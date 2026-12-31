use base::message_proto::ControlKey;
#[cfg(target_os = "macos")]
use core_graphics::{
    event::{CGEvent, CGEventFlags, CGEventTapLocation, EventField},
    event_source::{CGEventSource, CGEventSourceStateID},
};
#[cfg(target_os = "macos")]
use enigo::{Key as EnigoKey, ENIGO_INPUT_EXTRA_VALUE};
#[cfg(target_os = "macos")]
use hbb_common::throttled_log;
use hbb_common::protobuf::{Enum, EnumOrUnknown};
#[cfg(target_os = "macos")]
use std::time::Duration;

// macOS virtual keycodes (Carbon Events.h / libs/enigo/src/macos/keycodes.rs).
pub(crate) const VK_ANSI_A: u16 = 0x00;
pub(crate) const VK_RETURN: u16 = 0x24;
pub(crate) const VK_TAB: u16 = 0x30;
pub(crate) const VK_ANSI_GRAVE: u16 = 0x32;
pub(crate) const VK_RIGHT_COMMAND: u16 = 0x36;
pub(crate) const VK_COMMAND: u16 = 0x37;
pub(crate) const VK_SHIFT: u16 = 0x38;
pub(crate) const VK_CAPS_LOCK: u16 = 0x39;
pub(crate) const VK_OPTION: u16 = 0x3A;
pub(crate) const VK_CONTROL: u16 = 0x3B;
pub(crate) const VK_RIGHT_SHIFT: u16 = 0x3C;
pub(crate) const VK_RIGHT_OPTION: u16 = 0x3D;
pub(crate) const VK_RIGHT_CONTROL: u16 = 0x3E;
pub(crate) const VK_FUNCTION: u16 = 0x3F;
pub(crate) const VK_F17: u16 = 0x40;
pub(crate) const VK_KEYPAD_DECIMAL: u16 = 0x41;
pub(crate) const VK_KEYPAD_MULTIPLY: u16 = 0x43;
pub(crate) const VK_KEYPAD_PLUS: u16 = 0x45;
pub(crate) const VK_KEYPAD_CLEAR: u16 = 0x47;
pub(crate) const VK_KEYPAD_DIVIDE: u16 = 0x4B;
pub(crate) const VK_KEYPAD_ENTER: u16 = 0x4C;
pub(crate) const VK_KEYPAD_MINUS: u16 = 0x4E;
pub(crate) const VK_F18: u16 = 0x4F;
pub(crate) const VK_F19: u16 = 0x50;
pub(crate) const VK_KEYPAD_EQUALS: u16 = 0x51;
pub(crate) const VK_KEYPAD_0: u16 = 0x52;
pub(crate) const VK_KEYPAD_7: u16 = 0x59;
pub(crate) const VK_KEYPAD_8: u16 = 0x5B;
pub(crate) const VK_KEYPAD_9: u16 = 0x5C;
pub(crate) const VK_JIS_YEN: u16 = 0x5D;
pub(crate) const VK_JIS_UNDERSCORE: u16 = 0x5E;
pub(crate) const VK_F5: u16 = 0x60;
pub(crate) const VK_F6: u16 = 0x61;
pub(crate) const VK_F7: u16 = 0x62;
pub(crate) const VK_F3: u16 = 0x63;
pub(crate) const VK_F8: u16 = 0x64;
pub(crate) const VK_F9: u16 = 0x65;
pub(crate) const VK_F11: u16 = 0x67;
pub(crate) const VK_F13: u16 = 0x69;
pub(crate) const VK_F16: u16 = 0x6A;
pub(crate) const VK_F14: u16 = 0x6B;
pub(crate) const VK_F10: u16 = 0x6D;
pub(crate) const VK_F12: u16 = 0x6F;
pub(crate) const VK_F15: u16 = 0x71;
pub(crate) const VK_HELP: u16 = 0x72;
pub(crate) const VK_HOME: u16 = 0x73;
pub(crate) const VK_PAGE_UP: u16 = 0x74;
pub(crate) const VK_FORWARD_DELETE: u16 = 0x75;
pub(crate) const VK_F4: u16 = 0x76;
pub(crate) const VK_END: u16 = 0x77;
pub(crate) const VK_F2: u16 = 0x78;
pub(crate) const VK_PAGE_DOWN: u16 = 0x79;
pub(crate) const VK_F1: u16 = 0x7A;
pub(crate) const VK_LEFT_ARROW: u16 = 0x7B;
pub(crate) const VK_RIGHT_ARROW: u16 = 0x7C;
pub(crate) const VK_DOWN_ARROW: u16 = 0x7D;
pub(crate) const VK_UP_ARROW: u16 = 0x7E;
pub(crate) const VK_SPOTLIGHT: u16 = 129;
pub(crate) const VK_APPLICATION: u16 = 130;
pub(crate) const VK_LAUNCHPAD: u16 = 131;
pub(crate) const VK_BRIGHTNESS_UP: u16 = 144;
pub(crate) const VK_BRIGHTNESS_DOWN: u16 = 145;

// CGEventFlags bit values (IOLLEvent.h / core-graphics 0.22).
pub(crate) const FLAG_ALPHA_SHIFT: u64 = 0x0001_0000;
pub(crate) const FLAG_SHIFT: u64 = 0x0002_0000;
pub(crate) const FLAG_CONTROL: u64 = 0x0004_0000;
pub(crate) const FLAG_ALTERNATE: u64 = 0x0008_0000;
pub(crate) const FLAG_COMMAND: u64 = 0x0010_0000;
pub(crate) const FLAG_NUMERIC_PAD: u64 = 0x0020_0000;
pub(crate) const FLAG_HELP: u64 = 0x0040_0000;
pub(crate) const FLAG_SECONDARY_FN: u64 = 0x0080_0000;

#[cfg(target_os = "macos")]
const SYSTEM_EVENT_FLAG: u64 = 0x2000_0000;

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub(crate) struct MacosModifierState {
    pub(crate) left_shift: bool,
    pub(crate) right_shift: bool,
    pub(crate) left_ctrl: bool,
    pub(crate) right_ctrl: bool,
    pub(crate) left_option: bool,
    pub(crate) right_option: bool,
    pub(crate) left_cmd: bool,
    pub(crate) right_cmd: bool,
    pub(crate) fn_key: bool,
    pub(crate) caps_lock: bool,
}

impl MacosModifierState {
    pub(crate) fn update_modifier_keycode(&mut self, keycode: u16, down: bool) -> bool {
        match keycode {
            VK_SHIFT => self.left_shift = down,
            VK_RIGHT_SHIFT => self.right_shift = down,
            VK_CONTROL => self.left_ctrl = down,
            VK_RIGHT_CONTROL => self.right_ctrl = down,
            VK_OPTION => self.left_option = down,
            VK_RIGHT_OPTION => self.right_option = down,
            VK_COMMAND => self.left_cmd = down,
            VK_RIGHT_COMMAND => self.right_cmd = down,
            VK_FUNCTION => self.fn_key = down,
            _ => return false,
        }
        true
    }

    pub(crate) fn set_caps_lock(&mut self, down: bool) {
        self.caps_lock = down;
    }

    pub(crate) fn to_cg_flags_bits(&self) -> u64 {
        let mut bits = 0u64;
        if self.caps_lock {
            bits |= FLAG_ALPHA_SHIFT;
        }
        if self.left_shift || self.right_shift {
            bits |= FLAG_SHIFT;
        }
        if self.left_ctrl || self.right_ctrl {
            bits |= FLAG_CONTROL;
        }
        if self.left_option || self.right_option {
            bits |= FLAG_ALTERNATE;
        }
        if self.left_cmd || self.right_cmd {
            bits |= FLAG_COMMAND;
        }
        if self.fn_key {
            bits |= FLAG_SECONDARY_FN;
        }
        bits
    }

    /// Reconciles tracked modifiers against an authoritative modifier list (such as
    /// `MouseEvent.modifiers`), clearing any family absent from `modifiers` and returning
    /// the released macOS virtual keycodes so callers can post explicit key-up events.
    pub(crate) fn reconcile_with_modifiers(
        &mut self,
        modifiers: &[EnumOrUnknown<ControlKey>],
    ) -> Vec<u16> {
        let has_shift = modifiers.iter().any(|ck| {
            let v = ck.value();
            v == ControlKey::Shift.value() || v == ControlKey::RShift.value()
        });
        let has_ctrl = modifiers.iter().any(|ck| {
            let v = ck.value();
            v == ControlKey::Control.value() || v == ControlKey::RControl.value()
        });
        let has_alt = modifiers.iter().any(|ck| {
            let v = ck.value();
            v == ControlKey::Alt.value()
                || v == ControlKey::RAlt.value()
                || v == ControlKey::Option.value()
                || v == ControlKey::Menu.value()
        });
        let has_cmd = modifiers.iter().any(|ck| {
            let v = ck.value();
            v == ControlKey::Meta.value() || v == ControlKey::RWin.value()
        });

        let mut released = Vec::new();
        if !has_shift {
            if self.left_shift {
                self.left_shift = false;
                released.push(VK_SHIFT);
            }
            if self.right_shift {
                self.right_shift = false;
                released.push(VK_RIGHT_SHIFT);
            }
        }
        if !has_ctrl {
            if self.left_ctrl {
                self.left_ctrl = false;
                released.push(VK_CONTROL);
            }
            if self.right_ctrl {
                self.right_ctrl = false;
                released.push(VK_RIGHT_CONTROL);
            }
        }
        if !has_alt {
            if self.left_option {
                self.left_option = false;
                released.push(VK_OPTION);
            }
            if self.right_option {
                self.right_option = false;
                released.push(VK_RIGHT_OPTION);
            }
        }
        if !has_cmd {
            if self.left_cmd {
                self.left_cmd = false;
                released.push(VK_COMMAND);
            }
            if self.right_cmd {
                self.right_cmd = false;
                released.push(VK_RIGHT_COMMAND);
            }
        }
        released
    }

    pub(crate) fn drain_active_modifier_keycodes(&mut self) -> Vec<u16> {
        let mut active = Vec::new();
        for (flag, keycode) in [
            (&mut self.left_shift, VK_SHIFT),
            (&mut self.right_shift, VK_RIGHT_SHIFT),
            (&mut self.left_ctrl, VK_CONTROL),
            (&mut self.right_ctrl, VK_RIGHT_CONTROL),
            (&mut self.left_option, VK_OPTION),
            (&mut self.right_option, VK_RIGHT_OPTION),
            (&mut self.left_cmd, VK_COMMAND),
            (&mut self.right_cmd, VK_RIGHT_COMMAND),
            (&mut self.fn_key, VK_FUNCTION),
        ] {
            if *flag {
                *flag = false;
                active.push(keycode);
            }
        }
        self.caps_lock = false;
        active
    }
}

pub(crate) fn is_text_keycode(keycode: u16) -> bool {
    matches!(keycode, VK_ANSI_A..=VK_ANSI_GRAVE | VK_JIS_YEN | VK_JIS_UNDERSCORE)
        && !matches!(keycode, VK_RETURN | VK_TAB)
}

pub(crate) fn is_function_or_nav_keycode(keycode: u16) -> bool {
    matches!(
        keycode,
        VK_F1
            | VK_F2
            | VK_F3
            | VK_F4
            | VK_F5
            | VK_F6
            | VK_F7
            | VK_F8
            | VK_F9
            | VK_F10
            | VK_F11
            | VK_F12
            | VK_F13
            | VK_F14
            | VK_F15
            | VK_F16
            | VK_F17
            | VK_F18
            | VK_F19
            | VK_KEYPAD_CLEAR
            | VK_FORWARD_DELETE
            | VK_HOME
            | VK_END
            | VK_PAGE_DOWN
            | VK_PAGE_UP
            | VK_SPOTLIGHT
            | VK_APPLICATION
            | VK_LAUNCHPAD
            | VK_BRIGHTNESS_UP
            | VK_BRIGHTNESS_DOWN
    )
}

pub(crate) fn is_arrow_keycode(keycode: u16) -> bool {
    matches!(
        keycode,
        VK_LEFT_ARROW | VK_RIGHT_ARROW | VK_DOWN_ARROW | VK_UP_ARROW
    )
}

pub(crate) fn is_keypad_keycode(keycode: u16) -> bool {
    matches!(
        keycode,
        VK_KEYPAD_DECIMAL
            | VK_KEYPAD_MULTIPLY
            | VK_KEYPAD_PLUS
            | VK_KEYPAD_DIVIDE
            | VK_KEYPAD_ENTER
            | VK_KEYPAD_MINUS
            | VK_KEYPAD_EQUALS
            | VK_KEYPAD_0..=VK_KEYPAD_7
            | VK_KEYPAD_8
            | VK_KEYPAD_9
    )
}

/// Computes explicit `CGEventFlags` bits for a macOS keyboard event from our tracked
/// remote modifier state so events never inherit stale OS modifier bits while preserving
/// key-specific hardware flags (F11 SecondaryFn, arrows, keypad) on key-down and stripping
/// them on key-up (preserving fixes for issues #10126 and #16227).
pub(crate) fn compute_key_event_flags(
    mods: &MacosModifierState,
    keycode: u16,
    key_down: bool,
) -> u64 {
    let base = mods.to_cg_flags_bits();
    if is_text_keycode(keycode) {
        return base & !(FLAG_NUMERIC_PAD | FLAG_SECONDARY_FN);
    }
    if keycode == VK_HELP {
        return if key_down {
            base | FLAG_SECONDARY_FN | FLAG_HELP
        } else {
            base & !(FLAG_SECONDARY_FN | FLAG_HELP)
        };
    }
    if is_arrow_keycode(keycode) {
        return if key_down {
            base | FLAG_SECONDARY_FN | FLAG_NUMERIC_PAD
        } else {
            base & !(FLAG_SECONDARY_FN | FLAG_NUMERIC_PAD)
        };
    }
    if is_function_or_nav_keycode(keycode) {
        return if key_down {
            base | FLAG_SECONDARY_FN
        } else {
            base & !FLAG_SECONDARY_FN
        };
    }
    if is_keypad_keycode(keycode) {
        return if key_down {
            base | FLAG_NUMERIC_PAD
        } else {
            base & !FLAG_NUMERIC_PAD
        };
    }
    base
}

#[cfg(target_os = "macos")]
pub(crate) struct MacosKeyboardInjector {
    source: CGEventSource,
    modifiers: MacosModifierState,
    pub(crate) capslock_down: bool,
}

// CGEventSource is a CoreFoundation refcounted object; all accesses are serialized
// behind `VIRTUAL_INPUT_STATE`'s Mutex and invoked on macOS's main dispatch queue.
#[cfg(target_os = "macos")]
unsafe impl Send for MacosKeyboardInjector {}

#[cfg(target_os = "macos")]
const MACOS_INPUT_LOG_INTERVAL: Duration = Duration::from_secs(5);

#[cfg(target_os = "macos")]
impl MacosKeyboardInjector {
    pub(crate) fn new() -> Option<Self> {
        let source = match CGEventSource::new(CGEventSourceStateID::Private) {
            Ok(src) => src,
            Err(_) => {
                throttled_log!(
                    MACOS_INPUT_LOG_INTERVAL,
                    error,
                    "Failed to create macOS Private CGEventSource for keyboard injector"
                );
                return None;
            }
        };
        Some(Self {
            source,
            modifiers: MacosModifierState::default(),
            capslock_down: false,
        })
    }

    pub(crate) fn current_flags(&self) -> CGEventFlags {
        CGEventFlags::from_bits_truncate(self.modifiers.to_cg_flags_bits())
    }

    fn post_keycode_with_flags(&self, keycode: u16, key_down: bool, flag_bits: u64) -> bool {
        let Ok(event) = CGEvent::new_keyboard_event(self.source.clone(), keycode, key_down) else {
            throttled_log!(
                MACOS_INPUT_LOG_INTERVAL,
                error,
                "Failed to create macOS keyboard CGEvent (keycode={}, down={})",
                keycode,
                key_down
            );
            return false;
        };
        let cg_flags = if keycode == VK_F11 && key_down {
            let preserved_system = event.get_flags().bits() & SYSTEM_EVENT_FLAG;
            // F11 requires macOS's non-public system bit 0x20000000 alongside SecondaryFn.
            unsafe { CGEventFlags::from_bits_unchecked(flag_bits | preserved_system) }
        } else {
            CGEventFlags::from_bits_truncate(flag_bits)
        };
        event.set_flags(cg_flags);
        event.set_integer_value_field(EventField::EVENT_SOURCE_USER_DATA, ENIGO_INPUT_EXTRA_VALUE);
        event.post(CGEventTapLocation::HID);
        true
    }

    pub(crate) fn send_keycode(&mut self, keycode: u16, key_down: bool) -> bool {
        self.modifiers.update_modifier_keycode(keycode, key_down);
        let flag_bits = compute_key_event_flags(&self.modifiers, keycode, key_down);
        self.post_keycode_with_flags(keycode, key_down, flag_bits)
    }

    pub(crate) fn restore_capslock_down(&mut self, down: bool) {
        self.capslock_down = down;
        self.modifiers.set_caps_lock(down);
    }

    pub(crate) fn set_capslock_down(&mut self, down: bool) -> bool {
        self.modifiers.set_caps_lock(down);
        let flag_bits = self.modifiers.to_cg_flags_bits();
        if self.post_keycode_with_flags(VK_CAPS_LOCK, down, flag_bits) {
            self.capslock_down = down;
            true
        } else {
            false
        }
    }

    pub(crate) fn reconcile_with_mouse_modifiers(
        &mut self,
        modifiers: &[EnumOrUnknown<ControlKey>],
    ) {
        let released = self.modifiers.reconcile_with_modifiers(modifiers);
        if released.is_empty() {
            return;
        }
        let remaining_flags = self.modifiers.to_cg_flags_bits();
        for keycode in released {
            self.post_keycode_with_flags(keycode, false, remaining_flags);
        }
    }

    pub(crate) fn clear_enigo_modifier(&mut self, key: EnigoKey) {
        let keycode = match key {
            EnigoKey::Shift => VK_SHIFT,
            EnigoKey::RightShift => VK_RIGHT_SHIFT,
            EnigoKey::Control => VK_CONTROL,
            EnigoKey::RightControl => VK_RIGHT_CONTROL,
            EnigoKey::Alt | EnigoKey::Option => VK_OPTION,
            EnigoKey::RightAlt => VK_RIGHT_OPTION,
            EnigoKey::Meta => VK_COMMAND,
            EnigoKey::RWin => VK_RIGHT_COMMAND,
            _ => return,
        };
        self.modifiers.update_modifier_keycode(keycode, false);
    }

    pub(crate) fn release_all_modifiers(&mut self) {
        let active = self.modifiers.drain_active_modifier_keycodes();
        for keycode in active {
            self.post_keycode_with_flags(keycode, false, 0);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn left_and_right_modifiers_track_independently_until_both_released() {
        let mut mods = MacosModifierState::default();
        assert!(mods.update_modifier_keycode(VK_SHIFT, true));
        assert!(mods.update_modifier_keycode(VK_RIGHT_SHIFT, true));
        assert_eq!(mods.to_cg_flags_bits(), FLAG_SHIFT);

        assert!(mods.update_modifier_keycode(VK_SHIFT, false));
        assert_eq!(mods.to_cg_flags_bits(), FLAG_SHIFT);

        assert!(mods.update_modifier_keycode(VK_RIGHT_SHIFT, false));
        assert_eq!(mods.to_cg_flags_bits(), 0);
    }

    #[test]
    fn compute_key_event_flags_preserves_f11_arrows_keypad_and_strips_text_keys() {
        let mut mods = MacosModifierState::default();
        mods.update_modifier_keycode(VK_COMMAND, true);

        // Text key gets only active remote modifiers (no NumericPad / SecondaryFn).
        assert_eq!(
            compute_key_event_flags(&mods, VK_ANSI_A, true),
            FLAG_COMMAND
        );
        assert_eq!(
            compute_key_event_flags(&mods, VK_ANSI_A, false),
            FLAG_COMMAND
        );

        // F11 adds SecondaryFn on key-down and clears it on key-up (#10126).
        assert_eq!(
            compute_key_event_flags(&mods, VK_F11, true),
            FLAG_COMMAND | FLAG_SECONDARY_FN
        );
        assert_eq!(compute_key_event_flags(&mods, VK_F11, false), FLAG_COMMAND);

        // Arrow keys add SecondaryFn|NumericPad on down and clear both on up.
        assert_eq!(
            compute_key_event_flags(&mods, VK_LEFT_ARROW, true),
            FLAG_COMMAND | FLAG_SECONDARY_FN | FLAG_NUMERIC_PAD
        );
        assert_eq!(
            compute_key_event_flags(&mods, VK_LEFT_ARROW, false),
            FLAG_COMMAND
        );

        // Keypad keys add NumericPad on down and clear it on up (#16227).
        assert_eq!(
            compute_key_event_flags(&mods, VK_KEYPAD_0, true),
            FLAG_COMMAND | FLAG_NUMERIC_PAD
        );
        assert_eq!(
            compute_key_event_flags(&mods, VK_KEYPAD_0, false),
            FLAG_COMMAND
        );
    }

    #[test]
    fn reconcile_clears_stuck_modifiers_absent_from_mouse_event_and_drain_resets_all() {
        let mut mods = MacosModifierState::default();
        mods.update_modifier_keycode(VK_OPTION, true);
        mods.update_modifier_keycode(VK_COMMAND, true);
        mods.update_modifier_keycode(VK_SHIFT, true);

        // Mouse event reports only Shift held -> Option and Command must be released.
        let released = mods.reconcile_with_modifiers(&[EnumOrUnknown::new(ControlKey::Shift)]);
        assert_eq!(released, vec![VK_OPTION, VK_COMMAND]);
        assert_eq!(mods.to_cg_flags_bits(), FLAG_SHIFT);

        // Disconnect drain releases remaining modifiers and resets flags to 0.
        let drained = mods.drain_active_modifier_keycodes();
        assert_eq!(drained, vec![VK_SHIFT]);
        assert_eq!(mods.to_cg_flags_bits(), 0);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn cg_event_flag_bit_constants_match_core_graphics() {
        assert_eq!(FLAG_ALPHA_SHIFT, CGEventFlags::CGEventFlagAlphaShift.bits());
        assert_eq!(FLAG_SHIFT, CGEventFlags::CGEventFlagShift.bits());
        assert_eq!(FLAG_CONTROL, CGEventFlags::CGEventFlagControl.bits());
        assert_eq!(FLAG_ALTERNATE, CGEventFlags::CGEventFlagAlternate.bits());
        assert_eq!(FLAG_COMMAND, CGEventFlags::CGEventFlagCommand.bits());
        assert_eq!(FLAG_NUMERIC_PAD, CGEventFlags::CGEventFlagNumericPad.bits());
        assert_eq!(FLAG_HELP, CGEventFlags::CGEventFlagHelp.bits());
        assert_eq!(
            FLAG_SECONDARY_FN,
            CGEventFlags::CGEventFlagSecondaryFn.bits()
        );
    }
}
