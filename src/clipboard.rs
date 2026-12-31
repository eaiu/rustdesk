#[cfg(not(target_os = "android"))]
use arboard::{ClipboardData, ClipboardFormat};
#[cfg(target_os = "linux")]
use arboard::{LinuxClipboardKind, SetExtLinux};
use base::message_proto::*;
use hbb_common::{bail, log, ResultType};
#[cfg(not(target_os = "android"))]
use sha2::{Digest, Sha256};
#[cfg(not(target_os = "android"))]
use std::{sync::Condvar, time::Instant};
use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

pub const CLIPBOARD_NAME: &'static str = "clipboard";
#[cfg(feature = "unix-file-copy-paste")]
pub const FILE_CLIPBOARD_NAME: &'static str = "file-clipboard";
pub const CLIPBOARD_INTERVAL: u64 = 333;

pub const OPTION_ALLOW_SYNC_CLIPBOARD_BETWEEN_SESSIONS: &str =
    "allow-sync-clipboard-between-sessions";

#[cfg(all(feature = "flutter", not(any(target_os = "android", target_os = "ios"))))]
pub fn is_sync_clipboard_between_sessions_enabled() -> bool {
    hbb_common::config::option2bool(
        OPTION_ALLOW_SYNC_CLIPBOARD_BETWEEN_SESSIONS,
        &hbb_common::config::LocalConfig::get_option(OPTION_ALLOW_SYNC_CLIPBOARD_BETWEEN_SESSIONS),
    )
}

// This format is used to store the flag in the clipboard.
const RUSTDESK_CLIPBOARD_OWNER_FORMAT: &'static str = "dyn.com.rustdesk.owner";

// Add special format for Excel XML Spreadsheet
const CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET: &'static str = "XML Spreadsheet";

#[cfg(not(target_os = "android"))]
const REMOTE_TEXT_DOWNGRADE_COOLDOWN: Duration = Duration::from_millis(1500);

#[cfg(not(target_os = "android"))]
#[derive(Default)]
struct SideDigestState {
    last_synced_hash: Option<[u8; 32]>,
    last_remote_text: Option<([u8; 32], Instant)>,
}

#[cfg(not(target_os = "android"))]
#[derive(Default)]
struct ClipboardDedupState {
    host: SideDigestState,
    client: SideDigestState,
}

#[cfg(not(target_os = "android"))]
impl ClipboardDedupState {
    fn side_mut(&mut self, side: ClipboardSide) -> &mut SideDigestState {
        match side {
            ClipboardSide::Host => &mut self.host,
            ClipboardSide::Client => &mut self.client,
        }
    }

    fn record_remote_write(
        &mut self,
        side: ClipboardSide,
        full_hash: Option<[u8; 32]>,
        text_hash: Option<[u8; 32]>,
        now: Instant,
    ) {
        let slot = self.side_mut(side);
        if full_hash.is_some() {
            slot.last_synced_hash = full_hash;
        }
        slot.last_remote_text = text_hash.map(|h| (h, now));
    }

    fn should_skip_and_update(
        &mut self,
        side: ClipboardSide,
        data: &[ClipboardData],
        force: bool,
        now: Instant,
    ) -> bool {
        let full_hash = fingerprint_clipboard_data(data);
        let slot = self.side_mut(side);
        if !force {
            if full_hash.is_some() && full_hash == slot.last_synced_hash {
                return true;
            }
            if let Some(text_hash) = single_plain_text_hash(data) {
                if let Some((last_text_hash, written_at)) = slot.last_remote_text {
                    if last_text_hash == text_hash
                        && now.saturating_duration_since(written_at)
                            <= REMOTE_TEXT_DOWNGRADE_COOLDOWN
                    {
                        slot.last_synced_hash = full_hash;
                        return true;
                    }
                }
            }
        }
        if full_hash.is_some() {
            slot.last_synced_hash = full_hash;
        }
        false
    }
}

#[cfg(not(target_os = "android"))]
#[derive(Default)]
struct ClipboardWriterSlot {
    host: Option<Vec<Clipboard>>,
    client: Option<Vec<Clipboard>>,
}

#[cfg(not(target_os = "android"))]
impl ClipboardWriterSlot {
    fn push(&mut self, side: ClipboardSide, items: Vec<Clipboard>) {
        match side {
            ClipboardSide::Host => self.host = Some(items),
            ClipboardSide::Client => self.client = Some(items),
        }
    }

    fn take_next(&mut self) -> Option<(ClipboardSide, Vec<Clipboard>)> {
        if let Some(items) = self.host.take() {
            return Some((ClipboardSide::Host, items));
        }
        self.client
            .take()
            .map(|items| (ClipboardSide::Client, items))
    }
}

#[cfg(not(target_os = "android"))]
struct SerialClipboardWriter {
    queue: Arc<(Mutex<ClipboardWriterSlot>, Condvar)>,
}

#[cfg(not(target_os = "android"))]
impl SerialClipboardWriter {
    fn new() -> Self {
        let queue = Arc::new((Mutex::new(ClipboardWriterSlot::default()), Condvar::new()));
        let worker_queue = Arc::clone(&queue);
        if let Err(err) = std::thread::Builder::new()
            .name("clipboard-writer".to_owned())
            .spawn(move || loop {
                let next = {
                    let (lock, cvar) = &*worker_queue;
                    let mut guard = match lock.lock() {
                        Ok(g) => g,
                        Err(poisoned) => poisoned.into_inner(),
                    };
                    loop {
                        if let Some(task) = guard.take_next() {
                            break task;
                        }
                        guard = match cvar.wait(guard) {
                            Ok(g) => g,
                            Err(poisoned) => poisoned.into_inner(),
                        };
                    }
                };
                update_clipboard_(next.1, next.0);
            })
        {
            log::error!("Failed to spawn clipboard-writer thread: {}", err);
        }
        Self { queue }
    }

    fn enqueue(&self, side: ClipboardSide, items: Vec<Clipboard>) {
        let (lock, cvar) = &*self.queue;
        let mut guard = match lock.lock() {
            Ok(g) => g,
            Err(poisoned) => poisoned.into_inner(),
        };
        guard.push(side, items);
        cvar.notify_one();
    }
}

#[cfg(not(target_os = "android"))]
fn hash_bytes(tag: u8, sub_key: &str, payload: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update([tag]);
    hasher.update((sub_key.len() as u64).to_le_bytes());
    hasher.update(sub_key.as_bytes());
    hasher.update((payload.len() as u64).to_le_bytes());
    hasher.update(payload);
    hasher.finalize().into()
}

#[cfg(not(target_os = "android"))]
fn extract_plain_text_hash(data: &[ClipboardData]) -> Option<[u8; 32]> {
    data.iter().find_map(|item| match item {
        ClipboardData::Text(text) if !text.is_empty() => Some(hash_bytes(1, "", text.as_bytes())),
        _ => None,
    })
}

#[cfg(not(target_os = "android"))]
fn single_plain_text_hash(data: &[ClipboardData]) -> Option<[u8; 32]> {
    let mut found = None;
    for item in data {
        match item {
            ClipboardData::None | ClipboardData::Unsupported => continue,
            ClipboardData::Special((name, _)) if name == RUSTDESK_CLIPBOARD_OWNER_FORMAT => {
                continue;
            }
            ClipboardData::Text(text) if text.is_empty() => continue,
            ClipboardData::Text(text) => {
                if found.is_some() {
                    return None;
                }
                found = Some(hash_bytes(1, "", text.as_bytes()));
            }
            _ => return None,
        }
    }
    found
}

#[cfg(not(target_os = "android"))]
fn fingerprint_clipboard_data(data: &[ClipboardData]) -> Option<[u8; 32]> {
    let mut entries: Vec<(u8, String, [u8; 32])> = Vec::new();
    for item in data {
        match item {
            ClipboardData::None | ClipboardData::Unsupported => continue,
            ClipboardData::Text(text) => {
                if text.is_empty() {
                    continue;
                }
                entries.push((1, String::new(), hash_bytes(1, "", text.as_bytes())));
            }
            ClipboardData::Html(html) => {
                entries.push((2, String::new(), hash_bytes(2, "", html.as_bytes())));
            }
            ClipboardData::Rtf(rtf) => {
                entries.push((3, String::new(), hash_bytes(3, "", rtf.as_bytes())));
            }
            ClipboardData::Image(img) => match img {
                arboard::ImageData::Rgba(rgba) => {
                    let mut hasher = Sha256::new();
                    hasher.update([4]);
                    hasher.update((rgba.width as u64).to_le_bytes());
                    hasher.update((rgba.height as u64).to_le_bytes());
                    hasher.update((rgba.bytes.len() as u64).to_le_bytes());
                    hasher.update(rgba.bytes.as_ref());
                    entries.push((4, String::new(), hasher.finalize().into()));
                }
                arboard::ImageData::Png(png) => {
                    entries.push((5, String::new(), hash_bytes(5, "", png.as_ref())));
                }
                arboard::ImageData::Svg(svg) => {
                    entries.push((6, String::new(), hash_bytes(6, "", svg.as_bytes())));
                }
            },
            #[cfg(any(target_os = "linux", target_os = "macos"))]
            ClipboardData::FileUrl(urls) => {
                let mut hasher = Sha256::new();
                hasher.update([7]);
                for url in urls {
                    hasher.update((url.len() as u64).to_le_bytes());
                    hasher.update(url.as_bytes());
                }
                entries.push((7, String::new(), hasher.finalize().into()));
            }
            ClipboardData::Special((name, bytes)) => {
                if name == RUSTDESK_CLIPBOARD_OWNER_FORMAT {
                    continue;
                }
                entries.push((8, name.clone(), hash_bytes(8, name, bytes)));
            }
        }
    }
    if entries.is_empty() {
        return None;
    }
    entries.sort();
    let mut combined = Sha256::new();
    for (tag, sub_key, digest) in entries {
        combined.update([tag]);
        combined.update((sub_key.len() as u64).to_le_bytes());
        combined.update(sub_key.as_bytes());
        combined.update(digest);
    }
    Some(combined.finalize().into())
}

#[cfg(not(target_os = "android"))]
lazy_static::lazy_static! {
    static ref ARBOARD_MTX: Arc<Mutex<()>> = Arc::new(Mutex::new(()));
    // For updating in server and getting content in cm.
    // Clipboard on Linux is "server--clients" mode.
    // The clipboard content is owned by the server and passed to the clients when requested.
    // Plain text is the only exception, it does not require the server to be present.
    static ref CLIPBOARD_CTX: Arc<Mutex<Option<ClipboardContext>>> = Arc::new(Mutex::new(None));
    static ref CLIPBOARD_DEDUP_STATE: Mutex<ClipboardDedupState> =
        Mutex::new(ClipboardDedupState::default());
    static ref CLIPBOARD_WRITER: SerialClipboardWriter = SerialClipboardWriter::new();
}

#[cfg(not(target_os = "android"))]
const CLIPBOARD_GET_MAX_RETRY: usize = 3;
#[cfg(not(target_os = "android"))]
const CLIPBOARD_GET_RETRY_INTERVAL_DUR: Duration = Duration::from_millis(33);

#[cfg(not(target_os = "android"))]
fn valid_rgba_dimensions(width: i32, height: i32, data_len: usize) -> Option<(usize, usize)> {
    let width = usize::try_from(width).ok()?;
    let height = usize::try_from(height).ok()?;
    if width == 0 || height == 0 {
        return None;
    }
    let expected_len = width.checked_mul(height)?.checked_mul(4)?;
    (data_len == expected_len).then_some((width, height))
}

#[cfg(not(target_os = "android"))]
const SUPPORTED_FORMATS: &[ClipboardFormat] = &[
    ClipboardFormat::Text,
    ClipboardFormat::Html,
    ClipboardFormat::Rtf,
    ClipboardFormat::ImageRgba,
    ClipboardFormat::ImagePng,
    ClipboardFormat::ImageSvg,
    #[cfg(feature = "unix-file-copy-paste")]
    ClipboardFormat::FileUrl,
    ClipboardFormat::Special(CLIPBOARD_FORMAT_EXCEL_XML_SPREADSHEET),
    ClipboardFormat::Special(RUSTDESK_CLIPBOARD_OWNER_FORMAT),
];

#[cfg(not(target_os = "android"))]
pub fn check_clipboard(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<Message> {
    let (msg, _) = read_clipboard_message(ctx, side, force)?;
    Some(msg)
}

/// Apps that copy through OLE, such as WinForms `Clipboard.SetImage` and PowerShell
/// `Set-Clipboard`, change the clipboard two or three times per copy: `OleSetClipboard` offers
/// the formats, then `OleFlushClipboard` renders them. Reading at every change sends the copy
/// more than once, and opening the clipboard before the app has flushed makes its copy fail
/// ("Requested Clipboard operation did not succeed").
///
/// Returns the clipboard sequence number to read at, or `None` to skip this change: `last_read`
/// already read it, or another writer took over during the wait and the notification of its change
/// reads it. While OLE owns the clipboard, this waits until the clipboard has been closed and
/// unchanged for `CLIPBOARD_SETTLE`, at most `MAX_WAIT`; any other owner, and a copy with files, is
/// read at once, as before.
#[cfg(target_os = "windows")]
pub fn settled_clipboard_seq(last_read: u32) -> Option<u32> {
    const CLIPBOARD_SETTLE: Duration = Duration::from_millis(200);
    const POLL: Duration = Duration::from_millis(20);
    const MAX_WAIT: Duration = Duration::from_secs(2);
    use std::time::Instant;
    use winapi::um::winuser::{
        GetClipboardSequenceNumber, GetOpenClipboardWindow, IsClipboardFormatAvailable, CF_HDROP,
    };
    // 0 means the sequence number is not available; read every change then.
    let mut seq = unsafe { GetClipboardSequenceNumber() };
    if seq != 0 && seq == last_read {
        return None;
    }
    // The file clipboard sends a file copy at once. Its text, sent later, would replace the files
    // on the peer.
    let has_files = || unsafe { IsClipboardFormatAvailable(CF_HDROP) } != 0;
    if has_files() {
        return Some(seq);
    }
    let start = Instant::now();
    let mut settled_from = start;
    while is_ole_clipboard_owner() {
        if settled_from.elapsed() >= CLIPBOARD_SETTLE || start.elapsed() >= MAX_WAIT {
            return Some(seq);
        }
        std::thread::sleep(POLL);
        let now = unsafe { GetClipboardSequenceNumber() };
        // A number seen after a takeover, or with files on offer, belongs to a new copy.
        if !is_ole_clipboard_owner() || has_files() {
            break;
        }
        // OleFlushClipboard keeps the clipboard open while it renders, without a new number.
        if now != seq || !unsafe { GetOpenClipboardWindow() }.is_null() {
            seq = now;
            settled_from = Instant::now();
        }
    }
    // A new copy is read by its own notification. Otherwise the OLE owner went away, or offered
    // files, without changing the clipboard.
    (unsafe { GetClipboardSequenceNumber() } == seq).then_some(seq)
}

#[cfg(target_os = "windows")]
fn is_ole_clipboard_owner() -> bool {
    use winapi::um::winuser::{GetClassNameW, GetClipboardOwner};
    let owner = unsafe { GetClipboardOwner() };
    if owner.is_null() {
        return false;
    }
    let mut class = [0u16; 32];
    let len = unsafe { GetClassNameW(owner, class.as_mut_ptr(), class.len() as _) };
    len > 0 && String::from_utf16_lossy(&class[..len as usize]) == "CLIPBRDWNDCLASS"
}

#[cfg(target_os = "linux")]
pub fn peek_clipboard(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<Message> {
    let (msg, _) = read_clipboard_message(ctx, side, force)?;
    Some(msg)
}

#[cfg(not(target_os = "android"))]
fn read_clipboard_message(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<(Message, MultiClipboards)> {
    if ctx.is_none() {
        *ctx = ClipboardContext::new().ok();
    }
    let ctx2 = ctx.as_mut()?;
    match ctx2.get(side, force) {
        Ok(content) => {
            if !content.is_empty() {
                let mut msg = Message::new();
                let clipboards = proto::create_multi_clipboards(content);
                msg.set_multi_clipboards(clipboards.clone());
                return Some((msg, clipboards));
            }
        }
        Err(e) => {
            log::error!("Failed to get clipboard content. {}", e);
        }
    }
    None
}

#[cfg(all(feature = "unix-file-copy-paste", target_os = "macos"))]
pub fn is_file_url_set_by_rustdesk(url: &Vec<String>) -> bool {
    if url.len() != 1 {
        return false;
    }
    url.iter()
        .next()
        .map(|s| {
            // `.rustdesk_<uuid>` in the per-user temporary folder, see `placeholder_dir()`.
            s.rsplit('/')
                .next()
                .and_then(|name| name.strip_prefix(".rustdesk_"))
                .map_or(false, |id| id.parse::<uuid::Uuid>().is_ok())
        })
        .unwrap_or(false)
}

#[cfg(all(test, feature = "unix-file-copy-paste", target_os = "macos"))]
mod placeholder_url_tests {
    use super::is_file_url_set_by_rustdesk;

    #[test]
    fn placeholder_in_user_temp_dir_is_not_synced_back() {
        let url = format!(
            "file:////var/folders/ab/cd/T/.rustdesk_{}",
            uuid::Uuid::new_v4()
        );
        assert!(is_file_url_set_by_rustdesk(&vec![url.clone()]));
        assert!(is_file_url_set_by_rustdesk(&vec![url[7..].to_string()]));
        assert!(!is_file_url_set_by_rustdesk(&vec![
            "file:///Users/me/report.pdf".to_string()
        ]));
    }
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn check_clipboard_files(
    ctx: &mut Option<ClipboardContext>,
    side: ClipboardSide,
    force: bool,
) -> Option<Vec<String>> {
    if ctx.is_none() {
        *ctx = ClipboardContext::new().ok();
    }
    let ctx2 = ctx.as_mut()?;
    match ctx2.get_files(side, force) {
        Ok(Some(urls)) => {
            if !urls.is_empty() {
                return Some(urls);
            }
        }
        Err(e) => {
            log::error!("Failed to get clipboard file urls. {}", e);
        }
        _ => {}
    }
    None
}

#[cfg(all(target_os = "linux", feature = "unix-file-copy-paste"))]
pub fn update_clipboard_files(files: Vec<String>, side: ClipboardSide) {
    if !files.is_empty() {
        std::thread::spawn(move || {
            do_update_clipboard_(vec![ClipboardData::FileUrl(files)], side);
        });
    }
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn try_empty_clipboard_files(_side: ClipboardSide, _conn_id: i32) {
    std::thread::spawn(move || {
        if let Err(e) = try_empty_clipboard_files_sync(_side, _conn_id) {
            log::error!("Failed to empty clipboard files: {}", e);
        }
    });
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn try_empty_clipboard_files_sync(_side: ClipboardSide, _conn_id: i32) -> ResultType<()> {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        match ClipboardContext::new() {
            Ok(x) => {
                *ctx = Some(x);
            }
            Err(e) => {
                log::error!("Failed to create clipboard context: {}", e);
                bail!("Failed to create clipboard context: {}", e);
            }
        }
    }
    #[allow(unused_mut)]
    if let Some(mut ctx) = ctx.as_mut() {
        #[cfg(target_os = "linux")]
        {
            use clipboard::platform::unix;
            if unix::fuse::empty_local_files(_side == ClipboardSide::Client, _conn_id) {
                ctx.try_empty_clipboard_files(_side);
            }
        }
        #[cfg(target_os = "macos")]
        {
            ctx.try_empty_clipboard_files(_side);
            // No need to make sure the context is enabled.
            clipboard::ContextSend::proc(|context| -> ResultType<()> {
                if !context.empty_clipboard(_conn_id)? {
                    bail!("Failed to empty clipboard files for conn_id {}", _conn_id);
                }
                Ok(())
            })?;
        }
    }
    Ok(())
}

#[cfg(target_os = "windows")]
pub fn try_empty_clipboard_files(side: ClipboardSide, conn_id: i32) {
    log::debug!("try to empty {} cliprdr for conn_id {}", side, conn_id);
    let _ = clipboard::ContextSend::proc(|context| -> ResultType<()> {
        context.empty_clipboard(conn_id)?;
        Ok(())
    });
}

#[cfg(target_os = "windows")]
pub fn check_clipboard_cm() -> ResultType<MultiClipboards> {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        match ClipboardContext::new() {
            Ok(x) => {
                *ctx = Some(x);
            }
            Err(e) => {
                hbb_common::bail!("Failed to create clipboard context: {}", e);
            }
        }
    }
    if let Some(ctx) = ctx.as_mut() {
        let content = ctx.get(ClipboardSide::Host, false)?;
        let clipboards = proto::create_multi_clipboards(content);
        Ok(clipboards)
    } else {
        hbb_common::bail!("Failed to create clipboard context");
    }
}

#[cfg(not(target_os = "android"))]
fn update_clipboard_(multi_clipboards: Vec<Clipboard>, side: ClipboardSide) {
    let to_update_data = proto::from_multi_clipboards(multi_clipboards);
    if to_update_data.is_empty() {
        return;
    }
    do_update_clipboard_(to_update_data, side);
}

#[cfg(not(target_os = "android"))]
fn do_update_clipboard_(mut to_update_data: Vec<ClipboardData>, side: ClipboardSide) {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        match ClipboardContext::new() {
            Ok(x) => {
                *ctx = Some(x);
            }
            Err(e) => {
                log::error!("Failed to create clipboard context: {}", e);
                return;
            }
        }
    }
    if let Some(ctx) = ctx.as_mut() {
        let input_hash = fingerprint_clipboard_data(&to_update_data);
        let input_text_hash = extract_plain_text_hash(&to_update_data);
        to_update_data = append_owner_marker(to_update_data, side);
        if let Err(e) = ctx.set_and_record(&to_update_data, side, input_hash, input_text_hash) {
            log::debug!("Failed to set clipboard: {}", e);
        } else {
            log::debug!("{} updated on {}", CLIPBOARD_NAME, side);
        }
    }
}

#[cfg(not(target_os = "android"))]
fn append_owner_marker(mut data: Vec<ClipboardData>, side: ClipboardSide) -> Vec<ClipboardData> {
    let marker = ClipboardData::Special((
        RUSTDESK_CLIPBOARD_OWNER_FORMAT.to_owned(),
        side.get_owner_data(),
    ));
    // The Windows setter stops at the first format it fails to write, so a marker placed
    // last can be skipped, leaving content RustDesk no longer recognizes as its own.
    #[cfg(target_os = "windows")]
    data.insert(0, marker);
    #[cfg(not(target_os = "windows"))]
    data.push(marker);
    data
}

#[cfg(target_os = "linux")]
pub fn set_text_clipboard_with_owner_sync(text: &str, side: ClipboardSide) -> ResultType<()> {
    let mut ctx = CLIPBOARD_CTX.lock().unwrap();
    if ctx.is_none() {
        *ctx = Some(ClipboardContext::new()?);
    }
    let clipboard_ctx = match ctx.as_mut() {
        Some(ctx) => ctx,
        None => bail!("Failed to create clipboard context"),
    };
    let data = append_owner_marker(vec![ClipboardData::Text(text.to_owned())], side);
    clipboard_ctx.set_with_owner_marker_for_linux(&data)
}

#[cfg(not(target_os = "android"))]
pub fn update_clipboard(multi_clipboards: Vec<Clipboard>, side: ClipboardSide) {
    CLIPBOARD_WRITER.enqueue(side, multi_clipboards);
}

#[cfg(not(target_os = "android"))]
pub struct ClipboardContext {
    inner: arboard::Clipboard,
}

#[cfg(not(target_os = "android"))]
#[allow(unreachable_code)]
impl ClipboardContext {
    pub fn new() -> ResultType<ClipboardContext> {
        let board;
        #[cfg(not(target_os = "linux"))]
        {
            board = arboard::Clipboard::new()?;
        }
        #[cfg(target_os = "linux")]
        {
            let mut i = 1;
            loop {
                // Try 5 times to create clipboard
                // Arboard::new() connect to X server or Wayland compositor, which should be OK most times
                // But sometimes, the connection may fail, so we retry here.
                match arboard::Clipboard::new() {
                    Ok(x) => {
                        board = x;
                        break;
                    }
                    Err(e) => {
                        if i == 5 {
                            return Err(e.into());
                        } else {
                            std::thread::sleep(std::time::Duration::from_millis(30 * i));
                        }
                    }
                }
                i += 1;
            }
        }

        Ok(ClipboardContext { inner: board })
    }

    fn get_formats(&mut self, formats: &[ClipboardFormat]) -> ResultType<Vec<ClipboardData>> {
        // If there're multiple threads or processes trying to access the clipboard at the same time,
        // the previous clipboard owner will fail to access the clipboard.
        // `GetLastError()` will return `ERROR_CLIPBOARD_NOT_OPEN` (OSError(1418): Thread does not have a clipboard open) at this time.
        // See https://github.com/rustdesk-org/arboard/blob/747ab2d9b40a5c9c5102051cf3b0bb38b4845e60/src/platform/windows.rs#L34
        //
        // This is a common case on Windows, so we retry here.
        // Related issues:
        // https://github.com/rustdesk/rustdesk/issues/9263
        // https://github.com/rustdesk/rustdesk/issues/9222#issuecomment-2329233175
        for i in 0..CLIPBOARD_GET_MAX_RETRY {
            match self.inner.get_formats(formats) {
                Ok(data) => {
                    return Ok(data
                        .into_iter()
                        .filter(|c| !matches!(c, arboard::ClipboardData::None))
                        .collect())
                }
                Err(e) => match e {
                    arboard::Error::ClipboardOccupied => {
                        log::debug!("Failed to get clipboard formats, clipboard is occupied, retrying... {}", i + 1);
                        std::thread::sleep(CLIPBOARD_GET_RETRY_INTERVAL_DUR);
                    }
                    _ => {
                        log::error!("Failed to get clipboard formats, {}", e);
                        return Err(e.into());
                    }
                },
            }
        }
        bail!("Failed to get clipboard formats, clipboard is occupied, {CLIPBOARD_GET_MAX_RETRY} retries failed");
    }

    pub fn get(&mut self, side: ClipboardSide, force: bool) -> ResultType<Vec<ClipboardData>> {
        let _lock = ARBOARD_MTX.lock().unwrap();
        let data = self.get_formats_filter_locked(SUPPORTED_FORMATS, side, force)?;
        // We have a separate service named `file-clipboard` to handle file copy-paste.
        // We need to read the file urls because file copy may set the other clipboard formats such as text.
        #[cfg(feature = "unix-file-copy-paste")]
        {
            if data.iter().any(|c| matches!(c, ClipboardData::FileUrl(_))) {
                return Ok(vec![]);
            }
        }
        if data.is_empty() {
            return Ok(data);
        }
        if CLIPBOARD_DEDUP_STATE
            .lock()
            .unwrap()
            .should_skip_and_update(side, &data, force, Instant::now())
        {
            return Ok(vec![]);
        }
        Ok(data)
    }

    fn get_formats_filter(
        &mut self,
        formats: &[ClipboardFormat],
        side: ClipboardSide,
        force: bool,
    ) -> ResultType<Vec<ClipboardData>> {
        let _lock = ARBOARD_MTX.lock().unwrap();
        self.get_formats_filter_locked(formats, side, force)
    }

    fn get_formats_filter_locked(
        &mut self,
        formats: &[ClipboardFormat],
        side: ClipboardSide,
        force: bool,
    ) -> ResultType<Vec<ClipboardData>> {
        let data = self.get_formats(formats)?;
        if data.is_empty() {
            return Ok(data);
        }
        if !force {
            for c in data.iter() {
                if let ClipboardData::Special((s, d)) = c {
                    if s == RUSTDESK_CLIPBOARD_OWNER_FORMAT && side.is_owner(d) {
                        return Ok(vec![]);
                    }
                }
            }
        }
        Ok(data
            .into_iter()
            .filter(|c| match c {
                ClipboardData::Special((s, _)) => s != RUSTDESK_CLIPBOARD_OWNER_FORMAT,
                // Skip synchronizing empty text to the remote clipboard
                ClipboardData::Text(text) => !text.is_empty(),
                _ => true,
            })
            .collect())
    }

    #[cfg(feature = "unix-file-copy-paste")]
    pub fn get_files(
        &mut self,
        side: ClipboardSide,
        force: bool,
    ) -> ResultType<Option<Vec<String>>> {
        let data = self.get_formats_filter(
            &[
                ClipboardFormat::FileUrl,
                ClipboardFormat::Special(RUSTDESK_CLIPBOARD_OWNER_FORMAT),
            ],
            side,
            force,
        )?;
        Ok(data.into_iter().find_map(|c| match c {
            ClipboardData::FileUrl(urls) => Some(urls),
            _ => None,
        }))
    }

    fn set_and_record(
        &mut self,
        data: &[ClipboardData],
        side: ClipboardSide,
        input_hash: Option<[u8; 32]>,
        input_text_hash: Option<[u8; 32]>,
    ) -> ResultType<()> {
        let _lock = ARBOARD_MTX.lock().unwrap();
        self.inner.set_formats(data)?;
        #[cfg(target_os = "macos")]
        let (full_hash, text_hash) = {
            // Read back under the same lock so arboard's macOS rewrites (HTML charset
            // wrapper, RGBA->TIFF) match what the reader will observe.
            match self.get_formats(SUPPORTED_FORMATS) {
                Ok(readback) => (
                    fingerprint_clipboard_data(&readback).or(input_hash),
                    extract_plain_text_hash(&readback).or(input_text_hash),
                ),
                Err(_) => (input_hash, input_text_hash),
            }
        };
        #[cfg(not(target_os = "macos"))]
        let (full_hash, text_hash) = (input_hash, input_text_hash);
        CLIPBOARD_DEDUP_STATE.lock().unwrap().record_remote_write(
            side,
            full_hash,
            text_hash,
            Instant::now(),
        );
        Ok(())
    }

    #[cfg(target_os = "linux")]
    fn set_with_owner_marker_for_linux(&mut self, data: &[ClipboardData]) -> ResultType<()> {
        let _lock = ARBOARD_MTX.lock().unwrap();
        self.inner
            .set()
            .clipboard(LinuxClipboardKind::Clipboard)
            .formats(data)?;
        if let Err(e) = self
            .inner
            .set()
            .clipboard(LinuxClipboardKind::Primary)
            .formats(data)
        {
            log::warn!("Failed to set PRIMARY clipboard with owner marker: {}", e);
        }
        Ok(())
    }

    #[cfg(all(feature = "unix-file-copy-paste", target_os = "macos"))]
    fn get_file_urls_set_by_rustdesk(
        data: Vec<ClipboardData>,
        _side: ClipboardSide,
    ) -> Vec<String> {
        for item in data.into_iter() {
            if let ClipboardData::FileUrl(urls) = item {
                if is_file_url_set_by_rustdesk(&urls) {
                    return urls;
                }
            }
        }
        vec![]
    }

    #[cfg(all(feature = "unix-file-copy-paste", target_os = "linux"))]
    fn get_file_urls_set_by_rustdesk(data: Vec<ClipboardData>, side: ClipboardSide) -> Vec<String> {
        let exclude_path =
            clipboard::platform::unix::fuse::get_exclude_paths(side == ClipboardSide::Client);
        data.into_iter()
            .filter_map(|c| match c {
                ClipboardData::FileUrl(urls) => Some(
                    urls.into_iter()
                        .filter(|s| s.starts_with(&*exclude_path))
                        .collect::<Vec<_>>(),
                ),
                _ => None,
            })
            .flatten()
            .collect::<Vec<_>>()
    }

    #[cfg(feature = "unix-file-copy-paste")]
    fn try_empty_clipboard_files(&mut self, side: ClipboardSide) {
        let _lock = ARBOARD_MTX.lock().unwrap();
        if let Ok(data) = self.get_formats(&[ClipboardFormat::FileUrl]) {
            let urls = Self::get_file_urls_set_by_rustdesk(data, side);
            if !urls.is_empty() {
                // FIXME:
                // The host-side clear file clipboard `let _ = self.inner.clear();`,
                // does not work on KDE Plasma for the installed version.

                // Don't use `base::platform::linux::is_kde()` here.
                // It's not correct in the server process.
                #[cfg(target_os = "linux")]
                let is_kde_x11 = base::platform::linux::is_kde_session()
                    && crate::platform::linux::is_x11();
                #[cfg(target_os = "macos")]
                let is_kde_x11 = false;
                let clear_holder_text = if is_kde_x11 {
                    "RustDesk placeholder to clear the file clipboard"
                } else {
                    ""
                }
                .to_string();
                self.inner
                    .set_formats(&[
                        ClipboardData::Text(clear_holder_text),
                        ClipboardData::Special((
                            RUSTDESK_CLIPBOARD_OWNER_FORMAT.to_owned(),
                            side.get_owner_data(),
                        )),
                    ])
                    .ok();
            }
        }
    }
}

pub fn is_support_multi_clipboard(peer_version: &str, peer_platform: &str) -> bool {
    use hbb_common::get_version_number;
    if get_version_number(peer_version) < get_version_number("1.3.0") {
        return false;
    }
    if ["", &hbb_common::whoami::Platform::Ios.to_string()].contains(&peer_platform) {
        return false;
    }
    if "Android" == peer_platform && get_version_number(peer_version) < get_version_number("1.3.3")
    {
        return false;
    }
    true
}

#[cfg(not(target_os = "android"))]
pub fn get_current_clipboard_msg(
    peer_version: &str,
    peer_platform: &str,
    side: ClipboardSide,
) -> Option<Message> {
    // Clipboard changes can be skipped while synchronization is disabled.
    #[cfg(target_os = "linux")]
    if !clipboard_listener::is_ready() {
        log::error!("Cannot read initial clipboard before the listener is ready");
        return None;
    }
    let ctx = match ClipboardContext::new() {
        Ok(ctx) => ctx,
        Err(err) => {
            log::error!("Failed to create clipboard context for initial sync: {}", err);
            return None;
        }
    };
    let (msg, multi_clipboards) = read_clipboard_message(&mut Some(ctx), side, true)?;
    if multi_clipboards.clipboards.is_empty() {
        return None;
    }

    if is_support_multi_clipboard(peer_version, peer_platform) {
        Some(msg)
    } else {
        // Find the first text clipboard and send it.
        multi_clipboards
            .clipboards
            .iter()
            .find(|c| c.format.enum_value() == Ok(base::message_proto::ClipboardFormat::Text))
            .map(|c| {
                let mut msg = Message::new();
                msg.set_clipboard(c.clone());
                msg
            })
    }
}

#[derive(PartialEq, Eq, Clone, Copy)]
pub enum ClipboardSide {
    Host,
    Client,
}

impl ClipboardSide {
    // 01: the clipboard is owned by the host
    // 10: the clipboard is owned by the client
    fn get_owner_data(&self) -> Vec<u8> {
        match self {
            ClipboardSide::Host => vec![0b01],
            ClipboardSide::Client => vec![0b10],
        }
    }

    fn is_owner(&self, data: &[u8]) -> bool {
        if data.len() == 0 {
            return false;
        }
        data[0] & 0b11 != 0
    }
}

impl std::fmt::Display for ClipboardSide {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ClipboardSide::Host => write!(f, "host"),
            ClipboardSide::Client => write!(f, "client"),
        }
    }
}

pub use proto::get_msg_if_not_support_multi_clip;
mod proto {
    #[cfg(not(target_os = "android"))]
    use arboard::ClipboardData;
    use hbb_common::{
        compress::{compress as compress_func, decompress},
    };
    use base::message_proto::{Clipboard, ClipboardFormat, Message, MultiClipboards};

    fn plain_to_proto(s: String, format: ClipboardFormat) -> Clipboard {
        let compressed = compress_func(s.as_bytes());
        let compress = compressed.len() < s.as_bytes().len();
        let content = if compress {
            compressed
        } else {
            s.bytes().collect::<Vec<u8>>()
        };
        Clipboard {
            compress,
            content: content.into(),
            format: format.into(),
            ..Default::default()
        }
    }

    #[cfg(not(target_os = "android"))]
    fn image_to_proto(a: arboard::ImageData) -> Clipboard {
        match &a {
            arboard::ImageData::Rgba(rgba) => {
                let compressed = compress_func(&a.bytes());
                let compress = compressed.len() < a.bytes().len();
                let content = if compress {
                    compressed
                } else {
                    a.bytes().to_vec()
                };
                Clipboard {
                    compress,
                    content: content.into(),
                    width: rgba.width as _,
                    height: rgba.height as _,
                    format: ClipboardFormat::ImageRgba.into(),
                    ..Default::default()
                }
            }
            arboard::ImageData::Png(png) => Clipboard {
                compress: false,
                content: png.to_owned().to_vec().into(),
                format: ClipboardFormat::ImagePng.into(),
                ..Default::default()
            },
            arboard::ImageData::Svg(_) => {
                let compressed = compress_func(&a.bytes());
                let compress = compressed.len() < a.bytes().len();
                let content = if compress {
                    compressed
                } else {
                    a.bytes().to_vec()
                };
                Clipboard {
                    compress,
                    content: content.into(),
                    format: ClipboardFormat::ImageSvg.into(),
                    ..Default::default()
                }
            }
        }
    }

    fn special_to_proto(d: Vec<u8>, s: String) -> Clipboard {
        let compressed = compress_func(&d);
        let compress = compressed.len() < d.len();
        let content = if compress {
            compressed
        } else {
            d
        };
        Clipboard {
            compress,
            content: content.into(),
            format: ClipboardFormat::Special.into(),
            special_name: s,
            ..Default::default()
        }
    }

    #[cfg(not(target_os = "android"))]
    fn clipboard_data_to_proto(data: ClipboardData) -> Option<Clipboard> {
        let d = match data {
            ClipboardData::Text(s) => plain_to_proto(s, ClipboardFormat::Text),
            ClipboardData::Rtf(s) => plain_to_proto(s, ClipboardFormat::Rtf),
            ClipboardData::Html(s) => plain_to_proto(s, ClipboardFormat::Html),
            ClipboardData::Image(a) => image_to_proto(a),
            ClipboardData::Special((s, d)) => special_to_proto(d, s),
            _ => return None,
        };
        Some(d)
    }

    #[cfg(not(target_os = "android"))]
    pub fn create_multi_clipboards(vec_data: Vec<ClipboardData>) -> MultiClipboards {
        MultiClipboards {
            clipboards: vec_data
                .into_iter()
                .filter_map(clipboard_data_to_proto)
                .collect(),
            ..Default::default()
        }
    }

    #[cfg(not(target_os = "android"))]
    fn from_clipboard(clipboard: Clipboard) -> Option<ClipboardData> {
        let data = if clipboard.compress {
            decompress(&clipboard.content)
        } else {
            clipboard.content.into()
        };
        match clipboard.format.enum_value() {
            Ok(ClipboardFormat::Text) => String::from_utf8(data).ok().map(ClipboardData::Text),
            Ok(ClipboardFormat::Rtf) => String::from_utf8(data).ok().map(ClipboardData::Rtf),
            Ok(ClipboardFormat::Html) => String::from_utf8(data).ok().map(ClipboardData::Html),
            Ok(ClipboardFormat::ImageRgba) => {
                let (width, height) =
                    super::valid_rgba_dimensions(clipboard.width, clipboard.height, data.len())?;
                Some(ClipboardData::Image(arboard::ImageData::rgba(
                    width,
                    height,
                    data.into(),
                )))
            }
            Ok(ClipboardFormat::ImagePng) => {
                Some(ClipboardData::Image(arboard::ImageData::png(data.into())))
            }
            Ok(ClipboardFormat::ImageSvg) => Some(ClipboardData::Image(arboard::ImageData::svg(
                std::str::from_utf8(&data).unwrap_or_default(),
            ))),
            Ok(ClipboardFormat::Special) => {
                Some(ClipboardData::Special((clipboard.special_name, data)))
            }
            _ => None,
        }
    }

    #[cfg(not(target_os = "android"))]
    pub fn from_multi_clipboards(multi_clipboards: Vec<Clipboard>) -> Vec<ClipboardData> {
        multi_clipboards
            .into_iter()
            .filter_map(from_clipboard)
            .collect()
    }

    pub fn get_msg_if_not_support_multi_clip(
        version: &str,
        platform: &str,
        multi_clipboards: &MultiClipboards,
    ) -> Option<Message> {
        if crate::clipboard::is_support_multi_clipboard(version, platform) {
            return None;
        }

        // Find the first text clipboard and send it.
        multi_clipboards
            .clipboards
            .iter()
            .find(|c| c.format.enum_value() == Ok(ClipboardFormat::Text))
            .map(|c| {
                let mut msg = Message::new();
                msg.set_clipboard(c.clone());
                msg
            })
    }

    #[cfg(all(test, not(target_os = "android")))]
    mod tests {
        use super::{from_clipboard, special_to_proto};
        use arboard::ClipboardData;

        #[test]
        fn preserves_uncompressed_special_clipboard_data() {
            let data = vec![0x01, 0x02, 0x03];
            let name = "custom-format".to_owned();

            let clipboard = special_to_proto(data.clone(), name.clone());

            assert!(!clipboard.compress);
            assert_eq!(clipboard.content.as_ref(), data.as_slice());
            assert_eq!(clipboard.special_name, name);
            assert!(matches!(
                from_clipboard(clipboard),
                Some(ClipboardData::Special((restored_name, restored_data)))
                    if restored_name == name && restored_data == data
            ));
        }
    }
}

#[cfg(all(test, not(target_os = "android")))]
mod rgba_tests {
    use super::valid_rgba_dimensions;

    #[test]
    fn validates_dimensions_against_content_length() {
        assert_eq!(valid_rgba_dimensions(1, 1, 4), Some((1, 1)));
        assert_eq!(valid_rgba_dimensions(1, 1, 3), None);
        assert_eq!(valid_rgba_dimensions(-1, 1, 4), None);
        assert_eq!(valid_rgba_dimensions(0, 1, 0), None);
        assert_eq!(valid_rgba_dimensions(i32::MAX, i32::MAX, 4), None);
        #[cfg(target_pointer_width = "32")]
        assert_eq!(valid_rgba_dimensions(i32::MAX, 2, 0), None);
    }
}

#[cfg(target_os = "android")]
pub fn handle_msg_clipboard(mut cb: Clipboard) {
    use hbb_common::protobuf::Message;

    if cb.compress {
        cb.content = bytes::Bytes::from(hbb_common::compress::decompress(&cb.content));
    }
    let multi_clips = MultiClipboards {
        clipboards: vec![cb],
        ..Default::default()
    };
    if let Ok(bytes) = multi_clips.write_to_bytes() {
        let _ = scrap::android::ffi::call_clipboard_manager_update_clipboard(&bytes);
    }
}

#[cfg(target_os = "android")]
pub fn handle_msg_multi_clipboards(mut mcb: MultiClipboards) {
    use hbb_common::protobuf::Message;

    for cb in mcb.clipboards.iter_mut() {
        if cb.compress {
            cb.content = bytes::Bytes::from(hbb_common::compress::decompress(&cb.content));
        }
    }
    if let Ok(bytes) = mcb.write_to_bytes() {
        let _ = scrap::android::ffi::call_clipboard_manager_update_clipboard(&bytes);
    }
}

#[cfg(target_os = "android")]
pub fn get_clipboards_msg(client: bool) -> Option<Message> {
    let mut clipboards = scrap::android::ffi::get_clipboards(client)?;
    let mut msg = Message::new();
    for c in &mut clipboards.clipboards {
        let compressed = hbb_common::compress::compress(&c.content);
        let compress = compressed.len() < c.content.len();
        if compress {
            c.content = compressed.into();
        }
        c.compress = compress;
    }
    msg.set_multi_clipboards(clipboards);
    Some(msg)
}

// We need this mod to notify multiple subscribers when the clipboard changes.
// Because only one clipboard master(listener) can trigger the clipboard change event multiple listeners are created on Linux(x11).
// https://github.com/rustdesk-org/clipboard-master/blob/4fb62e5b62fb6350d82b571ec7ba94b3cd466695/src/master/x11.rs#L226
#[cfg(not(target_os = "android"))]
pub mod clipboard_listener {
    use clipboard_master::{CallbackResult, ClipboardHandler, Master, Shutdown};
    #[cfg(target_os = "linux")]
    use hbb_common::tokio::sync::watch;
    use hbb_common::{bail, log, ResultType};
    use std::{
        collections::HashMap,
        io,
        sync::atomic::{AtomicUsize, Ordering},
        sync::mpsc::{channel, Sender},
        sync::{Arc, Mutex},
        thread::JoinHandle,
    };

    lazy_static::lazy_static! {
        pub static ref CLIPBOARD_LISTENER: Arc<Mutex<ClipboardListener>> = Default::default();
    }

    static CLIPBOARD_GENERATION: AtomicUsize = AtomicUsize::new(0);

    pub enum ClipboardEvent {
        Changed,
        #[cfg(all(target_os = "linux", feature = "unix-file-copy-paste"))]
        InitialSelection,
        Stop,
        StopWithError(io::Error),
    }

    pub fn current_generation() -> usize {
        CLIPBOARD_GENERATION.load(Ordering::SeqCst)
    }

    #[cfg(target_os = "linux")]
    pub fn is_ready() -> bool {
        let listener = CLIPBOARD_LISTENER.lock().unwrap();
        let ready = listener
            .ready
            .as_ref()
            .map(|ready| *ready.borrow())
            .unwrap_or(false);
        ready
            && listener
                .handle
                .as_ref()
                .map(|(_, h)| !h.is_finished())
                .unwrap_or(false)
    }

    #[cfg(target_os = "linux")]
    pub async fn wait_for_ready() -> ResultType<()> {
        let Some(mut ready) = CLIPBOARD_LISTENER.lock().unwrap().ready.clone() else {
            bail!("Clipboard listener has not started");
        };
        let is_ready = *ready.borrow_and_update();
        if !is_ready {
            ready.changed().await?;
        }
        Ok(())
    }

    struct Handler {
        subscribers: Arc<Mutex<HashMap<String, Sender<ClipboardEvent>>>>,
        #[cfg(target_os = "linux")]
        ready: Option<watch::Sender<bool>>,
    }

    impl ClipboardHandler for Handler {
        #[cfg(target_os = "linux")]
        fn on_clipboard_ready(&mut self) {
            // A restart must invalidate older snapshots, including on X11 or an empty selection.
            CLIPBOARD_GENERATION.fetch_add(1, Ordering::SeqCst);
            if let Some(tx) = self.ready.take() {
                if let Err(err) = tx.send(true) {
                    log::debug!("Failed to report clipboard listener readiness: {}", err);
                }
            }
        }

        fn on_clipboard_change(&mut self) -> CallbackResult {
            // Empty or unsupported contents still invalidate an initial snapshot.
            CLIPBOARD_GENERATION.fetch_add(1, Ordering::SeqCst);
            let sub_lock = self.subscribers.lock().unwrap();
            for tx in sub_lock.values() {
                tx.send(ClipboardEvent::Changed).ok();
            }
            CallbackResult::Next
        }

        fn on_clipboard_initial_selection(&mut self) -> CallbackResult {
            // Only client file sync consumes this event; text initial sync is per session.
            #[cfg(all(target_os = "linux", feature = "unix-file-copy-paste"))]
            for tx in self.subscribers.lock().unwrap().values() {
                if let Err(err) = tx.send(ClipboardEvent::InitialSelection) {
                    log::debug!("Failed to notify initial clipboard selection: {}", err);
                }
            }
            CallbackResult::Next
        }

        fn on_clipboard_error(&mut self, error: io::Error) -> CallbackResult {
            let msg = format!("Clipboard listener error: {}", error);
            let sub_lock = self.subscribers.lock().unwrap();
            for tx in sub_lock.values() {
                tx.send(ClipboardEvent::StopWithError(io::Error::new(
                    io::ErrorKind::Other,
                    msg.clone(),
                )))
                .ok();
            }
            #[cfg(target_os = "linux")]
            if self.ready.is_some() {
                // Subscribers must receive the error before a failed startup stops.
                return CallbackResult::StopWithError(error);
            }
            CallbackResult::Next
        }
    }

    #[derive(Default)]
    pub struct ClipboardListener {
        subscribers: Arc<Mutex<HashMap<String, Sender<ClipboardEvent>>>>,
        handle: Option<(Shutdown, JoinHandle<()>)>,
        #[cfg(target_os = "linux")]
        ready: Option<watch::Receiver<bool>>,
    }

    pub fn subscribe(name: String, tx: Sender<ClipboardEvent>) -> ResultType<()> {
        log::info!("Subscribe clipboard listener: {}", &name);
        let mut listener_lock = CLIPBOARD_LISTENER.lock().unwrap();
        listener_lock
            .subscribers
            .lock()
            .unwrap()
            .insert(name.clone(), tx);

        cleanup_stale_listener(&mut listener_lock);
        if listener_lock.handle.is_none() {
            log::info!("Start clipboard listener thread");
            #[cfg(target_os = "linux")]
            let (tx_ready, rx_ready) = watch::channel(false);
            let handler = Handler {
                subscribers: listener_lock.subscribers.clone(),
                #[cfg(target_os = "linux")]
                ready: Some(tx_ready),
            };
            let (tx_start_res, rx_start_res) = channel();
            let h = start_clipboard_master_thread(handler, tx_start_res);
            let shutdown = match rx_start_res.recv() {
                Ok((Some(s), _)) => s,
                Ok((None, err)) => {
                    bail!(err);
                }

                Err(e) => {
                    bail!("Failed to create clipboard listener: {}", e);
                }
            };
            listener_lock.handle = Some((shutdown, h));
            #[cfg(target_os = "linux")]
            {
                // Initial-sync tasks await backend readiness without blocking the connection loop.
                listener_lock.ready = Some(rx_ready);
            }
            log::info!("Clipboard listener thread started");
        }

        log::info!("Clipboard listener subscribed: {}", name);
        Ok(())
    }

    fn cleanup_stale_listener(listener: &mut ClipboardListener) {
        if !listener
            .handle
            .as_ref()
            .map(|(_, h)| h.is_finished())
            .unwrap_or(false)
        {
            return;
        }
        if let Some((shutdown, h)) = listener.handle.take() {
            log::warn!("Cleaning up stale clipboard listener handle");
            if let Err(e) = h.join() {
                log::error!("Clipboard listener thread panicked during stale cleanup: {:?}", e);
            }
            drop(shutdown);
        }
    }

    pub fn unsubscribe(name: &str) {
        log::info!("Unsubscribe clipboard listener: {}", name);
        let mut listener_lock = CLIPBOARD_LISTENER.lock().unwrap();
        let is_empty = {
            let mut sub_lock = listener_lock.subscribers.lock().unwrap();
            if let Some(tx) = sub_lock.remove(name) {
                tx.send(ClipboardEvent::Stop).ok();
            }
            sub_lock.is_empty()
        };
        if is_empty {
            if let Some((shutdown, h)) = listener_lock.handle.take() {
                log::info!("Stop clipboard listener thread");
                shutdown.signal();
                h.join().ok();
                log::info!("Clipboard listener thread stopped");
            }
        }
        log::info!("Clipboard listener unsubscribed: {}", name);
    }

    fn start_clipboard_master_thread(
        handler: impl ClipboardHandler + Send + 'static,
        tx_start_res: Sender<(Option<Shutdown>, String)>,
    ) -> JoinHandle<()> {
        // https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getmessage#:~:text=The%20window%20must%20belong%20to%20the%20current%20thread.
        let h = std::thread::spawn(move || match Master::new(handler) {
            Ok(mut master) => {
                tx_start_res
                    .send((Some(master.shutdown_channel()), "".to_owned()))
                    .ok();
                log::debug!("Clipboard listener started");
                if let Err(err) = master.run() {
                    log::error!("Failed to run clipboard listener: {}", err);
                } else {
                    log::debug!("Clipboard listener stopped");
                }
            }
            Err(err) => {
                tx_start_res
                    .send((
                        None,
                        format!("Failed to create clipboard listener: {}", err),
                    ))
                    .ok();
            }
        });
        h
    }
}

#[cfg(all(test, not(target_os = "android")))]
mod tests {
    use super::*;

    #[test]
    fn dedup_blocks_owner_stripped_echo_and_preserves_rich_upgrade_and_force() {
        let mut state = ClipboardDedupState::default();
        let t0 = Instant::now();
        let written = vec![
            ClipboardData::Text("hello".to_owned()),
            ClipboardData::Html("<b>hello</b>".to_owned()),
        ];
        state.record_remote_write(
            ClipboardSide::Host,
            fingerprint_clipboard_data(&written),
            extract_plain_text_hash(&written),
            t0,
        );

        // Same formats in reversed order without owner marker must be skipped.
        let echoed = vec![
            ClipboardData::Html("<b>hello</b>".to_owned()),
            ClipboardData::Text("hello".to_owned()),
        ];
        assert!(state.should_skip_and_update(
            ClipboardSide::Host,
            &echoed,
            false,
            t0 + Duration::from_millis(100),
        ));

        // Plain-text downgrade right after remote write (e.g. Maccy strip-formatting) is skipped.
        let downgraded = vec![ClipboardData::Text("hello".to_owned())];
        assert!(state.should_skip_and_update(
            ClipboardSide::Host,
            &downgraded,
            false,
            t0 + Duration::from_millis(200),
        ));

        // Force sync (new connection initial snapshot) bypasses dedup.
        assert!(!state.should_skip_and_update(
            ClipboardSide::Host,
            &downgraded,
            true,
            t0 + Duration::from_millis(250),
        ));

        // Genuine new text passes, and upgrading that text to rich HTML also passes.
        let new_plain = vec![ClipboardData::Text("world".to_owned())];
        assert!(!state.should_skip_and_update(
            ClipboardSide::Host,
            &new_plain,
            false,
            t0 + Duration::from_millis(300),
        ));
        let new_rich = vec![
            ClipboardData::Text("world".to_owned()),
            ClipboardData::Html("<b>world</b>".to_owned()),
        ];
        assert!(!state.should_skip_and_update(
            ClipboardSide::Host,
            &new_rich,
            false,
            t0 + Duration::from_millis(350),
        ));
    }

    #[test]
    fn writer_slot_coalesces_per_side_to_latest() {
        let mut slot = ClipboardWriterSlot::default();
        let mk = |s: &str| {
            vec![Clipboard {
                content: s.as_bytes().to_vec().into(),
                ..Default::default()
            }]
        };
        slot.push(ClipboardSide::Host, mk("stale"));
        slot.push(ClipboardSide::Client, mk("client-latest"));
        slot.push(ClipboardSide::Host, mk("host-latest"));

        let first = slot.take_next().expect("host slot populated");
        assert!(first.0 == ClipboardSide::Host);
        assert_eq!(first.1[0].content.as_ref(), b"host-latest");

        let second = slot.take_next().expect("client slot populated");
        assert!(second.0 == ClipboardSide::Client);
        assert_eq!(second.1[0].content.as_ref(), b"client-latest");

        assert!(slot.take_next().is_none());
    }
}
