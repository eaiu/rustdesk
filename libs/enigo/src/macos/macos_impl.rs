use core_graphics;
// TODO(dustin): use only the things i need

use self::core_graphics::display::*;
use self::core_graphics::event::*;
use self::core_graphics::event_source::*;
use std::collections::HashMap as Map;
use std::ffi::c_void;
use std::ffi::CStr;
use std::os::raw::*;
use std::ptr::null_mut;

use crate::macos::keycodes::*;
use crate::{Key, KeyboardControllable, MouseButton, MouseControllable};
use objc::runtime::Class;

struct MyCGEvent;
type TISInputSourceRef = *mut c_void;
type CFDataRef = *const c_void;
type OptionBits = u32;
type OSStatus = i32;
type UniChar = u16;
type UniCharCount = usize;
type Boolean = c_uchar;
type CFStringEncoding = u32;

#[repr(C)]
#[derive(Debug, Copy, Clone)]
struct __CFString([u8; 0]);
type CFStringRef = *const __CFString;

#[allow(non_upper_case_globals)]
const kCFStringEncodingUTF8: u32 = 134_217_984;
#[allow(non_upper_case_globals)]
const kUCKeyActionDisplay: u16 = 3;
#[allow(non_upper_case_globals)]
const kUCKeyTranslateDeadKeysBit: OptionBits = 1 << 31;
const BUF_LEN: usize = 4;
const KEYBOARD_ERROR_LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(5);
const SECURE_INPUT_WARN_LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(10);
// CoreGraphics CGEventKeyboardSetUnicodeString truncates strings longer than 20 UTF-16 units.
const MAX_CGEVENT_UTF16_UNITS: usize = 20;
const KEY_SEQUENCE_CLUSTER_PACE: std::time::Duration = std::time::Duration::from_millis(1);

const MOUSE_EVENT_BUTTON_NUMBER_BACK: i64 = 3;
const MOUSE_EVENT_BUTTON_NUMBER_FORWARD: i64 = 4;

/// The event source user data value of cgevent.
pub const ENIGO_INPUT_EXTRA_VALUE: i64 = 100;

#[allow(improper_ctypes)]
#[allow(non_snake_case)]
#[link(name = "ApplicationServices", kind = "framework")]
#[link(name = "Carbon", kind = "framework")]
extern "C" {
    fn CFDataGetBytePtr(theData: CFDataRef) -> *const u8;
    fn TISCopyCurrentKeyboardInputSource() -> TISInputSourceRef;
    fn TISCopyCurrentKeyboardLayoutInputSource() -> TISInputSourceRef;
    fn TISCopyCurrentASCIICapableKeyboardLayoutInputSource() -> TISInputSourceRef;
    static kTISPropertyUnicodeKeyLayoutData: *mut c_void;
    static kTISPropertyInputSourceID: *mut c_void;
    fn UCKeyTranslate(
        keyLayoutPtr: *const u8, //*const UCKeyboardLayout,
        virtualKeyCode: u16,
        keyAction: u16,
        modifierKeyState: u32,
        keyboardType: u32,
        keyTranslateOptions: OptionBits,
        deadKeyState: *mut u32,
        maxStringLength: UniCharCount,
        actualStringLength: *mut UniCharCount,
        unicodeString: *mut [UniChar; BUF_LEN],
    ) -> OSStatus;
    fn LMGetKbdType() -> u8;
    fn CFStringGetCString(
        theString: CFStringRef,
        buffer: *mut c_char,
        bufferSize: CFIndex,
        encoding: CFStringEncoding,
    ) -> Boolean;

    fn CGEventPost(tapLocation: CGEventTapLocation, event: *mut MyCGEvent);
    // Actually return CFDataRef which is const here, but for coding convenience, return *mut c_void
    fn TISGetInputSourceProperty(source: TISInputSourceRef, property: *const c_void)
        -> *mut c_void;
    fn CGEventCreateScrollWheelEvent2(
        source: *const c_void,
        units: u32,
        wheelCount: u32,
        wheel1: i32,
        wheel2: i32,
        wheel3: i32,
    ) -> *mut MyCGEvent;
    fn CGEventSetLocation(event: *mut MyCGEvent, location: CGPoint);
    fn CGEventSetFlags(event: *mut MyCGEvent, flags: CGEventFlags);
    #[cfg(test)]
    fn CGEventGetIntegerValueField(event: *mut MyCGEvent, field: CGEventField) -> i64;
    fn CGEventSourceKeyState(stateID: i32, key: u16) -> bool;
    fn IsSecureEventInputEnabled() -> Boolean;
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NSPoint {
    x: f64,
    y: f64,
}

// not present in servo/core-graphics
#[allow(dead_code)]
#[derive(Debug)]
enum ScrollUnit {
    Pixel = 0,
    Line = 1,
}
// hack

/// The main struct for handling the event emitting
pub struct Enigo {
    event_source: Option<CGEventSource>,
    double_click_interval: u32,
    last_click_time: Option<std::time::Instant>,
    multiple_click: i64,
    mouse_event_number: i64,
    ignore_flags: bool,
    flags: CGEventFlags,
    last_posted_mouse_point: Option<(i32, i32, usize)>,
    char_to_vkey_map: Map<String, Map<char, CGKeyCode>>,
}

impl Enigo {
    /// Returns true when macOS Secure Event Input is active (e.g. password field).
    pub fn is_secure_event_input_enabled() -> bool {
        unsafe { IsSecureEventInputEnabled() != 0 }
    }

    /// Set if ignore flags when posting events.
    pub fn set_ignore_flags(&mut self, ignore: bool) {
        self.ignore_flags = ignore;
    }

    ///
    pub fn reset_flag(&mut self) {
        self.flags = CGEventFlags::CGEventFlagNull;
    }

    /// Set raw `CGEventFlags` bitmask directly on macOS.
    pub fn set_flags_bits(&mut self, bits: u64) {
        self.flags = CGEventFlags::from_bits_truncate(bits);
    }

    /// Force-release a modifier key with explicit empty flags, ignoring `ignore_flags`.
    /// Used by `fix_modifiers` and disconnect cleanup so stuck OS modifier bits are cleared
    /// even when Map/Translate mode is active.
    pub fn release_modifier_clear_flags(&mut self, key: Key) {
        let code = self.key_to_keycode(key);
        if code == u16::MAX {
            return;
        }
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), code, false) {
                event.set_flags(CGEventFlags::CGEventFlagNull);
                event.set_integer_value_field(
                    EventField::EVENT_SOURCE_USER_DATA,
                    ENIGO_INPUT_EXTRA_VALUE,
                );
                event.post(CGEventTapLocation::HID);
            }
        }
    }

    ///
    pub fn add_flag(&mut self, key: &Key) {
        let flag = match key {
            &Key::CapsLock => CGEventFlags::CGEventFlagAlphaShift,
            &Key::Shift | &Key::RightShift => CGEventFlags::CGEventFlagShift,
            &Key::Control | &Key::RightControl => CGEventFlags::CGEventFlagControl,
            &Key::Alt | &Key::Option | &Key::RightAlt => CGEventFlags::CGEventFlagAlternate,
            &Key::Meta | &Key::RWin => CGEventFlags::CGEventFlagCommand,
            &Key::NumLock => CGEventFlags::CGEventFlagNumericPad,
            _ => CGEventFlags::CGEventFlagNull,
        };
        self.flags |= flag;
    }

    #[inline]
    #[allow(non_upper_case_globals)]
    fn arrow_flags_for_keycode(keycode: u16) -> CGEventFlags {
        match keycode {
            kVK_LeftArrow | kVK_RightArrow | kVK_DownArrow | kVK_UpArrow => {
                CGEventFlags::CGEventFlagSecondaryFn | CGEventFlags::CGEventFlagNumericPad
            }
            _ => CGEventFlags::CGEventFlagNull,
        }
    }

    // Just check F11 for minimal changes.
    // Since enigo (legacy mode) is deprecated, it is currently in maintenance only.
    fn post(&self, event: CGEvent, keycode: Option<u16>) {
        if keycode == Some(kVK_F11) {
            // Some key events require the flags to work.
            // We can't simply set the flag to `CGEventFlags::CGEventFlagNull`.
            // eg. `F11` requires flags `CGEventFlags::CGEventFlagSecondaryFn | 0x20000000` to work.
            self.post_event(event, false);
        } else {
            // macOS system may use the previous event flag to generate the next event.
            // Only found this issue when locking the screen.
            // When we use enigo to lock the screen, the next mouse event will have the flag
            // `CGEventFlagControl | CGEventFlagCommand | 0x20000000`.
            // The key event will also have the flag `CGEventFlagControl | CGEventFlagCommand | 0x20000000`.
            // Therefore, we need to set the flag to `event.set_flags(self.flags)` to avoid this.
            let extra_flags = keycode
                .map(Self::arrow_flags_for_keycode)
                .unwrap_or(CGEventFlags::CGEventFlagNull);
            self.post_event_with_extra_flags(event, true, extra_flags);
        }
    }

    fn post_event(&self, event: CGEvent, force_flags: bool) {
        self.post_event_with_extra_flags(event, force_flags, CGEventFlags::CGEventFlagNull);
    }

    fn post_event_with_extra_flags(
        &self,
        event: CGEvent,
        force_flags: bool,
        extra_flags: CGEventFlags,
    ) {
        if !self.ignore_flags && (force_flags || self.flags != CGEventFlags::CGEventFlagNull) {
            event.set_flags(self.flags | extra_flags);
        }
        // Mouse events go out without the tag: some apps (e.g. Claude Duet) ignore
        // mouse events that carry one. Privacy mode still lets them through, as it
        // blocks only HIDSystemState events and this source is CombinedSessionState.
        if !matches!(
            event.get_type(),
            CGEventType::LeftMouseDown
                | CGEventType::LeftMouseUp
                | CGEventType::LeftMouseDragged
                | CGEventType::RightMouseDown
                | CGEventType::RightMouseUp
                | CGEventType::RightMouseDragged
                | CGEventType::OtherMouseDown
                | CGEventType::OtherMouseUp
                | CGEventType::OtherMouseDragged
                | CGEventType::MouseMoved
        ) {
            event.set_integer_value_field(
                EventField::EVENT_SOURCE_USER_DATA,
                ENIGO_INPUT_EXTRA_VALUE,
            );
        }
        event.post(CGEventTapLocation::HID);
    }
}

impl Default for Enigo {
    fn default() -> Self {
        let mut double_click_interval = 500;
        if let Some(ns_event) = Class::get("NSEvent") {
            let tm: f64 = unsafe { msg_send![ns_event, doubleClickInterval] };
            if tm > 0. {
                double_click_interval = (tm * 1000.) as u32;
                log::info!("double click interval: {}ms", double_click_interval);
            }
        }
        Self {
            // TODO(dustin): return error rather than panic here
            event_source: if let Ok(src) =
                CGEventSource::new(CGEventSourceStateID::CombinedSessionState)
            {
                Some(src)
            } else {
                None
            },
            double_click_interval,
            multiple_click: 1,
            mouse_event_number: 0,
            last_click_time: None,
            ignore_flags: false,
            flags: CGEventFlags::CGEventFlagNull,
            last_posted_mouse_point: None,
            char_to_vkey_map: Default::default(),
        }
    }
}

impl MouseControllable for Enigo {
    fn as_any(&self) -> &dyn std::any::Any {
        self
    }

    fn as_mut_any(&mut self) -> &mut dyn std::any::Any {
        self
    }

    fn mouse_move_to(&mut self, x: i32, y: i32) {
        // For absolute movement, we don't set delta values
        // This maintains backward compatibility
        self.mouse_move_to_impl(x, y, None);
    }

    fn mouse_move_relative(&mut self, x: i32, y: i32) {
        let (display_width, display_height) = Self::main_display_size();
        let (current_x, y_inv) = Self::mouse_location_raw_coords();
        let current_y = (display_height as i32) - y_inv;
        // Use saturating arithmetic to prevent overflow/wraparound
        let mut new_x = current_x.saturating_add(x);
        let mut new_y = current_y.saturating_add(y);

        // Define screen center and edge margins for cursor reset
        let center_x = (display_width / 2) as i32;
        let center_y = (display_height / 2) as i32;
        // Margin calculation: 5% of the smaller screen dimension with a minimum of 50px.
        // This provides a comfortable buffer zone to detect when the cursor is approaching
        // screen edges, allowing us to reset it to center before it hits the boundary.
        // This ensures continuous relative mouse movement without getting stuck at edges.
        let margin = (display_width.min(display_height) / 20).max(50) as i32;

        // Check if cursor is approaching screen boundaries
        // Use saturating_sub to prevent negative thresholds on very small displays
        let right = (display_width as i32).saturating_sub(margin);
        let bottom = (display_height as i32).saturating_sub(margin);
        let near_edge = new_x < margin
            || new_x > right
            || new_y < margin
            || new_y > bottom;

        if near_edge {
            // Reset cursor to screen center to allow continuous movement
            // The delta values are still passed correctly for games/apps
            new_x = center_x;
            new_y = center_y;
        }

        // Clamp to screen bounds as a safety measure.
        // Use saturating_sub(1) to ensure coordinates don't exceed the last valid pixel.
        let max_x = (display_width as i32).saturating_sub(1).max(0);
        let max_y = (display_height as i32).saturating_sub(1).max(0);
        new_x = new_x.clamp(0, max_x);
        new_y = new_y.clamp(0, max_y);

        // Pass delta values for relative movement
        // This is critical for browser Pointer Lock API support
        // The delta fields (MOUSE_EVENT_DELTA_X/Y) are used by browsers
        // to calculate movementX/Y in Pointer Lock mode
        self.mouse_move_to_impl(new_x, new_y, Some((x, y)));
    }

    fn mouse_down(&mut self, button: MouseButton) -> crate::ResultType {
        let now = std::time::Instant::now();
        if let Some(t) = self.last_click_time {
            if t.elapsed().as_millis() as u32 <= self.double_click_interval {
                self.multiple_click += 1;
            } else {
                self.multiple_click = 1;
            }
        }
        self.last_click_time = Some(now);
        let (current_x, current_y) = Self::mouse_location();
        let (button, event_type, btn_value) = match button {
            MouseButton::Left => (CGMouseButton::Left, CGEventType::LeftMouseDown, None),
            MouseButton::Middle => (CGMouseButton::Center, CGEventType::OtherMouseDown, None),
            MouseButton::Right => (CGMouseButton::Right, CGEventType::RightMouseDown, None),
            MouseButton::Back => (
                CGMouseButton::Left,
                CGEventType::OtherMouseDown,
                Some(MOUSE_EVENT_BUTTON_NUMBER_BACK),
            ),
            MouseButton::Forward => (
                CGMouseButton::Left,
                CGEventType::OtherMouseDown,
                Some(MOUSE_EVENT_BUTTON_NUMBER_FORWARD),
            ),
            _ => {
                log::info!("Unsupported button {:?}", button);
                return Ok(());
            }
        };
        // A real click gives its down, drags and up one shared, fresh event number
        // in 1..=i16::MAX so apps and IMEs keep composing across remote clicks.
        self.mouse_event_number = self.mouse_event_number % i16::MAX as i64 + 1;
        let dest = CGPoint::new(current_x as f64, current_y as f64);
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_mouse_event(src.clone(), event_type, dest, button) {
                event.set_integer_value_field(
                    EventField::MOUSE_EVENT_NUMBER,
                    self.mouse_event_number,
                );
                if self.multiple_click > 1 {
                    event.set_integer_value_field(
                        EventField::MOUSE_EVENT_CLICK_STATE,
                        self.multiple_click,
                    );
                }
                if let Some(v) = btn_value {
                    event.set_integer_value_field(EventField::MOUSE_EVENT_BUTTON_NUMBER, v);
                }
                self.last_posted_mouse_point = None;
                self.post(event, None);
            }
        }
        Ok(())
    }

    fn mouse_up(&mut self, button: MouseButton) {
        let (current_x, current_y) = Self::mouse_location();
        let (button, event_type, btn_value) = match button {
            MouseButton::Left => (CGMouseButton::Left, CGEventType::LeftMouseUp, None),
            MouseButton::Middle => (CGMouseButton::Center, CGEventType::OtherMouseUp, None),
            MouseButton::Right => (CGMouseButton::Right, CGEventType::RightMouseUp, None),
            MouseButton::Back => (
                CGMouseButton::Left,
                CGEventType::OtherMouseUp,
                Some(MOUSE_EVENT_BUTTON_NUMBER_BACK),
            ),
            MouseButton::Forward => (
                CGMouseButton::Left,
                CGEventType::OtherMouseUp,
                Some(MOUSE_EVENT_BUTTON_NUMBER_FORWARD),
            ),
            _ => {
                log::info!("Unsupported button {:?}", button);
                return;
            }
        };
        let dest = CGPoint::new(current_x as f64, current_y as f64);
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_mouse_event(src.clone(), event_type, dest, button) {
                event.set_integer_value_field(
                    EventField::MOUSE_EVENT_NUMBER,
                    self.mouse_event_number,
                );
                event.set_integer_value_field(
                    EventField::MOUSE_EVENT_CLICK_STATE,
                    self.multiple_click,
                );
                if let Some(v) = btn_value {
                    event.set_integer_value_field(EventField::MOUSE_EVENT_BUTTON_NUMBER, v);
                }
                self.last_posted_mouse_point = None;
                self.post(event, None);
            }
        }
    }

    fn mouse_click(&mut self, button: MouseButton) {
        self.mouse_down(button).ok();
        self.mouse_up(button);
    }

    fn mouse_scroll_x(&mut self, length: i32) {
        self.mouse_scroll_xy(length, 0, false);
    }

    fn mouse_scroll_y(&mut self, length: i32) {
        self.mouse_scroll_xy(0, length, false);
    }
}

// https://stackoverflow.
// com/questions/1918841/how-to-convert-ascii-character-to-cgkeycode

impl KeyboardControllable for Enigo {
    fn as_any(&self) -> &dyn std::any::Any {
        self
    }

    fn as_mut_any(&mut self) -> &mut dyn std::any::Any {
        self
    }

    fn key_sequence(&mut self, sequence: &str) {
        if sequence.is_empty() {
            return;
        }
        if Self::is_secure_event_input_enabled() {
            hbb_common::throttled_log!(
                SECURE_INPUT_WARN_LOG_INTERVAL,
                warn,
                "macOS Secure Event Input is active (e.g. password field); Unicode text injection may be ignored by the target app — switch to English keycode input or clipboard"
            );
        }
        let Some(src) = self.event_source.as_ref() else {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Failed to inject macOS Enigo key-sequence: event source is not initialized"
            );
            return;
        };
        let chunks = sequence_event_chunks(sequence);
        let total = chunks.len();
        for (idx, chunk) in chunks.into_iter().enumerate() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), 0, true) {
                event.set_string(chunk);
                // Clear flags unconditionally so Unicode text injection never inherits
                // stale modifier bits (e.g. Option/Command) in Translate mode.
                event.set_flags(CGEventFlags::CGEventFlagNull);
                event.set_integer_value_field(
                    EventField::EVENT_SOURCE_USER_DATA,
                    ENIGO_INPUT_EXTRA_VALUE,
                );
                event.post(CGEventTapLocation::HID);
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-sequence: could not create keyboard event"
                );
            }
            if idx + 1 < total {
                std::thread::sleep(KEY_SEQUENCE_CLUSTER_PACE);
            }
        }
    }

    fn key_click(&mut self, key: Key) {
        let keycode = self.key_to_keycode(key);
        if keycode == u16::MAX {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Failed to inject macOS Enigo key-click: keycode mapping is unavailable"
            );
            return;
        }

        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), keycode, true) {
                self.post(event, Some(keycode));
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-down in key-click: could not create keyboard event"
                );
            }

            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), keycode, false) {
                self.post(event, Some(keycode));
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-up in key-click: could not create keyboard event"
                );
            }
        } else {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Failed to inject macOS Enigo key-click: event source is not initialized"
            );
        }
    }

    fn key_down(&mut self, key: Key) -> crate::ResultType {
        let code = self.key_to_keycode(key);
        if code == u16::MAX {
            return Err("".into());
        }
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), code, true) {
                self.post(event, Some(code));
            }
        }
        Ok(())
    }

    fn key_up(&mut self, key: Key) {
        let code = self.key_to_keycode(key);
        if code == u16::MAX {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Cannot map macOS Enigo key-up to a keycode"
            );
        }
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) = CGEvent::new_keyboard_event(src.clone(), code, false) {
                self.post(event, Some(code));
            } else {
                hbb_common::throttled_log!(
                    KEYBOARD_ERROR_LOG_INTERVAL,
                    error,
                    "Failed to inject macOS Enigo key-up: could not create keyboard event"
                );
            }
        } else {
            hbb_common::throttled_log!(
                KEYBOARD_ERROR_LOG_INTERVAL,
                error,
                "Failed to inject macOS Enigo key-up: event source is not initialized"
            );
        }
    }

    fn get_key_state(&mut self, key: Key) -> bool {
        let keycode = self.key_to_keycode(key);
        unsafe { CGEventSourceKeyState(1, keycode) }
    }
}

impl Enigo {
    fn pressed_buttons() -> usize {
        if let Some(ns_event) = Class::get("NSEvent") {
            unsafe { msg_send![ns_event, pressedMouseButtons] }
        } else {
            0
        }
    }

    /// Internal implementation for mouse movement with optional delta values.
    ///
    /// The `delta` parameter is crucial for browser Pointer Lock API support.
    /// When a browser enters Pointer Lock mode, it reads mouse delta values
    /// (MOUSE_EVENT_DELTA_X/Y) directly from CGEvent to calculate movementX/Y.
    /// Without setting these fields, the browser sees zero movement.
    fn mouse_move_to_impl(&mut self, x: i32, y: i32, delta: Option<(i32, i32)>) {
        let pressed = Self::pressed_buttons();
        if should_skip_absolute_mouse_move(self.last_posted_mouse_point, x, y, pressed, delta) {
            return;
        }

        // Determine event type and corresponding mouse button based on pressed buttons.
        // The CGMouseButton must match the event type for drag events.
        let (event_type, button) = if pressed & 1 > 0 {
            (CGEventType::LeftMouseDragged, CGMouseButton::Left)
        } else if pressed & 2 > 0 {
            (CGEventType::RightMouseDragged, CGMouseButton::Right)
        } else if pressed & 4 > 0 {
            (CGEventType::OtherMouseDragged, CGMouseButton::Center)
        } else {
            (CGEventType::MouseMoved, CGMouseButton::Left) // Button doesn't matter for MouseMoved
        };

        let dest = CGPoint::new(x as f64, y as f64);
        if let Some(src) = self.event_source.as_ref() {
            if let Ok(event) =
                CGEvent::new_mouse_event(src.clone(), event_type, dest, button)
            {
                // Set delta fields for relative mouse movement
                // This is essential for Pointer Lock API in browsers
                if let Some((dx, dy)) = delta {
                    event.set_integer_value_field(EventField::MOUSE_EVENT_DELTA_X, dx as i64);
                    event.set_integer_value_field(EventField::MOUSE_EVENT_DELTA_Y, dy as i64);
                    self.last_posted_mouse_point = None;
                } else {
                    self.last_posted_mouse_point = Some((x, y, pressed));
                }
                if pressed & 7 > 0 {
                    event.set_integer_value_field(
                        EventField::MOUSE_EVENT_NUMBER,
                        self.mouse_event_number,
                    );
                    event.set_integer_value_field(
                        EventField::MOUSE_EVENT_CLICK_STATE,
                        self.multiple_click,
                    );
                }
                self.post(event, None);
            }
        }
    }

    /// Fetches the `(width, height)` in pixels of the main display
    pub fn main_display_size() -> (usize, usize) {
        let display_id = unsafe { CGMainDisplayID() };
        let width = unsafe { CGDisplayPixelsWide(display_id) };
        let height = unsafe { CGDisplayPixelsHigh(display_id) };
        (width, height)
    }

    /// Returns the current mouse location in Cocoa coordinates which have Y
    /// inverted from the Carbon coordinates used in the rest of the API.
    /// This function exists so that mouse_move_relative only has to fetch
    /// the screen size once.
    fn mouse_location_raw_coords() -> (i32, i32) {
        if let Some(ns_event) = Class::get("NSEvent") {
            let pt: NSPoint = unsafe { msg_send![ns_event, mouseLocation] };
            (pt.x as i32, pt.y as i32)
        } else {
            (0, 0)
        }
    }

    /// The mouse coordinates in points, only works on the main display
    pub fn mouse_location() -> (i32, i32) {
        let (x, y_inv) = Self::mouse_location_raw_coords();
        let (_, display_height) = Self::main_display_size();
        (x, (display_height as i32) - y_inv)
    }

    fn key_to_keycode(&mut self, key: Key) -> CGKeyCode {
        #[allow(deprecated)]
        // I mean duh, we still need to support deprecated keys until they're removed
        match key {
            Key::Alt => kVK_Option,
            Key::Backspace => kVK_Delete,
            Key::CapsLock => kVK_CapsLock,
            Key::Control => kVK_Control,
            Key::Delete => kVK_ForwardDelete,
            Key::DownArrow => kVK_DownArrow,
            Key::End => kVK_End,
            Key::Escape => kVK_Escape,
            Key::F1 => kVK_F1,
            Key::F10 => kVK_F10,
            Key::F11 => kVK_F11,
            Key::F12 => kVK_F12,
            Key::F2 => kVK_F2,
            Key::F3 => kVK_F3,
            Key::F4 => kVK_F4,
            Key::F5 => kVK_F5,
            Key::F6 => kVK_F6,
            Key::F7 => kVK_F7,
            Key::F8 => kVK_F8,
            Key::F9 => kVK_F9,
            Key::Home => kVK_Home,
            Key::LeftArrow => kVK_LeftArrow,
            Key::Option => kVK_Option,
            Key::PageDown => kVK_PageDown,
            Key::PageUp => kVK_PageUp,
            Key::Return => kVK_Return,
            Key::RightArrow => kVK_RightArrow,
            Key::Shift => kVK_Shift,
            Key::Space => kVK_Space,
            Key::Tab => kVK_Tab,
            Key::UpArrow => kVK_UpArrow,
            Key::Numpad0 => kVK_ANSI_Keypad0,
            Key::Numpad1 => kVK_ANSI_Keypad1,
            Key::Numpad2 => kVK_ANSI_Keypad2,
            Key::Numpad3 => kVK_ANSI_Keypad3,
            Key::Numpad4 => kVK_ANSI_Keypad4,
            Key::Numpad5 => kVK_ANSI_Keypad5,
            Key::Numpad6 => kVK_ANSI_Keypad6,
            Key::Numpad7 => kVK_ANSI_Keypad7,
            Key::Numpad8 => kVK_ANSI_Keypad8,
            Key::Numpad9 => kVK_ANSI_Keypad9,
            Key::Mute => kVK_Mute,
            Key::VolumeDown => kVK_VolumeUp,
            Key::VolumeUp => kVK_VolumeDown,
            Key::Help => kVK_Help,
            Key::Snapshot => kVK_F13,
            Key::Clear => kVK_ANSI_KeypadClear,
            Key::Decimal => kVK_ANSI_KeypadDecimal,
            Key::Multiply => kVK_ANSI_KeypadMultiply,
            Key::Add => kVK_ANSI_KeypadPlus,
            Key::Divide => kVK_ANSI_KeypadDivide,
            Key::NumpadEnter => kVK_ANSI_KeypadEnter,
            Key::Subtract => kVK_ANSI_KeypadMinus,
            Key::Equals => kVK_ANSI_KeypadEquals,
            Key::NumLock => kVK_ANSI_KeypadClear,
            Key::RWin => kVK_RIGHT_COMMAND,
            Key::RightShift => kVK_RightShift,
            Key::RightControl => kVK_RightControl,
            Key::RightAlt => kVK_RightOption,

            Key::Raw(raw_keycode) => raw_keycode,
            Key::Layout(c) => self.map_key_board(c),

            Key::Super | Key::Command | Key::Windows | Key::Meta => kVK_Command,
            _ => u16::MAX,
        }
    }

    #[inline]
    fn map_key_board(&mut self, ch: char) -> CGKeyCode {
        // no idea why below char not working with shift, https://github.com/rustdesk/rustdesk/issues/406#issuecomment-1145157327
        // seems related to numpad char
        if ch == '-' || ch == '=' || ch == '.' || ch == '/' || (ch >= '0' && ch <= '9') {
            return self.map_key_board_en(ch);
        }
        let mut code = u16::MAX;
        unsafe {
            let (keyboard, layout) = get_layout();
            if !keyboard.is_null() && !layout.is_null() {
                let name_ref = TISGetInputSourceProperty(keyboard, kTISPropertyInputSourceID);
                if !name_ref.is_null() {
                    let name = get_string(name_ref as _);
                    if let Some(name) = name {
                        if let Some(m) = self.char_to_vkey_map.get(&name) {
                            code = *m.get(&ch).unwrap_or(&u16::MAX);
                        } else {
                            let m = get_map(&name, layout);
                            code = *m.get(&ch).unwrap_or(&u16::MAX);
                            self.char_to_vkey_map.insert(name.clone(), m);
                        }
                    }
                }
            }
            if !keyboard.is_null() {
                CFRelease(keyboard);
            }
        }
        if code != u16::MAX {
            return code;
        }
        self.map_key_board_en(ch)
    }

    #[inline]
    fn map_key_board_en(&mut self, ch: char) -> CGKeyCode {
        match ch {
            'a' => kVK_ANSI_A,
            'b' => kVK_ANSI_B,
            'c' => kVK_ANSI_C,
            'd' => kVK_ANSI_D,
            'e' => kVK_ANSI_E,
            'f' => kVK_ANSI_F,
            'g' => kVK_ANSI_G,
            'h' => kVK_ANSI_H,
            'i' => kVK_ANSI_I,
            'j' => kVK_ANSI_J,
            'k' => kVK_ANSI_K,
            'l' => kVK_ANSI_L,
            'm' => kVK_ANSI_M,
            'n' => kVK_ANSI_N,
            'o' => kVK_ANSI_O,
            'p' => kVK_ANSI_P,
            'q' => kVK_ANSI_Q,
            'r' => kVK_ANSI_R,
            's' => kVK_ANSI_S,
            't' => kVK_ANSI_T,
            'u' => kVK_ANSI_U,
            'v' => kVK_ANSI_V,
            'w' => kVK_ANSI_W,
            'x' => kVK_ANSI_X,
            'y' => kVK_ANSI_Y,
            'z' => kVK_ANSI_Z,
            '0' => kVK_ANSI_0,
            '1' => kVK_ANSI_1,
            '2' => kVK_ANSI_2,
            '3' => kVK_ANSI_3,
            '4' => kVK_ANSI_4,
            '5' => kVK_ANSI_5,
            '6' => kVK_ANSI_6,
            '7' => kVK_ANSI_7,
            '8' => kVK_ANSI_8,
            '9' => kVK_ANSI_9,
            '-' => kVK_ANSI_Minus,
            '=' => kVK_ANSI_Equal,
            '[' => kVK_ANSI_LeftBracket,
            ']' => kVK_ANSI_RightBracket,
            '\\' => kVK_ANSI_Backslash,
            ';' => kVK_ANSI_Semicolon,
            '\'' => kVK_ANSI_Quote,
            ',' => kVK_ANSI_Comma,
            '.' => kVK_ANSI_Period,
            '/' => kVK_ANSI_Slash,
            '`' => kVK_ANSI_Grave,
            _ => u16::MAX,
        }
    }

    fn create_scroll_wheel_event(
        &self,
        dx: i32,
        dy: i32,
        is_track_pad: bool,
    ) -> Option<*mut MyCGEvent> {
        let (wheel1, wheel2) = compute_scroll_wheel_axes(dx, dy)?;
        let units = if is_track_pad {
            ScrollUnit::Pixel as u32
        } else {
            ScrollUnit::Line as u32
        };
        unsafe {
            let mouse_ev = CGEventCreateScrollWheelEvent2(null_mut(), units, 2, wheel1, wheel2, 0);
            if mouse_ev.is_null() {
                return None;
            }
            if let Some((cur_x, cur_y, _)) = self.last_posted_mouse_point {
                CGEventSetLocation(mouse_ev, CGPoint::new(cur_x as f64, cur_y as f64));
            }
            if !self.ignore_flags {
                CGEventSetFlags(mouse_ev, self.flags);
            }
            // Leave EVENT_SOURCE_USER_DATA at 0: macOS drops synthetic HID scroll
            // wheel events with non-zero user data, and privacy mode's event tap
            // only blocks kCGEventSourceStateHIDSystemState (1), whereas NULL-source
            // events carry state ID 0.
            Some(mouse_ev)
        }
    }

    /// Post a single dual-axis scroll event at the current cursor location.
    pub fn mouse_scroll_xy(&mut self, dx: i32, dy: i32, is_track_pad: bool) {
        if let Some(mouse_ev) = self.create_scroll_wheel_event(dx, dy, is_track_pad) {
            unsafe {
                CGEventPost(CGEventTapLocation::HID, mouse_ev);
                CFRelease(mouse_ev as *const std::ffi::c_void);
            }
        }
    }

    /// handle scroll vertically
    pub fn mouse_scroll_y(&mut self, length: i32, is_track_pad: bool) {
        self.mouse_scroll_xy(0, length, is_track_pad)
    }

    /// handle scroll horizontally
    pub fn mouse_scroll_x(&mut self, length: i32, is_track_pad: bool) {
        self.mouse_scroll_xy(length, 0, is_track_pad)
    }
}

#[inline]
unsafe fn get_string(cf_string: CFStringRef) -> Option<String> {
    if !cf_string.is_null() {
        let mut buf: [i8; 255] = [0; 255];
        let success = CFStringGetCString(
            cf_string,
            buf.as_mut_ptr(),
            buf.len() as _,
            kCFStringEncodingUTF8,
        );
        if success != 0 {
            let name: &CStr = CStr::from_ptr(buf.as_ptr());
            if let Ok(name) = name.to_str() {
                return Some(name.to_string());
            }
        }
    }
    None
}

#[inline]
unsafe fn get_layout() -> (TISInputSourceRef, *const u8) {
    let mut keyboard = TISCopyCurrentKeyboardInputSource();
    let mut layout = null_mut();
    if !keyboard.is_null() {
        layout = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData);
    }
    if layout.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        // https://github.com/microsoft/vscode/issues/23833
        keyboard = TISCopyCurrentKeyboardLayoutInputSource();
        if !keyboard.is_null() {
            layout = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData);
        }
    }
    if layout.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        keyboard = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
        if !keyboard.is_null() {
            layout = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData);
        }
    }
    if layout.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        return (null_mut(), null_mut());
    }
    let layout_ptr = CFDataGetBytePtr(layout as _);
    if layout_ptr.is_null() {
        if !keyboard.is_null() {
            CFRelease(keyboard);
        }
        return (null_mut(), null_mut());
    }
    (keyboard, layout_ptr)
}

#[inline]
fn get_map(name: &str, layout: *const u8) -> Map<char, CGKeyCode> {
    log::info!("Create keyboard map for {}", name);
    let mut keys_down: u32 = 0;
    let mut map = Map::new();
    for keycode in 0..128 {
        let mut buff = [0_u16; BUF_LEN];
        let kb_type = unsafe { LMGetKbdType() };
        let mut length: UniCharCount = 0;
        let _retval = unsafe {
            UCKeyTranslate(
                layout,
                keycode,
                kUCKeyActionDisplay as _,
                0,
                kb_type as _,
                kUCKeyTranslateDeadKeysBit as _,
                &mut keys_down,
                BUF_LEN,
                &mut length,
                &mut buff,
            )
        };
        if length > 0 {
            if let Ok(str) = String::from_utf16(&buff[..length]) {
                if let Some(chr) = str.chars().next() {
                    map.insert(chr, keycode as _);
                }
            }
        }
    }
    map
}
unsafe impl Send for Enigo {}

fn should_skip_absolute_mouse_move(
    last: Option<(i32, i32, usize)>,
    x: i32,
    y: i32,
    pressed: usize,
    delta: Option<(i32, i32)>,
) -> bool {
    delta.is_none() && last == Some((x, y, pressed))
}

fn compute_scroll_wheel_axes(dx: i32, dy: i32) -> Option<(i32, i32)> {
    if dx == 0 && dy == 0 {
        return None;
    }
    Some((dy.saturating_neg(), dx.saturating_neg()))
}

fn split_utf16_chunks(text: &str, max_units: usize) -> Vec<&str> {
    let limit = max_units.max(2);
    let mut chunks = Vec::new();
    let mut start = 0;
    let mut units = 0;
    for (idx, ch) in text.char_indices() {
        let ch_units = ch.len_utf16();
        if units + ch_units > limit && start < idx {
            chunks.push(&text[start..idx]);
            start = idx;
            units = 0;
        }
        units += ch_units;
    }
    if start < text.len() {
        chunks.push(&text[start..]);
    }
    chunks
}

fn sequence_event_chunks(sequence: &str) -> Vec<&str> {
    use unicode_segmentation::UnicodeSegmentation;
    let mut chunks = Vec::new();
    for cluster in UnicodeSegmentation::graphemes(sequence, true) {
        chunks.extend(split_utf16_chunks(cluster, MAX_CGEVENT_UTF16_UNITS));
    }
    chunks
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sequence_event_chunks_preserves_long_chinese_sentence_order() {
        let sentence = "今天下午三点在会议室开会，讨论《项目进度》与“发布计划”（含Emoji😀和ASCII 123）！";
        let chunks = sequence_event_chunks(sentence);
        assert_eq!(chunks.concat(), sentence);
        assert_eq!(chunks.first(), Some(&"今"));
        assert_eq!(chunks.last(), Some(&"！"));
        assert!(chunks.contains(&"😀"));
        assert!(chunks
            .iter()
            .all(|chunk| chunk.encode_utf16().count() <= MAX_CGEVENT_UTF16_UNITS));
    }

    #[test]
    fn sequence_event_chunks_keeps_zwj_emoji_and_splits_oversized_clusters() {
        let family = "👨‍👩‍👧‍👦";
        assert_eq!(sequence_event_chunks(family), vec![family]);

        let oversized = format!("a{}", "\u{0301}".repeat(25));
        let chunks = sequence_event_chunks(&oversized);
        assert!(chunks.len() > 1);
        assert_eq!(chunks.concat(), oversized);
        assert!(chunks
            .iter()
            .all(|chunk| chunk.encode_utf16().count() <= MAX_CGEVENT_UTF16_UNITS));
    }

    #[test]
    fn split_utf16_chunks_does_not_split_surrogate_pairs_at_boundary() {
        let text = format!("{}😀", "a".repeat(19));
        let chunks = split_utf16_chunks(&text, MAX_CGEVENT_UTF16_UNITS);
        assert_eq!(chunks, vec!["a".repeat(19).as_str(), "😀"]);
    }

    #[test]
    fn secure_event_input_query_succeeds() {
        let _ = Enigo::is_secure_event_input_enabled();
    }

    #[test]
    fn absolute_mouse_move_dedups_identical_point_and_button_state_only() {
        assert!(should_skip_absolute_mouse_move(
            Some((100, 200, 0)),
            100,
            200,
            0,
            None,
        ));
        assert!(!should_skip_absolute_mouse_move(
            Some((100, 200, 0)),
            100,
            200,
            1,
            None,
        ));
        assert!(!should_skip_absolute_mouse_move(
            Some((100, 200, 0)),
            100,
            200,
            0,
            Some((0, 0)),
        ));
    }

    #[test]
    fn scroll_wheel_axes_coalesce_dual_axis_and_avoid_min_overflow() {
        assert_eq!(compute_scroll_wheel_axes(0, 0), None);
        assert_eq!(compute_scroll_wheel_axes(3, -5), Some((5, -3)));
        assert_eq!(
            compute_scroll_wheel_axes(i32::MIN, i32::MIN),
            Some((i32::MAX, i32::MAX))
        );
    }

    #[test]
    fn scroll_wheel_event_leaves_source_user_data_zero_and_sets_axes() {
        let enigo = Enigo::default();
        for is_track_pad in [false, true] {
            let ev = enigo
                .create_scroll_wheel_event(2, -3, is_track_pad)
                .expect("scroll wheel CGEvent");
            unsafe {
                let user_data =
                    CGEventGetIntegerValueField(ev, EventField::EVENT_SOURCE_USER_DATA);
                let state_id = CGEventGetIntegerValueField(ev, EventField::EVENT_SOURCE_STATE_ID);
                let axis1 =
                    CGEventGetIntegerValueField(ev, EventField::SCROLL_WHEEL_EVENT_DELTA_AXIS_1);
                let axis2 =
                    CGEventGetIntegerValueField(ev, EventField::SCROLL_WHEEL_EVENT_DELTA_AXIS_2);
                CFRelease(ev as *const std::ffi::c_void);

                assert_eq!(
                    user_data, 0,
                    "macOS drops synthetic HID scroll events with non-zero EVENT_SOURCE_USER_DATA"
                );
                // Privacy mode's event tap blocks kCGEventSourceStateHIDSystemState (1).
                assert_ne!(state_id, 1);
                if !is_track_pad {
                    assert_eq!(axis1, 3);
                    assert_eq!(axis2, -2);
                }
            }
        }
    }

    #[test]
    fn arrow_keycodes_include_secondary_fn_and_numeric_pad_flags() {
        let expected =
            CGEventFlags::CGEventFlagSecondaryFn | CGEventFlags::CGEventFlagNumericPad;
        for keycode in [kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow] {
            assert_eq!(Enigo::arrow_flags_for_keycode(keycode), expected);
        }
        assert_eq!(
            Enigo::arrow_flags_for_keycode(kVK_ANSI_A),
            CGEventFlags::CGEventFlagNull
        );
    }
}
