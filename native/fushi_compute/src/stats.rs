//! 学习统计事实面的派生（`ffc_stats_*`，Dart 侧 `packages/fushi_compute/lib/src/stats/`，
//! 唯一调用方是 `packages/fushi_engine/lib/stats/` 的统计事实面）。
//!
//! 派生状态**常驻在 Rust**：一个句柄装一个（库, Profile）的事实表与由它们派生的各面
//! （[state::State]）。Dart 读库、把改动打包进来（[ffc_stats_apply]：小表整份替换，
//! `study_segments` 按段增量），再按请求要快照（[ffc_stats_view]）；与上一份快照相同的部分只回
//! 「旧表第几条起、几条」，新行才编码。写一段的代价因此与历史总量无关。不要常驻的读口
//! （单媒体、某日之后）同一套命令走一遍：开句柄 → 整份装入 → 取快照 → 关。
//!
//! 一份快照里有：
//!
//! - **日面 / 小时面**（`StatFacts.daily` / `hourly`）：段按（媒体, 日, 小时）归并成一条，
//!   两面共用；legacy 日行只在日面、legacy 小时行只在小时面；
//! - **会话流**（`StatFacts.sessions`）：段按同 (deviceId, mediaKind, mediaKey) 相邻 ≤ gap 归并，
//!   游戏以 `galgame_sessions` 行为骨架吸收区间相交的字数段；
//! - **按日合计**：全日面与阅读域日面各一份，按 dateKey 首次出现的顺序；
//! - **活动流**（`StatFacts.activityRows`，BUG-5203）：legacy 活动行 ∪ 非零段 ∪ 游玩会话骨架，
//!   按时刻倒序截到上限；legacy 行只回下标，行对象留在调用方；
//! - **段内查词合计**：按（媒体种类, 媒体, 统计日），与 `lookup_mining_counters` 同形。
//!
//! 字符串全程是 UTF-16 码元（Dart `String` 的内部表示），不经 UTF-8 往返。
//!
//! ## 输入（调用方打包）
//!
//! 三块缓冲：`ints`（`i64` 流）、`ends`（每个字符串在 `text` 里的结束偏移，`u32`）、
//! `text`（全部字符串的 UTF-16 码元首尾相接）。整数与字符串各按下列顺序依次读出：
//!
//! ```text
//! apply: [版本=4]，随后若干条操作，每条先 [操作码, 行数 n]，再 n 行；S = 字符串、I = 整数：
//!  1 epubs            S title, S bookKey, S format
//!  2 reading          S title, S dateKey | I ms, I chars, I pages, I lastModified
//!  3 watch            S bookUid(无=''), S title, S dateKey | I ms, I chars, I lastModified
//!  4 readingHourly    S format, S dateKey | I hour, I ms
//!  5 videoHourly      S dateKey | I hour, I ms
//!  6 gameTitles       S gameId, S title          （已移除游戏的会话快照名）
//!  7 gameDaily        S gameId, S dateKey | I seconds
//!  8 gameActivity     S mediaKey(无=''), S title, S dateKey | I chars(无=0), I timestampMs
//!  9 segments（按 uid 增改）
//!                     S uid, S deviceId, S mediaKind, S mediaKey, S title, S format, S dateKey
//!                     | I startAt, I endAt, I hour, I durationMs, I chars, I pages, I lookups
//! 10 segments（删除） S uid
//! 11 gameSessions     S gameId, S dateKey, S deviceId(计时器记下的='') | I id, I startMs, I endMs, I durationSeconds
//! 12 gameNames        S gameId, S name           （库内显示名）
//! 除 9 / 10 外都是整份替换。
//!
//! view: [版本=4, 活动流条数上限, 骨架条数上限, 要不要查词合计, 手里快照的代际(无=-1), legacy 令牌],
//!       S 域(''=全域), 复习格子 n × [自 1970-01-01 的天数, 小时, ms, last], legacy 活动行 n × [时刻]
//! ```
//!
//! ## 快照（[crate::hand_over_bytes]，调用方 `ffc_free_bytes`）
//!
//! `[nInts u64][nEnds u64][nText u64]`，随后 `ints`（i64）、`ends`（u32）、`text`（u16），
//! 各段按自身宽度对齐。`text` / `ends` 是字符串表，`ints` 里的字符串一律是表下标：
//!
//! ```text
//! 代际, 是不是差异(1 = 下面引用的旧表是手里那份；0 = 旧表当作空), 小时面共用起点 h
//! 7 张表依次：[总行数, 段数]，每段 [旧表起点, 行数]（取旧表那一截）或 [-1, 行数] + 新行：
//!  daily        kind, key, title, format, dateKey, hour, ms, chars, pages, lastActive
//!  legacyHourly 同上；小时面 = legacyHourly 接 daily 的第 h 条往后
//!  sessions     kind, key, title, format, deviceId, startAt, endAt, durationMs, chars, pages,
//!               gameSessionId(无 = -1, 有则 1 后跟 id), uid 个数 m, m 个 uid
//!  dayTotals / bookDayTotals   dateKey, chars, ms
//!  activity     0, 下标, 0… / 1（段）/ 2（游玩会话）, kind, key, title, dateKey, at, ms, chars
//!  lookups      kind, key, title, dateKey, lookups
//! ```

use std::collections::HashMap;
use std::sync::{Mutex, PoisonError};

use fushi_ffi_core::{FfiError, guard_result};

use crate::{guard_ptr, hand_over_bytes, into_handle, status};

mod state;

use state::{Activity, DayTotal, Fact, Id, LookupTotal, State, Strings};

/// 输入格式版本（打包端写在 ints[0]）。
const INPUT_VERSION: i64 = 4;

/// 解析失败（越界 / 版本不符）。
#[derive(Debug)]
struct BadInput;

/// 顺序读取整数流与字符串流。
struct Reader<'a> {
    ints: &'a [i64],
    ip: usize,
    ends: &'a [u32],
    sp: usize,
    text: &'a [u16],
}

impl<'a> Reader<'a> {
    fn new(ints: &'a [i64], ends: &'a [u32], text: &'a [u16]) -> Self {
        Self {
            ints,
            ip: 0,
            ends,
            sp: 0,
            text,
        }
    }

    fn at_end(&self) -> bool {
        self.ip == self.ints.len() && self.sp == self.ends.len()
    }

    fn int(&mut self) -> Result<i64, BadInput> {
        let v = *self.ints.get(self.ip).ok_or(BadInput)?;
        self.ip += 1;
        Ok(v)
    }

    fn ints<const N: usize>(&mut self) -> Result<[i64; N], BadInput> {
        let v = self.ints[self.ip..].first_chunk::<N>().ok_or(BadInput)?;
        self.ip += N;
        Ok(*v)
    }

    fn count(&mut self) -> Result<usize, BadInput> {
        usize::try_from(self.int()?).map_err(|_| BadInput)
    }

    fn str(&mut self) -> Result<&'a [u16], BadInput> {
        let end = *self.ends.get(self.sp).ok_or(BadInput)? as usize;
        let start = if self.sp == 0 {
            0
        } else {
            self.ends[self.sp - 1] as usize
        };
        self.sp += 1;
        self.text.get(start..end).ok_or(BadInput)
    }
}

/// 输出端：去重字符串表 + 整数流。
struct Writer<'a> {
    strings: &'a Strings,
    ints: Vec<i64>,
    index: HashMap<Id, i64>,
    ends: Vec<u32>,
    text: Vec<u16>,
}

impl<'a> Writer<'a> {
    fn new(strings: &'a Strings) -> Self {
        Self {
            strings,
            ints: Vec::new(),
            index: HashMap::new(),
            ends: Vec::new(),
            text: Vec::new(),
        }
    }

    fn int(&mut self, v: i64) {
        self.ints.push(v);
    }

    /// 一个只出现一次的字符串（段 uid）。
    fn text(&mut self, s: &[u16]) {
        self.ints.push(self.ends.len() as i64);
        self.text.extend_from_slice(s);
        // 总长在 [Self::finish] 里核对，不会静默截断。
        self.ends.push(self.text.len() as u32);
    }

    fn id(&mut self, id: Id) {
        if let Some(&at) = self.index.get(&id) {
            self.ints.push(at);
            return;
        }
        self.index.insert(id, self.ends.len() as i64);
        let strings = self.strings;
        self.text(strings.get(id));
    }

    fn fact(&mut self, f: &Fact) {
        for id in [f.kind, f.key, f.title, f.format, f.date_key] {
            self.id(id);
        }
        for v in [f.hour, f.ms, f.chars, f.pages, f.last_active] {
            self.int(v);
        }
    }

    fn day(&mut self, t: &DayTotal) {
        self.id(t.date_key);
        self.int(t.chars);
        self.int(t.ms);
    }

    fn lookup(&mut self, t: &LookupTotal) {
        for id in [t.kind, t.key, t.title, t.date_key] {
            self.id(id);
        }
        self.int(t.lookups);
    }

    fn activity(&mut self, a: &Activity) {
        match *a {
            Activity::Legacy { index, .. } => {
                self.int(0);
                self.int(index);
            }
            Activity::Segment {
                kind,
                key,
                title,
                date_key,
                at,
                ms,
                chars,
            } => {
                self.int(1);
                for id in [kind, key, title, date_key] {
                    self.id(id);
                }
                for v in [at, ms, chars] {
                    self.int(v);
                }
            }
            Activity::Game {
                key,
                title,
                date_key,
                at,
                ms,
            } => {
                self.int(2);
                for id in [key, title, date_key] {
                    self.id(id);
                }
                for v in [at, ms] {
                    self.int(v);
                }
            }
        }
    }

    fn finish(self) -> Result<Vec<u8>, BadInput> {
        u32::try_from(self.text.len()).map_err(|_| BadInput)?;
        let mut out: Vec<u8> = Vec::with_capacity(
            24 + self.ints.len() * 8 + self.ends.len() * 4 + self.text.len() * 2,
        );
        for n in [self.ints.len(), self.ends.len(), self.text.len()] {
            out.extend_from_slice(&(n as u64).to_le_bytes());
        }
        for v in &self.ints {
            out.extend_from_slice(&v.to_le_bytes());
        }
        for v in &self.ends {
            out.extend_from_slice(&v.to_le_bytes());
        }
        for v in &self.text {
            out.extend_from_slice(&v.to_le_bytes());
        }
        Ok(out)
    }
}

/// 复习格子的统计日 key：`statCalendarDayKeyOf(DateTime.utc(1970).add(Duration(days: day)))`
/// ——年不补零、月日补两位（与 Dart 逐字节同形）。
pub fn calendar_day_key(day: i64) -> String {
    // Howard Hinnant 的 civil_from_days。
    let z = day + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{y}-{m:02}-{d:02}")
}

/// 常驻派生状态的句柄。整份重建在后台 isolate 里做、增量在调用方 isolate 里做，锁只为守住
/// 「同一时刻只有一个调用」这条约定（调用方本来就串行）。
pub struct StatsHandle(Mutex<State>);

/// 在句柄的状态上跑 [body]，坏输入与「上次中途 panic 过」都转成错误：两种情况下状态都不再可信，
/// 调用方必须关掉它重建。
fn with_state<T>(
    handle: *const StatsHandle,
    body: impl FnOnce(&mut State) -> Result<T, BadInput>,
) -> Result<T, FfiError> {
    // SAFETY: 导出函数的契约——句柄来自 [ffc_stats_open] 且还没关。
    let handle = unsafe { handle.as_ref() }.ok_or(FfiError::from_status(status::NULL_ARGUMENT))?;
    let mut state = handle.0.lock().map_err(|_: PoisonError<_>| {
        FfiError::new(status::PANIC, "stats state poisoned by an earlier panic")
    })?;
    body(&mut state).map_err(|_| FfiError::from_status(status::BAD_INPUT))
}

/// 三块输入缓冲（见文件头）；任一指针为空返回错误。
///
/// # Safety
/// 各指针为空，或指向至少 `n_*` 个元素（长度为 0 时可为任意非空指针）。
unsafe fn reader<'a>(
    ints: *const i64,
    n_ints: usize,
    ends: *const u32,
    n_ends: usize,
    text: *const u16,
    n_text: usize,
) -> Result<Reader<'a>, FfiError> {
    if ints.is_null() || ends.is_null() || text.is_null() {
        return Err(FfiError::from_status(status::NULL_ARGUMENT));
    }
    Ok(Reader::new(
        std::slice::from_raw_parts(ints, n_ints),
        std::slice::from_raw_parts(ends, n_ends),
        std::slice::from_raw_parts(text, n_text),
    ))
}

/// 新建一份空的常驻派生状态；`gap_ms` 是会话归并间隔。失败返回空指针。
///
/// 句柄可跨线程 / isolate 传递，用 [ffc_stats_close] 释放。
#[no_mangle]
pub extern "C" fn ffc_stats_open(gap_ms: i64) -> *mut StatsHandle {
    guard_ptr(|| Ok(into_handle(StatsHandle(Mutex::new(State::new(gap_ms))))))
}

/// 释放 [ffc_stats_open] 的句柄；空指针为 no-op。
///
/// # Safety
/// `handle` 必须原样来自 [ffc_stats_open]，只释放一次，释放时没有别的调用在用它。
#[no_mangle]
pub unsafe extern "C" fn ffc_stats_close(handle: *mut StatsHandle) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

/// 应用一批改动（格式见模块文档的 apply）。
///
/// 返回 0 成功；必需指针为空 -1；输入格式不符（版本、越界、未知操作）-3；panic -100。失败后状态
/// 可能只应用了一半，调用方必须关掉句柄重建。
///
/// # Safety
/// `handle` 来自 [ffc_stats_open] 且未关；`ints` / `ends` / `text` 各指向至少 `n_*` 个元素
/// （长度为 0 时可为任意非空指针）。
#[no_mangle]
pub unsafe extern "C" fn ffc_stats_apply(
    handle: *const StatsHandle,
    ints: *const i64,
    n_ints: usize,
    ends: *const u32,
    n_ends: usize,
    text: *const u16,
    n_text: usize,
) -> i32 {
    guard_result(|| {
        let mut r = reader(ints, n_ints, ends, n_ends, text, n_text)?;
        with_state(handle, |state| state.apply(&mut r))?;
        Ok(status::OK)
    })
}

/// 按请求取一份快照（请求与快照格式见模块文档的 view）。
///
/// 返回 0 成功（`*out_ptr` / `*out_len` 交给调用方，用 `ffc_free_bytes` 释放）；其余同
/// [ffc_stats_apply]。
///
/// # Safety
/// 同 [ffc_stats_apply]；`out_ptr` / `out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_stats_view(
    handle: *const StatsHandle,
    ints: *const i64,
    n_ints: usize,
    ends: *const u32,
    n_ends: usize,
    text: *const u16,
    n_text: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    guard_result(|| {
        if out_ptr.is_null() || out_len.is_null() {
            return Err(FfiError::from_status(status::NULL_ARGUMENT));
        }
        let mut r = reader(ints, n_ints, ends, n_ends, text, n_text)?;
        let bytes = with_state(handle, |state| state.view(&mut r))?;
        hand_over_bytes(bytes, out_ptr, out_len);
        Ok(status::OK)
    })
}

#[cfg(test)]
mod tests;
