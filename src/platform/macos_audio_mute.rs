use base::config::keys;
use hbb_common::{config::Config, log};
use std::sync::Mutex;

extern "C" {
    fn MacSetHostSpeakerMute(enabled: bool) -> bool;
    fn MacIsHostSpeakerMuteActive() -> bool;
}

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

fn apply_native_host_speaker_mute(enabled: bool) -> bool {
    let ok = unsafe { MacSetHostSpeakerMute(enabled) };
    if ok {
        log::info!(
            "{} macOS host local speakers",
            if enabled { "muted" } else { "restored" }
        );
    } else {
        log::warn!(
            "failed to {} macOS host local speakers",
            if enabled { "mute" } else { "restore" }
        );
    }
    ok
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
// Lock order is strictly HOST_SPEAKER_MUTE -> AUTHED_CONNS / Config (released before native FFI).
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

// Used by atexit shutdown hooks where logging or acquiring locks is unsafe.
pub fn restore_host_speaker_mute_silent() {
    if unsafe { MacIsHostSpeakerMuteActive() } {
        unsafe {
            MacSetHostSpeakerMute(false);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{HostSpeakerMuteController, MacIsHostSpeakerMuteActive, MacSetHostSpeakerMute};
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

        // First incoming session mutes; second session does not re-trigger native call.
        assert!(ctrl.set_incoming_sessions(1));
        assert!(ctrl.set_incoming_sessions(2));
        assert!(ctrl.set_incoming_sessions(1));
        assert_eq!(*calls.borrow(), vec![true]);

        // Last session closing restores.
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
        // Idempotent re-entry does not re-call native mute.
        assert!(ctrl.set_privacy_active(true));
        assert_eq!(*calls.borrow(), vec![true]);

        // Turning privacy off restores even while incoming session remains active.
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
        // Turning privacy off while session is still active must stay muted without blip.
        assert!(ctrl.set_privacy_active(false));
        assert!(ctrl.is_muted());
        assert_eq!(*calls.borrow(), vec![true]);

        // Session ends -> restore once.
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

        // Session connects with both options off.
        assert!(!ctrl.set_incoming_sessions(1));
        assert!(calls.borrow().is_empty());

        // Enabling session mute mid-session mutes immediately.
        assert!(ctrl.set_options(true, false));
        assert_eq!(*calls.borrow(), vec![true]);

        // Disabling session mute mid-session restores immediately.
        assert!(!ctrl.set_options(false, false));
        assert_eq!(*calls.borrow(), vec![true, false]);

        // Privacy active, then toggled on/off live.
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

        // Repeated force_restore is a no-op.
        assert!(!ctrl.force_restore());
        assert_eq!(*calls.borrow(), vec![true, false]);
    }

    #[test]
    fn inactive_native_restore_is_safe_noop() {
        assert!(!unsafe { MacIsHostSpeakerMuteActive() });
        assert!(unsafe { MacSetHostSpeakerMute(false) });
        assert!(!unsafe { MacIsHostSpeakerMuteActive() });
    }
}
