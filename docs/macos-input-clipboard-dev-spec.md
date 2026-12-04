# RustDesk macOS 被控端输入与剪贴板稳定性优化开发文档

> **目标读者**：RustDesk 客户端/服务端维护者与实施开发者  
> **适用范围**：macOS 被控端（Server）键鼠注入与跨端剪贴板同步（重点解决 Windows / Android 主控 → macOS 被控场景）  
> **关联实证**：2026-12-03 本机实测服务端日志诊断、UU 远程 4.49.0 macOS 架构对照分析（§4 / §6.5 / §8 / §9）

---

## 1. 背景与问题根因

### 1.1 故障实证摘要（2026-12-03 Windows → macOS 会话日志）

在同一台 macOS 被控机与同一套外设环境下，RustDesk 出现**键盘输入全乱码 + 键鼠明显卡顿**，服务端日志定位到四类叠加根因：

| 现象 | 日志实证 | 代码级直接根因 |
| :--- | :--- | :--- |
| **键盘输入全乱码**（敲 `a/s/d/f` 变 `å/ß/∂/ƒ` 或误触快捷键） | 连续出现 **323 次** `Fixed Alt` / `Fixed RightAlt` / `Fixed Meta` / `Fixed RWin` / `Fixed Shift` / `Fixed RightShift` | 1. 默认 `Map`/`Translate` 走 `rdev::VirtualInput`（`CombinedSessionState` + `CGEventTapLocation::Session`），从不显式声明 `CGEventFlags`，一旦修饰键抬起丢失，系统隐式状态永久粘滞。<br>2. `fix_modifiers` 在 `Map/Translate` 下因 `en.set_ignore_flags(true)` 跳过了 `event.set_flags`，且投递到 `HID` 而非 `Session`，导致 323 次释放均未清除脏 flags。 |
| **持续 14 分钟剪贴板风暴** | 19:51–20:05 连续 **4,030 次** `clipboard updated on host`（精确 300 次/分钟 = 每 200ms 一次） | RustDesk 仅靠自定义类型 `dyn.com.rustdesk.owner` 判定归属；第三方剪贴板工具（如 Maccy）清洗/重写剪贴板后丢失该类型，触发双端无限回环；且每次更新 `thread::spawn` 抢 `ARBOARD_MTX`。 |
| **打字卡死鼠标移动** | 键鼠操作发木、延迟累积 | `Connection::handle_input` 为键鼠共用单线程串行消费；macOS 下 `handle_key` 每条 `KeyDown`/`KeyUp` 强制忙等 `key_sleep()` **12ms**（每完整按键 24ms），直接阻塞排在后面的 `MouseEvent`。 |
| **高分高帧编码失败 + 中继队头阻塞** | 38 次 `hevc_videotoolbox encode fail`（`3456×2234`, `custom_fps: 120`）；4/5 次会话 WebRTC P2P 超时回落中继 | 视频/输入/剪贴板共享单条可靠流，叠加编码器反复失败与 5 Hz 剪贴板风暴，放大队头阻塞。 |

### 1.2 架构对照与范围界定（采纳项 vs 不盲搬项）

| 能力 | 决策 | 依据 |
| :--- | :--- | :--- |
| 剪贴板多格式内容哈希去重 + 串行写队列 | **P0-1 立即落地** | 零协议变更，直接根治 Maccy 等剪贴板管理器导致的 5 Hz 回环风暴。 |
| macOS 显式声明式 `CGEventFlags` + 修复 `fix_modifiers`/`pressed_modifiers` + 收窄/移除 `key_sleep` | **P0-2 立即落地** | 同时根治 323 次修饰键粘连乱码与每按键 24ms 忙等阻塞鼠标。 |
| macOS 滚轮合并为单次双轴 `CGEventCreateScrollWheelEvent2` + `CGEventSetLocation` + `lastPostedMousePoint` 去重 | **P1 跟进落地** | 消除 `for _ in 0..length` 逐像素循环 `CGEventPost` 的主线程开销与静止微抖空转。 |
| 硬件编码连续失败自动降档保护 / 独立输入数据通道 | **P2 长期规划** | 涉及视频协商或双端传输层协议改动，改动面大，不在首轮 PR 内混做。 |
| 绝对坐标鼠标注入 | **已具备，保持现状** | `libs/enigo/src/macos/macos_impl.rs` 常规移动已用绝对 `CGEvent::new_mouse_event`，不用 `CGWarpMouseCursorPosition`，且保留了 `MOUSE_TYPE_MOVE_RELATIVE` 支持 Pointer Lock 游戏，不应删除相对模式。 |
| 客户端本地光标绘制 + 形状缓存 | **已具备，保持现状** | `src/server/input_service.rs` 已有 `cached_cursor_data` + `cursor_id` 独立通道，`sck_capturer.mm` 支持 `showsCursor = NO`。 |
| Unicode 中文文本直投 | **已具备，保持现状** | `libs/enigo/src/macos/macos_impl.rs` 已用 `virtualKey = 0` + `set_string` 逐 grapheme（≤20 UTF-16 units）投递并带 `IsSecureEventInputEnabled()` 告警。 |

---

## 2. 总体架构与工程约束

### 2.1 工程约束（对齐仓库 `AGENTS.md`）

1. **零新增依赖**：内容哈希复用根 `Cargo.toml` 已有的 `sha2 = "0.10"`；macOS 事件注入复用已有的 `core-graphics = "0.22"`，**不 fork 外部 git 依赖 `rdev`**。
2. **零协议破坏 & 向后兼容**：所有 P0/P1 改动仅在被控端（及共享剪贴板模块）内部闭环，兼容现有 Windows / macOS / Linux / Android / iOS / Web 旧客户端。
3. **最小侵入 & 保护共享 Trait**：不修改 `enigo::MouseControllable` / `KeyboardControllable` 共享 trait 签名（避免波及 Windows/Linux 调用方），macOS 专有能力以平台方法或独立模块提供。
4. **Rust / Tokio 规范**：生产路径禁止 `unwrap()` / `expect()`（锁毒化除外）；不在异步上下文持锁跨 `.await`；高频错误日志统一走 `hbb_common::throttled_log!`。
5. **保留既有路径**：Windows / Linux 输入路径和 macOS 相对鼠标模式行为零变化。

### 2.2 改动前后数据流对比

```mermaid
flowchart LR
    subgraph Before["改动前（故障路径）"]
        K1["KeyEvent (Map/Translate)"] --> HI1["handle_input 单线程"]
        M1["MouseEvent"] --> HI1
        HI1 -->|"每键忙等 12ms"| Q1["Queue::main()"]
        Q1 -->|"Session Tap / 无 set_flags"| VI1["rdev::VirtualInput (隐式状态)"]
        Q1 -->|"HID Tap / ignore_flags=true"| EN1["Enigo (fix_modifiers 空转)"]
        CB1["远端 Clipboard"] -->|"thread::spawn 抢锁"| W1["写 NSPasteboard + owner"]
        W1 -->|"Maccy 擦除 owner"| R1["clipboard_service 误判新内容 → 回传风暴"]
    end

    subgraph After["改动后（目标路径）"]
        K2["KeyEvent"] --> HI2["handle_input (非阻塞派发)"]
        M2["MouseEvent"] --> HI2
        HI2 -->|"0ms 阻塞"| Q2["Queue::main()"]
        Q2 -->|"HID Tap + 显式 CGEventFlags"| MS2["MacosInputState (声明式位图 + pressedKeys)"]
        Q2 -->|"同点去重 + 单次双轴滚轮"| EN2["Enigo macOS"]
        CB2["远端 Clipboard"] -->|"单工人串行覆盖队列"| W2["写 NSPasteboard + 锁内读回算 SHA-256"]
        W2 -->|"owner 或多格式指纹命中"| R2["clipboard_service 判重丢弃"]
    end
```

---

## 3. 模块一（P0-1）：剪贴板多格式内容哈希去重与串行写入队列

### 3.1 现状缺陷与两个关键实现陷阱

核对 [src/clipboard.rs](file:///Users/cairlen/Dev/Projects/rustdesk/src/clipboard.rs#L259-L460) 与 [src/server/clipboard_service.rs](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/clipboard_service.rs#L69-L91) 后，发现实施时必须规避两个隐蔽陷阱：

1. **双 `ClipboardContext` 实例陷阱**：
   - 读侧（`src/server/clipboard_service.rs:70`）在服务线程内创建独立的 `Handler { ctx: Some(ClipboardContext::new()?) }`。
   - 写侧（`src/clipboard.rs:41, 260`）使用全局静态 `CLIPBOARD_CTX`。
   - **结论**：去重状态**绝不能**作为字段挂在 `ClipboardContext` 实例上，必须放在模块级共享状态中（与 `ARBOARD_MTX` 协同），读写双方共用同一份状态。
2. **`arboard` macOS 写后变形陷阱**：
   - 核对 `arboard/src/platform/osx.rs:474-503`，写入 `ClipboardData::Html` 时 `arboard` 会自动包裹 `<html><head><meta http-equiv="content-type" content="text/html; charset=utf-8"></head><body>...</body></html>`。
   - 写入 `ClipboardData::Image(ImageData::Rgba(_))` 时 `osx.rs:534-544` 会经 `NSImage` 转为 TIFF 写入 `NSPasteboard`。
   - **结论**：若只在 `set_formats` **之前**对入参算哈希，HTML/图像写完后立刻读回的内容字节与入参不一致，Maccy 重写时仍会逃逸去重。因此必须在 `set_formats` 成功后、**释放 `ARBOARD_MTX` 之前**，对实际写入的剪贴板做一次轻量读回并记录其多格式指纹。

### 3.2 数据结构与并发设计（`src/clipboard.rs`）

#### 3.2.1 多格式内容指纹算法

复用 `Cargo.toml` 已有的 `sha2::{Digest, Sha256}`，构造纯函数 `fingerprint_clipboard_data(data: &[ClipboardData]) -> Option<[u8; 32]>`：

- **过滤规则**（与 `get_formats_filter` 保持一致）：
  - 跳过 `ClipboardData::None`、`ClipboardData::Unsupported`；
  - 跳过 `ClipboardData::Special((name, _))` 中 `name == RUSTDESK_CLIPBOARD_OWNER_FORMAT`；
  - 跳过 `ClipboardData::Text(t)` 中 `t.is_empty()`。
- **规范化编码**：
  - 将每条有效项编码为 `(sort_key: u8, sub_key: &str, payload_digest: [u8; 32])`；
  - 按 `(sort_key, sub_key, payload_digest)` 排序后依次喂入总 `Sha256`（消除不同平台或第三方工具改变 pasteboard 格式枚举顺序带来的误判）：
    - `Text(s)` → tag `1`, `s.as_bytes()`
    - `Html(s)` → tag `2`, `s.as_bytes()`
    - `Rtf(s)` → tag `3`, `s.as_bytes()`
    - `Image(ImageData::Rgba(img))` → tag `4`, `width.to_le_bytes()`, `height.to_le_bytes()`, `img.bytes`
    - `Image(ImageData::Png(bytes))` → tag `5`, `bytes`
    - `Image(ImageData::Svg(s))` → tag `6`, `s.as_bytes()`
    - `FileUrl(urls)` → tag `7`, 每条 `url.len()` + `url.as_bytes()`
    - `Special((name, bytes))` → tag `8`, `name`, `bytes`
  - 若过滤后为空，返回 `None`。
- **为何不用纯文本哈希**：保留全格式维度后，用户先复制纯文本 `"foo"`、紧接着复制带格式的 HTML `"<b>foo</b>"` 时指纹不同，富文本不会被误判为重复而退化。

#### 3.2.2 共享同步状态（按 `ClipboardSide` 分槽）

```rust
#[cfg(not(target_os = "android"))]
#[derive(Default)]
struct SideDigestState {
    /// 最近一次由本端同步出去或从远端写入成功的多格式指纹。
    last_synced_hash: Option<[u8; 32]>,
    /// 最近一次远端写入的纯文本指纹与时间戳（仅用于在极短冷却窗内吸收
    /// 剪贴板管理器把刚写入的 HTML/RTF 降级重写为纯文本的场景）。
    last_remote_text: Option<([u8; 32], std::time::Instant)>,
}

#[cfg(not(target_os = "android"))]
#[derive(Default)]
struct ClipboardDedupState {
    host: SideDigestState,
    client: SideDigestState,
}
```

- 冷却窗常量：`const REMOTE_TEXT_DOWNGRADE_COOLDOWN: Duration = Duration::from_millis(1500);`
- **锁顺序约定（防死锁）**：所有读写对 `DEDUP_STATE` 的访问均在持有 `ARBOARD_MTX` 之后执行，或者先释放 `DEDUP_STATE` 再操作剪贴板；永远禁止先持 `DEDUP_STATE` 再拿 `ARBOARD_MTX`。

#### 3.2.3 写入路径（`do_update_clipboard_`）与读取路径（`get_formats_filter`）

1. **写入路径（`ClipboardContext::set_with_dedup`）**：
   - 在 `ARBOARD_MTX` 锁内：
     1. 计算输入侧的 `input_hash` 与纯文本 `input_text_hash`（如有 `Text` 项）；
     2. 追加 `RUSTDESK_CLIPBOARD_OWNER_FORMAT` 后调用 `self.inner.set_formats(&to_update_data)`；
     3. 写入成功后，**仍在同一把 `ARBOARD_MTX` 锁内**，在 macOS（或所有平台）调用一次 `self.inner.get_formats(SUPPORTED_FORMATS)`，对读回结果算 `readback_hash`；
     4. 将 `DEDUP_STATE[side].last_synced_hash` 更新为 `readback_hash.or(input_hash)`，并将 `last_remote_text` 更新为 `input_text_hash.map(|h| (h, Instant::now()))`。
2. **读取路径（`ClipboardContext::get_formats_filter`）**：
   - 仍在 `ARBOARD_MTX` 锁内：
     1. 保持现有的 `RUSTDESK_CLIPBOARD_OWNER_FORMAT` 检查作为第一道快速过滤（`!force` 时命中直接返回 `Ok(vec![])`）；
     2. 过滤掉 owner marker 和空 `Text` 得到 `filtered`；
     3. 若 `!force`：
        - 计算 `hash = fingerprint_clipboard_data(&filtered)`；
        - 若 `hash.is_some() && hash == state.last_synced_hash` → 返回 `Ok(vec![])`（**命中内容去重**）；
        - 若 `filtered` 仅包含纯文本（单条 `Text`），且距 `last_remote_text` 未超过 `REMOTE_TEXT_DOWNGRADE_COOLDOWN` 且文本哈希一致 → 返回 `Ok(vec![])`（兜底 Maccy "纯文本模式"重写）；
     4. 确认为新内容时，更新 `state.last_synced_hash = hash`（防止同内容在 `changeCount` 抖动时反复重发），再返回 `Ok(filtered)`。
   - **`force == true` 豁免**：`check_clipboard_on_connect` 传 `force = true`，必须跳过 owner 检查与哈希拦截，但可选择性地记录本次发出的哈希。

#### 3.2.4 串行写入队列 + 最新覆盖（取代 `std::thread::spawn`）

当前 [src/clipboard.rs:312-316](file:///Users/cairlen/Dev/Projects/rustdesk/src/clipboard.rs#L312-L316) 每次收到远端消息都 `std::thread::spawn`：

```rust
// 现有问题代码
pub fn update_clipboard(multi_clipboards: Vec<Clipboard>, side: ClipboardSide) {
    std::thread::spawn(move || {
        update_clipboard_(multi_clipboards, side);
    });
}
```

改为**固定单工人线程 + 最新覆盖槽（Coalescing Slot）**：

- 共享状态：`Mutex<Option<(Vec<Clipboard>, ClipboardSide)>>` + `Condvar`（懒初始化一次后台线程 `"clipboard-writer"`）；
- `update_clipboard(...)` 仅加锁写入最新任务（若上一条尚未消费直接覆盖旧任务，等价于 UU 的 `taskID` 作废语义）并 `notify_one()`；
- 后台工人线程循环 `take()` 最新任务并同步调用 `update_clipboard_(items, side)`。
- **收益**：彻底杜绝突发剪贴板事件下的线程创建风暴、无界排队与 `ARBOARD_MTX` 并发争抢。

---

## 4. 模块二（P0-2）：macOS 显式声明式 `CGEventFlags` 与消除 `key_sleep`

### 4.1 现状故障链完整拆解

1. **双通道割裂**：
   - `Map` / `Translate` 键事件 → `VirtualInputState`（[input_service.rs:717-734](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/input_service.rs#L717-L734)）→ `CGEventSourceStateID::CombinedSessionState` + `CGEventTapLocation::Session`。
   - 鼠标 / `Legacy` / `Seq` / `fix_modifiers` → `Enigo`（[macos_impl.rs:174-180](file:///Users/cairlen/Dev/Projects/rustdesk/libs/enigo/src/macos/macos_impl.rs#L174-L180)）→ `CGEventSourceStateID::CombinedSessionState` + `CGEventTapLocation::HID`。
2. **`fix_modifiers` 在 `Map/Translate` 下失效**：
   - `handle_key_` 处理 `Map`/`Translate` 时调 `set_last_legacy_mode(false)` → `enigo_ignore_flags() == true`；
   - `handle_mouse_simulation_` 在 `L1367` 先执行 `en.set_ignore_flags(true)`，随后 `L1371` 执行 `fix_modifiers` → `en.key_up(key1)`；
   - `Enigo::post_event` 在 `self.ignore_flags == true` 时跳过 `event.set_flags(self.flags)`，因此发出的 `key_up` 从 `CombinedSessionState` 继承了仍然按下的修饰位，macOS 认为修饰键仍处于按下状态，下次鼠标点击再次检出并循环打印 `Fixed Alt`/`Fixed Meta`。
3. **连接级修饰键集合在 macOS 下失效**：
   - [connection.rs:3451-3463](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/connection.rs#L3451-L3463) 用 `if is_press { self.pressed_modifiers.insert(key); }`，但非 Linux 平台上 `is_press = me.press`，而修饰键在 `Map`/`Translate` 下发的是 `me.down = true, me.press = false`，导致 `self.pressed_modifiers` 从未被插入任何修饰键。
4. **`key_sleep()` 12ms 忙等阻塞鼠标**：
   - [input_service.rs:865-875, 1643-1655](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/input_service.rs#L1643-L1655) 在 `handle_key` 返回前忙等 12ms；
   - `Connection::handle_input`（[connection.rs:1306-1343](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/connection.rs#L1306-L1343)）是单线程串行 `recv_timeout` 循环，每处理一次按键阻塞 12ms（按+抬 24ms），直接拖死队列里的 `MessageInput::Mouse`。

### 4.2 声明式修饰键状态机设计（纯工作区内，不改 `rdev`）

在 `src/server/` 下新增独立聚焦模块 `src/server/macos_input.rs`（仅在 `#[cfg(target_os = "macos")]` 编译投递层，纯位图与 flags 计算逻辑用 `#[cfg(any(target_os = "macos", test))]` 暴露，确保 Linux CI 也能运行全部单元测试）。

#### 4.2.1 精确左右修饰键状态表 `MacosModifierState`

```rust
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub(crate) struct MacosModifierState {
    pub left_shift: bool,
    pub right_shift: bool,
    pub left_ctrl: bool,
    pub right_ctrl: bool,
    pub left_option: bool,
    pub right_option: bool,
    pub left_cmd: bool,
    pub right_cmd: bool,
    pub fn_key: bool,
    pub caps_lock: bool,
}
```

- **区分左右键原因**：用户同时按住 `LeftShift + RightShift` 后只抬起 `LeftShift` 时，总 `Shift` 位仍应保持置位；只有两边都抬起才清零。
- **支持键码映射到槽位**：
  - `0x38` (`kVK_Shift`) / `0x3C` (`kVK_RightShift`)
  - `0x3B` (`kVK_Control`) / `0x3E` (`kVK_RightControl`)
  - `0x3A` (`kVK_Option`) / `0x3D` (`kVK_RightOption`)
  - `0x37` (`kVK_Command`) / `0x36` (`kVK_RIGHT_COMMAND`)
  - `0x3F` (`kVK_Function`)
  - `0x39` (`kVK_CapsLock`)（配合 `LockModesHandler` 维护）
- **生成 `CGEventFlags` 的纯函数 `to_cg_flags_bits(&self) -> u64`**：
  - `shift_active()` → `0x0002_0000` (`CGEventFlagShift`)
  - `ctrl_active()` → `0x0004_0000` (`CGEventFlagControl`)
  - `option_active()` → `0x0008_0000` (`CGEventFlagAlternate`)
  - `cmd_active()` → `0x0010_0000` (`CGEventFlagCommand`)
  - `fn_key` → `0x0080_0000` (`CGEventFlagSecondaryFn`)
  - `caps_lock` → `0x0001_0000` (`CGEventFlagAlphaShift`)

#### 4.2.2 针对特定功能键的 `CGEventFlags` 规则（零回归保障）

为防止破坏已有 RustDesk macOS 回归修复（`#10126` 粘滞 Fn、`#16227` macOS 27 小键盘 NumericPad 触发西班牙语死键崩溃、`F11` 显示桌面），定义纯函数 `compute_key_event_flags(mods: &MacosModifierState, keycode: u16, key_down: bool) -> u64`：

| 按键类别 | `key_down == true` 的 flags | `key_down == false` 的 flags |
| :--- | :--- | :--- |
| **修饰键自身**（`0x36..=0x3F`） | 先按 `down=true` 更新 `mods`，输出更新后的 `mods.to_cg_flags_bits()` | 先按 `down=false` 更新 `mods`，输出更新后的 `mods.to_cg_flags_bits()`（该修饰位已清 0） |
| **普通文本键**（`kVK_ANSI_A..=kVK_ANSI_Grave`、`kVK_JIS_Yen`、`kVK_JIS_Underscore`，排除 `Return`/`Tab`） | `mods.to_cg_flags_bits()`（**绝不带** `NumericPad` / `SecondaryFn`） | `mods.to_cg_flags_bits()`（绝不带 `NumericPad`/`SecondaryFn`） |
| **功能键 / 导航键**（`F1..F19`、`Home/End/PageUp/PageDown/ForwardDelete/Clear`） | `mods.to_cg_flags_bits() \| SECONDARY_FN`（`F11` 等需要 `SecondaryFn` 触发系统行为） | `mods.to_cg_flags_bits()`（**剥离** `SecondaryFn`，防 `#10126` 粘滞） |
| **方向键**（`Left/Right/Up/Down`） | `mods.to_cg_flags_bits() \| SECONDARY_FN \| NUMERIC_PAD` | `mods.to_cg_flags_bits()`（**剥离** `SecondaryFn \| NUMERIC_PAD`） |
| **小键盘数字/运算符键**（`kVK_ANSI_Keypad0..=KeypadEquals`） | `mods.to_cg_flags_bits() \| NUMERIC_PAD` | `mods.to_cg_flags_bits()`（抬起清 `NUMERIC_PAD`，同时普通文本键侧已强制剥离，双重防护 `#16227`） |
| **其他非修饰键** | `mods.to_cg_flags_bits()` | `mods.to_cg_flags_bits()` |

> **为什么非修饰键的 `KeyUp` 建议输出 `mods.to_cg_flags_bits()` 而不是无脑硬写 `0`？**  
> 在连续组合键场景（如按住 `Shift` 连续输入 `ABC`，或按住 `Cmd` 连按 `Tab` 切窗），`A up` 若把 flags 硬写成 `0`，部分依赖 `KeyUp` 修饰位的终端/编辑器可能提前结束组合态；而按 `mods.to_cg_flags_bits()` 时，只要修饰键已抬起（或未按下），结果自然就是 `0`；修饰键仍按住时则精确维持当前应有的组合态。且每次事件均显式 `event.set_flags(...)`，绝不继承脏状态。

#### 4.2.3 统一事件源与 Tap 投递（取代 `rdev::VirtualInput`）

在 `src/server/macos_input.rs` 中直接用 `core-graphics = "0.22"` 构造和投递键盘事件：

```rust
// 关键点：
// 1. 使用 CGEventSourceStateID::Private（而非 CombinedSessionState），
//    彻底切断从系统全局脏状态隐式继承 flags 的通道。
// 2. 统一投递到 CGEventTapLocation::HID，与 Enigo 鼠标/文本注入处于同一层级，
//    不再出现 Session 与 HID 双状态割裂（也顺带修复了 issue #9729 提及的物理鼠标干扰）。
// 3. 写入 EVENT_SOURCE_USER_DATA = enigo::ENIGO_INPUT_EXTRA_VALUE，
//    确保被控端自身监听/过滤逻辑可识别为 RustDesk 合成事件。
```

- `VirtualInputState`（或替换后的 `MacosKeyboardInjector`）内部维护：
  - `source: CGEventSource`（`CGEventSourceStateID::Private`）
  - `modifiers: MacosModifierState`
  - `capslock_down: bool`
- `sim_rdev_rawkey_position(code, keydown)` 在 macOS 上直接走 `MacosKeyboardInjector::send_keycode(code as u16, keydown)`：
  1. 若 `code` 是修饰键，先更新 `self.modifiers`；
  2. 计算 `flags = compute_key_event_flags(&self.modifiers, code, keydown)`；
  3. 构造 `CGEvent::new_keyboard_event(self.source.clone(), code, keydown)`；
  4. 调用 `event.set_flags(CGEventFlags::from_bits_truncate(flags))`；
  5. 设置 `EVENT_SOURCE_USER_DATA = enigo::ENIGO_INPUT_EXTRA_VALUE`；
  6. `event.post(CGEventTapLocation::HID)`。

#### 4.2.4 兼容旧客户端的漂移校准（不改协议）

旧客户端在 `Map` 模式下不会在 `KeyEvent.modifiers` 里带 `Shift/Ctrl/Alt/Meta`，但**所有客户端在 `MouseEvent`（尤其是 `MOUSE_TYPE_DOWN`）里都会携带 `evt.modifiers`**。因此增加三道自愈校准：

1. **鼠标点击校准**：`handle_mouse_simulation_` 在 `MOUSE_TYPE_DOWN` 时，将 `evt.modifiers` 同步到 `MacosKeyboardInjector.modifiers`：若某修饰键在 `evt.modifiers` 中未出现、但在 `MacosKeyboardInjector.modifiers` 或 `CGEventSourceKeyState(HIDSystemState, kc)` 中仍为按下态，则立即清除 `MacosKeyboardInjector.modifiers` 对应位，并通过 `force_release_modifier_keycode(kc)` 发一条**强制 `set_flags(remaining_flags)`** 的抬起事件到 `HID`。
2. **Enigo 鼠标与 `fix_modifiers` 修复**：
   - 在 `libs/enigo/src/macos/macos_impl.rs` 增加 `pub fn release_modifier_force(&mut self, key: Key)`（或强制在 `fix_modifiers` 路径下调用 `en.set_ignore_flags(false)` + `en.reset_flag()`），确保修复释放事件**永远显式写入 `CGEventFlags::CGEventFlagNull`**，彻底终结 323 次空转。
   - 在 `handle_mouse_simulation_` 中，鼠标事件（`MOVE` / `DOWN` / `UP` / `WHEEL`）不再盲目设 `ignore_flags = true`，而是按 `MacosKeyboardInjector.modifiers`（或 `MOUSE_TYPE_DOWN` 的 `evt.modifiers`）显式设置 flags，保证 `Cmd+Click`、`Shift+Click`、`Option+Drag` 准确且不沾染脏位。
3. **断线 / 超时全量兜底 + 修复 `connection.rs` `pressed_modifiers`**：
   - 修复 [connection.rs:3457-3463](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/connection.rs#L3457-L3463)：用 `me.down || me.press` 判断按下插入、`!me.down && !me.press` 判断抬起移除（覆盖 `Map` / `Translate` 修饰键）。
   - `release_keys_and_reset_macos`（[input_service.rs:1061-1088](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/input_service.rs#L1061-L1088)）先读取 `MacosKeyboardInjector.modifiers` 中所有仍为 `true` 的修饰键，逐个发送 `flags = 0` 的 `KeyUp` 到 `HID`，再清空 `modifiers` 与 `KEYS_DOWN`，释放 `capslock_down`。

#### 4.2.5 移除 `key_sleep()` 忙等并解除鼠标阻塞

- `handle_key`（[input_service.rs:1643-1655](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/input_service.rs#L1643-L1655)）原本在 `QUEUE.exec_async(...)` 之后调用 `key_sleep()`（12ms 忙等），导致 `Connection::handle_input` 串行线程阻塞。
- 改为显式声明 `CGEventFlags` 后，**移除 `handle_key` 里的 `key_sleep()`**（`press_capslock` / `release_capslock` 为极低频锁存切换，保留或收窄至按需测试）。
- **验证安全阀**：实机高频率快打 `Shift+a -> a -> Shift+b -> b`、连续 `Cmd+C / Cmd+V`、长句中英文混输验证无大小写串位；若极老 macOS 版本偶现 CapsLock 同步时序问题，仅对 `CapsLock` 保留短延时，绝不放回常规按键与鼠标共用路径。

### 4.3 关键边界场景核对表

| 边界场景 | 预期行为与处理方式 |
| :--- | :--- |
| Windows 主控按 `Alt+Tab` 切走焦点导致 macOS 漏收 `Alt Up` | 返回窗口后第一次鼠标点击即通过 `MouseEvent.modifiers` 自动校准清除 `Option`；且在清除前即使误残留，下次按任意独立修饰键或失焦释放包也能立即恢复；后续如升级客户端在 `Map KeyEvent` 附带 `modifiers`，可做到**首键即自愈**。 |
| `Ctrl ↔ Cmd` 键位交换（Windows→macOS 常用） | 客户端 `swap_modifier_key` 已在发包前完成键码映射，服务端收到的就是交换后的 macOS keycode（`kVK_Command` / `kVK_Control`），`MacosModifierState` 天然按收到的 macOS keycode 精确追踪。 |
| `Legacy` 键盘模式（旧客户端 / 锁屏快捷键） | `Legacy` 仍走 `Enigo`，通过 `add_flags_to_enigo` 显式写入 `self.flags`，且 `set_last_legacy_mode(true)` 使 `ignore_flags == false`，行为完全保留。 |
| `Translate` 模式下的文本 `Seq` 注入 | `en.key_sequence(seq)` 投递 `virtualKey = 0` + Unicode；投递前显式设置 `event.set_flags(CGEventFlagNull)`，避免在修饰键状态变化瞬间把中文/标点误变成快捷键。 |
| macOS 密码框（Secure Event Input） | macOS 系统限制，继续保留 `IsSecureEventInputEnabled()` 节流告警提示用户切英文键码或粘贴。 |

---

## 5. 模块三（P1）：macOS 滚轮双轴合并与鼠标同点去重

### 5.1 现状问题定位

1. **滚轮事件风暴与 ABI 风险**（[libs/enigo/src/macos/macos_impl.rs:87-93, 792-831](file:///Users/cairlen/Dev/Projects/rustdesk/libs/enigo/src/macos/macos_impl.rs#L792-L831)）：
   - 当前 `mouse_scroll_impl` 使用 `for _ in 0..length` 循环，每次滚 1 单位并单独 `CGEventPost`。触控板单帧 `length = 40` 就会在主线程同步执行 40 次 `CGEventCreateScrollWheelEvent` + `CGEventPost` + `CFRelease`。
   - 调用的是已废弃且带可变参数（`...`）的 `CGEventCreateScrollWheelEvent`（在 Apple Silicon `arm64` 上可变参 FFI 易出错），且把 X 轴与 Y 轴拆成两次调用、从未调用 `CGEventSetLocation`。
2. **鼠标静止/重复坐标空转**（[libs/enigo/src/macos/macos_impl.rs:571-600](file:///Users/cairlen/Dev/Projects/rustdesk/libs/enigo/src/macos/macos_impl.rs#L571-L600)）：
   - 每次 `mouse_move_to(x, y)` 无论坐标是否变化，都会调 ObjC `NSEvent.pressedMouseButtons` + 分配/投递 `CGEvent`。

### 5.2 具体改动设计

#### 5.2.1 单次双轴滚轮 + 显式设置事件位置

在 [libs/enigo/src/macos/macos_impl.rs](file:///Users/cairlen/Dev/Projects/rustdesk/libs/enigo/src/macos/macos_impl.rs#L53-L96) 既有 `extern "C"` 块新增非可变参声明（零新增依赖）：

```rust
fn CGEventCreateScrollWheelEvent2(
    source: CGEventSourceRef,
    units: u32,
    wheelCount: u32,
    wheel1: i32,
    wheel2: i32,
    wheel3: i32,
) -> *mut MyCGEvent;
fn CGEventSetLocation(event: *mut MyCGEvent, location: CGPoint);
```

在 `impl Enigo` 上新增平台固有方法（不改动 `MouseControllable` trait）：

```rust
/// Post a single dual-axis scroll event at the current cursor location.
/// Keeps exact sign convention with existing `mouse_scroll_x`/`mouse_scroll_y`:
/// positive `dx`/`dy` in callers maps to `-dx`/`-dy` in Quartz wheel axes.
pub fn mouse_scroll_xy(&mut self, dx: i32, dy: i32, is_track_pad: bool)
```

- 若 `dx == 0 && dy == 0` 直接返回；
- 单位：`is_track_pad` → `ScrollUnit::Pixel as u32` (`0`)，否则 `ScrollUnit::Line as u32` (`1`)；
- 一次性构造 `CGEventCreateScrollWheelEvent2(src_ptr, units, 2, -dy, -dx, 0)`（与原 `scroll_direction = -1` 当 `length > 0`、`+1` 当 `length < 0` 符号严格一致；注意对 `i32::MIN` 使用 `saturating_neg()` 防溢出）；
- 调用 `CGEventSetLocation(ev, CGPoint::new(cur_x as f64, cur_y as f64))`（优先取 `last_posted_mouse_point`，无缓存时回退 `Self::mouse_location()`）；
- 设置 `EVENT_SOURCE_USER_DATA` 与当前修饰键 flags（若需要），单次 `CGEventPost(CGEventTapLocation::HID, ev)` + `CFRelease`。
- 在 [src/server/input_service.rs:1499-1519](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/input_service.rs#L1499-L1519) 中把原来的分开调用 `en.mouse_scroll_x` + `en.mouse_scroll_y` 改为单行 `en.mouse_scroll_xy(x, y, is_track_pad)`（保留 `Shift + scroll` 转横向的既有逻辑）。

#### 5.2.2 鼠标同点去重（`last_posted_mouse_point`）

在 `Enigo` 结构体中新增一个轻量字段：

```rust
last_posted_mouse_point: Option<(i32, i32, usize)>, // (x, y, pressed_buttons)
```

- 在 `mouse_move_to_impl(x, y, delta)` 中：
  - 仅当 `delta.is_none()`（**绝对移动模式**）且 `self.last_posted_mouse_point == Some((x, y, pressed))` 时直接返回，跳过 `CGEvent` 创建与投递；
  - 相对移动（`delta.is_some()`）永不去重（游戏视角微动即便钳位到中心点也必须投递 `DeltaX/DeltaY`），并将 `last_posted_mouse_point` 置为 `None`；
  - 在 `mouse_down` / `mouse_up` 成功投递后，将 `last_posted_mouse_point` 置为 `None`，确保点击后的下一次移动/拖拽绝不被误吞。

---

## 6. 模块四（P2 / 后续演进方向）

> 本节不纳入首轮修复 PR，作为后续独立迭代的架构预案。

1. **硬件编码连续失败降档保护**：
   - 在 `src/server/video_service.rs` 中追踪硬件编码器（如 `hevc_videotoolbox`）连续失败计数；
   - 连续失败超过阈值（例如 10 帧）时，优先降低目标 FPS 上限（如从 120 降回 60/30）或触发缩放分辨率/回退至稳定编码器，避免在 3456×2234 Retina 屏下持续空耗 CPU 与触发帧重传。
2. **P2P 连通性排查 & 独立输入数据通道**：
   - 优先排查 Windows ↔ macOS 之间 WebRTC/P2P 超时原因（本地防火墙、NAT 类型、IPv6/候选地址优先级）；
   - 长远若需从根本上隔离弱网下视频重传对键鼠的队头阻塞，需在传输层引入独立多路复用流（如 QUIC stream 或独立 WebRTC DataChannel）承载 `MouseEvent`/`KeyEvent`/`CursorData`，并与视频流解耦。

---

## 7. 实施计划、测试方案与回归面评估

### 7.1 分 PR 实施顺序（建议 3 个独立小 PR）

| 阶段 | PR 主题 | 修改文件 | 预估风险 |
| :--- | :--- | :--- | :--- |
| **PR-1（P0-1）** | 剪贴板多格式内容哈希去重 + 串行覆盖写队列 | `src/clipboard.rs` | 极低（纯增量防回环，保留 owner marker 第一道检查） |
| **PR-2（P0-2）** | macOS 显式 `CGEventFlags` 键盘注入 + 修复 `fix_modifiers` / `pressed_modifiers` + 移除 `key_sleep` | `src/server/macos_input.rs`（新增）、`src/server/input_service.rs`、`libs/enigo/src/macos/macos_impl.rs`、`src/server/connection.rs` | 中低（macOS 专有路径，需真机覆盖键位/快捷键/锁屏回归） |
| **PR-3（P1）** | macOS 单次双轴滚轮 + `CGEventSetLocation` + `lastPostedMousePoint` 去重 | `libs/enigo/src/macos/macos_impl.rs`、`src/server/input_service.rs` | 极低（改动集中且独立） |

### 7.2 单元测试与 CI 验证

按 `AGENTS.md` 测试规范：纯逻辑辅助函数标注 `#[cfg(any(target_os = "macos", test))]` 以便 Linux/macOS/Windows CI 全覆盖，每个修复配 1–3 个聚焦回归测试（断言公开行为，不测私有实现顺序）：

1. **PR-1 剪贴板单测（`src/clipboard.rs` `#[cfg(test)]`）**：
   - 相同多格式内容在不同格式排列顺序、有无 `dyn.com.rustdesk.owner` 标记时产出一致指纹，去重命中；
   - 纯文本与“纯文本 + HTML”产出不同指纹，不会误吞富文本；
   - `force = true` 时不触发去重拦截；
   - 连续快速入队多条写入任务时，串行覆盖槽只保留最新一条并全部完成无死锁。
2. **PR-2 macOS 修饰键单测（`src/server/macos_input.rs` `#[cfg(test)]`）**：
   - 左右修饰键同时按下、先松左键时总修饰位保持；两边均松开后清零；
   - 普通文本键（如 `kVK_ANSI_A`）即使前序按过小键盘/方向键，计算出的 flags 也不含 `NumericPad` / `SecondaryFn`（回归 `#16227` / `#10126`）；`kVK_F11` 按下带 `SecondaryFn`、抬起剥离；
   - `MouseEvent.modifiers` 校准能准确清除缺失抬起包的粘滞修饰位；断线重置输出需补发释放的键列表并清零全部状态。
3. **PR-3 滚轮与鼠标去重单测（`libs/enigo/src/macos/macos_impl.rs` `#[cfg(test)]`）**：
   - 相同 `(x, y, pressed)` 绝对移动返回跳过；按下态变化或相对移动不跳过；
   - 滚轮 `i32::MIN` 与正负轴值安全映射无溢出。

本地验证命令：
```bash
# macOS 本机（与 CI release feature 集对齐）
cargo test --lib
cargo test -p enigo --lib
```

### 7.3 实机手工验收清单（Windows 主控 → macOS 被控）

- [ ] **Maccy 压力测试**：macOS 后台开启 Maccy，在 Windows 端连续复制纯文本、富文本（HTML）、截图各 5 次，观察 `RustDesk` 服务端日志：每次复制仅产生 **1 条** `clipboard updated on host`，0 次回环。
- [ ] **修饰键粘连对抗测试**：在 Windows 远控窗口内按住 `Alt` 切 `Alt+Tab` 切走再切回、按 `Win+D` 再切回、快速连按 `Ctrl+C` / `Ctrl+V` / `Shift+字母`，切回 macOS 后立即输入 `asdf`，确认全部输出正常 ASCII 字符，日志中 `Fixed Alt`/`Fixed Meta` 计数为 **0**（或单次立即自愈不再重复）。
- [ ] **快打与键鼠并发测试**：在 macOS 编辑器快速连续输入大小写混合文本（如 `AbCdEfGh`）的同时高速画圈拖动鼠标，确认无大小写串位、鼠标不卡顿跳帧。
- [ ] **特殊键回归测试**：验证 `F11`、方向键、小键盘数字、`CapsLock`、中文拼音/Unicode 文本输入与 macOS 密码框告警均正常。
- [ ] **滚轮与 Pointer Lock 回归测试**：验证普通鼠标滚轮、`Shift+滚轮` 横向滚动、触控板双轴平滑滚动、以及浏览器 Pointer Lock 相对鼠标模式均正常。

### 7.4 回归面评估（Mandatory Regression-Surface Check）

| 文件 | 变更范围 | 对既有运行路径的影响 | 不可避免的原因 |
| :--- | :--- | :--- | :--- |
| [src/clipboard.rs](file:///Users/cairlen/Dev/Projects/rustdesk/src/clipboard.rs) | 写后读回多格式指纹去重 + 单工人覆盖写队列 | 所有桌面端剪贴板写入与非 `force` 读取 | 解决第三方剪贴板工具剥离 `dyn.com.rustdesk.owner` 引发的跨端乒乓风暴，且原 `thread::spawn` 存在并发竞争。 |
| `src/server/macos_input.rs`（新增） | 独立 macOS 声明式键盘注入模块 | 仅 macOS `Map`/`Translate` 键盘路径 | 避免改动外部 git 依赖 `rdev`，以最小增量实现每事件显式 `CGEventFlags` 与 `HID` 统一投递。 |
| [src/server/input_service.rs](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/input_service.rs) | `#[cfg(target_os = "macos")]` 薄挂钩：切换键盘注入调用、移除 `key_sleep()`、鼠标点击校准修饰键、调用 `mouse_scroll_xy` | 仅 macOS 服务端键鼠输入；Windows / Linux 路径完全不变 | 根治 macOS 修饰键粘连、解除 12ms 串行阻塞与合批滚轮事件。 |
| [libs/enigo/src/macos/macos_impl.rs](file:///Users/cairlen/Dev/Projects/rustdesk/libs/enigo/src/macos/macos_impl.rs) | 强制清 flags 释放修饰键、新增 `mouse_scroll_xy`（`CGEventCreateScrollWheelEvent2` + `CGEventSetLocation`）、新增绝对移动同点去重 | 仅 macOS `Enigo`；共享 trait 与其他平台完全不变 | 修复 `ignore_flags` 导致的 `fix_modifiers` 空转，消除滚轮循环发包与重复移动事件。 |
| [src/server/connection.rs](file:///Users/cairlen/Dev/Projects/rustdesk/src/server/connection.rs) | 修复 `L3457-L3463` `pressed_modifiers` 的按下/抬起跟踪条件 | 桌面服务端连接修饰键记录（原逻辑在非 Linux 平台恒不插入） | 修复断线释放连接级修饰键不生效的既有缺陷。 |
