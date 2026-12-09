//! `ffc_presence_*`：Discord 动态（Rich Presence）的本地 IPC 客户端（设计见
//! `docs/specs/2026-11-28-discord-presence.md`）。
//!
//! 为什么放在 fushi_compute 而不是新 crate：本库已是五端硬依赖，已有「进程级单例 + 后台工作线程 + Dart
//! 原生端口事件」的有状态引擎（音乐分析 / 超分），IPC 客户端是同一形态；新开 crate 要动原生登记表、五端
//! 构建脚本与多个 CI workflow。移动端照样编进来，但从不调用。只用 std，不加依赖。
//!
//! 分工：Dart 只发两条粗命令——[ffc_presence_set]（整段 `activity` JSON，Dart 组好，Rust 原样嵌入、不解读
//! 字段）与 [ffc_presence_clear]，不存镜像状态；连接、握手、重连退避、节流、去重都在这里。
//!
//! 协议（Discord 本地 IPC）：帧 = `u32 LE 操作码` + `u32 LE 载荷长度` + UTF-8 JSON。握手发操作码 0
//! `{"v":1,"client_id":…}`，回 `evt = READY` 的帧算成功；之后每条 `SET_ACTIVITY`（操作码 1）带递增
//! `nonce`，对方恰好回一帧同 `nonce` 的应答，`evt = ERROR` 即被拒。PING 原样回 PONG。
//!
//! **Windows 的坑**：同步命名管道句柄上的 I/O 是串行的——另一个线程挂着阻塞的 `ReadFile`，本线程的
//! `WriteFile` 就会一直卡住。所以这里没有常驻读线程：唯一的工作线程「写一帧 → 限时读应答」，Windows 上的
//! 限时读用 `PeekNamedPipe` 轮询有没有数据（有多少读多少，`ReadFile` 不会阻塞），Unix 上用 socket 读超时。
//! 超时或 I/O 失败都当作断开、丢掉连接（Discord 在连接关掉时会自己清掉这个连接设的状态）。
//!
//! 节奏（[Pacer]，纯逻辑、可注入时间测试）：
//! - 只在有事可做时连接：想要的状态非空且还没生效，或者要把清空送到一条活连接上；从没发过状态就不连。
//! - Discord 不在：重连退避 2 s、4 s、8 s…封顶 60 s，连上即复位；新命令会唤醒线程，但连接尝试仍守退避期限。
//! - 非空状态至少间隔 15 s，窗口内来了新值只在窗口打开时发最新的；清空不受节流（隐私硬规则），但会重置窗口。
//! - 想要的值与 Discord 已确认的相同就不发；被拒的值不重发（换了新值才再发）。
//! - 失败一律静默（没装 / 没开 / 被拦是常态），事件只报状态迁移。

use std::io;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use crate::dart_port::{DartPort, PostCObjectFn};
use crate::{guard, status};

/// 握手成功（收到 READY）。
pub const EVENT_CONNECTED: i64 = 1;
/// 之前连着、现在断了（Discord 关了 / 退出了）。只在「已连接 → 断开」迁移时发一次。
pub const EVENT_DISCONNECTED: i64 = 2;
/// Discord 确认了一条非空 `SET_ACTIVITY`。
pub const EVENT_ACTIVITY_APPLIED: i64 = 3;
/// Discord 确认了一条空 `SET_ACTIVITY`（清空）。
pub const EVENT_ACTIVITY_CLEARED: i64 = 4;
/// Discord 对 `SET_ACTIVITY` 回了 ERROR；`code` = Discord 错误码（解析不出为 0）。
pub const EVENT_ACTIVITY_REJECTED: i64 = 5;

/// 原生返回码（本域）：引擎没启动（[ffc_presence_set] 在 [ffc_presence_start] 之前 / [ffc_presence_stop] 之后）。
pub const STATUS_NOT_STARTED: i32 = -30;

/// 操作码：握手。
const OP_HANDSHAKE: u32 = 0;
/// 操作码：普通帧（命令 / 应答 / 分发）。
const OP_FRAME: u32 = 1;
/// 操作码：对方关闭连接。
const OP_CLOSE: u32 = 2;
/// 操作码：PING（原样回 PONG）。
const OP_PING: u32 = 3;
/// 操作码：PONG。
const OP_PONG: u32 = 4;

/// 单帧载荷上限：READY 带用户资料也只有几 KB，超过即视为坏流、断开。
const MAX_FRAME_PAYLOAD: usize = 1 << 20;
/// `activity` JSON 上限（Discord 的状态字段都很短）。
const MAX_ACTIVITY_LEN: usize = 64 * 1024;
/// Discord 应用 ID 是雪花数，最多 20 位；放宽到 32。
const MAX_CLIENT_ID_LEN: usize = 32;
/// [ffc_presence_stop] / 换应用 ID 时最多等工作线程收尾多久。
const STOP_WAIT: Duration = Duration::from_secs(2);

// ---------------------------------------------------------------------------------------------
// 帧编解码
// ---------------------------------------------------------------------------------------------

/// 编一帧：操作码 + 长度（都是 u32 LE）+ 载荷。
fn encode_frame(op: u32, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(8 + payload.len());
    out.extend_from_slice(&op.to_le_bytes());
    out.extend_from_slice(&(payload.len() as u32).to_le_bytes());
    out.extend_from_slice(payload);
    out
}

/// 一条 IPC 连接（真管道 / socket，测试里是内存管道）。
trait Transport: Send {
    /// 整段写出。
    fn send(&mut self, bytes: &[u8]) -> io::Result<()>;

    /// 在 `deadline` 之前把 `buf` 读满；过期回 `TimedOut`，`abort` 置位回 `Interrupted`。
    fn recv_exact(
        &mut self,
        buf: &mut [u8],
        deadline: Instant,
        abort: &AtomicBool,
    ) -> io::Result<()>;
}

/// 读一帧（限时）。载荷不是 UTF-8 或超过 [MAX_FRAME_PAYLOAD] 回 `InvalidData`。
fn read_frame(
    t: &mut dyn Transport,
    deadline: Instant,
    abort: &AtomicBool,
) -> io::Result<(u32, String)> {
    let mut header = [0u8; 8];
    t.recv_exact(&mut header, deadline, abort)?;
    let op = u32::from_le_bytes([header[0], header[1], header[2], header[3]]);
    let len = u32::from_le_bytes([header[4], header[5], header[6], header[7]]) as usize;
    if len > MAX_FRAME_PAYLOAD {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "frame too large",
        ));
    }
    let mut payload = vec![0u8; len];
    t.recv_exact(&mut payload, deadline, abort)?;
    let text = String::from_utf8(payload)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "frame is not UTF-8"))?;
    Ok((op, text))
}

fn write_frame(t: &mut dyn Transport, op: u32, payload: &str) -> io::Result<()> {
    t.send(&encode_frame(op, payload.as_bytes()))
}

// ---------------------------------------------------------------------------------------------
// 最小 JSON 扫描：只取顶层键的原始值（evt / nonce / data.code），不建树
// ---------------------------------------------------------------------------------------------

fn skip_ws(b: &[u8], i: &mut usize) {
    while *i < b.len() && matches!(b[*i], b' ' | b'\t' | b'\n' | b'\r') {
        *i += 1;
    }
}

/// `b[*i]` 是 `"`：跳过整个字符串（处理转义），返回内容区间（不含引号）。
fn scan_string(b: &[u8], i: &mut usize) -> Option<(usize, usize)> {
    if b.get(*i) != Some(&b'"') {
        return None;
    }
    let start = *i + 1;
    let mut j = start;
    while j < b.len() {
        match b[j] {
            b'\\' => j += 2,
            b'"' => {
                *i = j + 1;
                return Some((start, j));
            }
            _ => j += 1,
        }
    }
    None
}

/// 跳过一个值（字符串 / 对象 / 数组 / 字面量 / 数字）。
fn scan_value(b: &[u8], i: &mut usize) -> Option<()> {
    match *b.get(*i)? {
        b'"' => scan_string(b, i).map(|_| ()),
        b'{' | b'[' => {
            let mut depth = 0usize;
            while *i < b.len() {
                match b[*i] {
                    b'"' => {
                        scan_string(b, i)?;
                        continue;
                    }
                    b'{' | b'[' => depth += 1,
                    b'}' | b']' => {
                        depth -= 1;
                        if depth == 0 {
                            *i += 1;
                            return Some(());
                        }
                    }
                    _ => {}
                }
                *i += 1;
            }
            None
        }
        _ => {
            let start = *i;
            while *i < b.len()
                && !matches!(b[*i], b',' | b'}' | b']' | b' ' | b'\t' | b'\n' | b'\r')
            {
                *i += 1;
            }
            (*i > start).then_some(())
        }
    }
}

/// 一个 JSON 对象的顶层「键（原文，不反转义）→ 值原文」。不是对象 / 结构坏了回 None。
fn object_fields(json: &str) -> Option<Vec<(&str, &str)>> {
    let b = json.as_bytes();
    let mut i = 0;
    skip_ws(b, &mut i);
    if b.get(i) != Some(&b'{') {
        return None;
    }
    i += 1;
    let mut out = Vec::new();
    skip_ws(b, &mut i);
    if b.get(i) == Some(&b'}') {
        return Some(out);
    }
    loop {
        skip_ws(b, &mut i);
        let (ks, ke) = scan_string(b, &mut i)?;
        skip_ws(b, &mut i);
        if b.get(i) != Some(&b':') {
            return None;
        }
        i += 1;
        skip_ws(b, &mut i);
        let vs = i;
        scan_value(b, &mut i)?;
        out.push((&json[ks..ke], &json[vs..i]));
        skip_ws(b, &mut i);
        match b.get(i)? {
            b',' => i += 1,
            b'}' => return Some(out),
            _ => return None,
        }
    }
}

fn field<'a>(fields: &[(&str, &'a str)], key: &str) -> Option<&'a str> {
    fields.iter().find(|(k, _)| *k == key).map(|(_, v)| *v)
}

/// 字符串字面量的内容（不反转义；evt / nonce 只含 ASCII）。不是字符串回 None（含 `null`）。
fn json_str(raw: &str) -> Option<&str> {
    let b = raw.as_bytes();
    let mut i = 0;
    let (s, e) = scan_string(b, &mut i)?;
    (i == b.len()).then(|| &raw[s..e])
}

/// 一条应答 / 分发帧的要点。
#[derive(Debug, PartialEq)]
struct Reply<'a> {
    evt: Option<&'a str>,
    nonce: Option<&'a str>,
    /// `evt = ERROR` 时 `data.code`（解析不出为 0）。
    error_code: i64,
}

fn parse_reply(json: &str) -> Option<Reply<'_>> {
    let fields = object_fields(json)?;
    let evt = field(&fields, "evt").and_then(json_str);
    let nonce = field(&fields, "nonce").and_then(json_str);
    let error_code = if evt == Some("ERROR") {
        field(&fields, "data")
            .and_then(object_fields)
            .and_then(|d| field(&d, "code").and_then(|c| c.parse::<i64>().ok()))
            .unwrap_or(0)
    } else {
        0
    };
    Some(Reply {
        evt,
        nonce,
        error_code,
    })
}

// ---------------------------------------------------------------------------------------------
// 握手与请求
// ---------------------------------------------------------------------------------------------

/// 握手：发 `{"v":1,"client_id":…}`，等 READY。CLOSE / ERROR / 超时都算失败。
fn handshake(
    t: &mut dyn Transport,
    client_id: &str,
    timeout: Duration,
    abort: &AtomicBool,
) -> io::Result<()> {
    // client_id 在 [ffc_presence_start] 已校验为纯数字，不用转义。
    write_frame(
        t,
        OP_HANDSHAKE,
        &format!(r#"{{"v":1,"client_id":"{client_id}"}}"#),
    )?;
    let deadline = Instant::now() + timeout;
    loop {
        let (op, payload) = read_frame(t, deadline, abort)?;
        match op {
            OP_FRAME => match parse_reply(&payload).and_then(|r| r.evt) {
                Some("READY") => return Ok(()),
                Some("ERROR") => {
                    return Err(io::Error::new(
                        io::ErrorKind::ConnectionRefused,
                        "handshake error",
                    ));
                }
                _ => {}
            },
            OP_CLOSE => {
                return Err(io::Error::new(
                    io::ErrorKind::ConnectionRefused,
                    "handshake closed",
                ));
            }
            OP_PING => write_frame(t, OP_PONG, &payload)?,
            _ => {}
        }
    }
}

/// 一条命令的结果。
#[derive(Debug, PartialEq)]
enum Outcome {
    Ack,
    /// Discord 错误码（解析不出为 0）。
    Rejected(i64),
}

/// 发一条命令帧，等同 `nonce` 的应答（期间回 PING、跳过别的帧）。CLOSE / 超时 / I/O 失败回 Err。
fn request(
    t: &mut dyn Transport,
    payload: &str,
    nonce: &str,
    timeout: Duration,
    abort: &AtomicBool,
) -> io::Result<Outcome> {
    write_frame(t, OP_FRAME, payload)?;
    let deadline = Instant::now() + timeout;
    loop {
        let (op, reply) = read_frame(t, deadline, abort)?;
        match op {
            OP_FRAME => {
                if let Some(r) = parse_reply(&reply) {
                    if r.nonce == Some(nonce) {
                        return Ok(if r.evt == Some("ERROR") {
                            Outcome::Rejected(r.error_code)
                        } else {
                            Outcome::Ack
                        });
                    }
                }
            }
            OP_CLOSE => {
                return Err(io::Error::new(
                    io::ErrorKind::ConnectionAborted,
                    "closed by Discord",
                ));
            }
            OP_PING => write_frame(t, OP_PONG, &reply)?,
            _ => {}
        }
    }
}

fn set_activity_payload(activity: Option<&str>, nonce: &str) -> String {
    format!(
        r#"{{"cmd":"SET_ACTIVITY","args":{{"pid":{},"activity":{}}},"nonce":"{}"}}"#,
        std::process::id(),
        activity.unwrap_or("null"),
        nonce
    )
}

// ---------------------------------------------------------------------------------------------
// 端点与平台传输
// ---------------------------------------------------------------------------------------------

/// 默认端点：`discord-ipc-0` 到 `-9`，按序号优先（同一序号先试完所有目录）。
#[cfg(windows)]
fn default_endpoints() -> Vec<PathBuf> {
    (0..10)
        .map(|n| PathBuf::from(format!(r"\\?\pipe\discord-ipc-{n}")))
        .collect()
}

/// 默认端点：`$XDG_RUNTIME_DIR` / `$TMPDIR` / `$TMP` / `$TEMP` / `/tmp`（跳过未设 / 空、去重）下的根目录与
/// Flatpak / Snap / Vesktop 子目录，序号 0..9。
#[cfg(unix)]
fn default_endpoints() -> Vec<PathBuf> {
    let mut bases: Vec<PathBuf> = Vec::new();
    for var in ["XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"] {
        if let Some(v) = std::env::var_os(var) {
            if !v.is_empty() {
                let p = PathBuf::from(v);
                if !bases.contains(&p) {
                    bases.push(p);
                }
            }
        }
    }
    let tmp = PathBuf::from("/tmp");
    if !bases.contains(&tmp) {
        bases.push(tmp);
    }
    const SUBDIRS: [&str; 4] = [
        "",
        "app/com.discordapp.Discord/",
        "snap.discord/",
        ".flatpak/dev.vencord.Vesktop/xdg-run/",
    ];
    let mut out = Vec::new();
    for n in 0..10 {
        for base in &bases {
            for sub in SUBDIRS {
                out.push(base.join(sub).join(format!("discord-ipc-{n}")));
            }
        }
    }
    out
}

#[cfg(not(any(windows, unix)))]
fn default_endpoints() -> Vec<PathBuf> {
    Vec::new()
}

#[cfg(windows)]
mod platform {
    use super::Transport;
    use std::ffi::c_void;
    use std::fs::File;
    use std::io::{self, Read, Write};
    use std::os::windows::io::AsRawHandle;
    use std::path::Path;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::{Duration, Instant};

    #[link(name = "kernel32")]
    extern "system" {
        fn PeekNamedPipe(
            pipe: *mut c_void,
            buffer: *mut c_void,
            buffer_size: u32,
            bytes_read: *mut u32,
            total_available: *mut u32,
            bytes_left_this_message: *mut u32,
        ) -> i32;
    }

    /// 命名管道客户端：同步句柄，只由工作线程用（写完再限时读，见模块头的 Windows 坑）。
    pub(super) struct PipeTransport {
        file: File,
    }

    /// [paths] 里有没有正开着的命名管道。枚举 `\\.\pipe\` 目录（`FindFirstFileW`）只读
    /// 名字，**不连接**任何实例：Discord 那边看不到任何连接，也就不会给它发任何东西。
    pub(super) fn any_present(paths: &[std::path::PathBuf]) -> bool {
        let Ok(dir) = std::fs::read_dir(r"\\.\pipe\") else {
            return false;
        };
        let open: Vec<std::ffi::OsString> = dir
            .filter_map(|e| e.ok())
            .map(|e| e.file_name())
            .collect();
        paths
            .iter()
            .filter_map(|p| p.file_name())
            .any(|name| open.iter().any(|o| o.as_os_str() == name))
    }

    pub(super) fn open(path: &Path) -> io::Result<Box<dyn Transport>> {
        let file = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(path)?;
        Ok(Box::new(PipeTransport { file }))
    }

    impl Transport for PipeTransport {
        fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
            self.file.write_all(bytes)
        }

        fn recv_exact(
            &mut self,
            buf: &mut [u8],
            deadline: Instant,
            abort: &AtomicBool,
        ) -> io::Result<()> {
            let mut filled = 0;
            let mut nap = Duration::from_millis(1);
            while filled < buf.len() {
                if abort.load(Ordering::Acquire) {
                    return Err(io::Error::from(io::ErrorKind::Interrupted));
                }
                let mut available: u32 = 0;
                // 安全：句柄归 self.file，活到本调用结束；不读数据，只取可读字节数。
                let ok = unsafe {
                    PeekNamedPipe(
                        self.file.as_raw_handle(),
                        std::ptr::null_mut(),
                        0,
                        std::ptr::null_mut(),
                        &mut available,
                        std::ptr::null_mut(),
                    )
                };
                if ok == 0 {
                    return Err(io::Error::last_os_error());
                }
                if available > 0 {
                    // 只读已到的字节：ReadFile 不会阻塞，也就不会挡住之后的 WriteFile。
                    let want = (available as usize).min(buf.len() - filled);
                    let n = self.file.read(&mut buf[filled..filled + want])?;
                    if n == 0 {
                        return Err(io::Error::from(io::ErrorKind::UnexpectedEof));
                    }
                    filled += n;
                    nap = Duration::from_millis(1);
                    continue;
                }
                let now = Instant::now();
                if now >= deadline {
                    return Err(io::Error::from(io::ErrorKind::TimedOut));
                }
                std::thread::sleep(nap.min(deadline - now));
                nap = (nap * 2).min(Duration::from_millis(16));
            }
            Ok(())
        }
    }
}

#[cfg(unix)]
mod platform {
    use super::Transport;
    use std::io::{self, Read};
    use std::os::unix::net::UnixStream;
    use std::path::Path;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::{Duration, Instant};

    /// 单次阻塞读最长多久（之间查一次取消标志）。
    const READ_SLICE: Duration = Duration::from_millis(100);
    /// 写超时：Discord 不读了也不能把工作线程永远卡住。
    const WRITE_TIMEOUT: Duration = Duration::from_secs(5);

    // 对端关掉后再写会触发 SIGPIPE，默认处置是杀掉整个进程；本库被载入 Dart / Flutter 进程，不能指望
    // 宿主忽略了它。Linux / Android 每次 send 带 MSG_NOSIGNAL；Apple 在 socket 上设 SO_NOSIGPIPE。
    #[cfg(any(target_os = "linux", target_os = "android"))]
    mod nosig {
        use std::ffi::{c_int, c_void};
        use std::io;
        use std::os::unix::io::AsRawFd;
        use std::os::unix::net::UnixStream;

        const MSG_NOSIGNAL: c_int = 0x4000;

        extern "C" {
            fn send(fd: c_int, buf: *const c_void, len: usize, flags: c_int) -> isize;
        }

        pub(super) fn prepare(_stream: &UnixStream) -> io::Result<()> {
            Ok(())
        }

        pub(super) fn write_all(stream: &mut UnixStream, mut bytes: &[u8]) -> io::Result<()> {
            while !bytes.is_empty() {
                // 安全：fd 归 stream，缓冲区在调用期间有效。
                let n = unsafe {
                    send(
                        stream.as_raw_fd(),
                        bytes.as_ptr() as *const c_void,
                        bytes.len(),
                        MSG_NOSIGNAL,
                    )
                };
                if n < 0 {
                    let err = io::Error::last_os_error();
                    if err.kind() == io::ErrorKind::Interrupted {
                        continue;
                    }
                    return Err(err);
                }
                if n == 0 {
                    return Err(io::Error::from(io::ErrorKind::WriteZero));
                }
                bytes = &bytes[n as usize..];
            }
            Ok(())
        }
    }

    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    mod nosig {
        use std::ffi::{c_int, c_void};
        use std::io::{self, Write};
        use std::os::unix::io::AsRawFd;
        use std::os::unix::net::UnixStream;

        const SOL_SOCKET: c_int = 0xffff;
        const SO_NOSIGPIPE: c_int = 0x1022;

        extern "C" {
            fn setsockopt(
                fd: c_int,
                level: c_int,
                name: c_int,
                value: *const c_void,
                len: u32,
            ) -> c_int;
        }

        pub(super) fn prepare(stream: &UnixStream) -> io::Result<()> {
            let on: c_int = 1;
            // 安全：fd 归 stream；value 指向一个活着的 c_int。
            let rc = unsafe {
                setsockopt(
                    stream.as_raw_fd(),
                    SOL_SOCKET,
                    SO_NOSIGPIPE,
                    &on as *const c_int as *const c_void,
                    std::mem::size_of::<c_int>() as u32,
                )
            };
            if rc != 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        }

        pub(super) fn write_all(stream: &mut UnixStream, bytes: &[u8]) -> io::Result<()> {
            stream.write_all(bytes)
        }
    }

    pub(super) struct SocketTransport {
        stream: UnixStream,
    }

    /// [paths] 里有没有 Unix 套接字文件（只 `lstat`，**不连接**）。残留的套接字文件（Discord
    /// 崩溃没清掉）也算在——这里只决定要不要提示用户「可以开启」，不决定发不发东西。
    pub(super) fn any_present(paths: &[std::path::PathBuf]) -> bool {
        use std::os::unix::fs::FileTypeExt;
        paths.iter().any(|p| {
            std::fs::symlink_metadata(p)
                .map(|m| m.file_type().is_socket())
                .unwrap_or(false)
        })
    }

    pub(super) fn open(path: &Path) -> io::Result<Box<dyn Transport>> {
        let stream = UnixStream::connect(path)?;
        nosig::prepare(&stream)?;
        stream.set_write_timeout(Some(WRITE_TIMEOUT))?;
        Ok(Box::new(SocketTransport { stream }))
    }

    impl Transport for SocketTransport {
        fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
            nosig::write_all(&mut self.stream, bytes)
        }

        fn recv_exact(
            &mut self,
            buf: &mut [u8],
            deadline: Instant,
            abort: &AtomicBool,
        ) -> io::Result<()> {
            let mut filled = 0;
            while filled < buf.len() {
                if abort.load(Ordering::Acquire) {
                    return Err(io::Error::from(io::ErrorKind::Interrupted));
                }
                let now = Instant::now();
                if now >= deadline {
                    return Err(io::Error::from(io::ErrorKind::TimedOut));
                }
                let slice = (deadline - now)
                    .min(READ_SLICE)
                    .max(Duration::from_millis(1));
                self.stream.set_read_timeout(Some(slice))?;
                match self.stream.read(&mut buf[filled..]) {
                    Ok(0) => return Err(io::Error::from(io::ErrorKind::UnexpectedEof)),
                    Ok(n) => filled += n,
                    Err(e)
                        if matches!(
                            e.kind(),
                            io::ErrorKind::WouldBlock
                                | io::ErrorKind::TimedOut
                                | io::ErrorKind::Interrupted
                        ) => {}
                    Err(e) => return Err(e),
                }
            }
            Ok(())
        }
    }
}

#[cfg(not(any(windows, unix)))]
mod platform {
    use super::Transport;
    use std::io;
    use std::path::Path;

    pub(super) fn any_present(_paths: &[std::path::PathBuf]) -> bool {
        false
    }

    pub(super) fn open(_path: &Path) -> io::Result<Box<dyn Transport>> {
        Err(io::Error::from(io::ErrorKind::Unsupported))
    }
}

// ---------------------------------------------------------------------------------------------
// 节奏策略（纯逻辑）
// ---------------------------------------------------------------------------------------------

/// 各种时长（测试里缩短）。
#[derive(Clone, Copy, Debug)]
struct Timing {
    /// 两条非空 SET_ACTIVITY 的最短间隔。
    throttle: Duration,
    /// 第一次连接失败后的退避。
    backoff_initial: Duration,
    /// 退避上限。
    backoff_max: Duration,
    /// 等一帧应答（含握手）最长多久。
    reply_timeout: Duration,
    /// 停止时那条清空最长等多久。
    stop_clear_timeout: Duration,
}

impl Timing {
    const PRODUCTION: Timing = Timing {
        throttle: Duration::from_secs(15),
        backoff_initial: Duration::from_secs(2),
        backoff_max: Duration::from_secs(60),
        reply_timeout: Duration::from_secs(5),
        stop_clear_timeout: Duration::from_millis(1500),
    };
}

/// 工作线程下一步做什么。
#[derive(Debug, PartialEq)]
enum Step {
    /// 等新命令；`Some` = 最晚到这个时刻再看一次（节流窗口 / 退避期限）。
    Wait(Option<Instant>),
    /// 去连 Discord（握手）。
    Connect,
    /// 发一条 SET_ACTIVITY（None = 清空）。
    Send(Option<String>),
}

/// 连接与发送的节奏状态。不碰 I/O，`now` 由调用方给（测试注入）。
#[derive(Debug)]
struct Pacer {
    timing: Timing,
    connected: bool,
    /// 当前连接上 Discord 已确认的状态（None = 什么也没显示）。断开即 None（Discord 会清掉）。
    applied: Option<String>,
    /// 被 Discord 拒掉的那个值：想要的还是它就不重发。
    rejected: Option<String>,
    /// 上一条 SET_ACTIVITY（含清空）发出的时刻。
    last_set: Option<Instant>,
    /// 退避期限：之前不再尝试连接。
    next_connect: Option<Instant>,
    /// 下一次连接失败要退避多久。
    backoff: Duration,
}

impl Pacer {
    fn new(timing: Timing) -> Self {
        Self {
            timing,
            connected: false,
            applied: None,
            rejected: None,
            last_set: None,
            next_connect: None,
            backoff: timing.backoff_initial,
        }
    }

    fn plan(&self, desired: Option<&str>, now: Instant) -> Step {
        if !self.connected {
            return match desired {
                // 没连着 = Discord 上没有本进程的状态，清空无事可做，也不为它去连。
                None => Step::Wait(None),
                Some(a) if self.rejected.as_deref() == Some(a) => Step::Wait(None),
                Some(_) => match self.next_connect {
                    Some(t) if now < t => Step::Wait(Some(t)),
                    _ => Step::Connect,
                },
            };
        }
        if desired == self.applied.as_deref() {
            return Step::Wait(None);
        }
        match desired {
            None => Step::Send(None),
            Some(a) if self.rejected.as_deref() == Some(a) => {
                // 新值被拒了，旧值已经过时：清掉，别让 Discord 一直挂着上一部作品。
                if self.applied.is_some() {
                    Step::Send(None)
                } else {
                    Step::Wait(None)
                }
            }
            Some(a) => match self.last_set {
                Some(t) if now < t + self.timing.throttle => {
                    Step::Wait(Some(t + self.timing.throttle))
                }
                _ => Step::Send(Some(a.to_owned())),
            },
        }
    }

    fn on_connected(&mut self) {
        self.connected = true;
        self.applied = None;
        self.next_connect = None;
        self.backoff = self.timing.backoff_initial;
    }

    fn on_connect_failed(&mut self, now: Instant) {
        self.next_connect = Some(now + self.backoff);
        self.backoff = (self.backoff * 2).min(self.timing.backoff_max);
    }

    /// 发出（还没应答）。清空也算：它同样重置节流窗口。
    fn on_sent(&mut self, now: Instant) {
        self.last_set = Some(now);
    }

    fn on_ack(&mut self, activity: Option<String>) {
        self.applied = activity;
    }

    fn on_rejected(&mut self, activity: String) {
        self.rejected = Some(activity);
    }

    /// 连接断了（I/O 失败 / 超时 / CLOSE）。返回之前是否连着（决定发不发 DISCONNECTED）。
    /// 立刻允许重连一次（Discord 可能只是重启了），之后失败再按退避来。
    fn on_dropped(&mut self) -> bool {
        let was = self.connected;
        self.connected = false;
        self.applied = None;
        self.next_connect = None;
        was
    }
}

// ---------------------------------------------------------------------------------------------
// 引擎：共享控制块 + 工作线程
// ---------------------------------------------------------------------------------------------

#[derive(Clone)]
struct Config {
    endpoints: Vec<PathBuf>,
    timing: Timing,
}

#[derive(Default)]
struct Ctl {
    desired: Option<String>,
    /// 有新命令还没被工作线程看过（防丢唤醒）。
    dirty: bool,
    stopping: bool,
    exited: bool,
    sink: Option<DartPort>,
}

struct Shared {
    ctl: Mutex<Ctl>,
    cv: Condvar,
    /// 停止时打断正在等的应答（不用等满应答超时）。
    abort: AtomicBool,
}

impl Shared {
    fn lock(&self) -> MutexGuard<'_, Ctl> {
        self.ctl.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn emit(&self, kind: i64, code: i64) {
        let sink = self.lock().sink;
        if let Some(sink) = sink {
            sink.post_ints(&[kind, code]);
        }
    }
}

/// 一个运行中的客户端（一个应用 ID 一条工作线程）。
struct Engine {
    client_id: String,
    shared: Arc<Shared>,
    handle: Option<JoinHandle<()>>,
}

impl Engine {
    fn spawn(client_id: String, sink: DartPort, config: Config) -> io::Result<Engine> {
        let shared = Arc::new(Shared {
            ctl: Mutex::new(Ctl {
                sink: Some(sink),
                ..Ctl::default()
            }),
            cv: Condvar::new(),
            abort: AtomicBool::new(false),
        });
        let worker_shared = Arc::clone(&shared);
        let worker_id = client_id.clone();
        let handle = std::thread::Builder::new()
            .name("fushi-discord-presence".into())
            .spawn(move || {
                // panic 也要标记退出：连接随 Worker 一起 drop，Discord 自己清掉状态。
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    Worker::new(Arc::clone(&worker_shared), worker_id, config).run()
                }));
                worker_shared.lock().exited = true;
                worker_shared.cv.notify_all();
            })?;
        Ok(Engine {
            client_id,
            shared,
            handle: Some(handle),
        })
    }

    fn alive(&self) -> bool {
        !self.shared.lock().exited
    }

    fn repoint(&self, sink: DartPort) {
        self.shared.lock().sink = Some(sink);
    }

    fn set(&self, desired: Option<String>) {
        let mut ctl = self.shared.lock();
        ctl.desired = desired;
        ctl.dirty = true;
        drop(ctl);
        self.shared.cv.notify_all();
    }

    /// 让工作线程清空、断开并退出，最多等 `wait`。按时退出返回 true（已 join）；否则放它自己收尾（detach）。
    fn shutdown(mut self, wait: Duration) -> bool {
        let deadline = Instant::now() + wait;
        let mut ctl = self.shared.lock();
        ctl.stopping = true;
        ctl.desired = None;
        ctl.dirty = true;
        self.shared.abort.store(true, Ordering::Release);
        self.shared.cv.notify_all();
        while !ctl.exited {
            let now = Instant::now();
            if now >= deadline {
                return false;
            }
            ctl = self
                .shared
                .cv
                .wait_timeout(ctl, deadline - now)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        drop(ctl);
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
        true
    }
}

/// 工作线程独占的状态（连接、节奏、nonce）。
struct Worker {
    shared: Arc<Shared>,
    client_id: String,
    config: Config,
    pacer: Pacer,
    conn: Option<Box<dyn Transport>>,
    nonce: u64,
}

impl Worker {
    fn new(shared: Arc<Shared>, client_id: String, config: Config) -> Self {
        let pacer = Pacer::new(config.timing);
        Self {
            shared,
            client_id,
            config,
            pacer,
            conn: None,
            nonce: 0,
        }
    }

    fn run(mut self) {
        loop {
            let (desired, stopping) = {
                let mut ctl = self.shared.lock();
                ctl.dirty = false;
                (ctl.desired.clone(), ctl.stopping)
            };
            if stopping {
                self.finish();
                return;
            }
            match self.pacer.plan(desired.as_deref(), Instant::now()) {
                Step::Wait(deadline) => self.wait(deadline),
                Step::Connect => self.connect(),
                Step::Send(activity) => {
                    let timeout = self.config.timing.reply_timeout;
                    let abort = Arc::clone(&self.shared);
                    self.send(activity, timeout, &abort.abort);
                }
            }
        }
    }

    /// 等新命令 / 停止，或到 `deadline`。
    fn wait(&self, deadline: Option<Instant>) {
        let mut ctl = self.shared.lock();
        while !ctl.dirty && !ctl.stopping {
            match deadline {
                None => {
                    ctl = self
                        .shared
                        .cv
                        .wait(ctl)
                        .unwrap_or_else(PoisonError::into_inner)
                }
                Some(d) => {
                    let now = Instant::now();
                    if now >= d {
                        return;
                    }
                    ctl = self
                        .shared
                        .cv
                        .wait_timeout(ctl, d - now)
                        .unwrap_or_else(PoisonError::into_inner)
                        .0;
                }
            }
        }
    }

    fn connect(&mut self) {
        let timeout = self.config.timing.reply_timeout;
        for endpoint in &self.config.endpoints {
            if self.shared.abort.load(Ordering::Acquire) {
                break;
            }
            let Ok(mut t) = platform::open(endpoint) else {
                continue;
            };
            if handshake(t.as_mut(), &self.client_id, timeout, &self.shared.abort).is_ok() {
                self.conn = Some(t);
                self.pacer.on_connected();
                self.shared.emit(EVENT_CONNECTED, 0);
                return;
            }
        }
        self.pacer.on_connect_failed(Instant::now());
    }

    fn send(&mut self, activity: Option<String>, timeout: Duration, abort: &AtomicBool) {
        let Some(conn) = self.conn.as_mut() else {
            return;
        };
        self.nonce += 1;
        let nonce = self.nonce.to_string();
        let payload = set_activity_payload(activity.as_deref(), &nonce);
        self.pacer.on_sent(Instant::now());
        match request(conn.as_mut(), &payload, &nonce, timeout, abort) {
            Ok(Outcome::Ack) => {
                let kind = if activity.is_some() {
                    EVENT_ACTIVITY_APPLIED
                } else {
                    EVENT_ACTIVITY_CLEARED
                };
                self.pacer.on_ack(activity);
                self.shared.emit(kind, 0);
            }
            Ok(Outcome::Rejected(code)) => {
                self.shared.emit(EVENT_ACTIVITY_REJECTED, code);
                match activity {
                    Some(a) => self.pacer.on_rejected(a),
                    // 清空都被拒：断开连接，Discord 随连接关闭清掉状态（隐私优先）。
                    None => self.drop_connection(),
                }
            }
            Err(_) => self.drop_connection(),
        }
    }

    fn drop_connection(&mut self) {
        self.conn = None;
        if self.pacer.on_dropped() {
            self.shared.emit(EVENT_DISCONNECTED, 0);
        }
    }

    /// 停止：连着且显示过状态就先清空（限时，不受停止打断），再断开。
    fn finish(&mut self) {
        if self.conn.is_some() && self.pacer.applied.is_some() {
            let fresh = AtomicBool::new(false);
            self.send(None, self.config.timing.stop_clear_timeout, &fresh);
        }
        self.conn = None;
    }
}

// ---------------------------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------------------------

static ENGINE: Mutex<Option<Engine>> = Mutex::new(None);

fn engine_slot() -> MutexGuard<'static, Option<Engine>> {
    ENGINE.lock().unwrap_or_else(PoisonError::into_inner)
}

/// 读调用方的 UTF-8 字节。指针为空回 Err(NULL_ARGUMENT)，不是 UTF-8 回 Err(INVALID_ARGUMENT)。
///
/// # Safety
/// `ptr` 为空或指向 `len` 个可读字节。
unsafe fn utf8_arg<'a>(ptr: *const u8, len: usize) -> Result<&'a str, i32> {
    if ptr.is_null() {
        return Err(status::NULL_ARGUMENT);
    }
    std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).map_err(|_| status::INVALID_ARGUMENT)
}

fn valid_client_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= MAX_CLIENT_ID_LEN && id.bytes().all(|b| b.is_ascii_digit())
}

/// 只做最外层检查（是 `{…}` 对象），字段由 Dart 负责。
fn valid_activity(json: &str) -> bool {
    let t = json.trim();
    let mut end = 0;
    // 整段必须恰好是一个对象：`{…} {` 这种尾随垃圾会把 SET_ACTIVITY 帧弄坏。
    t.len() <= MAX_ACTIVITY_LEN
        && object_fields(t).is_some()
        && scan_value(t.as_bytes(), &mut end).is_some()
        && end == t.len()
}

fn start_with(client_id: &str, sink: DartPort, config: impl FnOnce() -> Config) -> i32 {
    let mut slot = engine_slot();
    if let Some(engine) = slot.as_ref() {
        if engine.client_id == client_id && engine.alive() {
            engine.repoint(sink);
            return status::OK;
        }
    }
    if let Some(old) = slot.take() {
        old.shutdown(STOP_WAIT);
    }
    match Engine::spawn(client_id.to_owned(), sink, config()) {
        Ok(engine) => {
            *slot = Some(engine);
            status::OK
        }
        Err(_) => status::IO_ERROR,
    }
}

/// 启动（进程级单例）。`client_id` = Discord 应用 ID（UTF-8 纯数字）；事件发到 Dart 端口 `port`
/// （`SendPort.nativePort`），`post` = `NativeApi.postCObject`，每条消息 `[kind, code]`（`EVENT_*`）。
///
/// 已在跑且应用 ID 相同：只把事件改发到新端口。应用 ID 不同：先清空、断开旧连接（最多等 2 s），再以新 ID
/// 重启（想要的状态不带过去，调用方重新 [ffc_presence_set]）。启动本身不连 Discord，有状态要发才连。
///
/// # Safety
/// `client_id` 为空或指向 `len` 个可读字节。
#[no_mangle]
pub unsafe extern "C" fn ffc_presence_start(
    client_id: *const u8,
    len: usize,
    post: Option<PostCObjectFn>,
    port: i64,
) -> i32 {
    guard(|| {
        let Some(sink) = DartPort::new(post, port) else {
            return status::NULL_ARGUMENT;
        };
        let id = match utf8_arg(client_id, len) {
            Ok(id) => id,
            Err(code) => return code,
        };
        if !valid_client_id(id) {
            return status::INVALID_ARGUMENT;
        }
        start_with(id, sink, || Config {
            endpoints: default_endpoints(),
            timing: Timing::PRODUCTION,
        })
    })
}

/// 设置想要的状态：`activity_json` 是 Discord `activity` 字段的 UTF-8 JSON 对象（Dart 组好，原样嵌入）。
/// 最新的为准；只存下并唤醒工作线程，不做 I/O。没启动回 [STATUS_NOT_STARTED]；不是 JSON 对象回 `-2`。
///
/// # Safety
/// `activity_json` 为空或指向 `len` 个可读字节。
#[no_mangle]
pub unsafe extern "C" fn ffc_presence_set(activity_json: *const u8, len: usize) -> i32 {
    guard(|| {
        let json = match utf8_arg(activity_json, len) {
            Ok(json) => json,
            Err(code) => return code,
        };
        if !valid_activity(json) {
            return status::INVALID_ARGUMENT;
        }
        match engine_slot().as_ref() {
            Some(engine) => {
                engine.set(Some(json.trim().to_owned()));
                status::OK
            }
            None => STATUS_NOT_STARTED,
        }
    })
}

/// 清空状态（不受节流，立刻发）。没启动时本来就没有状态，回 OK。
#[no_mangle]
pub extern "C" fn ffc_presence_clear() -> i32 {
    guard(|| {
        if let Some(engine) = engine_slot().as_ref() {
            engine.set(None);
        }
        status::OK
    })
}

/// 本机有没有在跑的 Discord（默认端点里任一个存在）：1 = 有，0 = 没有。只看端点在不在，**不连接、
/// 不握手、不发任何东西**，与引擎是否启动无关。Dart 在用户还没开启动态时用它决定要不要提示一次「可以
/// 开启」（拍板 pr4659：默认关，检测到 Discord 才提示）。Windows 枚举管道名、Unix 只 `lstat`，都是
/// 微秒级的本地调用。
#[no_mangle]
pub extern "C" fn ffc_presence_discord_present() -> i32 {
    guard(|| i32::from(platform::any_present(&default_endpoints())))
}

/// 停止：连着就先清空，再断开、结束工作线程。最多阻塞约 2 s（工作线程没按时收尾就放它自己结束）。
#[no_mangle]
pub extern "C" fn ffc_presence_stop() -> i32 {
    guard(|| {
        let mut slot = engine_slot();
        if let Some(engine) = slot.take() {
            engine.shutdown(STOP_WAIT);
        }
        status::OK
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dart_port::testing;
    use std::collections::VecDeque;
    use std::io::{Read, Write};

    // ---- 内存传输 ----

    /// 预置对方要回的字节；读不够即超时。
    struct MemPipe {
        input: VecDeque<u8>,
        output: Vec<u8>,
    }

    impl MemPipe {
        fn with_frames(frames: &[(u32, &str)]) -> Self {
            let mut input = VecDeque::new();
            for (op, payload) in frames {
                input.extend(encode_frame(*op, payload.as_bytes()));
            }
            Self {
                input,
                output: Vec::new(),
            }
        }

        /// 客户端写出的所有帧。
        fn written(&self) -> Vec<(u32, String)> {
            let mut out = Vec::new();
            let mut rest = MemPipe {
                input: self.output.iter().copied().collect(),
                output: Vec::new(),
            };
            let never = AtomicBool::new(false);
            while !rest.input.is_empty() {
                out.push(read_frame(&mut rest, Instant::now(), &never).unwrap());
            }
            out
        }
    }

    impl Transport for MemPipe {
        fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
            self.output.extend_from_slice(bytes);
            Ok(())
        }

        fn recv_exact(
            &mut self,
            buf: &mut [u8],
            _deadline: Instant,
            _abort: &AtomicBool,
        ) -> io::Result<()> {
            if self.input.len() < buf.len() {
                return Err(io::Error::from(io::ErrorKind::TimedOut));
            }
            for b in buf.iter_mut() {
                *b = self.input.pop_front().unwrap();
            }
            Ok(())
        }
    }

    const T: Duration = Duration::from_millis(50);

    // ---- 帧 ----

    #[test]
    fn frame_roundtrip_and_layout() {
        let bytes = encode_frame(OP_FRAME, br#"{"a":1}"#);
        assert_eq!(&bytes[..8], &[1, 0, 0, 0, 7, 0, 0, 0]);
        let mut pipe = MemPipe {
            input: bytes.into_iter().collect(),
            output: Vec::new(),
        };
        let never = AtomicBool::new(false);
        let (op, payload) = read_frame(&mut pipe, Instant::now(), &never).unwrap();
        assert_eq!((op, payload.as_str()), (OP_FRAME, r#"{"a":1}"#));
        // 截断 = 超时；超长 / 非 UTF-8 = 坏流。
        let mut short = MemPipe {
            input: encode_frame(OP_FRAME, b"abc")[..9]
                .iter()
                .copied()
                .collect(),
            output: Vec::new(),
        };
        assert_eq!(
            read_frame(&mut short, Instant::now(), &never)
                .unwrap_err()
                .kind(),
            io::ErrorKind::TimedOut
        );
        let mut huge = MemPipe {
            input: [
                1u32.to_le_bytes(),
                (MAX_FRAME_PAYLOAD as u32 + 1).to_le_bytes(),
            ]
            .concat()
            .into_iter()
            .collect(),
            output: Vec::new(),
        };
        assert_eq!(
            read_frame(&mut huge, Instant::now(), &never)
                .unwrap_err()
                .kind(),
            io::ErrorKind::InvalidData
        );
        let mut bad = MemPipe {
            input: encode_frame(OP_FRAME, &[0xff, 0xfe]).into_iter().collect(),
            output: Vec::new(),
        };
        assert_eq!(
            read_frame(&mut bad, Instant::now(), &never)
                .unwrap_err()
                .kind(),
            io::ErrorKind::InvalidData
        );
    }

    #[test]
    fn reply_parsing_reads_top_level_keys_only() {
        let ok = r#"{"cmd":"SET_ACTIVITY","data":{"details":"\"evt\":\"ERROR\"","evt":"ERROR"},"evt":null,"nonce":"7"}"#;
        assert_eq!(
            parse_reply(ok),
            Some(Reply {
                evt: None,
                nonce: Some("7"),
                error_code: 0
            })
        );
        let err = r#" { "cmd" : "SET_ACTIVITY" , "evt" : "ERROR" , "data" : { "message" : "bad}" , "code" : 4000 } , "nonce" : "8" } "#;
        assert_eq!(
            parse_reply(err),
            Some(Reply {
                evt: Some("ERROR"),
                nonce: Some("8"),
                error_code: 4000
            })
        );
        let no_code = r#"{"evt":"ERROR","data":{"message":"x"},"nonce":"9"}"#;
        assert_eq!(parse_reply(no_code).unwrap().error_code, 0);
        assert_eq!(parse_reply("not json"), None);
        assert_eq!(parse_reply(r#"{"evt":"READY""#), None);
        assert_eq!(object_fields("{}"), Some(vec![]));
    }

    // ---- 握手 / 请求 ----

    #[test]
    fn handshake_succeeds_on_ready_and_answers_ping() {
        let never = AtomicBool::new(false);
        let mut pipe = MemPipe::with_frames(&[
            (OP_PING, r#"{"p":1}"#),
            (
                OP_FRAME,
                r#"{"cmd":"DISPATCH","evt":"READY","data":{"v":1}}"#,
            ),
        ]);
        handshake(&mut pipe, "1234", T, &never).unwrap();
        assert_eq!(
            pipe.written(),
            vec![
                (OP_HANDSHAKE, r#"{"v":1,"client_id":"1234"}"#.to_owned()),
                (OP_PONG, r#"{"p":1}"#.to_owned()),
            ]
        );
    }

    #[test]
    fn handshake_fails_on_close_error_or_silence() {
        let never = AtomicBool::new(false);
        let mut closed =
            MemPipe::with_frames(&[(OP_CLOSE, r#"{"code":4000,"message":"Invalid Client ID"}"#)]);
        assert!(handshake(&mut closed, "1", T, &never).is_err());
        let mut error =
            MemPipe::with_frames(&[(OP_FRAME, r#"{"evt":"ERROR","data":{"code":4000}}"#)]);
        assert!(handshake(&mut error, "1", T, &never).is_err());
        let mut silent = MemPipe::with_frames(&[]);
        assert_eq!(
            handshake(&mut silent, "1", T, &never).unwrap_err().kind(),
            io::ErrorKind::TimedOut
        );
    }

    #[test]
    fn request_matches_nonce_and_classifies_reply() {
        let never = AtomicBool::new(false);
        let mut pipe = MemPipe::with_frames(&[
            (OP_FRAME, r#"{"evt":"ACTIVITY_JOIN","nonce":null}"#),
            (
                OP_FRAME,
                r#"{"cmd":"SET_ACTIVITY","evt":"ERROR","nonce":"1","data":{"code":1}}"#,
            ),
            (OP_PING, "{}"),
            (OP_FRAME, r#"{"cmd":"SET_ACTIVITY","evt":null,"nonce":"2"}"#),
        ]);
        let payload = set_activity_payload(Some(r#"{"details":"x"}"#), "2");
        assert_eq!(
            request(&mut pipe, &payload, "2", T, &never).unwrap(),
            Outcome::Ack
        );
        let written = pipe.written();
        assert_eq!(written[0], (OP_FRAME, payload.clone()));
        assert_eq!(written[1], (OP_PONG, "{}".to_owned()));
        assert!(payload.contains(&format!(r#""pid":{}"#, std::process::id())));
        assert!(payload.contains(r#""activity":{"details":"x"}"#));
        assert!(set_activity_payload(None, "3").contains(r#""activity":null"#));

        let mut rejected = MemPipe::with_frames(&[(
            OP_FRAME,
            r#"{"evt":"ERROR","nonce":"5","data":{"code":4002,"message":"bad"}}"#,
        )]);
        assert_eq!(
            request(&mut rejected, "{}", "5", T, &never).unwrap(),
            Outcome::Rejected(4002)
        );
        let mut closed = MemPipe::with_frames(&[(OP_CLOSE, "{}")]);
        assert!(request(&mut closed, "{}", "6", T, &never).is_err());
    }

    // ---- 节奏（注入时间）----

    fn timing() -> Timing {
        Timing::PRODUCTION
    }

    fn connected_pacer(t0: Instant, applied: Option<&str>) -> Pacer {
        let mut p = Pacer::new(timing());
        p.on_connected();
        p.on_sent(t0);
        p.on_ack(applied.map(str::to_owned));
        p
    }

    #[test]
    fn throttle_coalesces_to_the_latest_value() {
        let t0 = Instant::now();
        let p = connected_pacer(t0, Some("A"));
        let open = t0 + Duration::from_secs(15);
        assert_eq!(
            p.plan(Some("B"), t0 + Duration::from_secs(1)),
            Step::Wait(Some(open))
        );
        assert_eq!(
            p.plan(Some("C"), t0 + Duration::from_secs(5)),
            Step::Wait(Some(open))
        );
        // 窗口打开只发当时最新的那个。
        assert_eq!(p.plan(Some("C"), open), Step::Send(Some("C".into())));
    }

    #[test]
    fn clear_bypasses_throttle_but_restarts_the_window() {
        let t0 = Instant::now();
        let mut p = connected_pacer(t0, Some("A"));
        let t1 = t0 + Duration::from_secs(1);
        assert_eq!(p.plan(None, t1), Step::Send(None));
        p.on_sent(t1);
        p.on_ack(None);
        assert_eq!(p.plan(None, t1), Step::Wait(None));
        assert_eq!(
            p.plan(Some("B"), t1 + Duration::from_secs(14)),
            Step::Wait(Some(t1 + Duration::from_secs(15)))
        );
        assert_eq!(
            p.plan(Some("B"), t1 + Duration::from_secs(15)),
            Step::Send(Some("B".into()))
        );
    }

    #[test]
    fn unchanged_value_is_not_resent() {
        let t0 = Instant::now();
        let p = connected_pacer(t0, Some("A"));
        assert_eq!(
            p.plan(Some("A"), t0 + Duration::from_secs(60)),
            Step::Wait(None)
        );
    }

    #[test]
    fn rejected_value_is_not_retried_and_stale_one_is_cleared() {
        let t0 = Instant::now();
        let mut p = connected_pacer(t0, Some("A"));
        let later = t0 + Duration::from_secs(20);
        assert_eq!(p.plan(Some("BAD"), later), Step::Send(Some("BAD".into())));
        p.on_sent(later);
        p.on_rejected("BAD".into());
        // 旧的 A 不能一直挂着：先清空，之后不再碰 BAD。
        assert_eq!(p.plan(Some("BAD"), later), Step::Send(None));
        p.on_ack(None);
        assert_eq!(
            p.plan(Some("BAD"), later + Duration::from_secs(60)),
            Step::Wait(None)
        );
        // 换了新值照常发。
        assert_eq!(
            p.plan(Some("B"), later + Duration::from_secs(60)),
            Step::Send(Some("B".into()))
        );
    }

    #[test]
    fn idle_without_activity_never_connects() {
        let p = Pacer::new(timing());
        assert_eq!(p.plan(None, Instant::now()), Step::Wait(None));
        assert_eq!(p.plan(Some("A"), Instant::now()), Step::Connect);
    }

    #[test]
    fn reconnect_backoff_doubles_to_a_cap_and_resets_on_success() {
        let mut p = Pacer::new(timing());
        let mut now = Instant::now();
        let mut delays = Vec::new();
        for _ in 0..8 {
            assert_eq!(p.plan(Some("A"), now), Step::Connect);
            p.on_connect_failed(now);
            let deadline = p.next_connect.unwrap();
            delays.push((deadline - now).as_secs());
            // 期限内（哪怕来了新值）只等，不连。
            assert_eq!(
                p.plan(Some("B"), deadline - Duration::from_millis(1)),
                Step::Wait(Some(deadline))
            );
            now = deadline;
        }
        assert_eq!(delays, vec![2, 4, 8, 16, 32, 60, 60, 60]);
        p.on_connected();
        assert!(p.on_dropped());
        // 断开后立刻可以重连一次，再失败从 2 s 起。
        assert_eq!(p.plan(Some("A"), now), Step::Connect);
        p.on_connect_failed(now);
        assert_eq!(p.next_connect.unwrap() - now, Duration::from_secs(2));
        assert!(!p.on_dropped());
    }

    #[test]
    fn dropped_connection_forgets_applied_state() {
        let t0 = Instant::now();
        let mut p = connected_pacer(t0, Some("A"));
        assert!(p.on_dropped());
        // 断开 = Discord 上已经没了：想要清空时无事可做，想要 A 时要重连重发。
        assert_eq!(p.plan(None, t0), Step::Wait(None));
        assert_eq!(p.plan(Some("A"), t0), Step::Connect);
    }

    // ---- 参数校验 ----

    #[test]
    fn argument_validation() {
        assert!(valid_client_id("1234567890123456789"));
        assert!(!valid_client_id(""));
        assert!(!valid_client_id("12a"));
        assert!(!valid_client_id(r#"1","x":"#));
        assert!(!valid_client_id(&"1".repeat(33)));
        assert!(valid_activity(
            r#" {"details":"x","assets":{"large_image":"https://e/x.png"}} "#
        ));
        assert!(!valid_activity("null"));
        assert!(!valid_activity(r#"{"details":"x""#));
        assert!(!valid_activity(r#"{"a":1} {"#));
        assert!(!valid_activity(&format!(
            r#"{{"d":"{}"}}"#,
            "x".repeat(MAX_ACTIVITY_LEN)
        )));
    }

    // ---- 假 Discord（真管道 / socket）----

    fn unique_name(tag: &str) -> String {
        use std::sync::atomic::AtomicU64;
        static SEQ: AtomicU64 = AtomicU64::new(0);
        format!(
            "fushi-presence-test-{}-{}-{}",
            std::process::id(),
            tag,
            SEQ.fetch_add(1, Ordering::Relaxed)
        )
    }

    #[cfg(windows)]
    mod fake {
        use std::ffi::c_void;
        use std::fs::File;
        use std::io;
        use std::os::windows::io::{AsRawHandle, FromRawHandle};
        use std::path::PathBuf;

        #[link(name = "kernel32")]
        extern "system" {
            fn CreateNamedPipeW(
                name: *const u16,
                open_mode: u32,
                pipe_mode: u32,
                max_instances: u32,
                out_buffer: u32,
                in_buffer: u32,
                default_timeout: u32,
                security: *mut c_void,
            ) -> *mut c_void;
            fn ConnectNamedPipe(pipe: *mut c_void, overlapped: *mut c_void) -> i32;
        }

        const PIPE_ACCESS_DUPLEX: u32 = 3;
        const PIPE_UNLIMITED_INSTANCES: u32 = 255;
        const ERROR_PIPE_CONNECTED: i32 = 535;

        pub type ServerConn = File;

        /// 命名管道服务端：总有一个待连的实例，接上一个就再开下一个（客户端重连不会扑空）。
        pub struct Listener {
            name: Vec<u16>,
            pending: File,
        }

        fn instance(name: &[u16]) -> io::Result<File> {
            // 安全：name 以 NUL 结尾；返回的句柄交给 File 管理。
            let h = unsafe {
                CreateNamedPipeW(
                    name.as_ptr(),
                    PIPE_ACCESS_DUPLEX,
                    0,
                    PIPE_UNLIMITED_INSTANCES,
                    4096,
                    4096,
                    0,
                    std::ptr::null_mut(),
                )
            };
            if h as isize == -1 {
                return Err(io::Error::last_os_error());
            }
            Ok(unsafe { File::from_raw_handle(h) })
        }

        impl Listener {
            /// 返回服务端与客户端要打开的端点路径。
            pub fn bind(name: &str) -> (Listener, PathBuf) {
                let wide: Vec<u16> = format!(r"\\.\pipe\{name}")
                    .encode_utf16()
                    .chain([0])
                    .collect();
                let pending = instance(&wide).unwrap();
                (
                    Listener {
                        name: wide,
                        pending,
                    },
                    PathBuf::from(format!(r"\\?\pipe\{name}")),
                )
            }

            pub fn accept(&mut self) -> ServerConn {
                let ok =
                    unsafe { ConnectNamedPipe(self.pending.as_raw_handle(), std::ptr::null_mut()) };
                if ok == 0 {
                    let err = io::Error::last_os_error();
                    assert_eq!(err.raw_os_error(), Some(ERROR_PIPE_CONNECTED), "{err}");
                }
                let next = instance(&self.name).unwrap();
                std::mem::replace(&mut self.pending, next)
            }
        }
    }

    #[cfg(unix)]
    mod fake {
        use std::os::unix::net::{UnixListener, UnixStream};
        use std::path::PathBuf;
        use std::time::Duration;

        pub type ServerConn = UnixStream;

        pub struct Listener {
            listener: UnixListener,
            dir: PathBuf,
        }

        impl Listener {
            pub fn bind(name: &str) -> (Listener, PathBuf) {
                let dir = std::env::temp_dir().join(name);
                std::fs::create_dir_all(&dir).unwrap();
                let path = dir.join("discord-ipc-0");
                let listener = UnixListener::bind(&path).unwrap();
                (Listener { listener, dir }, path)
            }

            pub fn accept(&mut self) -> ServerConn {
                let (stream, _) = self.listener.accept().unwrap();
                stream
                    .set_read_timeout(Some(Duration::from_secs(10)))
                    .unwrap();
                stream
            }
        }

        impl Drop for Listener {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.dir);
            }
        }
    }

    use fake::{Listener, ServerConn};

    fn srv_read(conn: &mut ServerConn) -> (u32, String) {
        let mut header = [0u8; 8];
        conn.read_exact(&mut header).unwrap();
        let op = u32::from_le_bytes(header[..4].try_into().unwrap());
        let len = u32::from_le_bytes(header[4..].try_into().unwrap()) as usize;
        let mut payload = vec![0u8; len];
        conn.read_exact(&mut payload).unwrap();
        (op, String::from_utf8(payload).unwrap())
    }

    fn srv_write(conn: &mut ServerConn, op: u32, payload: &str) {
        conn.write_all(&encode_frame(op, payload.as_bytes()))
            .unwrap();
    }

    /// 读一条 SET_ACTIVITY，回它的 activity 原文与 nonce。
    fn srv_read_set(conn: &mut ServerConn) -> (String, String) {
        let (op, payload) = srv_read(conn);
        assert_eq!(op, OP_FRAME, "{payload}");
        let fields = object_fields(&payload).unwrap();
        assert_eq!(field(&fields, "cmd"), Some(r#""SET_ACTIVITY""#));
        let args = object_fields(field(&fields, "args").unwrap()).unwrap();
        assert_eq!(
            field(&args, "pid"),
            Some(std::process::id().to_string().as_str())
        );
        let nonce = json_str(field(&fields, "nonce").unwrap())
            .unwrap()
            .to_owned();
        (field(&args, "activity").unwrap().to_owned(), nonce)
    }

    fn srv_ack(conn: &mut ServerConn, nonce: &str) {
        srv_write(
            conn,
            OP_FRAME,
            &format!(r#"{{"cmd":"SET_ACTIVITY","data":{{}},"evt":null,"nonce":"{nonce}"}}"#),
        );
    }

    fn srv_handshake(conn: &mut ServerConn, client_id: &str) {
        let (op, payload) = srv_read(conn);
        assert_eq!(op, OP_HANDSHAKE);
        assert_eq!(payload, format!(r#"{{"v":1,"client_id":"{client_id}"}}"#));
        srv_write(
            conn,
            OP_FRAME,
            r#"{"cmd":"DISPATCH","evt":"READY","data":{"v":1}}"#,
        );
    }

    /// 读到对端关闭为止。
    fn srv_drain_to_eof(conn: &mut ServerConn) {
        let mut buf = [0u8; 256];
        while matches!(conn.read(&mut buf), Ok(n) if n > 0) {}
    }

    fn test_config(endpoints: Vec<PathBuf>) -> Config {
        Config {
            endpoints,
            timing: Timing {
                throttle: Duration::from_millis(30),
                backoff_initial: Duration::from_millis(20),
                backoff_max: Duration::from_millis(80),
                reply_timeout: Duration::from_secs(3),
                stop_clear_timeout: Duration::from_secs(1),
            },
        }
    }

    fn missing_endpoint() -> PathBuf {
        #[cfg(windows)]
        return PathBuf::from(format!(r"\\?\pipe\{}", unique_name("missing")));
        #[cfg(not(windows))]
        return std::env::temp_dir()
            .join(unique_name("missing"))
            .join("discord-ipc-0");
    }

    /// 等端口 `port` 至少收到 `n` 条消息（最多 5 s）。
    fn wait_events(port: i64, n: usize) -> Vec<Vec<i64>> {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let got = testing::received(port);
            if got.len() >= n || Instant::now() >= deadline {
                return got;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    #[test]
    fn discord_probe_sees_open_endpoint_without_connecting() {
        assert!(!platform::any_present(&[missing_endpoint()]));
        assert!(!platform::any_present(&[]));
        let (_listener, endpoint) = Listener::bind(&unique_name("probe"));
        assert!(platform::any_present(&[missing_endpoint(), endpoint.clone()]));
        // 探测不占用端点：反复探测结果不变（Windows 只枚举管道名，不吃掉待连实例）。
        assert!(platform::any_present(std::slice::from_ref(&endpoint)));
    }

    #[test]
    fn end_to_end_against_a_fake_discord() {
        const PORT: i64 = 7301;
        const ID: &str = "4242";
        let (mut listener, endpoint) = Listener::bind(&unique_name("e2e"));
        let (close_tx, close_rx) = std::sync::mpsc::channel::<()>();
        let server = std::thread::spawn(move || {
            // 连接 1：握手 → 设（中间插一个 PING）→ 清空 → 被拒的值 → 等测试示意后关掉。
            let mut c1 = listener.accept();
            srv_handshake(&mut c1, ID);
            let (activity, nonce) = srv_read_set(&mut c1);
            assert_eq!(activity, r#"{"details":"A","state":"p. 3"}"#);
            srv_write(&mut c1, OP_PING, r#"{"ping":1}"#);
            assert_eq!(srv_read(&mut c1), (OP_PONG, r#"{"ping":1}"#.to_owned()));
            srv_ack(&mut c1, &nonce);
            let (activity, nonce) = srv_read_set(&mut c1);
            assert_eq!(activity, "null");
            srv_ack(&mut c1, &nonce);
            let (activity, nonce) = srv_read_set(&mut c1);
            assert_eq!(activity, r#"{"details":"BAD"}"#);
            srv_write(
                &mut c1,
                OP_FRAME,
                &format!(
                    r#"{{"cmd":"SET_ACTIVITY","evt":"ERROR","data":{{"code":4000,"message":"bad"}},"nonce":"{nonce}"}}"#
                ),
            );
            close_rx.recv().unwrap();
            drop(c1);
            // 连接 2：客户端发现断开后重连，重发最新值；停止时先收到清空，再是关闭。
            let mut c2 = listener.accept();
            srv_handshake(&mut c2, ID);
            let (activity, nonce) = srv_read_set(&mut c2);
            assert_eq!(activity, r#"{"details":"B"}"#);
            srv_ack(&mut c2, &nonce);
            let (activity, nonce) = srv_read_set(&mut c2);
            assert_eq!(activity, "null");
            srv_ack(&mut c2, &nonce);
            srv_drain_to_eof(&mut c2);
        });

        // 第一个端点不存在：要接着试下一个。
        let engine = Engine::spawn(
            ID.into(),
            testing::port(PORT),
            test_config(vec![missing_endpoint(), endpoint]),
        )
        .unwrap();
        std::thread::sleep(Duration::from_millis(30));
        assert!(
            testing::received(PORT).is_empty(),
            "connected without anything to show"
        );

        engine.set(Some(r#"{"details":"A","state":"p. 3"}"#.into()));
        assert_eq!(wait_events(PORT, 2), vec![vec![1, 0], vec![3, 0]]);
        engine.set(None);
        assert_eq!(wait_events(PORT, 3).len(), 3);
        engine.set(Some(r#"{"details":"BAD"}"#.into()));
        let events = wait_events(PORT, 4);
        assert_eq!(events[2..], [vec![4, 0], vec![5, 4000]]);
        close_tx.send(()).unwrap();

        engine.set(Some(r#"{"details":"B"}"#.into()));
        let events = wait_events(PORT, 7);
        assert_eq!(events[4..], [vec![2, 0], vec![1, 0], vec![3, 0]]);

        let started = Instant::now();
        assert!(engine.shutdown(Duration::from_secs(2)));
        assert!(started.elapsed() < Duration::from_secs(2));
        server.join().unwrap();
        assert_eq!(testing::received(PORT)[7..], [vec![4, 0]]);
    }

    #[test]
    fn absent_discord_is_silent_and_stops_fast() {
        const PORT: i64 = 7302;
        let engine = Engine::spawn(
            "1".into(),
            testing::port(PORT),
            test_config(vec![missing_endpoint()]),
        )
        .unwrap();
        engine.set(Some(r#"{"details":"A"}"#.into()));
        // 几轮退避（20 / 40 / 80 ms…）都失败，不发任何事件。
        std::thread::sleep(Duration::from_millis(250));
        engine.set(None);
        let started = Instant::now();
        assert!(engine.shutdown(Duration::from_secs(2)));
        assert!(started.elapsed() < Duration::from_millis(500));
        assert!(testing::received(PORT).is_empty());
    }

    /// 全局 C 入口只测校验与生命周期，不 set 有效状态（开发机上可能真开着 Discord）。
    #[test]
    fn c_abi_validates_and_stops_quickly() {
        let post = Some(testing::fake_post as PostCObjectFn);
        let id = b"123456789";
        let activity = br#"{"details":"x"}"#;
        unsafe {
            assert_eq!(ffc_presence_stop(), status::OK);
            assert_eq!(
                ffc_presence_set(activity.as_ptr(), activity.len()),
                STATUS_NOT_STARTED
            );
            assert_eq!(ffc_presence_clear(), status::OK);
            assert_eq!(
                ffc_presence_start(std::ptr::null(), 0, post, 7303),
                status::NULL_ARGUMENT
            );
            assert_eq!(
                ffc_presence_start(id.as_ptr(), id.len(), None, 7303),
                status::NULL_ARGUMENT
            );
            assert_eq!(
                ffc_presence_start(b"12x".as_ptr(), 3, post, 7303),
                status::INVALID_ARGUMENT
            );
            assert_eq!(
                ffc_presence_start(id.as_ptr(), id.len(), post, 7303),
                status::OK
            );
            assert_eq!(
                ffc_presence_start(id.as_ptr(), id.len(), post, 7304),
                status::OK
            );
            assert_eq!(
                ffc_presence_set(b"[1]".as_ptr(), 3),
                status::INVALID_ARGUMENT
            );
            assert_eq!(ffc_presence_set(std::ptr::null(), 0), status::NULL_ARGUMENT);
            assert_eq!(
                ffc_presence_set([0xffu8].as_ptr(), 1),
                status::INVALID_ARGUMENT
            );
            assert_eq!(ffc_presence_clear(), status::OK);
            // 换应用 ID：旧线程收尾、新线程起来。
            assert_eq!(
                ffc_presence_start(b"987".as_ptr(), 3, post, 7304),
                status::OK
            );
            assert_eq!(
                engine_slot().as_ref().map(|e| e.client_id.clone()),
                Some("987".into())
            );
            let started = Instant::now();
            assert_eq!(ffc_presence_stop(), status::OK);
            assert!(started.elapsed() < Duration::from_millis(500));
            assert!(engine_slot().is_none());
            assert_eq!(ffc_presence_stop(), status::OK);
        }
        assert!(testing::received(7303).is_empty());
        assert!(testing::received(7304).is_empty());
    }
}
