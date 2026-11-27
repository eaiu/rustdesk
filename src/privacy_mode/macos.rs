use super::{PrivacyMode, PrivacyModeState, INVALID_PRIVACY_MODE_CONN_ID};
use crate::{ipc::Data, server::AUTHED_CONNS};
use hbb_common::{
    anyhow::anyhow, bail, log, tokio::sync::mpsc::UnboundedSender, ResultType,
};
use std::sync::Once;

type MacPrivacyModeExitCallback = extern "C" fn(i32);

const MAC_PRIVACY_EXIT_LOCAL_ESCAPE: i32 = 1;
const MAC_PRIVACY_EXIT_ERROR: i32 = 2;

#[link(name = "Carbon", kind = "framework")]
extern "C" {
    fn MacSetPrivacyMode(on: bool) -> bool;
    fn MacSetPrivacyModeExitCallback(callback: Option<MacPrivacyModeExitCallback>);
    fn MacIsPrivacyModeActive() -> bool;
}

pub const PRIVACY_MODE_IMPL: &str = "privacy_mode_impl_macos";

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

fn register_native_exit_callback() {
    static REGISTER_ONCE: Once = Once::new();
    REGISTER_ONCE.call_once(|| unsafe {
        MacSetPrivacyModeExitCallback(Some(on_native_privacy_mode_exit));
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
}

impl PrivacyModeImpl {
    pub fn new(impl_key: &str) -> Self {
        Self {
            impl_key: impl_key.to_owned(),
            conn_id: INVALID_PRIVACY_MODE_CONN_ID,
            set_native_privacy_mode: mac_set_privacy_mode,
            notify_owner: notify_owner_connection,
            register_callback: register_native_exit_callback,
        }
    }

    #[cfg(test)]
    fn with_hooks(
        impl_key: &str,
        set_native_privacy_mode: fn(bool) -> bool,
        notify_owner: fn(i32, PrivacyModeState, &str),
        register_callback: fn(),
    ) -> Self {
        Self {
            impl_key: impl_key.to_owned(),
            conn_id: INVALID_PRIVACY_MODE_CONN_ID,
            set_native_privacy_mode,
            notify_owner,
            register_callback,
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
        self.conn_id = INVALID_PRIVACY_MODE_CONN_ID;
    }

    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
        if self.check_on_conn_id(conn_id)? {
            return Ok(true);
        }
        (self.register_callback)();
        if !(self.set_native_privacy_mode)(true) {
            return Err(anyhow!("Failed to turn on privacy mode"));
        }
        self.conn_id = conn_id;
        Ok(true)
    }

    fn turn_off_privacy(
        &mut self,
        conn_id: i32,
        state: Option<PrivacyModeState>,
    ) -> ResultType<()> {
        self.check_off_conn_id(conn_id)?;
        let prev_conn_id = self.conn_id;
        if !(self.set_native_privacy_mode)(false) {
            return Err(anyhow!("Failed to turn off privacy mode"));
        }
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
    static TEST_LOCK: Mutex<()> = Mutex::new(());

    fn fake_set_native(on: bool) -> bool {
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

    #[test]
    fn local_escape_clears_owner_and_notifies_peer() {
        let _guard = TEST_LOCK.lock().unwrap();
        TEST_NATIVE_ACTIVE.store(false, Ordering::SeqCst);
        TEST_NATIVE_FAIL_OFF.store(false, Ordering::SeqCst);
        TEST_NOTIFICATIONS.lock().unwrap().clear();

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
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

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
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

        let mut mode = PrivacyModeImpl::with_hooks(
            PRIVACY_MODE_IMPL,
            fake_set_native,
            fake_notify_owner,
            noop_register,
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
    fn inactive_native_turn_off_returns_without_main_queue() {
        assert!(!unsafe { MacIsPrivacyModeActive() });
        assert!(unsafe { MacSetPrivacyMode(false) });
    }
}
