use std::{
    ptr,
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    },
};

use block::{Block, ConcreteBlock};
use hbb_common::{libc::c_void, log};

use super::{
    config::Config,
    display::Display,
    ffi::*,
    frame::Frame,
    sck::{self, SckCapturer},
};

static ACTIVE_LEGACY_COUNT: AtomicUsize = AtomicUsize::new(0);

pub fn is_legacy_capture_active() -> bool {
    ACTIVE_LEGACY_COUNT.load(Ordering::Acquire) > 0
}

struct LegacyCapturer {
    stream: CGDisplayStreamRef,
    queue: DispatchQueue,
    stopped: Arc<Mutex<bool>>,
}

impl LegacyCapturer {
    fn new<F: Fn(Frame) + 'static>(
        display: Display,
        width: usize,
        height: usize,
        format: PixelFormat,
        config: Config,
        handler: F,
    ) -> Result<Self, CGError> {
        let stopped = Arc::new(Mutex::new(false));
        let cloned_stopped = stopped.clone();
        let handler: FrameAvailableHandler = ConcreteBlock::new(move |status, _, surface, _| {
            use self::CGDisplayStreamFrameStatus::*;
            if status == Stopped {
                let mut lock = cloned_stopped.lock().unwrap();
                *lock = true;
                return;
            }
            if status == FrameComplete {
                handler(unsafe { Frame::new(surface) });
            }
        })
        .copy();

        let queue = unsafe {
            dispatch_queue_create(
                b"quadrupleslap.scrap\0".as_ptr() as *const i8,
                ptr::null_mut(),
            )
        };

        let stream = unsafe {
            let config = config.build();
            let stream = CGDisplayStreamCreateWithDispatchQueue(
                display.id(),
                width,
                height,
                format,
                config,
                queue,
                &*handler as *const Block<_, _> as *const c_void,
            );
            CFRelease(config);
            stream
        };

        if stream.is_null() {
            unsafe {
                dispatch_release(queue);
            }
            return Err(CGError::Failure);
        }

        match unsafe { CGDisplayStreamStart(stream) } {
            CGError::Success => {
                ACTIVE_LEGACY_COUNT.fetch_add(1, Ordering::AcqRel);
                Ok(Self {
                    stream,
                    queue,
                    stopped,
                })
            }
            x => {
                unsafe {
                    CFRelease(stream);
                    dispatch_release(queue);
                }
                Err(x)
            }
        }
    }
}

impl Drop for LegacyCapturer {
    fn drop(&mut self) {
        unsafe {
            let _ = CGDisplayStreamStop(self.stream);
            loop {
                if *self.stopped.lock().unwrap() {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(30));
            }
            CFRelease(self.stream);
            dispatch_release(self.queue);
        }
        ACTIVE_LEGACY_COUNT.fetch_sub(1, Ordering::AcqRel);
    }
}

enum Backend {
    Sck(SckCapturer),
    #[allow(dead_code)]
    Legacy(LegacyCapturer),
}

pub struct Capturer {
    backend: Backend,

    width: usize,
    height: usize,
    format: PixelFormat,
    display: Display,
}

impl Capturer {
    pub fn new<F: Fn(Frame) + 'static>(
        display: Display,
        width: usize,
        height: usize,
        format: PixelFormat,
        config: Config,
        handler: F,
    ) -> Result<Capturer, CGError> {
        let backend = if sck::is_sck_available() {
            match SckCapturer::new(display, width, height, format, &config, handler) {
                Ok(sck) => {
                    log::info!(
                        "Started ScreenCaptureKit capture for display {} ({}x{}, cursor={})",
                        display.id(),
                        width,
                        height,
                        config.cursor
                    );
                    Backend::Sck(sck)
                }
                Err((reason, fallback_handler)) => {
                    log::warn!(
                        "ScreenCaptureKit capture failed for display {} ({}); falling back to legacy CGDisplayStream",
                        display.id(),
                        reason
                    );
                    let legacy = LegacyCapturer::new(
                        display,
                        width,
                        height,
                        format,
                        config,
                        move |frame| fallback_handler(frame),
                    )?;
                    log::warn!(
                        "Started legacy CGDisplayStream capture for display {} ({}x{})",
                        display.id(),
                        width,
                        height
                    );
                    Backend::Legacy(legacy)
                }
            }
        } else {
            log::warn!(
                "ScreenCaptureKit unavailable for display {}; falling back to legacy CGDisplayStream",
                display.id()
            );
            let legacy = LegacyCapturer::new(display, width, height, format, config, handler)?;
            log::warn!(
                "Started legacy CGDisplayStream capture for display {} ({}x{})",
                display.id(),
                width,
                height
            );
            Backend::Legacy(legacy)
        };

        Ok(Capturer {
            backend,
            width,
            height,
            format,
            display,
        })
    }

    pub fn stopped_error(&self) -> Option<String> {
        match &self.backend {
            Backend::Sck(sck) => sck.stopped_error(),
            Backend::Legacy(_) => None,
        }
    }

    pub fn width(&self) -> usize {
        self.width
    }
    pub fn height(&self) -> usize {
        self.height
    }
    pub fn format(&self) -> PixelFormat {
        self.format
    }
    pub fn display(&self) -> Display {
        self.display
    }
}
