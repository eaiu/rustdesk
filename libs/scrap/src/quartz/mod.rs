pub use self::capturer::{is_legacy_capture_active, Capturer};
pub use self::config::Config;
pub use self::display::Display;
pub use self::ffi::{CGError, PixelFormat};
pub use self::frame::Frame;
pub use self::sck::{is_sck_available, is_sck_capture_active, set_excluded_window_ids};

mod capturer;
mod config;
mod display;
pub mod ffi;
mod frame;
mod sck;

use std::sync::{Arc, Mutex};

lazy_static::lazy_static! {
    pub static ref ENABLE_RETINA: Arc<Mutex<bool>> = Arc::new(Mutex::new(true));
}
