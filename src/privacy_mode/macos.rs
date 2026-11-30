use super::{PrivacyMode, PrivacyModeState, INVALID_PRIVACY_MODE_CONN_ID};
use crate::{ipc::Data, server::AUTHED_CONNS};
use base::config::keys::{
    OPTION_MAC_PRIVACY_MODE_IMAGE_PATH, OPTION_MAC_PRIVACY_MODE_STYLE,
    OPTION_MAC_PRIVACY_MODE_TEXT,
};
use hbb_common::{
    anyhow::anyhow, bail, config::Config, log, tokio::sync::mpsc::UnboundedSender, ResultType,
};
use scrap::quartz::{is_legacy_capture_active, is_sck_available, set_excluded_window_ids};
use std::{ffi::CString, os::raw::c_char, panic::catch_unwind, ptr, slice, sync::Once};

type MacPrivacyModeExitCallback = extern "C" fn(i32);
pub type MacPrivacyOverlayWindowsCallback = extern "C" fn(*const u32, usize);

const MAC_PRIVACY_EXIT_LOCAL_ESCAPE: i32 = 1;
const MAC_PRIVACY_EXIT_ERROR: i32 = 2;

pub const PRIVACY_OVERLAY_STYLE_BLACK: &str = "black";
pub const PRIVACY_OVERLAY_STYLE_IMAGE: &str = "image";
pub const PRIVACY_OVERLAY_STYLE_TEXT: &str = "text";

#[link(name = "Carbon", kind = "framework")]
extern "C" {
    fn MacSetPrivacyMode(on: bool) -> bool;
    fn MacSetPrivacyModeExitCallback(callback: Option<MacPrivacyModeExitCallback>);
    fn MacIsPrivacyModeActive() -> bool;
    fn MacConfigurePrivacyOverlay(
        style: *const c_char,
        image_path: *const c_char,
        custom_text: *const c_char,
    );
    fn MacSetPrivacyOverlayWindowsCallback(callback: Option<MacPrivacyOverlayWindowsCallback>);
    fn MacGetPrivacyOverlayWindowIds(out_ids: *mut u32, max_count: usize) -> usize;
}

pub const PRIVACY_MODE_IMPL: &str = "privacy_mode_impl_macos";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrivacyOverlayConfig {
    pub style: String,
    pub image_path: String,
    pub custom_text: String,
}

pub fn normalize_overlay_style(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        PRIVACY_OVERLAY_STYLE_IMAGE => PRIVACY_OVERLAY_STYLE_IMAGE,
        PRIVACY_OVERLAY_STYLE_TEXT => PRIVACY_OVERLAY_STYLE_TEXT,
        _ => PRIVACY_OVERLAY_STYLE_BLACK,
    }
}

fn overlay_config_from_reader(get_opt: impl Fn(&str) -> String) -> PrivacyOverlayConfig {
    PrivacyOverlayConfig {
        style: normalize_overlay_style(&get_opt(OPTION_MAC_PRIVACY_MODE_STYLE)).to_owned(),
        image_path: get_opt(OPTION_MAC_PRIVACY_MODE_IMAGE_PATH).trim().to_owned(),
        custom_text: get_opt(OPTION_MAC_PRIVACY_MODE_TEXT),
    }
}

pub fn read_overlay_config() -> PrivacyOverlayConfig {
    overlay_config_from_reader(Config::get_option)
}

fn to_c_string_sanitized(value: &str) -> CString {
    match CString::new(value) {
        Ok(cstr) => cstr,
        Err(_) => CString::new(value.replace('\0', "")).unwrap_or_default(),
    }
}

pub fn configure_privacy_overlay(config: &PrivacyOverlayConfig) {
    let style = to_c_string_sanitized(normalize_overlay_style(&config.style));
    let image_path = to_c_string_sanitized(&config.image_path);
    let custom_text = to_c_string_sanitized(&config.custom_text);
    unsafe {
        MacConfigurePrivacyOverlay(style.as_ptr(), image_path.as_ptr(), custom_text.as_ptr());
    }
}

pub fn configure_overlay_from_config() {
    let config = read_overlay_config();
    configure_privacy_overlay(&config);
}

pub fn set_overlay_windows_callback(callback: Option<MacPrivacyOverlayWindowsCallback>) {
    unsafe {
        MacSetPrivacyOverlayWindowsCallback(callback);
    }
}

pub fn get_overlay_window_ids() -> Vec<u32> {
    let count = unsafe { MacGetPrivacyOverlayWindowIds(ptr::null_mut(), 0) };
    if count == 0 {
        return Vec::new();
    }
    let mut ids = vec![0u32; count];
    let written = unsafe { MacGetPrivacyOverlayWindowIds(ids.as_mut_ptr(), ids.len()) };
    ids.truncate(written);
    ids
}

fn check_sck_privacy_readiness(sck_available: bool, legacy_capture_active: bool) -> ResultType<()> {
    if !sck_available {
        log::error!(
            "Refusing to enable macOS privacy mode: ScreenCaptureKit is unavailable (requires macOS 12.3+)"
        );
        bail!("Privacy mode on macOS requires ScreenCaptureKit (macOS 12.3 or later).");
    }
    if legacy_capture_active {
        log::error!(
            "Refusing to enable macOS privacy mode: legacy CGDisplayStream capture is active and cannot exclude the privacy overlay"
        );
        bail!("Privacy mode cannot be enabled while legacy screen capture is active.");
    }
    Ok(())
}

fn check_sck_ready_for_privacy() -> ResultType<()> {
    check_sck_privacy_readiness(is_sck_available(), is_legacy_capture_active())
}

fn clear_sck_excluded_windows() {
    set_excluded_window_ids(&[]);
}

fn forward_overlay_window_ids(
    window_ids: *const u32,
    count: usize,
    set_excluded: impl FnOnce(&[u32]),
) {
    let ids = if window_ids.is_null() || count == 0 {
        &[]
    } else {
        // SAFETY: `MacSetPrivacyOverlayWindowsCallback` invokes this synchronously
        // with a valid `window_ids` buffer of length `count` (or null with 0).
        unsafe { slice::from_raw_parts(window_ids, count) }
    };
    set_excluded(ids);
}

extern "C" fn on_native_overlay_windows_changed(window_ids: *const u32, count: usize) {
    let _ = catch_unwind(|| {
        forward_overlay_window_ids(window_ids, count, set_excluded_window_ids);
    });
}

fn mac_set_privacy_mode(on: bool) -> bool {
    unsafe { MacSetPrivacyMode(on) }
}

fn exit_reason_to_state(reason: i32) -> PrivacyModeState {
    match reason {
        MAC_PRIVACY_EXIT_LOCAL_ESCAPE => PrivacyModeState::OffByPeer,
        MAC_PRIVACY_EXIT_ERROR => PrivacyModeState::OffUnknown,
        _ => PrivacyModeState::OffUnknown,
    }
}

fn notify_privacy_mode_exit<'a>(
    connections: impl IntoIterator<Item = (i32, &'a UnboundedSender<Data>)>,
    owner_id: i32,
    state: PrivacyModeState,
    impl_key: &str,
) -> ResultType<()> {
    let Some((_, sender)) = connections
        .into_iter()
        .find(|(conn_id, _)| *conn_id == owner_id)
    else {
        bail!("Privacy mode owner connection {} is unavailable.", owner_id);
    };
    sender.send(Data::PrivacyModeState((
        owner_id,
        state,
        impl_key.to_owned(),
    )))?;
    Ok(())
}

fn notify_owner_connection(owner_id: i32, state: PrivacyModeState, impl_key: &str) {
    let conns = AUTHED_CONNS.lock().unwrap();
    if let Err(err) = notify_privacy_mode_exit(
        conns.iter().map(|c| (c.conn_id, &c.sender)),
        owner_id,
        state,
        impl_key,
    ) {
        log::debug!("Skip notifying privacy mode owner {}: {}", owner_id, err);
    }
}

fn register_native_callbacks() {
    static REGISTER_ONCE: Once = Once::new();
    REGISTER_ONCE.call_once(|| unsafe {
        MacSetPrivacyModeExitCallback(Some(on_native_privacy_mode_exit));
        MacSetPrivacyOverlayWindowsCallback(Some(on_native_overlay_windows_changed));
    });
}

fn apply_native_exit_sync(
    mode: &mut dyn PrivacyMode,
    is_native_active: impl FnOnce() -> bool,
    reason: i32,
) -> Option<ResultType<()>> {
    if is_native_active() {
        return None;
    }
    Some(mode.turn_off_privacy(
        INVALID_PRIVACY_MODE_CONN_ID,
        Some(exit_reason_to_state(reason)),
    ))
}

fn sync_native_privacy_mode_exit(reason: i32, is_native_active: impl FnOnce() -> bool) {
    if let Some(Some(Err(e))) =
        super::with_privacy_mode(|mode| apply_native_exit_sync(mode, is_native_active, reason))
    {
        log::error!("Failed to sync native macOS privacy mode exit: {}", e);
    }
}

extern "C" fn on_native_privacy_mode_exit(reason: i32) {
    sync_native_privacy_mode_exit(reason, || unsafe { MacIsPrivacyModeActive() });
}

pub struct PrivacyModeImpl {
    impl_key: String,
    conn_id: i32,
    set_native_privacy_mode: fn(bool) -> bool,
    notify_owner: fn(i32, PrivacyModeState, &str),
    register_callback: fn(),
    configure_overlay: fn(),
    check_capture_backend: fn() -> ResultType<()>,
    clear_excluded_windows: fn(),
}

impl PrivacyModeImpl {
    pub fn new(impl_key: &str) -> Self {
        Self {
            impl_key: impl_key.to_owned(),
            conn_id: INVALID_PRIVACY_MODE_CONN_ID,
            set_native_privacy_mode: mac_set_privacy_mode,
            notify_owner: notify_owner_connection,
            register_callback: register_native_callbacks,
            configure_overlay: configure_overlay_from_config,
            check_capture_backend: check_sck_ready_for_privacy,
            clear_excluded_windows: clear_sck_excluded_windows,
        }
    }

    #[cfg(test)]
    fn with_hooks(
        impl_key: &str,
        set_native_privacy_mode: fn(bool) -> bool,
        notify_owner: fn(i32, PrivacyModeState, &str),
        register_callback: fn(),
        configure_overlay: fn(),
        check_capture_backend: fn() -> ResultType<()>,
        clear_excluded_windows: fn(),
    ) -> Self {
        Self {
            impl_key: impl_key.to_owned(),
            conn_id: INVALID_PRIVACY_MODE_CONN_ID,
            set_native_privacy_mode,
            notify_owner,
            register_callback,
            configure_overlay,
            check_capture_backend,
            clear_excluded_windows,
        }
    }
}

impl PrivacyMode for PrivacyModeImpl {
    fn is_async_privacy_mode(&self) -> bool {
        false
    }

    fn init(&self) -> ResultType<()> {
        (self.register_callback)();
        Ok(())
    }

    fn clear(&mut self) {
        (self.set_native_privacy_mode)(false);
        (self.clear_excluded_windows)();
        self.conn_id = INVALID_PRIVACY_MODE_CONN_ID;
        crate::platform::set_host_speaker_mute_privacy_active(false);
    }

    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
        if self.check_on_conn_id(conn_id)? {
            return Ok(true);
        }
        (self.check_capture_backend)()?;
        (self.register_callback)();
        (self.configure_overlay)();
        if !(self.set_native_privacy_mode)(true) {
            return Err(anyhow!("Failed to turn on privacy mode"));
        }
        self.conn_id = conn_id;
        crate::platform::set_host_speaker_mute_privacy_active(true);
        Ok(true)
    }

    fn turn_off_privacy(
        &mut self,
        conn_id: i32,
        state: Option<PrivacyModeState>,
    ) -> ResultType<()> {
        self.check_off_conn_id(conn_id)?;
        let prev_conn_id = self.conn_id;
        let success = (self.set_native_privacy_mode)(false);
        crate::platform::set_host_speaker_mute_privacy_active(false);
        if !success {
            return Err(anyhow!("Failed to turn off privacy mode"));
        }
        (self.clear_excluded_windows)();
        self.conn_id = INVALID_PRIVACY_MODE_CONN_ID;
        if prev_conn_id != INVALID_PRIVACY_MODE_CONN_ID {
            if let Some(state) = state {
                (self.notify_owner)(prev_conn_id, state, &self.impl_key);
            }
        }
        Ok(())
    }

    fn pre_conn_id(&self) -> i32 {
        self.conn_id
    }

    fn get_impl_key(&self) -> &str {
        &self.impl_key
    }
}

impl Drop for PrivacyModeImpl {
    fn drop(&mut self) {
        // Use the same cleanup logic as other code paths to keep conn_id consistent
        // and ensure all cleanup is centralized in one place.
        self.clear();
    }
}

fn turn_off_before_lock_with(
    conn_id: i32,
    get_owner: impl FnOnce() -> Option<i32>,
    turn_off: impl FnOnce(i32) -> Option<ResultType<()>>,
) {
    if get_owner() == Some(conn_id) {
        if let Some(Err(e)) = turn_off(conn_id) {
            log::error!("Failed to turn off privacy mode before locking: {}", e);
        }
    }
}

/// Most closes lock before the connection loop turns privacy mode off, and a lock shortcut
/// injected while the tap and the blackout are torn down can be lost (#15875).
pub fn turn_off_before_lock(conn_id: i32) {
    turn_off_before_lock_with(conn_id, super::get_privacy_mode_conn_id, |id| {
        super::turn_off_privacy(id, None)
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::tokio::sync::mpsc::{error::TryRecvError, unbounded_channel};
    use std::sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    };

    static TEST_NATIVE_ACTIVE: AtomicBool = AtomicBool::new(false);
    static TEST_NATIVE_FAIL_OFF: AtomicBool = AtomicBool::new(false);
    static TEST_NOTIFICATIONS: Mutex<Vec<(i32, PrivacyModeState, String)>> = Mutex::new(Vec::new());
    static TEST_CALL_ORDER: Mutex<Vec<&'static str>> = Mutex::new(Vec::new());
    static TEST_LOCK: Mutex<()> = Mutex::new(());

    fn fake_set_native(on: bool) -> bool {
        TEST_CALL_ORDER
            .lock()
            .unwrap()
            .push(if on { "native_on" } else { "native_off" });
        if !on && TEST_NATIVE_FAIL_OFF.load(Ordering::SeqCst) {
            return false;
        }
        TEST_NATIVE_ACTIVE.store(on, Ordering::SeqCst);
        true
    }

    fn fake_notify_owner(conn_id: i32, state: PrivacyModeState, impl_key: &str) {
        TEST_NOTIFICATIONS
            .lock()
            .unwrap()
            .push((conn_id, state, impl_key.to_owned()));
    }

    fn noop_register() {}

    fn fake_configure_overlay() {
        TEST_CALL_ORDER.lock().unwrap().push("configure_overlay");
    }

    fn fake_check_backend_ok() -> ResultType<()> {
        TEST_CALL_ORDER.lock().unwrap().push("check_backend");
        Ok(())
    }

    fn fake_check_backend_err() -> ResultType<()> {
        TEST_CALL_ORDER.lock().unwrap().push("check_backend_err");
        bail!("legacy capture active");
    }

    fn fake_clear_excluded_windows() {
        TEST_CALL_ORDER
            .lock()
            .unwrap()
            .push("clear_excluded_windows");
    }

    extern "C" fn noop_overlay_windows_callback(_ids: *const u32, _count: usize) {}

    #[test]
    fn local_escape_clears_owner_and_notifies_peer() {
        let _guard = TEST_LOCK.lock().unwrap();
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        TEST_NOTIFICATIONS.lock().unwrap().clear();
        TEST_CALL_ORDER.lock().unwrap().clear();

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
            fake_configure_overlay,
            fake_check_backend_ok,
            fake_clear_excluded_windows,
        );
        assert!(mode.turn_on_privacy(42).unwrap());
        assert_eq!(mode.pre_conn_id(), 42);

        // Simulate native local escape teardown followed by Rust-side state sync.
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        apply_native_exit_sync(
            &mut mode,
            || TEST_NATIVE_ACTIVE.load(Ordering::SeqCst),
            MAC_PRIVACY_EXIT_LOCAL_ESCAPE,
        )
        .unwrap()
        .unwrap();

        assert_eq!(mode.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        let events = TEST_NOTIFICATIONS.lock().unwrap();
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].0, 42);
        assert!(matches!(events[0].1, PrivacyModeState::OffByPeer));
        assert_eq!(events[0].2, PRIVACY_MODE_IMPL);
        drop(events);

        // Reconnect with a new connection id succeeds without OCCUPIED error.
        assert!(mode.turn_on_privacy(99).unwrap());
        assert_eq!(mode.pre_conn_id(), 99);

        // Stale exit callback must not clear a newly activated privacy session.
        assert!(apply_native_exit_sync(
            &mut mode,
            || TEST_NATIVE_ACTIVE.load(Ordering::SeqCst),
            MAC_PRIVACY_EXIT_LOCAL_ESCAPE,
        )
        .is_none());
        assert_eq!(mode.pre_conn_id(), 99);
        assert_eq!(TEST_NOTIFICATIONS.lock().unwrap().len(), 1);
    }

    #[test]
    fn privacy_mode_exit_notifies_only_owner_channel() {
        const OWNER_CONN_ID: i32 = 7;
        const OTHER_CONN_ID: i32 = 8;
        let (owner_tx, mut owner_rx) = unbounded_channel();
        let (other_tx, mut other_rx) = unbounded_channel();
        let conns = [(OWNER_CONN_ID, &owner_tx), (OTHER_CONN_ID, &other_tx)];

        notify_privacy_mode_exit(
            conns,
            OWNER_CONN_ID,
            exit_reason_to_state(MAC_PRIVACY_EXIT_LOCAL_ESCAPE),
            PRIVACY_MODE_IMPL,
        )
        .unwrap();
        assert!(matches!(
            owner_rx.try_recv().unwrap(),
            Data::PrivacyModeState((OWNER_CONN_ID, PrivacyModeState::OffByPeer, impl_key))
                if impl_key == PRIVACY_MODE_IMPL
        ));
        assert_eq!(other_rx.try_recv().err(), Some(TryRecvError::Empty));

        notify_privacy_mode_exit(
            conns,
            OWNER_CONN_ID,
            exit_reason_to_state(MAC_PRIVACY_EXIT_ERROR),
            PRIVACY_MODE_IMPL,
        )
        .unwrap();
        assert!(matches!(
            owner_rx.try_recv().unwrap(),
            Data::PrivacyModeState((OWNER_CONN_ID, PrivacyModeState::OffUnknown, impl_key))
                if impl_key == PRIVACY_MODE_IMPL
        ));
        assert!(notify_privacy_mode_exit(conns, 999, PrivacyModeState::OffByPeer, PRIVACY_MODE_IMPL).is_err());
    }

    #[test]
    fn turn_off_before_lock_respects_ownership_and_post_escape_state() {
        let _guard = TEST_LOCK.lock().unwrap();
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        TEST_NOTIFICATIONS.lock().unwrap().clear();
        TEST_CALL_ORDER.lock().unwrap().clear();

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
            fake_configure_overlay,
            fake_check_backend_ok,
            fake_clear_excluded_windows,
        );
        assert!(mode.turn_on_privacy(11).unwrap());

        // Non-owner disconnect must not turn off privacy mode before lock.
        let owner = mode.pre_conn_id();
        turn_off_before_lock_with(
            22,
            || Some(owner),
            |id| Some(mode.turn_off_privacy(id, None)),
        );
        assert_eq!(mode.pre_conn_id(), 11);
        assert!(TEST_NATIVE_ACTIVE.load(Ordering::SeqCst));

        // Owner disconnect turns off privacy mode synchronously before lock.
        let owner = mode.pre_conn_id();
        turn_off_before_lock_with(
            11,
            || Some(owner),
            |id| Some(mode.turn_off_privacy(id, None)),
        );
        assert_eq!(mode.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        assert!(!TEST_NATIVE_ACTIVE.load(Ordering::SeqCst));
        assert!(TEST_NOTIFICATIONS.lock().unwrap().is_empty());

        // Calling again after local escape or turn-off is a no-op.
        let mut called = false;
        turn_off_before_lock_with(
            11,
            || Some(mode.pre_conn_id()),
            |_| {
                called = true;
                Some(Ok(()))
            },
        );
        assert!(!called);
    }

    #[test]
    fn failed_turn_off_preserves_owner_and_skips_notification() {
        let _guard = TEST_LOCK.lock().unwrap();
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        TEST_NOTIFICATIONS.lock().unwrap().clear();
        TEST_CALL_ORDER.lock().unwrap().clear();

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
            fake_configure_overlay,
            fake_check_backend_ok,
            fake_clear_excluded_windows,
        );
        assert!(mode.turn_on_privacy(5).unwrap());

        TEST_NATIVE_FAIL_OFF.store(true, Ordering::SeqCst);
        assert!(mode
            .turn_off_privacy(5, Some(PrivacyModeState::OffByPeer))
            .is_err());
        assert_eq!(mode.pre_conn_id(), 5);
        assert!(TEST_NOTIFICATIONS.lock().unwrap().is_empty());

        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        assert!(mode.turn_off_privacy(6, None).is_err());
        assert_eq!(mode.pre_conn_id(), 5);
    }

    #[test]
    fn overlay_style_normalization_and_option_parsing() {
        assert_eq!(normalize_overlay_style(""), PRIVACY_OVERLAY_STYLE_BLACK);
        assert_eq!(normalize_overlay_style("black"), PRIVACY_OVERLAY_STYLE_BLACK);
        assert_eq!(normalize_overlay_style("  BLACK "), PRIVACY_OVERLAY_STYLE_BLACK);
        assert_eq!(normalize_overlay_style("image"), PRIVACY_OVERLAY_STYLE_IMAGE);
        assert_eq!(normalize_overlay_style(" Image "), PRIVACY_OVERLAY_STYLE_IMAGE);
        assert_eq!(normalize_overlay_style("text"), PRIVACY_OVERLAY_STYLE_TEXT);
        assert_eq!(normalize_overlay_style("TEXT"), PRIVACY_OVERLAY_STYLE_TEXT);
        assert_eq!(normalize_overlay_style("unknown"), PRIVACY_OVERLAY_STYLE_BLACK);

        let default_cfg = overlay_config_from_reader(|_| String::new());
        assert_eq!(
            default_cfg,
            PrivacyOverlayConfig {
                style: PRIVACY_OVERLAY_STYLE_BLACK.to_owned(),
                image_path: String::new(),
                custom_text: String::new(),
            }
        );

        let custom_cfg = overlay_config_from_reader(|key| match key {
            OPTION_MAC_PRIVACY_MODE_STYLE => " IMAGE ".to_owned(),
            OPTION_MAC_PRIVACY_MODE_IMAGE_PATH => "  /tmp/overlay.png  ".to_owned(),
            OPTION_MAC_PRIVACY_MODE_TEXT => "Line 1\nLine 2".to_owned(),
            _ => String::new(),
        });
        assert_eq!(
            custom_cfg,
            PrivacyOverlayConfig {
                style: PRIVACY_OVERLAY_STYLE_IMAGE.to_owned(),
                image_path: "/tmp/overlay.png".to_owned(),
                custom_text: "Line 1\nLine 2".to_owned(),
            }
        );

        assert_eq!(to_c_string_sanitized("a\0b").to_str().unwrap(), "ab");
    }

    #[test]
    fn turn_on_configures_overlay_before_native_activation() {
        let _guard = TEST_LOCK.lock().unwrap();
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        TEST_NOTIFICATIONS.lock().unwrap().clear();
        TEST_CALL_ORDER.lock().unwrap().clear();

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
            fake_configure_overlay,
            fake_check_backend_ok,
            fake_clear_excluded_windows,
        );
        assert!(mode.turn_on_privacy(77).unwrap());
        assert_eq!(
            *TEST_CALL_ORDER.lock().unwrap(),
            vec!["check_backend", "configure_overlay", "native_on"]
        );

        // Same owner re-entry is idempotent and does not reconfigure or re-activate.
        assert!(mode.turn_on_privacy(77).unwrap());
        assert_eq!(
            *TEST_CALL_ORDER.lock().unwrap(),
            vec!["check_backend", "configure_overlay", "native_on"]
        );
    }

    #[test]
    fn sck_readiness_blocks_unavailable_or_legacy_capture() {
        assert!(check_sck_privacy_readiness(true, false).is_ok());
        assert!(check_sck_privacy_readiness(false, false).is_err());
        assert!(check_sck_privacy_readiness(true, true).is_err());
        assert!(check_sck_privacy_readiness(false, true).is_err());

        let _guard = TEST_LOCK.lock().unwrap();
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        TEST_CALL_ORDER.lock().unwrap().clear();

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
            fake_configure_overlay,
            fake_check_backend_err,
            fake_clear_excluded_windows,
        );
        assert!(mode.turn_on_privacy(88).is_err());
        assert_eq!(mode.pre_conn_id(), INVALID_PRIVACY_MODE_CONN_ID);
        assert_eq!(*TEST_CALL_ORDER.lock().unwrap(), vec!["check_backend_err"]);
    }

    #[test]
    fn overlay_window_id_forwarding_and_teardown_clearing() {
        let mut received = Vec::new();
        forward_overlay_window_ids(ptr::null(), 0, |ids| received.push(ids.to_vec()));
        let sample = [101u32, 202u32];
        forward_overlay_window_ids(sample.as_ptr(), sample.len(), |ids| {
            received.push(ids.to_vec())
        });
        assert_eq!(received, vec![vec![], vec![101, 202]]);

        let _guard = TEST_LOCK.lock().unwrap();
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        TEST_CALL_ORDER.lock().unwrap().clear();

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
            fake_configure_overlay,
            fake_check_backend_ok,
            fake_clear_excluded_windows,
        );
        assert!(mode.turn_on_privacy(33).unwrap());
        TEST_CALL_ORDER.lock().unwrap().clear();
        mode.turn_off_privacy(33, None).unwrap();
        assert_eq!(
            *TEST_CALL_ORDER.lock().unwrap(),
            vec!["native_off", "clear_excluded_windows"]
        );
    }

    #[test]
    fn inactive_native_turn_off_and_overlay_ffi_work_without_main_queue() {
        let _guard = TEST_LOCK.lock().unwrap();
        assert!(!unsafe { MacIsPrivacyModeActive() });
        assert!(unsafe { MacSetPrivacyMode(false) });

        set_overlay_windows_callback(Some(noop_overlay_windows_callback));
        configure_privacy_overlay(&PrivacyOverlayConfig {
            style: PRIVACY_OVERLAY_STYLE_TEXT.to_owned(),
            image_path: String::new(),
            custom_text: "Custom test text".to_owned(),
        });
        configure_privacy_overlay(&PrivacyOverlayConfig {
            style: PRIVACY_OVERLAY_STYLE_BLACK.to_owned(),
            image_path: String::new(),
            custom_text: String::new(),
        });
        assert!(get_overlay_window_ids().is_empty());
        set_overlay_windows_callback(None);
    }
}
