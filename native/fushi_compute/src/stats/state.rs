//! 统计事实面的常驻派生状态（见 [super] 的文件头）。
//!
//! 一份 [State] 装一个（库, Profile）的全部事实表与由它们派生的各面。改动按表替换（小表）
//! 或按段增量（`study_segments`）进来，[State::settle] 只重算被碰到的格子 / 会话组；
//! [State::view] 按请求拼出一份快照，与该请求上一份快照的差异才交出去。
//!
//! **顺序全部由内容决定**（段 = 起始时刻 + uid，会话 = 结束时刻倒序 + 起始时刻倒序 + 身份），
//! 不看行到达的先后：同一批行不管一次给还是分多次给、中间改过几次，结果逐项相同。

use std::cmp::{Ordering, Reverse};
use std::collections::{BTreeMap, BinaryHeap, HashMap, HashSet};
use std::hash::{Hash, Hasher};
use std::sync::Arc;

use super::{BadInput, INPUT_VERSION, Reader, Writer, calendar_day_key};

/// 驻留字符串的编号（只在一份 [State] 内有意义）。
pub(super) type Id = u32;

/// 段 uid（UTF-16 码元；不进驻留表：删掉的段要能把它还回去）。
type Uid = Arc<[u16]>;

/// 最多记住几种请求各自的上一份快照（与 Dart 侧缓存条数同量级；再多就从最久没用的扔，
/// 扔掉的下次给整份）。
const MAX_SLOTS: usize = 16;

#[derive(Default)]
pub(super) struct Strings {
    ids: HashMap<Arc<[u16]>, Id>,
    list: Vec<Arc<[u16]>>,
}

impl Strings {
    fn intern(&mut self, s: &[u16]) -> Id {
        if let Some(&id) = self.ids.get(s) {
            return id;
        }
        let id = self.list.len() as Id;
        let owned: Arc<[u16]> = s.into();
        self.list.push(owned.clone());
        self.ids.insert(owned, id);
        id
    }

    fn intern_str(&mut self, s: &str) -> Id {
        self.intern(&s.encode_utf16().collect::<Vec<u16>>())
    }

    pub(super) fn get(&self, id: Id) -> &[u16] {
        &self.list[id as usize]
    }
}

/// 媒体域值与复习身份（`ActivityMediaKind.dbValue`、`kStatMediaReview` / `kStatReviewMediaKey`）。
#[derive(Clone, Copy)]
struct Consts {
    empty: Id,
    book: Id,
    video: Id,
    game: Id,
    review: Id,
    review_key: Id,
}

/// 一条事实（字段同 Dart `StatFact`）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) struct Fact {
    pub kind: Id,
    pub key: Id,
    pub title: Id,
    pub format: Id,
    pub date_key: Id,
    pub hour: i64,
    pub ms: i64,
    pub chars: i64,
    pub pages: i64,
    pub last_active: i64,
}

/// 按日合计的一行。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) struct DayTotal {
    pub date_key: Id,
    pub chars: i64,
    pub ms: i64,
}

/// 段内查词按（媒体种类, 媒体, 统计日）的合计。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) struct LookupTotal {
    pub kind: Id,
    pub key: Id,
    pub title: Id,
    pub date_key: Id,
    pub lookups: i64,
}

/// 活动流一行。legacy 行只给（令牌, 下标），行对象在调用方。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) enum Activity {
    Legacy {
        token: i64,
        index: i64,
    },
    Segment {
        kind: Id,
        key: Id,
        title: Id,
        date_key: Id,
        at: i64,
        ms: i64,
        chars: i64,
    },
    Game {
        key: Id,
        title: Id,
        date_key: Id,
        at: i64,
        ms: i64,
    },
}

/// 一段（`study_segments` 行里派生要用的列）。
struct Segment {
    uid: Uid,
    device: Id,
    kind: Id,
    key: Id,
    title: Id,
    format: Id,
    date_key: Id,
    start_at: i64,
    end_at: i64,
    hour: i64,
    ms: i64,
    chars: i64,
    pages: i64,
    lookups: i64,
}

impl Segment {
    /// 写零的段（用户删过）：不进事实面、会话流、活动流。
    fn is_zero(&self) -> bool {
        self.ms <= 0 && self.chars <= 0 && self.pages <= 0
    }

    fn cell_key(&self) -> CellKey {
        CellKey {
            kind: self.kind,
            key: self.key,
            title: self.title,
            format: self.format,
            date_key: self.date_key,
            hour: self.hour,
            positive: (self.ms > 0, self.chars > 0, self.pages > 0),
        }
    }

    fn run_key(&self) -> RunKey {
        (self.device, self.kind, self.key)
    }

    fn order(&self) -> SegmentOrder {
        SegmentOrder {
            start_at: self.start_at,
            uid: self.uid.clone(),
        }
    }
}

/// 段的唯一顺序：起始时刻，并列按 uid。
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct SegmentOrder {
    start_at: i64,
    uid: Uid,
}

/// 段在日面 / 小时面里的归并格子：展示与分组用到的全部身份列 + 三个量各自是否为正。
///
/// 后三位让读方「时长与字数都有才算阅读速度」「字数为正才计」这类**逐行**判据在归并后
/// 仍选中同一批量：不同正负形态的段不并到一起。
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
struct CellKey {
    kind: Id,
    key: Id,
    title: Id,
    format: Id,
    date_key: Id,
    hour: i64,
    positive: (bool, bool, bool),
}

struct Cell {
    key: CellKey,
    members: Vec<u32>,
    fact: Fact,
    /// 在 [State::cell_order] 里登记的位置（= 最早一段）。
    order: Option<SegmentOrder>,
}

type RunKey = (Id, Id, Id);

/// 同一（设备, 域, 媒体）的非游戏段与它们归并出的会话。
#[derive(Default)]
struct Run {
    members: Vec<u32>,
    sessions: Vec<SessionOrder>,
}

/// 一次学习会话（字段同 Dart `StudySession`；段以槽位记，交出时才换成 uid）。
#[derive(Debug, PartialEq)]
pub(super) struct Session {
    pub kind: Id,
    pub key: Id,
    pub title: Id,
    pub format: Id,
    pub device: Id,
    pub start_at: i64,
    pub end_at: i64,
    pub ms: i64,
    pub chars: i64,
    pub pages: i64,
    pub segments: Vec<u32>,
    pub game_session: Option<i64>,
}

/// 会话流的唯一顺序：结束时刻倒序、起始时刻倒序，再并列按身份（骨架行 id / 首段 uid）。
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct SessionOrder {
    end_at: Reverse<i64>,
    start_at: Reverse<i64>,
    game_session: Option<i64>,
    first: Option<Uid>,
}

type Sessions = BTreeMap<SessionOrder, Arc<Session>>;

/// 这一批里要重算的会话组撤下来的旧会话，供 [reuse] 沿用。
type OldSessions = HashMap<SessionOrder, Arc<Session>>;

/// 一条游玩会话骨架（`galgame_sessions`）。
#[derive(Clone, Copy)]
struct GameSession {
    game: Id,
    date_key: Id,
    /// 这次游玩从哪来（手动补记有自己的来源身份）；计时器记下的是空串，取吸收的字数段的设备。
    device: Id,
    id: i64,
    start_ms: i64,
    end_ms: i64,
    seconds: i64,
}

/// 按「最近 N 条骨架」派生的游戏会话（N 是请求的一部分）。
#[derive(Default)]
struct GameLayer {
    recent: Vec<GameSession>,
    /// 最早一条骨架的起点：之前的游戏段不做会话。
    window_start: Option<i64>,
    by_game: HashMap<Id, Vec<SessionOrder>>,
    order: Sessions,
}

#[derive(Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
struct LookupKey {
    kind: Arc<[u16]>,
    key: Arc<[u16]>,
    date_key: Arc<[u16]>,
}

struct LookupCell {
    members: Vec<u32>,
    total: LookupTotal,
}

/// 一批改动里被碰到、等 [State::settle] 重算的东西。
#[derive(Default)]
struct Dirty {
    /// 内容变过的段槽位：含它们的旧会话不许原样沿用。
    segments: HashSet<u32>,
    cells: HashSet<u32>,
    runs: HashSet<RunKey>,
    games: HashSet<Id>,
    all_games: bool,
    lookups: HashSet<LookupKey>,
    legacy: bool,
}

/// 一种请求（范围 + 条数 + 要不要查词）上一次交出去的快照。
struct Slot {
    params: SlotParams,
    generation: i64,
    lists: Lists,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct SlotParams {
    kind: Option<Id>,
    activity_limit: i64,
    skeleton_limit: i64,
    lookups: bool,
}

#[derive(Default)]
struct Lists {
    daily: Vec<Fact>,
    legacy_hourly: Vec<Fact>,
    sessions: Vec<SharedSession>,
    days: Vec<DayTotal>,
    book_days: Vec<DayTotal>,
    activity: Vec<Activity>,
    lookups: Vec<LookupTotal>,
}

/// 按对象身份比较的会话：同一个对象 = 同一次会话且内容没变（见 [reuse]）。
#[derive(Clone)]
struct SharedSession(Arc<Session>);

impl PartialEq for SharedSession {
    fn eq(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }
}
impl Eq for SharedSession {}
impl Hash for SharedSession {
    fn hash<H: Hasher>(&self, state: &mut H) {
        Arc::as_ptr(&self.0).hash(state);
    }
}

pub(super) struct State {
    gap_ms: i64,
    strings: Strings,
    c: Consts,

    epubs: Vec<(Id, Id, Id)>,
    reading: Vec<(Id, Id, [i64; 4])>,
    watch: Vec<(Id, Id, Id, [i64; 3])>,
    reading_hourly: Vec<(Id, Id, [i64; 2])>,
    video_hourly: Vec<(Id, [i64; 2])>,
    game_titles: HashMap<Id, Id>,
    game_daily: Vec<(Id, Id, i64)>,
    game_activity: Vec<(Id, Id, Id, [i64; 2])>,
    game_sessions: Vec<GameSession>,
    game_names: HashMap<Id, Id>,
    legacy_daily: Vec<Fact>,
    legacy_hourly: Vec<Fact>,

    segments: Vec<Option<Segment>>,
    free: Vec<u32>,
    by_uid: HashMap<Uid, u32>,

    cells: Vec<Cell>,
    free_cells: Vec<u32>,
    cell_of: HashMap<CellKey, u32>,
    cell_order: BTreeMap<SegmentOrder, u32>,

    runs: HashMap<RunKey, Run>,
    run_order: Sessions,
    game_segments: HashMap<Id, Vec<u32>>,
    layers: HashMap<i64, GameLayer>,

    lookups: BTreeMap<LookupKey, LookupCell>,

    dirty: Dirty,
    slots: Vec<Slot>,
    generation: i64,
}

/// 一次请求（[State::view]）。
struct ViewRequest {
    params: SlotParams,
    /// 调用方手里那份快照的代际；-1 = 没有。
    base: i64,
    legacy_token: i64,
    reviews: Vec<[i64; 4]>,
    legacy_ts: Vec<i64>,
}

impl State {
    pub(super) fn new(gap_ms: i64) -> Self {
        let mut strings = Strings::default();
        let c = Consts {
            empty: strings.intern_str(""),
            book: strings.intern_str("book"),
            video: strings.intern_str("video"),
            game: strings.intern_str("game"),
            review: strings.intern_str("review"),
            review_key: strings.intern_str("srs"),
        };
        Self {
            gap_ms,
            strings,
            c,
            epubs: Vec::new(),
            reading: Vec::new(),
            watch: Vec::new(),
            reading_hourly: Vec::new(),
            video_hourly: Vec::new(),
            game_titles: HashMap::new(),
            game_daily: Vec::new(),
            game_activity: Vec::new(),
            game_sessions: Vec::new(),
            game_names: HashMap::new(),
            legacy_daily: Vec::new(),
            legacy_hourly: Vec::new(),
            segments: Vec::new(),
            free: Vec::new(),
            by_uid: HashMap::new(),
            cells: Vec::new(),
            free_cells: Vec::new(),
            cell_of: HashMap::new(),
            cell_order: BTreeMap::new(),
            runs: HashMap::new(),
            run_order: BTreeMap::new(),
            game_segments: HashMap::new(),
            layers: HashMap::new(),
            lookups: BTreeMap::new(),
            dirty: Dirty::default(),
            slots: Vec::new(),
            generation: 0,
        }
    }

    // ── 改动 ─────────────────────────────────────────────────────────

    /// 应用一批改动（操作序列，格式见 [super] 文件头），随后把派生状态算到最新。
    pub(super) fn apply(&mut self, r: &mut Reader<'_>) -> Result<(), BadInput> {
        if r.int()? != INPUT_VERSION {
            return Err(BadInput);
        }
        while !r.at_end() {
            let op = r.int()?;
            let n = r.count()?;
            self.apply_op(op, n, r)?;
        }
        self.settle();
        Ok(())
    }

    fn str(&mut self, r: &mut Reader<'_>) -> Result<Id, BadInput> {
        Ok(self.strings.intern(r.str()?))
    }

    fn apply_op(&mut self, op: i64, n: usize, r: &mut Reader<'_>) -> Result<(), BadInput> {
        match op {
            1 => {
                self.epubs.clear();
                for _ in 0..n {
                    let row = (self.str(r)?, self.str(r)?, self.str(r)?);
                    self.epubs.push(row);
                }
            }
            2 => {
                self.reading.clear();
                for _ in 0..n {
                    let (t, d) = (self.str(r)?, self.str(r)?);
                    self.reading.push((t, d, r.ints()?));
                }
            }
            3 => {
                self.watch.clear();
                for _ in 0..n {
                    let (u, t, d) = (self.str(r)?, self.str(r)?, self.str(r)?);
                    self.watch.push((u, t, d, r.ints()?));
                }
            }
            4 => {
                self.reading_hourly.clear();
                for _ in 0..n {
                    let (f, d) = (self.str(r)?, self.str(r)?);
                    self.reading_hourly.push((f, d, r.ints()?));
                }
            }
            5 => {
                self.video_hourly.clear();
                for _ in 0..n {
                    let d = self.str(r)?;
                    self.video_hourly.push((d, r.ints()?));
                }
            }
            6 => {
                self.game_titles.clear();
                for _ in 0..n {
                    let (id, title) = (self.str(r)?, self.str(r)?);
                    self.game_titles.insert(id, title);
                }
                self.dirty.all_games = true;
            }
            7 => {
                self.game_daily.clear();
                for _ in 0..n {
                    let (g, d) = (self.str(r)?, self.str(r)?);
                    self.game_daily.push((g, d, r.int()?));
                }
            }
            8 => {
                self.game_activity.clear();
                for _ in 0..n {
                    let (k, t, d) = (self.str(r)?, self.str(r)?, self.str(r)?);
                    self.game_activity.push((k, t, d, r.ints()?));
                }
            }
            9 => {
                for _ in 0..n {
                    self.upsert_segment(r)?;
                }
                return Ok(());
            }
            10 => {
                for _ in 0..n {
                    if let Some(slot) = self.by_uid.remove(r.str()?) {
                        self.unlink(slot);
                        self.segments[slot as usize] = None;
                        self.free.push(slot);
                    }
                }
                return Ok(());
            }
            11 => {
                self.game_sessions.clear();
                for _ in 0..n {
                    let (game, date_key, device) = (self.str(r)?, self.str(r)?, self.str(r)?);
                    let [id, start_ms, end_ms, seconds] = r.ints()?;
                    self.game_sessions.push(GameSession {
                        game,
                        date_key,
                        device,
                        id,
                        start_ms,
                        end_ms,
                        seconds,
                    });
                }
                self.game_sessions
                    .sort_by_key(|g| (Reverse(g.end_ms), Reverse(g.id)));
                self.dirty.all_games = true;
                return Ok(());
            }
            12 => {
                self.game_names.clear();
                for _ in 0..n {
                    let (id, name) = (self.str(r)?, self.str(r)?);
                    self.game_names.insert(id, name);
                }
                self.dirty.all_games = true;
                return Ok(());
            }
            _ => return Err(BadInput),
        }
        self.dirty.legacy = true;
        Ok(())
    }

    fn upsert_segment(&mut self, r: &mut Reader<'_>) -> Result<(), BadInput> {
        let uid = r.str()?;
        let known = self.by_uid.get(uid).copied();
        let uid: Uid = match known {
            Some(slot) => self.segment(slot).uid.clone(),
            None => uid.into(),
        };
        let (device, kind, key, title, format, date_key) = (
            self.str(r)?,
            self.str(r)?,
            self.str(r)?,
            self.str(r)?,
            self.str(r)?,
            self.str(r)?,
        );
        let [start_at, end_at, hour, ms, chars, pages, lookups] = r.ints()?;
        let segment = Segment {
            uid,
            device,
            kind,
            key,
            title,
            format,
            date_key,
            start_at,
            end_at,
            hour,
            ms,
            chars,
            pages,
            lookups,
        };
        let slot = match known {
            Some(slot) => {
                self.unlink(slot);
                slot
            }
            None => self.free.pop().unwrap_or_else(|| {
                self.segments.push(None);
                (self.segments.len() - 1) as u32
            }),
        };
        self.by_uid.insert(segment.uid.clone(), slot);
        self.segments[slot as usize] = Some(segment);
        self.link(slot);
        Ok(())
    }

    fn segment(&self, slot: u32) -> &Segment {
        live(&self.segments, slot)
    }

    /// 把一段登记进它所属的格子 / 会话组 / 查词组（只挂上、记脏，不重算）。
    fn link(&mut self, slot: u32) {
        self.dirty.segments.insert(slot);
        let s = live(&self.segments, slot);
        if s.lookups > 0 {
            let key = lookup_key(&self.strings, s);
            self.lookups
                .entry(key.clone())
                .or_insert_with(|| LookupCell {
                    members: Vec::new(),
                    total: LookupTotal {
                        kind: s.kind,
                        key: s.key,
                        title: s.title,
                        date_key: s.date_key,
                        lookups: 0,
                    },
                })
                .members
                .push(slot);
            self.dirty.lookups.insert(key);
        }
        if s.is_zero() {
            return;
        }
        let key = s.cell_key();
        let cell = match self.cell_of.get(&key) {
            Some(&i) => i,
            None => {
                let fresh = Cell {
                    key,
                    members: Vec::new(),
                    fact: Fact {
                        kind: s.kind,
                        key: s.key,
                        title: s.title,
                        format: s.format,
                        date_key: s.date_key,
                        hour: s.hour,
                        ms: 0,
                        chars: 0,
                        pages: 0,
                        last_active: 0,
                    },
                    order: None,
                };
                let i = match self.free_cells.pop() {
                    Some(i) => {
                        self.cells[i as usize] = fresh;
                        i
                    }
                    None => {
                        self.cells.push(fresh);
                        (self.cells.len() - 1) as u32
                    }
                };
                self.cell_of.insert(key, i);
                i
            }
        };
        self.cells[cell as usize].members.push(slot);
        self.dirty.cells.insert(cell);
        if s.kind == self.c.game {
            self.game_segments.entry(s.key).or_default().push(slot);
            self.dirty.games.insert(s.key);
        } else {
            let key = s.run_key();
            self.runs.entry(key).or_default().members.push(slot);
            self.dirty.runs.insert(key);
        }
    }

    /// [Self::link] 的逆操作（段的旧内容还在槽里时调）。
    fn unlink(&mut self, slot: u32) {
        self.dirty.segments.insert(slot);
        let s = live(&self.segments, slot);
        if s.lookups > 0 {
            let key = lookup_key(&self.strings, s);
            if let Some(cell) = self.lookups.get_mut(&key) {
                cell.members.retain(|&m| m != slot);
            }
            self.dirty.lookups.insert(key);
        }
        if s.is_zero() {
            return;
        }
        if let Some(&i) = self.cell_of.get(&s.cell_key()) {
            self.cells[i as usize].members.retain(|&m| m != slot);
            self.dirty.cells.insert(i);
        }
        if s.kind == self.c.game {
            if let Some(members) = self.game_segments.get_mut(&s.key) {
                members.retain(|&m| m != slot);
            }
            self.dirty.games.insert(s.key);
        } else {
            let key = s.run_key();
            if let Some(run) = self.runs.get_mut(&key) {
                run.members.retain(|&m| m != slot);
            }
            self.dirty.runs.insert(key);
        }
    }

    // ── 重算被碰到的部分 ─────────────────────────────────────────────

    fn settle(&mut self) {
        let dirty = std::mem::take(&mut self.dirty);
        if dirty.legacy {
            self.derive_legacy();
        }
        // 每一种有序登记都先把被碰到的旧位置全撤下，再放新位置：一段换了格子 / 换了组而起始时刻
        // 没变时，新旧两处用的是同一个位置，交错着做会把刚放上的又撤掉。
        for &i in &dirty.cells {
            if let Some(old) = self.cells[i as usize].order.take() {
                self.cell_order.remove(&old);
            }
        }
        for &i in &dirty.cells {
            self.settle_cell(i);
        }
        for key in &dirty.lookups {
            self.settle_lookup(key);
        }
        let mut old = OldSessions::new();
        for key in &dirty.runs {
            if let Some(run) = self.runs.get_mut(key) {
                take_sessions(&mut self.run_order, run.sessions.drain(..), &mut old);
            }
        }
        for key in &dirty.runs {
            self.settle_run(*key, &mut old, &dirty.segments);
        }
        for game in &dirty.games {
            if let Some(members) = self.game_segments.get_mut(game) {
                sort_members(&self.segments, members);
                if members.is_empty() {
                    self.game_segments.remove(game);
                }
            }
        }
        let limits: Vec<i64> = self.layers.keys().copied().collect();
        for limit in limits {
            let mut layer = self.layers.remove(&limit).expect("listed above");
            if dirty.all_games {
                self.rebuild_layer(&mut layer, limit, &dirty.segments);
            } else {
                self.settle_games(&mut layer, &dirty.games, &dirty.segments);
            }
            self.layers.insert(limit, layer);
        }
    }

    fn settle_cell(&mut self, index: u32) {
        let cell = &mut self.cells[index as usize];
        sort_members(&self.segments, &mut cell.members);
        if cell.members.is_empty() {
            self.cell_of.remove(&cell.key);
            self.free_cells.push(index);
            return;
        }
        let order = live(&self.segments, cell.members[0]).order();
        self.cell_order.insert(order.clone(), index);
        cell.order = Some(order);
        let f = &mut cell.fact;
        (f.ms, f.chars, f.pages, f.last_active) = (0, 0, 0, i64::MIN);
        for &m in &cell.members {
            let s = live(&self.segments, m);
            f.ms = f.ms.wrapping_add(s.ms);
            f.chars = f.chars.wrapping_add(s.chars);
            f.pages = f.pages.wrapping_add(s.pages);
            f.last_active = f.last_active.max(s.end_at);
        }
    }

    fn settle_lookup(&mut self, key: &LookupKey) {
        let Some(cell) = self.lookups.get_mut(key) else {
            return;
        };
        if cell.members.is_empty() {
            self.lookups.remove(key);
            return;
        }
        let mut title: Option<Id> = None;
        cell.total.lookups = 0;
        for &m in &cell.members {
            let s = live(&self.segments, m);
            cell.total.lookups = cell.total.lookups.wrapping_add(s.lookups);
            // 与 SQL `MAX(title)`（BINARY = 按码点）同一口径。
            if title.is_none_or(|t| {
                code_points(self.strings.get(s.title)).gt(code_points(self.strings.get(t)))
            }) {
                title = Some(s.title);
            }
        }
        cell.total.title = title.unwrap_or(self.c.empty);
    }

    /// 一个（设备, 域, 媒体）的会话：整组重新归并（组内是一次线性扫描），内容没变的会话沿用
    /// 原对象，于是快照差异只含真的变了的那几次。
    fn settle_run(&mut self, key: RunKey, old: &mut OldSessions, changed: &HashSet<u32>) {
        let Some(run) = self.runs.get_mut(&key) else {
            return;
        };
        sort_members(&self.segments, &mut run.members);
        if run.members.is_empty() {
            self.runs.remove(&key);
            return;
        }
        for session in split_sessions(&self.segments, self.c.empty, self.gap_ms, &run.members) {
            let order = session_order(&self.segments, &session);
            let shared = reuse(old, &order, session, changed);
            run.sessions.push(order.clone());
            self.run_order.insert(order, shared);
        }
    }

    fn rebuild_layer(&self, layer: &mut GameLayer, limit: i64, changed: &HashSet<u32>) {
        let take = usize::try_from(limit).unwrap_or(0);
        layer.recent = self.game_sessions.iter().take(take).copied().collect();
        layer.window_start = layer.recent.iter().map(|g| g.start_ms).min();
        let games: HashSet<Id> = layer
            .by_game
            .keys()
            .chain(self.game_segments.keys())
            .copied()
            .chain(layer.recent.iter().map(|g| g.game))
            .collect();
        self.settle_games(layer, &games, changed);
    }

    fn settle_games(&self, layer: &mut GameLayer, games: &HashSet<Id>, changed: &HashSet<u32>) {
        let mut old = OldSessions::new();
        for game in games {
            let orders = layer.by_game.remove(game).unwrap_or_default();
            take_sessions(&mut layer.order, orders.into_iter(), &mut old);
        }
        for &game in games {
            self.settle_game(layer, game, &mut old, changed);
        }
    }

    /// 一个游戏的会话。骨架一行一会话，吸收区间相交的同游戏段；其余段按设备归并。
    fn settle_game(
        &self,
        layer: &mut GameLayer,
        game: Id,
        old: &mut OldSessions,
        changed: &HashSet<u32>,
    ) {
        let none: Vec<u32> = Vec::new();
        let members = self.game_segments.get(&game).unwrap_or(&none);
        // 前缀最大结束时刻：起点有序，再加它就能二分出「可能相交」的那一截。
        let mut max_end: Vec<i64> = Vec::with_capacity(members.len());
        for &m in members {
            let end = self.segment(m).end_at;
            max_end.push(max_end.last().map_or(end, |&p| p.max(end)));
        }
        let mut absorbed: HashSet<u32> = HashSet::new();
        let mut out: Vec<Session> = Vec::new();
        for g in layer.recent.iter().filter(|g| g.game == game) {
            let from = max_end.partition_point(|&end| end <= g.start_ms);
            let to = members.partition_point(|&m| self.segment(m).start_at < g.end_ms);
            let hits: Vec<u32> = members
                .get(from..to)
                .unwrap_or_default()
                .iter()
                .copied()
                .filter(|&m| self.segment(m).end_at > g.start_ms)
                .collect();
            absorbed.extend(&hits);
            let first = hits.first().map(|&m| self.segment(m));
            out.push(Session {
                kind: self.c.game,
                key: game,
                title: self
                    .game_name(game)
                    .unwrap_or_else(|| first.map_or(self.c.empty, |s| s.title)),
                format: self.c.empty,
                device: match first {
                    Some(s) if g.device == self.c.empty => s.device,
                    _ => g.device,
                },
                start_at: g.start_ms,
                end_at: g.end_ms,
                ms: g.seconds.wrapping_mul(1000),
                chars: hits
                    .iter()
                    .fold(0, |sum, &m| sum.wrapping_add(self.segment(m).chars)),
                pages: 0,
                segments: hits,
                game_session: Some(g.id),
            });
        }
        // 骨架窗口之外的游戏段不做会话（没有骨架行，做出来是 0 分钟的孤儿会话）。
        let mut by_device: HashMap<Id, Vec<u32>> = HashMap::new();
        for &m in members {
            let s = self.segment(m);
            if absorbed.contains(&m) || layer.window_start.is_some_and(|w| s.start_at < w) {
                continue;
            }
            by_device.entry(s.device).or_default().push(m);
        }
        for rest in by_device.values() {
            out.extend(split_sessions(
                &self.segments,
                self.c.empty,
                self.gap_ms,
                rest,
            ));
        }
        if out.is_empty() {
            return;
        }
        let mut orders: Vec<SessionOrder> = Vec::with_capacity(out.len());
        for session in out {
            let order = session_order(&self.segments, &session);
            let shared = reuse(old, &order, session, changed);
            orders.push(order.clone());
            layer.order.insert(order, shared);
        }
        layer.by_game.insert(game, orders);
    }

    /// 库内显示名优先，已从库移除的游戏回落会话行上的快照名。
    fn game_name(&self, game: Id) -> Option<Id> {
        self.game_names
            .get(&game)
            .or_else(|| self.game_titles.get(&game))
            .copied()
    }

    /// v92 前的四张投影表 + 游玩日时长 + legacy 游戏字数（都是小表，整份重算）。
    fn derive_legacy(&mut self) {
        let c = self.c;
        let blank = Fact {
            kind: c.empty,
            key: c.empty,
            title: c.empty,
            format: c.empty,
            date_key: c.empty,
            hour: -1,
            ms: 0,
            chars: 0,
            pages: 0,
            last_active: 0,
        };
        // BUG-2216：库里恰好一本叫这个名字才反查（同名 ≥2 本不贴给任意一本）。
        let mut by_title: HashMap<Id, Option<(Id, Id)>> = HashMap::new();
        for &(title, key, format) in &self.epubs {
            by_title
                .entry(title)
                .and_modify(|e| *e = None)
                .or_insert(Some((key, format)));
        }
        let mut daily: Vec<Fact> = Vec::new();
        for &(title, date_key, [ms, chars, pages, last_active]) in &self.reading {
            let (key, format) = by_title
                .get(&title)
                .copied()
                .flatten()
                .unwrap_or((c.empty, c.empty));
            daily.push(Fact {
                kind: c.book,
                key,
                title,
                format,
                date_key,
                ms,
                chars,
                pages,
                last_active,
                ..blank
            });
        }
        for &(key, title, date_key, [ms, chars, last_active]) in &self.watch {
            daily.push(Fact {
                kind: c.video,
                key,
                title,
                date_key,
                ms,
                chars,
                last_active,
                ..blank
            });
        }
        // 游戏时长真相源 galgame_sessions：按 (game, day) 进日面；title 只带已移除游戏的快照名。
        for &(key, date_key, seconds) in &self.game_daily {
            daily.push(Fact {
                kind: c.game,
                key,
                title: self.game_titles.get(&key).copied().unwrap_or(c.empty),
                date_key,
                ms: seconds.wrapping_mul(1000),
                ..blank
            });
        }
        // legacy 游戏活动行：只取 hook 字数（时长真相源是 galgame_sessions，取了就双计）。
        for &(key, title, date_key, [chars, last_active]) in &self.game_activity {
            if chars > 0 {
                daily.push(Fact {
                    kind: c.game,
                    key,
                    title,
                    date_key,
                    chars,
                    last_active,
                    ..blank
                });
            }
        }
        // legacy 小时行（无身份、无 title）。
        let mut hourly: Vec<Fact> = Vec::new();
        for &(format, date_key, [hour, ms]) in &self.reading_hourly {
            hourly.push(Fact {
                kind: c.book,
                format,
                date_key,
                hour,
                ms,
                ..blank
            });
        }
        for &(date_key, [hour, ms]) in &self.video_hourly {
            hourly.push(Fact {
                kind: c.video,
                date_key,
                hour,
                ms,
                ..blank
            });
        }
        self.legacy_daily = daily;
        self.legacy_hourly = hourly;
    }

    // ── 快照 ─────────────────────────────────────────────────────────

    /// 按请求拼一份快照；调用方手里那份（`base`）就是上次交给它的，就只交差异。
    pub(super) fn view(&mut self, r: &mut Reader<'_>) -> Result<Vec<u8>, BadInput> {
        let request = self.parse_view(r)?;
        let params = request.params;
        if !self.layers.contains_key(&params.skeleton_limit)
            && self.covers(params.kind, self.c.game)
        {
            let mut layer = GameLayer::default();
            self.rebuild_layer(&mut layer, params.skeleton_limit, &HashSet::new());
            self.layers.insert(params.skeleton_limit, layer);
        }
        let (lists, hourly_from) = self.lists(&request);

        let base = self
            .slots
            .iter()
            .position(|s| s.params == params)
            .map(|i| self.slots.remove(i))
            .filter(|s| s.generation == request.base);
        self.generation += 1;
        let empty = Lists::default();
        let old = base.as_ref().map_or(&empty, |s| &s.lists);

        let mut w = Writer::new(&self.strings);
        w.int(self.generation);
        w.int(i64::from(base.is_some()));
        w.int(hourly_from as i64);
        write_list(&mut w, &old.daily, &lists.daily, Writer::fact);
        write_list(
            &mut w,
            &old.legacy_hourly,
            &lists.legacy_hourly,
            Writer::fact,
        );
        write_list(&mut w, &old.sessions, &lists.sessions, |w, s| {
            self.write_session(w, &s.0)
        });
        write_list(&mut w, &old.days, &lists.days, Writer::day);
        write_list(&mut w, &old.book_days, &lists.book_days, Writer::day);
        write_list(&mut w, &old.activity, &lists.activity, Writer::activity);
        write_list(&mut w, &old.lookups, &lists.lookups, Writer::lookup);
        let bytes = w.finish()?;

        if self.slots.len() >= MAX_SLOTS {
            self.slots.remove(0);
        }
        self.slots.push(Slot {
            params,
            generation: self.generation,
            lists,
        });
        // 没有快照再用的骨架条数不留着跟着重算。
        let used: HashSet<i64> = self.slots.iter().map(|s| s.params.skeleton_limit).collect();
        self.layers.retain(|limit, _| used.contains(limit));
        Ok(bytes)
    }

    fn parse_view(&mut self, r: &mut Reader<'_>) -> Result<ViewRequest, BadInput> {
        let [
            version,
            activity_limit,
            skeleton_limit,
            lookups,
            base,
            legacy_token,
        ] = r.ints()?;
        if version != INPUT_VERSION {
            return Err(BadInput);
        }
        let kind = self.str(r)?;
        let n = r.count()?;
        let mut reviews = Vec::new();
        for _ in 0..n {
            reviews.push(r.ints()?);
        }
        let n = r.count()?;
        let mut legacy_ts = Vec::new();
        for _ in 0..n {
            legacy_ts.push(r.int()?);
        }
        if !r.at_end() {
            return Err(BadInput);
        }
        Ok(ViewRequest {
            params: SlotParams {
                kind: (kind != self.c.empty).then_some(kind),
                activity_limit: activity_limit.max(0),
                skeleton_limit: skeleton_limit.max(0),
                lookups: lookups != 0,
            },
            base,
            legacy_token,
            reviews,
            legacy_ts,
        })
    }

    fn covers(&self, only: Option<Id>, kind: Id) -> bool {
        only.is_none_or(|k| k == kind)
    }

    /// 各面的当前内容；第二个值是日面里从第几条起与小时面共用。
    fn lists(&mut self, request: &ViewRequest) -> (Lists, usize) {
        let only = request.params.kind;
        let review_days: Vec<Id> = request
            .reviews
            .iter()
            .map(|&[day, ..]| self.strings.intern_str(&calendar_day_key(day)))
            .collect();
        let wanted = |f: &Fact| only.is_none_or(|k| k == f.kind);
        let mut daily: Vec<Fact> = self
            .legacy_daily
            .iter()
            .copied()
            .filter(|f| wanted(f))
            .collect();
        let hourly_from = daily.len();
        daily.extend(
            self.cell_order
                .values()
                .map(|&i| self.cells[i as usize].fact)
                .filter(|f| wanted(f)),
        );
        // SRS 复习：一条 (统计日, 小时) 一行；时长 0 的格子不出。
        for (i, &[_, hour, ms, last_active]) in request.reviews.iter().enumerate() {
            if ms > 0 {
                daily.push(Fact {
                    kind: self.c.review,
                    key: self.c.review_key,
                    title: self.c.empty,
                    format: self.c.empty,
                    date_key: review_days[i],
                    hour,
                    ms,
                    chars: 0,
                    pages: 0,
                    last_active,
                });
            }
        }
        let layer = self.layers.get(&request.params.skeleton_limit);
        let games = layer
            .filter(|_| self.covers(only, self.c.game))
            .map(|l| &l.order);
        let sessions = merged_sessions(&self.run_order, games)
            .filter(|s| only.is_none_or(|k| k == s.kind))
            .map(|s| SharedSession(s.clone()))
            .collect();
        let lists = Lists {
            days: self.day_totals(&daily, None),
            book_days: self.day_totals(&daily, Some(self.c.book)),
            legacy_hourly: self
                .legacy_hourly
                .iter()
                .copied()
                .filter(|f| wanted(f))
                .collect(),
            activity: self.activity(request),
            lookups: if request.params.lookups {
                self.lookups.values().map(|c| c.total).collect()
            } else {
                Vec::new()
            },
            sessions,
            daily,
        };
        (lists, hourly_from)
    }

    /// 按 dateKey 求和（首次出现顺序），[only] 非空时只算该域。
    fn day_totals(&self, daily: &[Fact], only: Option<Id>) -> Vec<DayTotal> {
        const NONE: u32 = u32::MAX;
        let mut index: Vec<u32> = vec![NONE; self.strings.list.len()];
        let mut out: Vec<DayTotal> = Vec::new();
        for f in daily.iter().filter(|f| only.is_none_or(|k| k == f.kind)) {
            let at = &mut index[f.date_key as usize];
            if *at == NONE {
                *at = out.len() as u32;
                out.push(DayTotal {
                    date_key: f.date_key,
                    chars: 0,
                    ms: 0,
                });
            }
            let total = &mut out[*at as usize];
            total.chars = total.chars.wrapping_add(f.chars);
            total.ms = total.ms.wrapping_add(f.ms);
        }
        out
    }

    /// 活动流：legacy 行 ∪ 非零段 ∪ 游玩会话骨架，按时刻倒序截到上限。
    ///
    /// 只留最靠前的 N 条（小顶堆）。非游戏段沿会话流（结束时刻倒序）往回取，某次会话的结束
    /// 时刻已经排不进前 N 就停：它与更早的会话里没有更晚的段。
    fn activity(&self, request: &ViewRequest) -> Vec<Activity> {
        let limit = usize::try_from(request.params.activity_limit).unwrap_or(0);
        if limit == 0 {
            return Vec::new();
        }
        let only = request.params.kind;
        let mut top: BinaryHeap<Reverse<ActivityOrder>> = BinaryHeap::new();
        let push = |top: &mut BinaryHeap<Reverse<ActivityOrder>>, o: ActivityOrder| {
            top.push(Reverse(o));
            if top.len() > limit {
                top.pop();
            }
        };
        for (i, &at) in request.legacy_ts.iter().enumerate() {
            push(
                &mut top,
                ActivityOrder {
                    at,
                    source: ActivityRef::Legacy(Reverse(i)),
                },
            );
        }
        let segment = |slot: u32| {
            let s = self.segment(slot);
            ActivityOrder {
                at: s.end_at,
                source: ActivityRef::Segment(s.order(), slot),
            }
        };
        if self.covers(only, self.c.game) {
            if let Some(layer) = self.layers.get(&request.params.skeleton_limit) {
                for (i, g) in layer.recent.iter().enumerate() {
                    push(
                        &mut top,
                        ActivityOrder {
                            at: g.end_ms,
                            source: ActivityRef::Game(g.id, i),
                        },
                    );
                }
            }
            for &m in self.game_segments.values().flatten() {
                push(&mut top, segment(m));
            }
        }
        for s in self.run_order.values() {
            if top.len() == limit && top.peek().is_some_and(|Reverse(o)| s.end_at < o.at) {
                break;
            }
            if only.is_none_or(|k| k == s.kind) {
                for &m in &s.segments {
                    push(&mut top, segment(m));
                }
            }
        }
        // 倒着取 = 从最靠前的开始。
        let recent = self.layers.get(&request.params.skeleton_limit);
        top.into_sorted_vec()
            .into_iter()
            .map(|Reverse(o)| match o.source {
                ActivityRef::Legacy(Reverse(i)) => Activity::Legacy {
                    token: request.legacy_token,
                    index: i as i64,
                },
                ActivityRef::Segment(_, slot) => {
                    let s = self.segment(slot);
                    Activity::Segment {
                        kind: s.kind,
                        key: s.key,
                        title: s.title,
                        date_key: s.date_key,
                        at: s.end_at,
                        ms: s.ms,
                        chars: s.chars,
                    }
                }
                ActivityRef::Game(_, i) => {
                    let g = &recent.expect("game rows come from this layer").recent[i];
                    Activity::Game {
                        key: g.game,
                        title: self.game_name(g.game).unwrap_or(self.c.empty),
                        date_key: g.date_key,
                        at: g.end_ms,
                        ms: g.seconds.wrapping_mul(1000),
                    }
                }
            })
            .collect()
    }

    fn write_session(&self, w: &mut Writer<'_>, s: &Session) {
        for id in [s.kind, s.key, s.title, s.format, s.device] {
            w.id(id);
        }
        for v in [s.start_at, s.end_at, s.ms, s.chars, s.pages] {
            w.int(v);
        }
        match s.game_session {
            Some(id) => {
                w.int(1);
                w.int(id);
            }
            None => w.int(-1),
        }
        w.int(s.segments.len() as i64);
        for &m in &s.segments {
            w.text(&self.segment(m).uid);
        }
    }
}

/// 活动流的先后（大 = 靠前）：时刻，并列时 legacy 行 > 游玩会话 > 段，各自再按内容定死。
#[derive(PartialEq, Eq, PartialOrd, Ord)]
struct ActivityOrder {
    at: i64,
    source: ActivityRef,
}

#[derive(PartialEq, Eq, PartialOrd, Ord)]
enum ActivityRef {
    Segment(SegmentOrder, u32),
    Game(i64, usize),
    Legacy(Reverse<usize>),
}

fn live(segments: &[Option<Segment>], slot: u32) -> &Segment {
    segments[slot as usize]
        .as_ref()
        .expect("linked slot is live")
}

fn sort_members(segments: &[Option<Segment>], members: &mut [u32]) {
    members.sort_by(|&a, &b| {
        let (x, y) = (live(segments, a), live(segments, b));
        x.start_at.cmp(&y.start_at).then_with(|| x.uid.cmp(&y.uid))
    });
}

fn lookup_key(strings: &Strings, s: &Segment) -> LookupKey {
    let shared = |id: Id| strings.list[id as usize].clone();
    LookupKey {
        kind: shared(s.kind),
        key: shared(s.key),
        date_key: shared(s.date_key),
    }
}

fn code_points(s: &[u16]) -> impl Iterator<Item = u32> + '_ {
    char::decode_utf16(s.iter().copied()).map(|c| match c {
        Ok(c) => c as u32,
        Err(e) => u32::from(e.unpaired_surrogate()),
    })
}

/// 有序的同组段按「与已归并部分的结束时刻间隔 ≤ gap」切成会话。
fn split_sessions(
    segments: &[Option<Segment>],
    empty: Id,
    gap_ms: i64,
    members: &[u32],
) -> Vec<Session> {
    let mut out: Vec<Session> = Vec::new();
    for &m in members {
        let s = live(segments, m);
        let joins = out
            .last()
            .is_some_and(|r| s.start_at.wrapping_sub(r.end_at) <= gap_ms);
        if !joins {
            out.push(Session {
                kind: s.kind,
                key: s.key,
                title: empty,
                format: s.format,
                device: s.device,
                start_at: s.start_at,
                end_at: s.end_at,
                ms: 0,
                chars: 0,
                pages: 0,
                segments: Vec::new(),
                game_session: None,
            });
        }
        let r = out.last_mut().expect("pushed above");
        r.end_at = r.end_at.max(s.end_at);
        r.ms = r.ms.wrapping_add(s.ms);
        r.chars = r.chars.wrapping_add(s.chars);
        r.pages = r.pages.wrapping_add(s.pages);
        r.segments.push(m);
        // 最新一段的 title 快照最接近当前显示名。
        if s.title != empty {
            r.title = s.title;
        }
    }
    out
}

fn session_order(segments: &[Option<Segment>], s: &Session) -> SessionOrder {
    SessionOrder {
        end_at: Reverse(s.end_at),
        start_at: Reverse(s.start_at),
        game_session: s.game_session,
        first: match s.game_session {
            Some(_) => None,
            None => s.segments.first().map(|&m| live(segments, m).uid.clone()),
        },
    }
}

fn take_sessions(
    from: &mut Sessions,
    orders: impl Iterator<Item = SessionOrder>,
    into: &mut OldSessions,
) {
    for order in orders {
        if let Some(s) = from.remove(&order) {
            into.insert(order, s);
        }
    }
}

/// 内容与旧的相同、且没有一段在这一批里动过，就沿用旧对象（对象身份 = 快照差异的判据）。
fn reuse(
    old: &mut OldSessions,
    order: &SessionOrder,
    session: Session,
    changed: &HashSet<u32>,
) -> Arc<Session> {
    match old.remove(order) {
        Some(s) if *s == session && !session.segments.iter().any(|m| changed.contains(m)) => s,
        _ => Arc::new(session),
    }
}

/// 两份各自有序的会话流合成一份。
fn merged_sessions<'a>(
    runs: &'a Sessions,
    games: Option<&'a Sessions>,
) -> impl Iterator<Item = &'a Arc<Session>> {
    let mut a = runs.iter().peekable();
    let mut b = games.into_iter().flatten().peekable();
    std::iter::from_fn(move || {
        let from_a = match (a.peek(), b.peek()) {
            (Some((x, _)), Some((y, _))) => x.cmp(y) != Ordering::Greater,
            (x, _) => x.is_some(),
        };
        if from_a { a.next() } else { b.next() }.map(|(_, s)| s)
    })
}

/// 把 [new] 写成「旧表里的一截」与「新行」交替的若干段。
fn write_list<'s, T: Eq + Hash>(
    w: &mut Writer<'s>,
    old: &[T],
    new: &[T],
    mut item: impl FnMut(&mut Writer<'s>, &T),
) {
    let parts = diff(old, new);
    w.int(new.len() as i64);
    w.int(parts.len() as i64);
    let mut at = 0usize;
    for (from, len) in parts {
        w.int(from.map_or(-1, |i| i as i64));
        w.int(len as i64);
        if from.is_none() {
            for v in &new[at..at + len] {
                item(w, v);
            }
        }
        at += len;
    }
}

/// [new] = 依次拼接各段；`(Some(i), n)` 取 `old[i..i + n]`，`(None, n)` 是 n 条新行。
pub(super) fn diff<T: Eq + Hash>(old: &[T], new: &[T]) -> Vec<(Option<usize>, usize)> {
    let head = old.iter().zip(new).take_while(|(a, b)| a == b).count();
    let tail = old[head..]
        .iter()
        .rev()
        .zip(new[head..].iter().rev())
        .take_while(|(a, b)| a == b)
        .count();
    let old_mid = &old[head..old.len() - tail];
    let at: HashMap<&T, usize> = old_mid
        .iter()
        .enumerate()
        .map(|(i, v)| (v, head + i))
        .collect();
    let mut parts: Vec<(Option<usize>, usize)> = Vec::new();
    let mut add = |from: Option<usize>, len: usize| {
        if len == 0 {
            return;
        }
        if let Some((last, n)) = parts.last_mut() {
            let continues = match (*last, from) {
                (Some(a), Some(b)) => a + *n == b,
                (None, None) => true,
                _ => false,
            };
            if continues {
                *n += len;
                return;
            }
        }
        parts.push((from, len));
    };
    add(Some(0), head);
    for v in &new[head..new.len() - tail] {
        add(at.get(v).copied(), 1);
    }
    add(Some(old.len() - tail), tail);
    parts
}
