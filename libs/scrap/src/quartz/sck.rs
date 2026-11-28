use std::{
    ffi::CStr,
    os::raw::c_char,
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        Arc, Mutex,
    },
};

use hbb_common::{libc::c_void, log};

use super::{
    config::Config,
    display::Display,
    ffi::{IOSurfaceRef, PixelFormat},
    frame::Frame,
};

type SckFrameCallback = unsafe extern "C" fn(ctx: *mut c_void, iosurface: *mut c_void);
type SckErrorCallback =
    unsafe extern "C" fn(ctx: *mut c_void, code: i64, message: *const c_char);

extern "C" {
    fn sck_is_available() -> bool;
    fn sck_stream_create(
        display_id: u32,
        width: usize,
        height: usize,
        pixel_format: u32,
        show_cursor: bool,
        preserve_aspect_ratio: bool,
        throttle_secs: f64,
        queue_depth: i32,
        excluded_ids: *const u32,
        excluded_count: usize,
        excluded_generation: u64,
        frame_cb: SckFrameCallback,
        error_cb: SckErrorCallback,
        cb_ctx: *mut c_void,
        err_buf: *mut c_char,
        err_buf_len: usize,
    ) -> *mut c_void;
    fn sck_stream_update_excluded_windows(
        stream_handle: *mut c_void,
        excluded_ids: *const u32,
        excluded_count: usize,
        generation: u64,
    );
    fn sck_stream_destroy(stream_handle: *mut c_void);
}

#[derive(Default)]
struct ExcludedWindowState {
    ids: Vec<u32>,
    generation: u64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct StreamHandle(*mut c_void);

unsafe impl Send for StreamHandle {}

lazy_static::lazy_static! {
    static ref EXCLUDED_WINDOW_STATE: Mutex<ExcludedWindowState> =
        Mutex::new(ExcludedWindowState::default());
    static ref ACTIVE_SCK_STREAMS: Mutex<Vec<StreamHandle>> = Mutex::new(Vec::new());
}

static ACTIVE_SCK_COUNT: AtomicUsize = AtomicUsize::new(0);

fn normalize_excluded_ids(ids: &[u32]) -> Vec<u32> {
    let mut normalized: Vec<u32> = ids.iter().copied().filter(|&id| id != 0).collect();
    normalized.sort_unstable();
    normalized.dedup();
    normalized
}

fn snapshot_excluded_state() -> (Vec<u32>, u64) {
    let state = EXCLUDED_WINDOW_STATE
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    (state.ids.clone(), state.generation)
}

pub fn set_excluded_window_ids(ids: &[u32]) {
    let normalized = normalize_excluded_ids(ids);
    let updated = {
        let mut state = EXCLUDED_WINDOW_STATE
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if state.ids == normalized {
            None
        } else {
            state.ids = normalized;
            state.generation = state.generation.saturating_add(1);
            Some((state.ids.clone(), state.generation))
        }
    };

    if let Some((excluded_ids, generation)) = updated {
        let streams = ACTIVE_SCK_STREAMS
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let ptr = if excluded_ids.is_empty() {
            ptr::null()
        } else {
            excluded_ids.as_ptr()
        };
        for handle in streams.iter() {
            unsafe {
                sck_stream_update_excluded_windows(handle.0, ptr, excluded_ids.len(), generation);
            }
        }
    }
}

pub fn is_sck_available() -> bool {
    unsafe { sck_is_available() }
}

pub fn is_sck_capture_active() -> bool {
    ACTIVE_SCK_COUNT.load(Ordering::Acquire) > 0
}

struct SckCallbackContext {
    display_id: u32,
    handler: Option<Box<dyn Fn(Frame) + 'static>>,
    stop_error: Arc<Mutex<Option<String>>>,
    active_counted: Arc<AtomicBool>,
}

impl SckCallbackContext {
    fn mark_inactive(&self) {
        if self.active_counted.swap(false, Ordering::AcqRel) {
            ACTIVE_SCK_COUNT.fetch_sub(1, Ordering::AcqRel);
        }
    }
}

unsafe extern "C" fn sck_frame_trampoline(ctx: *mut c_void, iosurface: *mut c_void) {
    if ctx.is_null() || iosurface.is_null() {
        return;
    }
    let ctx = &*(ctx as *const SckCallbackContext);
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let Some(ref handler) = ctx.handler {
            handler(Frame::new(iosurface as IOSurfaceRef));
        }
    }));
}

unsafe extern "C" fn sck_error_trampoline(
    ctx: *mut c_void,
    code: i64,
    message: *const c_char,
) {
    if ctx.is_null() {
        return;
    }
    let ctx = &*(ctx as *const SckCallbackContext);
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let msg = if message.is_null() {
            "unknown error".to_string()
        } else {
            CStr::from_ptr(message).to_string_lossy().into_owned()
        };
        log::warn!(
            "ScreenCaptureKit stream stopped for display {} (code={}): {}",
            ctx.display_id,
            code,
            msg
        );
        let mut guard = ctx.stop_error.lock().unwrap_or_else(|e| e.into_inner());
        if guard.is_none() {
            *guard = Some(format!(
                "ScreenCaptureKit stream stopped (code {}): {}",
                code, msg
            ));
        }
        ctx.mark_inactive();
        drop(guard);
    }));
}

pub(super) struct SckCapturer {
    handle: StreamHandle,
    ctx_ptr: *mut SckCallbackContext,
    stop_error: Arc<Mutex<Option<String>>>,
    active_counted: Arc<AtomicBool>,
}

impl SckCapturer {
    pub(super) fn new<F: Fn(Frame) + 'static>(
        display: Display,
        width: usize,
        height: usize,
        format: PixelFormat,
        config: &Config,
        handler: F,
    ) -> Result<Self, (String, Box<dyn Fn(Frame) + 'static>)> {
        let (initial_ids, initial_gen) = snapshot_excluded_state();
        let stop_error = Arc::new(Mutex::new(None));
        let active_counted = Arc::new(AtomicBool::new(false));
        let ctx = Box::new(SckCallbackContext {
            display_id: display.id(),
            handler: Some(Box::new(handler)),
            stop_error: stop_error.clone(),
            active_counted: active_counted.clone(),
        });
        let ctx_ptr = Box::into_raw(ctx);

        let mut err_buf = [0 as c_char; 512];
        let ids_ptr = if initial_ids.is_empty() {
            ptr::null()
        } else {
            initial_ids.as_ptr()
        };

        let raw_handle = unsafe {
            sck_stream_create(
                display.id(),
                width,
                height,
                format as i32 as u32,
                config.cursor,
                config.letterbox,
                config.throttle,
                config.queue_length as i32,
                ids_ptr,
                initial_ids.len(),
                initial_gen,
                sck_frame_trampoline,
                sck_error_trampoline,
                ctx_ptr as *mut c_void,
                err_buf.as_mut_ptr(),
                err_buf.len(),
            )
        };

        if raw_handle.is_null() {
            let reason = unsafe { CStr::from_ptr(err_buf.as_ptr()) }
                .to_string_lossy()
                .into_owned();
            let mut boxed = unsafe { Box::from_raw(ctx_ptr) };
            let recovered_handler = boxed
                .handler
                .take()
                .unwrap_or_else(|| Box::new(|_| {}));
            return Err((reason, recovered_handler));
        }

        let handle = StreamHandle(raw_handle);
        {
            let stopped = stop_error.lock().unwrap_or_else(|e| e.into_inner());
            if stopped.is_none() {
                ACTIVE_SCK_COUNT.fetch_add(1, Ordering::AcqRel);
                active_counted.store(true, Ordering::Release);
            }
        }

        // Register before re-checking excluded window generation so updates that raced
        // with stream startup are never missed.
        {
            let mut streams = ACTIVE_SCK_STREAMS
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            streams.push(handle);
        }
        let (current_ids, current_gen) = snapshot_excluded_state();
        if current_gen != initial_gen {
            let streams = ACTIVE_SCK_STREAMS
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if streams.contains(&handle) {
                let ptr = if current_ids.is_empty() {
                    ptr::null()
                } else {
                    current_ids.as_ptr()
                };
                unsafe {
                    sck_stream_update_excluded_windows(
                        handle.0,
                        ptr,
                        current_ids.len(),
                        current_gen,
                    );
                }
            }
        }

        Ok(Self {
            handle,
            ctx_ptr,
            stop_error,
            active_counted,
        })
    }

    pub(super) fn stopped_error(&self) -> Option<String> {
        self.stop_error
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

impl Drop for SckCapturer {
    fn drop(&mut self) {
        {
            let mut streams = ACTIVE_SCK_STREAMS
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if let Some(pos) = streams.iter().position(|h| *h == self.handle) {
                streams.swap_remove(pos);
            }
        }

        unsafe {
            sck_stream_destroy(self.handle.0);
            drop(Box::from_raw(self.ctx_ptr));
        }

        if self.active_counted.swap(false, Ordering::AcqRel) {
            ACTIVE_SCK_COUNT.fetch_sub(1, Ordering::AcqRel);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{
        is_sck_available, is_sck_capture_active, normalize_excluded_ids,
        set_excluded_window_ids, snapshot_excluded_state,
    };
    use crate::quartz::is_legacy_capture_active;

    #[test]
    fn normalize_excluded_ids_filters_zero_sorts_and_dedups() {
        assert_eq!(normalize_excluded_ids(&[]), Vec::<u32>::new());
        assert_eq!(normalize_excluded_ids(&[0, 0]), Vec::<u32>::new());
        assert_eq!(
            normalize_excluded_ids(&[0, 42, 7, 42, 0, 15, 7]),
            vec![7, 15, 42]
        );
    }

    #[test]
    fn set_excluded_window_ids_tracks_dedup_and_generation() {
        set_excluded_window_ids(&[]);
        let (ids0, gen0) = snapshot_excluded_state();
        assert!(ids0.is_empty());

        set_excluded_window_ids(&[101, 0, 55, 101]);
        let (ids1, gen1) = snapshot_excluded_state();
        assert_eq!(ids1, vec![55, 101]);
        assert_eq!(gen1, gen0 + 1);

        // Equivalent set in different order / with duplicates must not bump generation.
        set_excluded_window_ids(&[55, 101, 0, 55]);
        let (ids2, gen2) = snapshot_excluded_state();
        assert_eq!(ids2, vec![55, 101]);
        assert_eq!(gen2, gen1);

        set_excluded_window_ids(&[]);
        let (ids3, gen3) = snapshot_excluded_state();
        assert!(ids3.is_empty());
        assert_eq!(gen3, gen2 + 1);
    }

    #[test]
    fn sck_availability_and_initial_capture_telemetry() {
        assert!(is_sck_available());
        assert!(!is_sck_capture_active());
        assert!(!is_legacy_capture_active());
    }
}
