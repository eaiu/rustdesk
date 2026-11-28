#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>

#if defined(__has_include) && __has_include(<ScreenCaptureKit/ScreenCaptureKit.h>)
#define RUSTDESK_HAS_SCREENCAPTUREKIT_SDK 1
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#else
#define RUSTDESK_HAS_SCREENCAPTUREKIT_SDK 0
#endif

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <memory>
#include <mutex>
#include <vector>

typedef void (*SckFrameCallback)(void *ctx, void *iosurface);
typedef void (*SckErrorCallback)(void *ctx, int64_t code, const char *message);

static void write_err(char *err_buf, size_t err_buf_len, const char *msg) {
    if (err_buf == nullptr || err_buf_len == 0) {
        return;
    }
    const char *safe = (msg != nullptr && msg[0] != '\0') ? msg : "unknown error";
    std::snprintf(err_buf, err_buf_len, "%s", safe);
}

#if RUSTDESK_HAS_SCREENCAPTUREKIT_SDK

namespace {

static void *const kSampleQueueKey = (void *)&kSampleQueueKey;
static constexpr int64_t kStartTimeoutSeconds = 5;
static constexpr int64_t kStopTimeoutSeconds = 2;

struct SckRuntime {
    bool available = false;
    void *dl_handle = nullptr;
    Class shareableContentClass = Nil;
    Class contentFilterClass = Nil;
    Class streamConfigClass = Nil;
    Class streamClass = Nil;
    CFStringRef statusKey = nullptr;
};

static const SckRuntime &get_sck_runtime() {
    static SckRuntime rt;
    static std::once_flag once;
    std::call_once(once, []() {
        @autoreleasepool {
            if (@available(macOS 12.3, *)) {
                void *handle = dlopen(
                    "/System/Library/Frameworks/ScreenCaptureKit.framework/ScreenCaptureKit",
                    RTLD_LAZY | RTLD_LOCAL);
                Class shareableContentClass = NSClassFromString(@"SCShareableContent");
                Class contentFilterClass = NSClassFromString(@"SCContentFilter");
                Class streamConfigClass = NSClassFromString(@"SCStreamConfiguration");
                Class streamClass = NSClassFromString(@"SCStream");

                CFStringRef statusKey = nullptr;
                if (handle != nullptr) {
                    void *sym = dlsym(handle, "SCStreamFrameInfoStatus");
                    if (sym != nullptr) {
                        NSString *key = *reinterpret_cast<NSString *const *>(sym);
                        if (key != nil) {
                            statusKey = (__bridge CFStringRef)key;
                        }
                    }
                }
                if (statusKey == nullptr) {
                    void *sym = dlsym(RTLD_DEFAULT, "SCStreamFrameInfoStatus");
                    if (sym != nullptr) {
                        NSString *key = *reinterpret_cast<NSString *const *>(sym);
                        if (key != nil) {
                            statusKey = (__bridge CFStringRef)key;
                        }
                    }
                }

                if (shareableContentClass != Nil &&
                    contentFilterClass != Nil &&
                    streamConfigClass != Nil &&
                    streamClass != Nil &&
                    statusKey != nullptr) {
                    rt.available = true;
                    rt.dl_handle = handle;
                    rt.shareableContentClass = shareableContentClass;
                    rt.contentFilterClass = contentFilterClass;
                    rt.streamConfigClass = streamConfigClass;
                    rt.streamClass = streamClass;
                    rt.statusKey = statusKey;
                }
            }
        }
    });
    return rt;
}

struct SckStreamState : public std::enable_shared_from_this<SckStreamState> {
    CGDirectDisplayID display_id = 0;
    size_t width = 0;
    size_t height = 0;
    OSType pixel_format = kCVPixelFormatType_32BGRA;

    // Never hold state_mutex and callback_mutex simultaneously.
    std::mutex callback_mutex;
    bool callbacks_active = true;
    SckFrameCallback frame_cb = nullptr;
    SckErrorCallback error_cb = nullptr;
    void *cb_ctx = nullptr;

    std::mutex state_mutex;
    bool stopped = false;
    bool destroying = false;
    bool filter_update_in_flight = false;
    bool filter_update_pending = false;
    std::vector<uint32_t> excluded_window_ids;
    uint64_t filter_generation = 0;

    // Stored as `id` so the struct compiles cleanly under older deployment targets.
    id stream = nil;
    id output = nil;
    dispatch_queue_t sample_queue = nil;
    dispatch_queue_t control_queue = nil;
};

struct SckStreamBox {
    std::shared_ptr<SckStreamState> state;
};

static std::vector<uint32_t> normalize_window_ids(const uint32_t *ids, size_t count) {
    std::vector<uint32_t> result;
    if (ids == nullptr || count == 0) {
        return result;
    }
    result.reserve(count);
    for (size_t i = 0; i < count; ++i) {
        if (ids[i] != 0) {
            result.push_back(ids[i]);
        }
    }
    std::sort(result.begin(), result.end());
    result.erase(std::unique(result.begin(), result.end()), result.end());
    return result;
}

API_AVAILABLE(macos(12.3))
static SCContentFilter *build_content_filter(
    const SckRuntime &rt,
    SCShareableContent *content,
    CGDirectDisplayID display_id,
    const std::vector<uint32_t> &sorted_excluded_ids,
    char *err_buf,
    size_t err_buf_len) {
    if (content == nil) {
        write_err(err_buf, err_buf_len, "SCShareableContent returned nil");
        return nil;
    }

    SCDisplay *target_display = nil;
    for (SCDisplay *display in content.displays) {
        if (display.displayID == display_id) {
            target_display = display;
            break;
        }
    }
    if (target_display == nil) {
        char msg[128];
        std::snprintf(msg, sizeof(msg), "Display %u not found in SCShareableContent", display_id);
        write_err(err_buf, err_buf_len, msg);
        return nil;
    }

    NSMutableArray<SCWindow *> *excluded_windows = [NSMutableArray array];
    if (!sorted_excluded_ids.empty()) {
        for (SCWindow *window in content.windows) {
            uint32_t wid = static_cast<uint32_t>(window.windowID);
            if (std::binary_search(sorted_excluded_ids.begin(), sorted_excluded_ids.end(), wid)) {
                [excluded_windows addObject:window];
            }
        }
    }

    return [(SCContentFilter *)[rt.contentFilterClass alloc]
         initWithDisplay:target_display
        excludingWindows:excluded_windows];
}

API_AVAILABLE(macos(12.3))
static void run_filter_update_step(std::shared_ptr<SckStreamState> state) {
    if (!state) {
        return;
    }
    dispatch_queue_t control_queue = state->control_queue;
    if (control_queue == nil) {
        return;
    }

    dispatch_async(control_queue, ^{
        @autoreleasepool {
            std::vector<uint32_t> target_ids;
            CGDirectDisplayID display_id = 0;
            SCStream *stream = nil;
            {
                std::lock_guard<std::mutex> lock(state->state_mutex);
                if (state->destroying || state->stopped || !state->filter_update_pending) {
                    state->filter_update_in_flight = false;
                    return;
                }
                state->filter_update_pending = false;
                target_ids = state->excluded_window_ids;
                display_id = state->display_id;
                stream = (SCStream *)state->stream;
                if (stream == nil) {
                    state->filter_update_in_flight = false;
                    return;
                }
            }

            const SckRuntime &rt = get_sck_runtime();
            if (!rt.available) {
                std::lock_guard<std::mutex> lock(state->state_mutex);
                state->filter_update_in_flight = false;
                return;
            }

            auto finish_or_continue = [state]() {
                bool run_again = false;
                {
                    std::lock_guard<std::mutex> lock(state->state_mutex);
                    if (!state->destroying && !state->stopped && state->filter_update_pending) {
                        run_again = true;
                    } else {
                        state->filter_update_in_flight = false;
                    }
                }
                if (run_again) {
                    run_filter_update_step(state);
                }
            };

            [rt.shareableContentClass
                getShareableContentExcludingDesktopWindows:NO
                                       onScreenWindowsOnly:NO
                                         completionHandler:^(SCShareableContent *content, NSError *error) {
                @autoreleasepool {
                    {
                        std::lock_guard<std::mutex> lock(state->state_mutex);
                        if (state->destroying || state->stopped) {
                            state->filter_update_in_flight = false;
                            return;
                        }
                    }

                    if (error != nil || content == nil) {
                        NSLog(@"[scrap::sck] Failed to refresh SCShareableContent for display %u: %@",
                              display_id, error);
                        finish_or_continue();
                        return;
                    }

                    char err_buf[256] = {0};
                    SCContentFilter *filter = build_content_filter(
                        rt, content, display_id, target_ids, err_buf, sizeof(err_buf));
                    if (filter == nil) {
                        NSLog(@"[scrap::sck] Failed to build updated SCContentFilter for display %u: %s",
                              display_id, err_buf);
                        finish_or_continue();
                        return;
                    }

                    [stream updateContentFilter:filter completionHandler:^(NSError *updateError) {
                        @autoreleasepool {
                            if (updateError != nil) {
                                NSLog(@"[scrap::sck] updateContentFilter failed for display %u: %@",
                                      display_id, updateError);
                            }
                            finish_or_continue();
                        }
                    }];
                }
            }];
        }
    });
}

}  // namespace

API_AVAILABLE(macos(12.3))
@interface RustDeskSCKStreamOutput : NSObject <SCStreamOutput, SCStreamDelegate> {
    std::weak_ptr<SckStreamState> _state;
}
- (instancetype)initWithState:(std::weak_ptr<SckStreamState>)state;
@end

API_AVAILABLE(macos(12.3))
@implementation RustDeskSCKStreamOutput

- (instancetype)initWithState:(std::weak_ptr<SckStreamState>)state {
    self = [super init];
    if (self != nil) {
        _state = std::move(state);
    }
    return self;
}

- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
                   ofType:(SCStreamOutputType)type {
    (void)stream;
    if (type != SCStreamOutputTypeScreen || sampleBuffer == nullptr) {
        return;
    }
    if (!CMSampleBufferIsValid(sampleBuffer)) {
        return;
    }

    auto state = _state.lock();
    if (!state) {
        return;
    }

    const SckRuntime &rt = get_sck_runtime();
    if (!rt.available || rt.statusKey == nullptr) {
        return;
    }

    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
    if (attachments == nullptr || CFArrayGetCount(attachments) == 0) {
        return;
    }
    CFDictionaryRef attachment = (CFDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
    if (attachment == nullptr) {
        return;
    }

    CFTypeRef statusValue = CFDictionaryGetValue(attachment, rt.statusKey);
    if (statusValue == nullptr || CFGetTypeID(statusValue) != CFNumberGetTypeID()) {
        return;
    }
    NSInteger status = -1;
    if (!CFNumberGetValue((CFNumberRef)statusValue, kCFNumberNSIntegerType, &status)) {
        return;
    }
    if ((SCFrameStatus)status != SCFrameStatusComplete) {
        return;
    }

    CVImageBufferRef imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (imageBuffer == nullptr) {
        return;
    }
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(imageBuffer);
    if (surface == nullptr) {
        return;
    }

    const size_t surf_w = IOSurfaceGetWidth(surface);
    const size_t surf_h = IOSurfaceGetHeight(surface);
    const size_t alloc_size = IOSurfaceGetAllocSize(surface);
    if (surf_w != state->width || surf_h != state->height || alloc_size == 0) {
        return;
    }
    if (state->pixel_format == kCVPixelFormatType_32BGRA) {
        const size_t bpr = IOSurfaceGetBytesPerRowOfPlane(surface, 0);
        if (bpr < state->width * 4 || alloc_size < bpr * state->height) {
            return;
        }
    }

    std::lock_guard<std::mutex> lock(state->callback_mutex);
    if (!state->callbacks_active || state->frame_cb == nullptr) {
        return;
    }
    // Frame::new on the Rust side immediately calls CFRetain + IOSurfaceIncrementUseCount
    // synchronously while sampleBuffer keeps this IOSurface alive.
    state->frame_cb(state->cb_ctx, (void *)surface);
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    @autoreleasepool {
        auto state = _state.lock();
        if (!state) {
            return;
        }

        {
            std::lock_guard<std::mutex> lock(state->state_mutex);
            state->stopped = true;
            if (state->destroying) {
                return;
            }
        }

        const int64_t code = (error != nil) ? static_cast<int64_t>(error.code) : 0;
        const char *desc = (error != nil && error.localizedDescription != nil)
            ? [error.localizedDescription UTF8String]
            : "stream stopped";

        std::lock_guard<std::mutex> lock(state->callback_mutex);
        if (!state->callbacks_active || state->error_cb == nullptr) {
            return;
        }
        state->error_cb(state->cb_ctx, code, desc);
    }
}

@end

#endif  // RUSTDESK_HAS_SCREENCAPTUREKIT_SDK

extern "C" bool sck_is_available(void) {
#if RUSTDESK_HAS_SCREENCAPTUREKIT_SDK
    return get_sck_runtime().available;
#else
    return false;
#endif
}

extern "C" void *sck_stream_create(
    uint32_t display_id,
    size_t width,
    size_t height,
    uint32_t pixel_format,
    bool show_cursor,
    bool preserve_aspect_ratio,
    double throttle_secs,
    int32_t queue_depth,
    const uint32_t *excluded_ids,
    size_t excluded_count,
    uint64_t excluded_generation,
    SckFrameCallback frame_cb,
    SckErrorCallback error_cb,
    void *cb_ctx,
    char *err_buf,
    size_t err_buf_len) {
#if !RUSTDESK_HAS_SCREENCAPTUREKIT_SDK
    (void)display_id;
    (void)width;
    (void)height;
    (void)pixel_format;
    (void)show_cursor;
    (void)preserve_aspect_ratio;
    (void)throttle_secs;
    (void)queue_depth;
    (void)excluded_ids;
    (void)excluded_count;
    (void)excluded_generation;
    (void)frame_cb;
    (void)error_cb;
    (void)cb_ctx;
    write_err(err_buf, err_buf_len, "Built without ScreenCaptureKit SDK headers");
    return nullptr;
#else
    @autoreleasepool {
        if (@available(macOS 12.3, *)) {
            const SckRuntime &rt = get_sck_runtime();
            if (!rt.available) {
                write_err(err_buf, err_buf_len, "ScreenCaptureKit runtime unavailable");
                return nullptr;
            }
            if (width == 0 || height == 0 || frame_cb == nullptr) {
                write_err(err_buf, err_buf_len, "Invalid ScreenCaptureKit stream arguments");
                return nullptr;
            }
            if ([NSThread isMainThread]) {
                write_err(err_buf, err_buf_len, "Refusing to start ScreenCaptureKit synchronously on main thread");
                return nullptr;
            }

            dispatch_semaphore_t content_sem = dispatch_semaphore_create(0);
            __block SCShareableContent *fetched_content = nil;
            __block NSError *content_error = nil;
            [rt.shareableContentClass
                getShareableContentExcludingDesktopWindows:NO
                                       onScreenWindowsOnly:NO
                                         completionHandler:^(SCShareableContent *content, NSError *error) {
                fetched_content = content;
                content_error = error;
                dispatch_semaphore_signal(content_sem);
            }];

            dispatch_time_t content_timeout =
                dispatch_time(DISPATCH_TIME_NOW, kStartTimeoutSeconds * NSEC_PER_SEC);
            if (dispatch_semaphore_wait(content_sem, content_timeout) != 0) {
                write_err(err_buf, err_buf_len, "Timed out waiting for SCShareableContent");
                return nullptr;
            }
            if (content_error != nil || fetched_content == nil) {
                const char *desc = (content_error != nil && content_error.localizedDescription != nil)
                    ? [content_error.localizedDescription UTF8String]
                    : "SCShareableContent failed";
                write_err(err_buf, err_buf_len, desc);
                return nullptr;
            }

            std::vector<uint32_t> sorted_excluded = normalize_window_ids(excluded_ids, excluded_count);
            SCContentFilter *filter = build_content_filter(
                rt, fetched_content, display_id, sorted_excluded, err_buf, err_buf_len);
            if (filter == nil) {
                return nullptr;
            }

            SCStreamConfiguration *cfg = [(SCStreamConfiguration *)[rt.streamConfigClass alloc] init];
            cfg.width = width;
            cfg.height = height;
            cfg.pixelFormat = static_cast<OSType>(pixel_format);
            cfg.showsCursor = show_cursor ? YES : NO;
            if (throttle_secs > 0.0) {
                cfg.minimumFrameInterval = CMTimeMakeWithSeconds(throttle_secs, 600);
            } else {
                cfg.minimumFrameInterval = CMTimeMake(1, 60);
            }
            cfg.queueDepth = (queue_depth >= 1 && queue_depth <= 8) ? queue_depth : 3;
            if (@available(macOS 13.0, *)) {
                cfg.capturesAudio = NO;
            }
            if (@available(macOS 14.0, *)) {
                cfg.preservesAspectRatio = preserve_aspect_ratio ? YES : NO;
            }

            auto state = std::make_shared<SckStreamState>();
            state->display_id = display_id;
            state->width = width;
            state->height = height;
            state->pixel_format = static_cast<OSType>(pixel_format);
            state->frame_cb = frame_cb;
            state->error_cb = error_cb;
            state->cb_ctx = cb_ctx;
            state->excluded_window_ids = std::move(sorted_excluded);
            state->filter_generation = excluded_generation;

            dispatch_queue_attr_t sample_attr = dispatch_queue_attr_make_with_qos_class(
                DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
            state->sample_queue = dispatch_queue_create("com.rustdesk.scrap.sck.sample", sample_attr);
            dispatch_queue_set_specific(state->sample_queue, kSampleQueueKey, state.get(), nullptr);

            dispatch_queue_attr_t ctrl_attr = dispatch_queue_attr_make_with_qos_class(
                DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
            state->control_queue = dispatch_queue_create("com.rustdesk.scrap.sck.control", ctrl_attr);

            RustDeskSCKStreamOutput *output =
                [[RustDeskSCKStreamOutput alloc] initWithState:std::weak_ptr<SckStreamState>(state)];
            SCStream *stream = [(SCStream *)[rt.streamClass alloc]
                initWithFilter:filter
                 configuration:cfg
                      delegate:output];
            if (stream == nil) {
                write_err(err_buf, err_buf_len, "Failed to allocate SCStream");
                return nullptr;
            }

            NSError *add_error = nil;
            if (![stream addStreamOutput:output
                                    type:SCStreamOutputTypeScreen
                      sampleHandlerQueue:state->sample_queue
                                   error:&add_error]) {
                const char *desc = (add_error != nil && add_error.localizedDescription != nil)
                    ? [add_error.localizedDescription UTF8String]
                    : "addStreamOutput failed";
                write_err(err_buf, err_buf_len, desc);
                return nullptr;
            }

            state->stream = stream;
            state->output = output;

            dispatch_semaphore_t start_sem = dispatch_semaphore_create(0);
            __block NSError *start_error = nil;
            [stream startCaptureWithCompletionHandler:^(NSError *error) {
                start_error = error;
                dispatch_semaphore_signal(start_sem);
            }];

            dispatch_time_t start_timeout =
                dispatch_time(DISPATCH_TIME_NOW, kStartTimeoutSeconds * NSEC_PER_SEC);
            if (dispatch_semaphore_wait(start_sem, start_timeout) != 0) {
                {
                    std::lock_guard<std::mutex> slock(state->state_mutex);
                    state->destroying = true;
                }
                {
                    std::lock_guard<std::mutex> clock(state->callback_mutex);
                    state->callbacks_active = false;
                    state->frame_cb = nullptr;
                    state->error_cb = nullptr;
                    state->cb_ctx = nullptr;
                }
                NSError *rm_err = nil;
                [stream removeStreamOutput:output type:SCStreamOutputTypeScreen error:&rm_err];
                [stream stopCaptureWithCompletionHandler:^(NSError * _Nullable) {}];
                write_err(err_buf, err_buf_len, "Timed out starting SCStream capture");
                return nullptr;
            }

            if (start_error != nil) {
                {
                    std::lock_guard<std::mutex> slock(state->state_mutex);
                    state->destroying = true;
                }
                {
                    std::lock_guard<std::mutex> clock(state->callback_mutex);
                    state->callbacks_active = false;
                    state->frame_cb = nullptr;
                    state->error_cb = nullptr;
                    state->cb_ctx = nullptr;
                }
                NSError *rm_err = nil;
                [stream removeStreamOutput:output type:SCStreamOutputTypeScreen error:&rm_err];
                const char *desc = (start_error.localizedDescription != nil)
                    ? [start_error.localizedDescription UTF8String]
                    : "startCaptureWithCompletionHandler failed";
                write_err(err_buf, err_buf_len, desc);
                return nullptr;
            }

            return new SckStreamBox{std::move(state)};
        }

        write_err(err_buf, err_buf_len, "macOS 12.3+ required for ScreenCaptureKit");
        return nullptr;
    }
#endif
}

extern "C" void sck_stream_update_excluded_windows(
    void *stream_handle,
    const uint32_t *excluded_ids,
    size_t excluded_count,
    uint64_t generation) {
#if !RUSTDESK_HAS_SCREENCAPTUREKIT_SDK
    (void)stream_handle;
    (void)excluded_ids;
    (void)excluded_count;
    (void)generation;
#else
    if (stream_handle == nullptr) {
        return;
    }
    if (@available(macOS 12.3, *)) {
        auto *box = static_cast<SckStreamBox *>(stream_handle);
        auto state = box->state;
        if (!state) {
            return;
        }

        std::vector<uint32_t> normalized = normalize_window_ids(excluded_ids, excluded_count);
        bool should_dispatch = false;
        {
            std::lock_guard<std::mutex> lock(state->state_mutex);
            if (state->destroying || state->stopped || generation <= state->filter_generation) {
                return;
            }
            state->excluded_window_ids = std::move(normalized);
            state->filter_generation = generation;
            state->filter_update_pending = true;
            if (!state->filter_update_in_flight) {
                state->filter_update_in_flight = true;
                should_dispatch = true;
            }
        }

        if (should_dispatch) {
            run_filter_update_step(std::move(state));
        }
    }
#endif
}

extern "C" void sck_stream_destroy(void *stream_handle) {
#if !RUSTDESK_HAS_SCREENCAPTUREKIT_SDK
    (void)stream_handle;
#else
    if (stream_handle == nullptr) {
        return;
    }
    @autoreleasepool {
        std::unique_ptr<SckStreamBox> box(static_cast<SckStreamBox *>(stream_handle));
        auto state = box->state;
        if (!state) {
            return;
        }

        id raw_stream = nil;
        id raw_output = nil;
        bool already_stopped = false;
        {
            std::lock_guard<std::mutex> lock(state->state_mutex);
            state->destroying = true;
            state->filter_update_pending = false;
            already_stopped = state->stopped;
            raw_stream = state->stream;
            raw_output = state->output;
        }
        {
            std::lock_guard<std::mutex> lock(state->callback_mutex);
            state->callbacks_active = false;
            state->frame_cb = nullptr;
            state->error_cb = nullptr;
            state->cb_ctx = nullptr;
        }

        if (@available(macOS 12.3, *)) {
            SCStream *stream = (SCStream *)raw_stream;
            RustDeskSCKStreamOutput *output = (RustDeskSCKStreamOutput *)raw_output;
            if (stream != nil) {
                if (!already_stopped) {
                    const bool on_sample_queue =
                        (dispatch_get_specific(kSampleQueueKey) == state.get());
                    if (on_sample_queue) {
                        [stream stopCaptureWithCompletionHandler:^(NSError * _Nullable) {}];
                    } else {
                        dispatch_semaphore_t stop_sem = dispatch_semaphore_create(0);
                        [stream stopCaptureWithCompletionHandler:^(NSError * _Nullable) {
                            dispatch_semaphore_signal(stop_sem);
                        }];
                        dispatch_time_t stop_timeout =
                            dispatch_time(DISPATCH_TIME_NOW, kStopTimeoutSeconds * NSEC_PER_SEC);
                        dispatch_semaphore_wait(stop_sem, stop_timeout);
                    }
                }
                if (output != nil) {
                    NSError *rm_err = nil;
                    [stream removeStreamOutput:output type:SCStreamOutputTypeScreen error:&rm_err];
                }
            }
        }

        {
            std::lock_guard<std::mutex> lock(state->state_mutex);
            state->stream = nil;
            state->output = nil;
        }
    }
#endif
}
