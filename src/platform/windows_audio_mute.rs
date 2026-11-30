#[derive(Debug)]
pub struct HostSpeakerMuteController<F> {
    incoming_sessions: usize,
    privacy_active: bool,
    mute_on_session: bool,
    mute_on_privacy: bool,
    currently_muted: bool,
    apply_mute: F,
}

impl<F: FnMut(bool) -> bool> HostSpeakerMuteController<F> {
    pub const fn new(apply_mute: F) -> Self {
        Self {
            incoming_sessions: 0,
            privacy_active: false,
            mute_on_session: false,
            mute_on_privacy: false,
            currently_muted: false,
            apply_mute,
        }
    }

    pub fn should_mute(&self) -> bool {
        (self.incoming_sessions > 0 && self.mute_on_session)
            || (self.privacy_active && self.mute_on_privacy)
    }

    pub fn is_muted(&self) -> bool {
        self.currently_muted
    }

    fn sync(&mut self) -> bool {
        let desired = self.should_mute();
        if desired == self.currently_muted {
            return self.currently_muted;
        }
        if (self.apply_mute)(desired) {
            self.currently_muted = desired;
        }
        self.currently_muted
    }

    pub fn set_options(&mut self, mute_on_session: bool, mute_on_privacy: bool) -> bool {
        self.mute_on_session = mute_on_session;
        self.mute_on_privacy = mute_on_privacy;
        self.sync()
    }

    pub fn set_incoming_sessions(&mut self, count: usize) -> bool {
        self.incoming_sessions = count;
        self.sync()
    }

    pub fn set_privacy_active(&mut self, active: bool) -> bool {
        self.privacy_active = active;
        self.sync()
    }

    pub fn update_incoming_sessions_with_options(
        &mut self,
        count: usize,
        mute_on_session: bool,
        mute_on_privacy: bool,
    ) -> bool {
        self.incoming_sessions = count;
        self.mute_on_session = mute_on_session;
        self.mute_on_privacy = mute_on_privacy;
        self.sync()
    }

    pub fn update_privacy_active_with_options(
        &mut self,
        active: bool,
        mute_on_session: bool,
        mute_on_privacy: bool,
    ) -> bool {
        self.privacy_active = active;
        self.mute_on_session = mute_on_session;
        self.mute_on_privacy = mute_on_privacy;
        self.sync()
    }

    pub fn force_restore(&mut self) -> bool {
        self.incoming_sessions = 0;
        self.privacy_active = false;
        if self.currently_muted {
            if (self.apply_mute)(false) {
                self.currently_muted = false;
            }
            return true;
        }
        false
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct SavedEndpointMute {
    endpoint_id: Option<Vec<u16>>,
    applied_mute: bool,
}

fn mute_endpoint_if_needed<E>(
    endpoint_id: Option<Vec<u16>>,
    is_muted: impl FnOnce() -> Result<bool, E>,
    set_muted: impl FnOnce() -> Result<(), E>,
) -> Result<SavedEndpointMute, E> {
    let was_already_muted = is_muted()?;
    if !was_already_muted {
        set_muted()?;
    }
    Ok(SavedEndpointMute {
        endpoint_id,
        applied_mute: !was_already_muted,
    })
}

fn restore_with<E>(
    endpoint_id: Option<&[u16]>,
    mut unmute_by_id: impl FnMut(&[u16]) -> Result<(), E>,
    mut unmute_default: impl FnMut() -> Result<(), E>,
) -> Result<(), E> {
    if let Some(id) = endpoint_id.filter(|id| id.len() > 1 && id.last() == Some(&0)) {
        if unmute_by_id(id).is_ok() {
            return Ok(());
        }
    }
    unmute_default()
}

#[cfg(windows)]
mod native {
    use super::{
        mute_endpoint_if_needed, restore_with, HostSpeakerMuteController, SavedEndpointMute,
    };
    use base::config::keys;
    use hbb_common::{config::Config, log};
    use std::{
        ffi::c_void,
        sync::{
            atomic::{AtomicBool, Ordering},
            Mutex,
        },
    };
    use windows::{
        core::{Result as WinResult, PCWSTR, PWSTR},
        Win32::{
            Foundation::RPC_E_CHANGED_MODE,
            Media::Audio::{
                eConsole, eRender, Endpoints::IAudioEndpointVolume, IMMDevice,
                IMMDeviceEnumerator, MMDeviceEnumerator,
            },
            System::Com::{
                CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_ALL,
                COINIT_MULTITHREADED,
            },
        },
    };

    struct ComGuard;

    impl Drop for ComGuard {
        fn drop(&mut self) {
            unsafe { CoUninitialize() };
        }
    }

    fn init_com() -> WinResult<Option<ComGuard>> {
        let hr = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
        if hr == RPC_E_CHANGED_MODE {
            // Thread already initialized COM in another apartment (e.g. STA);
            // reuse it without calling CoUninitialize on drop.
            return Ok(None);
        }
        hr.ok()?;
        Ok(Some(ComGuard))
    }

    struct CoTaskMemPwstr(PWSTR);

    impl Drop for CoTaskMemPwstr {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CoTaskMemFree(Some(self.0.as_ptr() as *const c_void)) };
            }
        }
    }

    unsafe fn read_endpoint_id(device: &IMMDevice) -> Option<Vec<u16>> {
        let raw = CoTaskMemPwstr(device.GetId().ok()?);
        if raw.0.is_null() {
            return None;
        }
        let wide = raw.0.as_wide();
        if wide.is_empty() {
            return None;
        }
        let mut id = Vec::with_capacity(wide.len() + 1);
        id.extend_from_slice(wide);
        id.push(0);
        Some(id)
    }

    unsafe fn create_enumerator() -> WinResult<IMMDeviceEnumerator> {
        CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
    }

    unsafe fn activate_endpoint_volume(device: &IMMDevice) -> WinResult<IAudioEndpointVolume> {
        device.Activate(CLSCTX_ALL, None)
    }

    fn wasapi_mute_default_endpoint() -> WinResult<SavedEndpointMute> {
        let _com = init_com()?;
        // Release all COM interfaces before `_com` calls CoUninitialize.
        let result = {
            let enumerator = unsafe { create_enumerator() }?;
            let device = unsafe { enumerator.GetDefaultAudioEndpoint(eRender, eConsole) }?;
            let endpoint_id = unsafe { read_endpoint_id(&device) };
            let volume = unsafe { activate_endpoint_volume(&device) }?;
            mute_endpoint_if_needed(
                endpoint_id,
                || unsafe { volume.GetMute() }.map(|muted| muted.as_bool()),
                || unsafe { volume.SetMute(true, std::ptr::null()) },
            )
        };
        result
    }

    fn wasapi_restore_endpoint(endpoint_id: Option<&[u16]>) -> WinResult<()> {
        let _com = init_com()?;
        // Release all COM interfaces before `_com` calls CoUninitialize.
        let result = {
            let enumerator = unsafe { create_enumerator() }?;
            restore_with(
                endpoint_id,
                |id| {
                    let device = unsafe { enumerator.GetDevice(PCWSTR(id.as_ptr())) }?;
                    let volume = unsafe { activate_endpoint_volume(&device) }?;
                    unsafe { volume.SetMute(false, std::ptr::null()) }
                },
                || {
                    let device =
                        unsafe { enumerator.GetDefaultAudioEndpoint(eRender, eConsole) }?;
                    let volume = unsafe { activate_endpoint_volume(&device) }?;
                    unsafe { volume.SetMute(false, std::ptr::null()) }
                },
            )
        };
        result
    }

    static WINDOWS_SPEAKER_MUTE_ACTIVE: AtomicBool = AtomicBool::new(false);
    static WINDOWS_MUTE_STATE: Mutex<Option<SavedEndpointMute>> = Mutex::new(None);

    fn apply_native_host_speaker_mute(enabled: bool) -> bool {
        if enabled {
            match wasapi_mute_default_endpoint() {
                Ok(saved) => {
                    let applied_mute = saved.applied_mute;
                    *WINDOWS_MUTE_STATE.lock().unwrap() = Some(saved);
                    WINDOWS_SPEAKER_MUTE_ACTIVE.store(applied_mute, Ordering::Release);
                    if applied_mute {
                        log::info!("muted Windows host local speakers");
                    } else {
                        log::info!(
                            "Windows host local speakers already muted; preserving user mute state"
                        );
                    }
                    true
                }
                Err(err) => {
                    log::warn!("failed to mute Windows host local speakers: {err}");
                    false
                }
            }
        } else {
            WINDOWS_SPEAKER_MUTE_ACTIVE.store(false, Ordering::Release);
            let saved = WINDOWS_MUTE_STATE.lock().unwrap().take();
            let Some(state) = saved else {
                return true;
            };
            if !state.applied_mute {
                log::info!("preserved pre-existing Windows host local speaker mute state");
                return true;
            }
            match wasapi_restore_endpoint(state.endpoint_id.as_deref()) {
                Ok(()) => {
                    log::info!("restored Windows host local speakers");
                }
                Err(err) => {
                    log::warn!("failed to restore Windows host local speakers: {err}");
                }
            }
            true
        }
    }

    fn read_mute_options() -> (bool, bool) {
        (
            Config::get_bool_option(keys::OPTION_ALLOW_MUTE_HOST_DURING_INCOMING_SESSIONS),
            Config::get_bool_option(keys::OPTION_ALLOW_MUTE_HOST_DURING_PRIVACY_MODE),
        )
    }

    static HOST_SPEAKER_MUTE: Mutex<HostSpeakerMuteController<fn(bool) -> bool>> = Mutex::new(
        HostSpeakerMuteController::new(apply_native_host_speaker_mute),
    );

    pub fn sync_host_speaker_mute_options() {
        let mut ctrl = HOST_SPEAKER_MUTE.lock().unwrap();
        let (mute_on_session, mute_on_privacy) = read_mute_options();
        ctrl.set_options(mute_on_session, mute_on_privacy);
    }

    // Compute live remote session count and read options under HOST_SPEAKER_MUTE so a
    // racing disconnect or toggle OFF cannot be overwritten by a stale pre-fetched value.
    // Lock order is strictly HOST_SPEAKER_MUTE -> AUTHED_CONNS / Config (released before WASAPI).
    pub fn sync_host_speaker_mute_incoming_sessions(read_count: impl FnOnce() -> usize) {
        let mut ctrl = HOST_SPEAKER_MUTE.lock().unwrap();
        let count = read_count();
        let (mute_on_session, mute_on_privacy) = read_mute_options();
        ctrl.update_incoming_sessions_with_options(count, mute_on_session, mute_on_privacy);
    }

    pub fn set_host_speaker_mute_privacy_active(active: bool) {
        let mut ctrl = HOST_SPEAKER_MUTE.lock().unwrap();
        let (mute_on_session, mute_on_privacy) = read_mute_options();
        ctrl.update_privacy_active_with_options(active, mute_on_session, mute_on_privacy);
    }

    pub fn restore_host_speaker_mute() {
        HOST_SPEAKER_MUTE.lock().unwrap().force_restore();
    }

    // Used by atexit shutdown hooks where logging or acquiring contended locks is unsafe.
    pub fn restore_host_speaker_mute_silent() {
        if !WINDOWS_SPEAKER_MUTE_ACTIVE.swap(false, Ordering::AcqRel) {
            return;
        }
        let saved = WINDOWS_MUTE_STATE
            .try_lock()
            .ok()
            .and_then(|mut state| state.take());
        if let Some(state) = saved {
            if state.applied_mute {
                let _ = wasapi_restore_endpoint(state.endpoint_id.as_deref());
            }
        }
    }
}

#[cfg(windows)]
pub use native::{
    restore_host_speaker_mute, restore_host_speaker_mute_silent,
    set_host_speaker_mute_privacy_active, sync_host_speaker_mute_incoming_sessions,
    sync_host_speaker_mute_options,
};

#[cfg(test)]
mod tests {
    use super::{
        mute_endpoint_if_needed, restore_with, HostSpeakerMuteController, SavedEndpointMute,
    };
    use base::config::keys::{
        OPTION_ALLOW_MUTE_HOST_DURING_INCOMING_SESSIONS, OPTION_ALLOW_MUTE_HOST_DURING_PRIVACY_MODE,
    };
    use hbb_common::config::option2bool;
    use std::cell::RefCell;

    #[test]
    fn options_default_off_and_never_call_native_mute() {
        assert!(!option2bool(
            OPTION_ALLOW_MUTE_HOST_DURING_INCOMING_SESSIONS,
            ""
        ));
        assert!(!option2bool(
            OPTION_ALLOW_MUTE_HOST_DURING_INCOMING_SESSIONS,
            "N"
        ));
        assert!(option2bool(
            OPTION_ALLOW_MUTE_HOST_DURING_INCOMING_SESSIONS,
            "Y"
        ));
        assert!(!option2bool(
            OPTION_ALLOW_MUTE_HOST_DURING_PRIVACY_MODE,
            ""
        ));
        assert!(!option2bool(
            OPTION_ALLOW_MUTE_HOST_DURING_PRIVACY_MODE,
            "N"
        ));
        assert!(option2bool(
            OPTION_ALLOW_MUTE_HOST_DURING_PRIVACY_MODE,
            "Y"
        ));

        let calls = RefCell::new(Vec::new());
        let mut ctrl = HostSpeakerMuteController::new(|enabled| {
            calls.borrow_mut().push(enabled);
            true
        });

        assert!(!ctrl.set_incoming_sessions(1));
        assert!(!ctrl.set_privacy_active(true));
        assert!(!ctrl.set_incoming_sessions(2));
        assert!(!ctrl.set_privacy_active(false));
        assert!(!ctrl.set_incoming_sessions(0));
        assert!(!ctrl.force_restore());
        assert!(calls.borrow().is_empty());
    }

    #[test]
    fn session_only_mute_and_restore() {
        let calls = RefCell::new(Vec::new());
        let mut ctrl = HostSpeakerMuteController::new(|enabled| {
            calls.borrow_mut().push(enabled);
            true
        });

        assert!(!ctrl.set_options(true, false));
        assert!(calls.borrow().is_empty());

        assert!(ctrl.set_incoming_sessions(1));
        assert!(ctrl.set_incoming_sessions(2));
        assert!(ctrl.set_incoming_sessions(1));
        assert_eq!(*calls.borrow(), vec![true]);

        assert!(!ctrl.set_incoming_sessions(0));
        assert_eq!(*calls.borrow(), vec![true, false]);
    }

    #[test]
    fn privacy_only_mute_and_restore() {
        let calls = RefCell::new(Vec::new());
        let mut ctrl = HostSpeakerMuteController::new(|enabled| {
            calls.borrow_mut().push(enabled);
            true
        });

        assert!(!ctrl.set_options(false, true));
        assert!(!ctrl.set_incoming_sessions(1));
        assert!(calls.borrow().is_empty());

        assert!(ctrl.set_privacy_active(true));
        assert!(ctrl.set_privacy_active(true));
        assert_eq!(*calls.borrow(), vec![true]);

        assert!(!ctrl.set_privacy_active(false));
        assert_eq!(*calls.borrow(), vec![true, false]);
    }

    #[test]
    fn overlapping_session_and_privacy_avoid_unmute_blip() {
        let calls = RefCell::new(Vec::new());
        let mut ctrl = HostSpeakerMuteController::new(|enabled| {
            calls.borrow_mut().push(enabled);
            true
        });

        assert!(!ctrl.set_options(true, true));
        assert!(ctrl.set_incoming_sessions(1));
        assert!(ctrl.set_privacy_active(true));
        assert!(ctrl.set_privacy_active(false));
        assert!(ctrl.is_muted());
        assert_eq!(*calls.borrow(), vec![true]);

        assert!(!ctrl.set_incoming_sessions(0));
        assert!(!ctrl.is_muted());
        assert_eq!(*calls.borrow(), vec![true, false]);
    }

    #[test]
    fn live_option_toggle_mid_session_and_privacy() {
        let calls = RefCell::new(Vec::new());
        let mut ctrl = HostSpeakerMuteController::new(|enabled| {
            calls.borrow_mut().push(enabled);
            true
        });

        assert!(!ctrl.set_incoming_sessions(1));
        assert!(calls.borrow().is_empty());

        assert!(ctrl.set_options(true, false));
        assert_eq!(*calls.borrow(), vec![true]);

        assert!(!ctrl.set_options(false, false));
        assert_eq!(*calls.borrow(), vec![true, false]);

        assert!(!ctrl.set_privacy_active(true));
        assert!(ctrl.set_options(false, true));
        assert!(!ctrl.set_options(false, false));
        assert_eq!(*calls.borrow(), vec![true, false, true, false]);
    }

    #[test]
    fn shutdown_force_restore_unmutes_once_and_resets_state() {
        let calls = RefCell::new(Vec::new());
        let mut ctrl = HostSpeakerMuteController::new(|enabled| {
            calls.borrow_mut().push(enabled);
            true
        });

        assert!(ctrl.update_incoming_sessions_with_options(1, true, true));
        assert!(ctrl.set_privacy_active(true));
        assert_eq!(*calls.borrow(), vec![true]);

        assert!(ctrl.force_restore());
        assert!(!ctrl.is_muted());
        assert!(!ctrl.should_mute());
        assert_eq!(*calls.borrow(), vec![true, false]);

        assert!(!ctrl.force_restore());
        assert_eq!(*calls.borrow(), vec![true, false]);
    }

    #[test]
    fn already_muted_endpoint_is_not_overwritten_or_unmuted() {
        let endpoint: Vec<u16> = "endpoint-1\0".encode_utf16().collect();
        let mut muted_called = false;
        let saved = mute_endpoint_if_needed::<&str>(
            Some(endpoint.clone()),
            || Ok(true),
            || {
                muted_called = true;
                Ok(())
            },
        )
        .unwrap();

        assert!(!muted_called);
        assert_eq!(
            saved,
            SavedEndpointMute {
                endpoint_id: Some(endpoint),
                applied_mute: false,
            }
        );
    }

    #[test]
    fn restore_prefers_saved_endpoint_and_falls_back_to_default() {
        let endpoint: Vec<u16> = "endpoint-1\0".encode_utf16().collect();
        let mut by_id_calls = Vec::new();
        let mut default_calls = 0;

        restore_with::<&str>(
            Some(&endpoint),
            |id| {
                by_id_calls.push(id.to_vec());
                Ok(())
            },
            || {
                default_calls += 1;
                Ok(())
            },
        )
        .unwrap();
        assert_eq!(by_id_calls, vec![endpoint.clone()]);
        assert_eq!(default_calls, 0);

        // Unplugged saved endpoint falls back to current default render endpoint.
        restore_with::<&str>(
            Some(&endpoint),
            |_| Err("unplugged"),
            || {
                default_calls += 1;
                Ok(())
            },
        )
        .unwrap();
        assert_eq!(default_calls, 1);
    }
}
