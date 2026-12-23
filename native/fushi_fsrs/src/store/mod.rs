//! SRS 事件库：Rust 独占的 `srs.db`（docs/specs/2026-10-23-srs-rust-store.md）。
//!
//! 一条写连接（在一把 Mutex 里）+ 两个只读连接池：写命令 = 写连接上的一个事务（这把锁就是 SRS 的写锁），
//! 读命令从内核读连接池（[SrsCore::reader]）借一条连接、在它的 WAL 快照上读，不被长写挡住、读命令之间也不排队
//! （全库统计读着时复习排队照常，BUG-4298）；Dart 查询道发来的只读查询命令（`read`，store/reads.rs）走它自己的
//! 只读连接池（[SrsCore::read_query]），两边互不占用（store/read_pool.rs）。对象可以从任意线程 / isolate 调用。
//!
//! 一次命令 panic（FFI 接成 -100）之后库自行恢复，不需要重开（BUG-4297）：持着的连接锁被毒化，下一个取这把锁的
//! 调用先把连接恢复到命令之间应有的状态再清掉毒化标记（[lock_recovering]）——写连接上整笔回滚 panic 留下的事务
//! （[SrsCore::recover_writer]），读连接结束停在半路的读事务，内存缓存丢掉重建。
//!
//! 关闭（[SrsCore::close]）与在途调用互斥：它先关两个读连接池、再拿写锁丢掉写连接，所以会等别的线程手上
//! 的命令跑完；之后的命令（含另开旁路连接的 [SrsCore::wal_checkpoint]）一律报「已关闭」。还开着的旁路连接
//! （[SideConnection]）一并关掉：在途的那次操作跑完后连接随即关掉——close 返回时
//! 本对象打开过的 srs.db 连接一条不剩（Windows 下关库后文件可删可改名）。C ABI 的句柄是
//! 句柄表里的编号、调用期间握一份 `Arc`（见 [ffi]），结构体在最后一份引用放掉时释放。
//!
//! 只打开 `srs.db`、它的备份快照副本或自己生成的临时文件；绝不打开主库 `fushi.db`（同一进程里
//! Drift 那份 SQLite 与这里自带的一份同开一个文件，会在 POSIX 平台上互相清掉文件锁）。

pub(crate) mod binding;
pub(crate) mod browse;
pub mod bulk;
pub(crate) mod cache_rev;
pub(crate) mod caches;
pub(crate) mod compact;
pub(crate) mod due_cost;
pub mod ffi;
pub mod gen4;
pub(crate) mod ids;
#[cfg(test)]
mod kernel_reads_tests;
pub(crate) mod legacy3;
pub(crate) mod legacy_clock;
pub(crate) mod local_state;
pub(crate) mod media_gc;
mod mem_budget;
#[cfg(test)]
mod panic_recovery_tests;
mod prof;
mod profile_data;
mod projections;
#[cfg(test)]
mod projections_scan_tests;
pub(crate) mod queue;
mod read_pool;
pub(crate) mod reads;
mod refresh;
pub(crate) mod repr_rewrite;
pub mod rows;
pub mod schema;
pub(crate) mod seal;
pub(crate) mod series;
pub(crate) mod slim;
pub(crate) mod stats;
pub mod study;
pub mod sync2;

use std::ops::{Deref, DerefMut};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::Duration;

use rusqlite::types::Value;
#[cfg(any(test, feature = "raw_sql"))]
use rusqlite::types::ValueRef;
use rusqlite::{Connection, OpenFlags};

/// 协议 3 库里「协议 1 主库表已搬进来」的标记（`srs_meta`）。
const LEGACY_KEY: &str = "legacy_import";

/// 已关闭的库上任何命令的错误文本（Dart 侧按它认「已关闭」）。
pub(crate) const CLOSED: &str = "srs store is closed";

/// 这个库没编进测试专用的原始 SQL 通道（cargo feature `raw_sql`，见 Cargo.toml）：`ffsrs_store_exec` mode 4 / 5 与
/// `ffsrs_store_exec_batch` 报这个错误、不执行、不取写锁。发布 / 随包构建都是这样；Dart 同文（`kSrsRawSqlAbsent`）。
pub const RAW_SQL_ABSENT: &str =
    "srs: the raw SQL channel is not built into this library (cargo feature raw_sql)";

/// 备份快照的目标卷空间不够（[SrsCore::snapshot_into]）：错误文本前缀，后面是 `{"need","free"}`。
pub const SNAPSHOT_NO_SPACE: &str = "srs.db snapshot needs more free disk space: ";

pub struct SrsCore {
    // 字段按声明顺序析构：只读连接先关，写连接最后关。最后一个关闭的连接负责把 WAL 并回主文件
    // 并删掉 -wal；只读连接做不了，让它最后关会把整段 WAL 留在磁盘上（拷库 / 换库时丢数据）。
    // `None` = 已关闭（[SrsCore::close]）。
    /// 内核只读命令的只读连接池（[SrsCore::reader] / [SrsCore::read_visible]）：并发的读命令各借一条，一条全库长读
    /// 不挡复习排队（BUG-4298）。不与 [SrsCore::query_readers] 合用：Dart 查询道的 worker 数等于那个池的上限，几条
    /// 长读（同步冲突扫描）就能把它借满，复习排队若去那里等连接就又排在长读后面。
    /// 两个池都只在测试构建里有（G7-6）：生产构建的协议 3 内核只跑冻结命令，全走写连接，不留用不到的常驻读连接。
    #[cfg(test)]
    readers: read_pool::ReadPool,
    /// 查询道专用的只读连接池（[SrsCore::read_query]：Dart 发来的只读查询命令 `read` / `read_lib`，store/reads.rs）。
    #[cfg(test)]
    query_readers: read_pool::ReadPool,
    writer: Mutex<Option<Connection>>,
    /// 旧库搬迁的事务开着（写连接上挂着一个 BEGIN）：别的写命令一律拒绝。写连接上唯一能跨调用留着的事务——
    /// 其余写入都是一次调用里提交或回滚的内核命令（Dart 没有别的入口能在写连接上开事务）。
    legacy_open: AtomicBool,
    /// 库文件路径（[SrsCore::wal_checkpoint] 另开旁路连接用）。
    path: PathBuf,
    /// 开过的旁路连接（弱引用）：[SrsCore::close] 逐个关掉还开着的。只在借着一条内核读连接时登记，close
    /// 先关内核读连接池（等借出的放回），所以不会漏掉一条正在开的。
    side_conns: Mutex<Vec<Weak<SideConnection>>>,
    /// 分批收段的阶段（[sync2::transport::IngestPhase]：没有 / 会话开着 / 收尾刷缓存中）。只经
    /// [SrsCore::set_ingest_phase] 转换。换代后收段会话只在测试构建里编（G7-6），生产构建没有这个阶段。
    #[cfg(test)]
    ingest: Mutex<sync2::transport::IngestPhase>,
    /// 有写入在等写锁，正在投的收段那一片尽快收：等在内核写锁上的线程数（[SrsCore::writer] 记）+ Dart 侧排队置的
    /// 请求（[SrsCore::sync2_ingest_yield]）。
    ingest_yield: sync2::transport::YieldSignal,
    /// [SrsCore] `ingest` 不是 `Idle` 时为真：写连接放回时不还页缓存（[trim_idle_cache]），每 150 ms 一片的投递与
    /// 收尾的各块就不反复从盘上读回同一批索引页。它只是阶段的无锁镜像（写连接守卫析构时不能去拿会话锁），只由
    /// [SrsCore::set_ingest_phase] 与阶段一起写，不单独置位；会话怎么结束（收尾刷完、出错作废、Dart 收手发
    /// `ingest_end`、删 profile）页缓存就随之放掉，不靠下一轮碰巧收尾。
    ingest_holds_cache: AtomicBool,
    /// Dart 的批量写入（`bulkWrites`：导入包、大批改写）进行中：写连接放回时不还页缓存，批与批之间不从盘上重读同一批
    /// 索引页。它是 [SrsCore] `bulk` 深度的无锁镜像（写连接守卫析构时不能去拿那把锁），只由 [SrsCore::bulk_begin] /
    /// [SrsCore::bulk_end] 与深度一起写。结束后下一次放回照常收回。
    bulk_holds_cache: AtomicBool,
    /// 批量写入的嵌套深度与要恢复的写连接 `wal_autocheckpoint`（`bulk_cache` 命令，[SrsCore::bulk_begin]）。按库计数：
    /// 几个 profile 的副本共用这一个写连接，只有最外层改 / 恢复阈值。
    #[cfg(test)]
    bulk: Mutex<BulkDepth>,
    /// 各 profile 的缓存配置（内置笔记类型的代码默认值、默认牌组：只有 Dart 知道），Dart 每次打开副本时发
    /// `cache_config_set` 注册（store/cache_rev.rs）。只在内存：库重开（覆盖恢复会重开）就没了，所以每次打开都注册。
    /// 投影命令带了 `caches` 的以带来的为准，没带的用这里注册的。
    cache_configs: Mutex<std::collections::HashMap<String, Arc<caches::CacheConfig>>>,
    /// 写连接页缓存上限的自适应状态（store/mem_budget.rs）：取写连接时按可用内存重算。
    writer_cache: Mutex<mem_budget::WriterCache>,
    /// 库里可能有进行中的新设备收段通道（store/sync2/channel.rs，`sync2_boot` 有行）：打开时按已提交的表置、开通道
    /// 时置位，做完通道后写连接不在事务里时按表重置。为假时分发器不必拿写锁查通道（只读命令不排在写锁后面）。
    /// 只能多不能少：库只由这一个 [SrsCore] 打开写（别的进程 / 实例开同一个库不在这个约定里）。
    channel_live: AtomicBool,
    /// 进程内刷新键（store/refresh.rs）：Dart 按它判断牌组树 / 修改记录 / 角标 / 统计 / RWKV 分数表的缓存还能不能用。
    /// 只在内存、按 profile；每次打开库换一个随机前缀。
    refresh: Mutex<refresh::Refresh>,
    /// 常驻复习队列（store/queue.rs）：写连接上的触发器记下写过的卡 / 日志，`study` 按 profile 增量排队。
    study_hub: Arc<queue::StudyHub>,
    /// 浏览页与 AnkiConnect 共用的常驻会话（store/browse.rs，按 profile）：搜索语料、列数据随写入增量更新；
    /// 按持有者登记，最后一个持有者释放才关。
    #[cfg(test)]
    browse: Mutex<browse::Sessions>,
    /// 测试钩子：收段预处理拿完公钥、开始解码之前调用（测预处理不持写锁）。
    #[cfg(test)]
    #[allow(clippy::type_complexity)]
    pub(crate) ingest_prepare_hook: Mutex<Option<Box<dyn Fn() + Send>>>,
    /// 测试钩子：收段的一片投递完、提交之前（还持着写锁、事务没结束）调用，参数是这个库本身。
    #[cfg(test)]
    #[allow(clippy::type_complexity)]
    pub(crate) ingest_commit_hook: Mutex<Option<Box<dyn Fn(&SrsCore) + Send>>>,
    /// 存活计数（[live_cores]）：构造时 +1、结构体真正释放时 -1。放最后：连接都关完才减。
    _live: LiveCore,
}

/// 进程内还没释放的 [SrsCore] 个数（含已从句柄表摘掉、在途调用还握着 `Arc` 的）。
static LIVE_CORES: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

/// [SrsCore] 的存活令牌：内存诊断（`ffsrs_store_diag_counts`）看「退役的库是否还驻留」。
struct LiveCore;

impl LiveCore {
    fn new() -> Self {
        LIVE_CORES.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        Self
    }
}

impl Drop for LiveCore {
    fn drop(&mut self) {
        LIVE_CORES.fetch_sub(1, std::sync::atomic::Ordering::Relaxed);
    }
}

/// 进程内还没释放的 [SrsCore] 个数。
pub fn live_cores() -> usize {
    LIVE_CORES.load(std::sync::atomic::Ordering::Relaxed)
}

/// 一条不占 [SrsCore] 读 / 写连接的旁路连接（[SrsCore::wal_checkpoint] 用，[SrsCore::register_side] 登记）。
/// [SideConnection::close]（或析构）关闭；所属的库关闭时也一并关闭（[SrsCore::close]）。可以跨线程共享：连接在一把锁里，
/// 关闭会等在途操作跑完。
pub struct SideConnection {
    // `None` = 已关闭。
    conn: Mutex<Option<Connection>>,
}

/// 打开着的一条连接（[SrsCore::reader] / [SrsCore::writer]），持有它就持有那把锁。写连接的守卫带着常驻复习队列：
/// 释放时写连接已回到 autocommit（事务提交或回滚完）就把触发器记下的「未提交」id 挪成「已提交」（store/queue.rs）。
/// 这一步晚于 COMMIT 对别的连接可见，且没法与 COMMIT 原子：SQLite 的 commit hook 在提交可见之前调（提前挪会让读快照
/// 取走 id 却看不到提交 → 永远漏读），提交之后才有的回调与这里一样晚。所以正确性不靠挪的时机：排队的读路径连
/// 「未提交」的 id 一起重读（只读不清，store/queue.rs `with_session`），这里只负责尽早把它们挪成可清的。
pub(crate) struct Conn<'a>(
    MutexGuard<'a, Option<Connection>>,
    Option<&'a queue::StudyHub>,
    Option<&'a AtomicBool>,
    /// 批量写入期间留着页缓存（[SrsCore] `bulk_holds_cache`）。
    Option<&'a AtomicBool>,
);

impl<'a> Conn<'a> {
    fn with_hub(
        guard: MutexGuard<'a, Option<Connection>>,
        hub: Option<&'a queue::StudyHub>,
    ) -> Result<Self, String> {
        if guard.is_none() {
            return Err(CLOSED.to_string());
        }
        Ok(Self(guard, hub, None, None))
    }
}

/// 大批量写入期间写连接的 WAL 自动 checkpoint 阈值（页，缺省页大小 4 KB 下约 192 MB）：远大于一个导入批次的写入量
/// （同一批热页不每批并回一次），又把 WAL 限在 12 个 wal-index 哈希段以内（[SrsCore::bulk_begin]）。
///
/// 一次并回要两次落盘、把攒下的热页拷回主库，全压在导入的写线程上。ID 是散的，每一批都把索引的大部分页改一遍：4000 条
/// 笔记的包写 4.2 万帧（170 MB），而库只有 48 MB——阈值 64 MB 时中途要多并一次。
pub(crate) const BULK_WAL_AUTOCHECKPOINT_PAGES: i64 = 49152;

/// 批量写入过后 WAL 文件留在盘上的上限（`journal_size_limit`）：并回之后的第一笔写入从头用这个文件，那时超出的截掉。
pub(crate) const BULK_WAL_KEEP_BYTES: i64 = 64 << 20;

/// [SrsCore] `bulk`：批量写入的嵌套深度与最外层开始时写连接的 `wal_autocheckpoint`。
#[cfg(test)]
#[derive(Default)]
struct BulkDepth {
    depth: u32,
    restore: i64,
}

/// 命令之间一条连接留着的页缓存上限。一条命令里照样能用满 `cache_size`（64 MB：收段后的缓存刷新这类大写事务
/// 靠它不反复换页，压到 8 MB 实测端到端慢约 20%）；命令结束（守卫放锁）时还超过这个数，就把能丢的页还掉，
/// 大命令跑完不常驻几十 MB。
const IDLE_CACHE_BYTES: i32 = 8 * 1024 * 1024;

/// 一条命令跑完、连接放回时：页缓存超过 [IDLE_CACHE_BYTES] 就把能丢的页还掉。
pub(crate) fn trim_idle_cache(c: &Connection) {
    let (mut used, mut high) = (0, 0);
    // SAFETY: 句柄属于调用方独占着的这条连接，只读一项统计。
    let rc = unsafe {
        rusqlite::ffi::sqlite3_db_status(
            c.handle(),
            rusqlite::ffi::SQLITE_DBSTATUS_CACHE_USED,
            &mut used,
            &mut high,
            0,
        )
    };
    if rc == rusqlite::ffi::SQLITE_OK && used > IDLE_CACHE_BYTES {
        let _ = c.release_memory();
    }
}

impl Drop for Conn<'_> {
    fn drop(&mut self) {
        let Some(c) = self.0.as_ref() else { return };
        if let Some(hub) = self.1 {
            if c.is_autocommit() {
                hub.settle();
            }
        }
        // 收段会话开着 / 收尾刷缓存中 / 批量写入期间留着页缓存（[SrsCore] `ingest_holds_cache` / `bulk_holds_cache`）。
        let held = |h: Option<&AtomicBool>| {
            h.is_some_and(|h| h.load(std::sync::atomic::Ordering::Relaxed))
        };
        if !held(self.2) && !held(self.3) {
            trim_idle_cache(c);
        }
    }
}

impl Deref for Conn<'_> {
    type Target = Connection;

    fn deref(&self) -> &Connection {
        self.0
            .as_ref()
            .expect("Conn::with_hub checked the connection is open")
    }
}

impl DerefMut for Conn<'_> {
    fn deref_mut(&mut self) -> &mut Connection {
        self.0
            .as_mut()
            .expect("Conn::with_hub checked the connection is open")
    }
}

impl SideConnection {
    /// 关闭连接（幂等）。会等别的线程上在途的操作跑完；之后再用报「已关闭」。
    pub fn close(&self) {
        let conn = self.conn.lock().unwrap_or_else(|e| e.into_inner()).take();
        drop(conn);
    }
}

/// 一条只读语句的结果页：首行列名，其后每行一组值（rows.rs 编码）。写语句一律拒绝。
fn query_rows(conn: &Connection, sql: &str, params: &[Value]) -> Result<Vec<u8>, String> {
    let mut stmt = conn.prepare(sql).map_err(|e| e.to_string())?;
    if !stmt.readonly() {
        return Err("only read-only statements are allowed here".into());
    }
    let names: Vec<Value> = stmt
        .column_names()
        .iter()
        .map(|n| Value::Text((*n).to_string()))
        .collect();
    let n = names.len();
    let id_cols = ids::id_columns(&stmt);
    let mut out: Vec<Vec<Value>> = vec![names];
    let mut q = stmt
        .query(rusqlite::params_from_iter(params.iter()))
        .map_err(|e| e.to_string())?;
    while let Some(row) = q.next().map_err(|e| e.to_string())? {
        let mut vals = Vec::with_capacity(n);
        for i in 0..n {
            let v = row.get_ref(i).map_err(|e| e.to_string())?;
            vals.push(match ids::outward(&id_cols, i, v) {
                Some(t) => Value::Text(t),
                None => v.into(),
            });
        }
        out.push(vals);
    }
    Ok(rows::encode(n, &out))
}

/// 测试构建：关库时查 ID 绑定审计（store/ids.rs `audit`）；关之前把库灌进协议 4 的新存储对拍一遍（`gen4/parity.rs`，
/// 换代设计 §8 G6 行的验收）。
#[cfg(test)]
impl Drop for SrsCore {
    fn drop(&mut self) {
        gen4::parity::check_core(self);
        if let Ok(w) = self.writer() {
            ids::audit::check_stored(&w);
        }
        ids::audit::check();
    }
}

/// 取一把锁；锁被 panic 毒化过（持锁的命令跑到一半 panic，FFI 接成 -100）就先用 [recover] 把锁里的状态恢复到命令
/// 之间应有的样子，再清掉毒化标记，之后照常可用（BUG-4297）。恢复失败就保持毒化、报错：不在状态不明的连接上跑任何
/// 命令，下一个取锁的调用再恢复。库里所有连接 / 会话状态的锁都经这里，策略一致：写连接回滚（[SrsCore::recover_writer]），
/// 读连接结束停在半路的读事务（[end_read_tx]），旁路连接与纯簿记照常用，收段会话作废。
pub(crate) fn lock_recovering<T>(
    m: &Mutex<T>,
    recover: impl FnOnce(&mut T) -> Result<(), String>,
) -> Result<MutexGuard<'_, T>, String> {
    match m.lock() {
        Ok(g) => Ok(g),
        Err(poisoned) => {
            let mut g = poisoned.into_inner();
            recover(&mut g)?;
            m.clear_poison();
            Ok(g)
        }
    }
}

/// 只读连接的恢复：panic 时停在读事务里（`BEGIN` 之后没走到 `ROLLBACK`）就结束它。不结束，这条连接之后每次读都
/// 读那份旧快照，WAL 也一直并不回主库。
#[cfg(test)]
pub(crate) fn end_read_tx(c: &Connection) -> Result<(), String> {
    if c.is_autocommit() {
        return Ok(());
    }
    c.execute_batch("ROLLBACK")
        .map_err(|e| format!("srs: end a read transaction left open by a panic: {e}"))
}

impl SrsCore {
    /// 写连接的恢复（一次命令持着写锁 panic，[lock_recovering]）。panic 跳过了那条命令自己的提交 / 回滚
    /// （`sync2::in_savepoint` 不在 panic 时 `ROLLBACK TO`），连接上可能还挂着它开的事务 / SAVEPOINT。不回滚的话，
    /// 下一条命令的写入落进这笔半截事务、由它的提交一起交上去。所以整笔回滚：
    /// - 命令自己开的事务：回到命令之前（与命令报错时一样，什么都没写）。
    /// - 旧库搬迁事务（`legacy_open`）：回滚并结束；之后 legacy_page / legacy_commit 报「未开始」，legacy_abort 照常成功。
    ///
    /// 复习队列 / 浏览会话的待重读 id 不丢：被回滚的行照样在待重读里，写锁守卫放回时（已回到 autocommit）挪成已提交，
    /// 下次排队按库里的终态重读（store/queue.rs）。
    fn recover_writer(&self, c: &Connection) -> Result<(), String> {
        if !c.is_autocommit() {
            c.execute_batch("ROLLBACK")
                .map_err(|e| format!("srs: roll back a write left open by a panic: {e}"))?;
        }
        self.legacy_open.store(false, Ordering::SeqCst);
        Ok(())
    }
}

/// [read_pool::ReadPool]（内核读连接池与查询道的连接池）的开连接函数：只读打开、配置同读连接（mmap 按次要
/// 连接，见 [MmapRole]）。
#[cfg(test)]
fn open_pool_reader(path: &Path) -> Result<Connection, String> {
    let conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(|e| format!("open drift reader {}: {e}", path.display()))?;
    configure(&conn)?;
    #[cfg(any(test, feature = "id_audit"))]
    let conn = ids::audit::installed(conn);
    Ok(conn)
}

/// 一条连接在 mmap 预算里的角色（BUG-4013）。SQLite 的 mmap 是**每条连接各映射一份**主库文件：写连接 + 两个
/// 读连接池（内核读命令、查询道的查询命令，各至多 [read_pool::READERS_MAX] 条），每条至多 256 MB 的**虚拟地址**（物理
/// 页是系统文件缓存，各连接共享、干净可回收，不是每条连接真占 256 MB 内存）。
///
/// 64 位进程（含 iOS，配合 extended-virtual-addressing）地址空间远大于此，全部连接照旧映射：关掉 mmap 反而让每条
/// 连接把页拷进私有页缓存（cache_size 64 MB/条，真占内存）并多一次拷贝，是负优化。只有 32 位进程（Android
/// armeabi-v7a，整个进程约 3 GB 地址空间）放不下：那里次要连接不映射，只保留写连接（内核读命令以前用的
/// 常驻读连接也映射，BUG-4298 起读命令改走池子，32 位上读命令不再走 mmap、只用页缓存）。
///
/// 新代库（`gen4/kernel.rs` `G4Core`）按同一份角色配：写连接 [MmapRole::Primary]，读连接池与 Secondary 打开的连接
/// [MmapRole::Secondary]；只有迁移用的连接不映射（设计 §6.5，`gen4/schema.rs` `open`）。
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum MmapRole {
    /// 写连接。
    Primary,
    /// 读连接：新代读连接池；协议 3 的读连接池、快照整理换代后只在测试构建里编（G7-6）。
    Secondary,
}

/// 单条连接的 mmap 上限（字节）。
pub(crate) const MMAP_BYTES: i64 = 268_435_456;

/// [role] 这条连接在本平台上的 mmap_size。
pub(crate) fn mmap_size_for(role: MmapRole) -> i64 {
    match role {
        MmapRole::Primary => MMAP_BYTES,
        MmapRole::Secondary if cfg!(target_pointer_width = "32") => 0,
        MmapRole::Secondary => MMAP_BYTES,
    }
}

#[cfg(test)]
fn configure(conn: &Connection) -> Result<(), String> {
    configure_as(conn, MmapRole::Secondary)
}

fn configure_as(conn: &Connection, role: MmapRole) -> Result<(), String> {
    conn.busy_timeout(Duration::from_millis(5000))
        .map_err(|e| e.to_string())?;
    // 摘要桶触发器用的 SQL 函数（store/sync2/digest.rs，审查 S-7）：三张投影表的每次写入都经它们增减桶值。
    sync2::digest::register(conn).map_err(|e| e.to_string())?;
    // ID 列编码（store/ids.rs）：`srs_id` / `srs_idt`，Rust 与 Dart 的 SQL 都用。
    ids::register(conn).map_err(|e| e.to_string())?;
    slim::register(conn).map_err(|e| e.to_string())?;
    conn.execute_batch("PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = OFF;")
        .map_err(|e| e.to_string())?;
    tune_for_daily_use(conn, role)
}

/// 日常连接的内存映射与页缓存（协议 3 [configure_as] 与新代 `gen4/kernel.rs` `G4Core` 共用这一份）。
///
/// mmap + 64 MB 页缓存：缓存刷新 / 历史这类一次读几万行日志的命令，默认 2 MB 页缓存下每页一次
/// 系统调用（3000 笔记 / 6.6 万条日志实测读取 320–400 ms → 158 ms）。mmap 只占虚拟地址，
/// 上限 256 MB；WAL 模式下 SQLite 照常处理。哪些连接映射见 [MmapRole]。写连接的页缓存上限之后按可用内存再调
/// （[retune_writer_cache]），命令之间超出 [IDLE_CACHE_BYTES] 的页还掉（[trim_idle_cache]）。
pub(crate) fn tune_for_daily_use(conn: &Connection, role: MmapRole) -> Result<(), String> {
    conn.execute_batch(&format!(
        "PRAGMA mmap_size = {}; PRAGMA cache_size = -{};",
        mmap_size_for(role),
        mem_budget::MAX_KIB
    ))
    .map_err(|e| e.to_string())
}

/// 写连接页缓存上限按可用内存重算（至多每 [mem_budget::RECHECK] 一次，store/mem_budget.rs）：[st] 是这条写连接的
/// 预算状态，取写连接时调。调低时 SQLite 当场还掉超出的页。设不上（库正被关）不影响这次命令，下次再试。协议 3
/// [SrsCore] 与新代 `G4Core` 共用。
pub(crate) fn retune_writer_cache(st: &Mutex<mem_budget::WriterCache>, w: &Connection) {
    // 只是几个数：panic 毒化过照常用。
    let Ok(mut st) = lock_recovering(st, |_| Ok(())) else {
        return;
    };
    if let Some(kib) = st.due(std::time::Instant::now(), mem_budget::available_bytes) {
        if w.execute_batch(&format!("PRAGMA cache_size = -{kib}"))
            .is_err()
        {
            st.checked = None;
        }
    }
}

impl SrsCore {
    /// 打开（不存在就建）。建表 / 升级在写连接上一个事务里做完才开读连接。
    pub fn open(path: &Path) -> Result<Self, String> {
        Self::open_with_free_space(path, compact::free_bytes)
    }

    /// [open]，库所在卷的空闲空间由 [free] 给（测试注入）：升级前空间不够就不升级、报
    /// [schema::UPGRADE_NO_SPACE]（库不动）。
    pub(crate) fn open_with_free_space(
        path: &Path,
        free: impl Fn(&Path) -> Option<u64>,
    ) -> Result<Self, String> {
        // 升级阶梯整表重建 / 建索引、整理、快照的排序溢出都落临时文件：Android 上宿主必须先给进程级临时目录。
        compact::require_temp_dir()?;
        let open_writer = || -> Result<Connection, String> {
            #[allow(unused_mut)]
            let mut writer = Connection::open_with_flags(
                path,
                OpenFlags::SQLITE_OPEN_READ_WRITE
                    | OpenFlags::SQLITE_OPEN_CREATE
                    | OpenFlags::SQLITE_OPEN_NO_MUTEX,
            )
            .map_err(|e| format!("open {}: {e}", path.display()))?;
            configure_as(&writer, MmapRole::Primary)?;
            // 探针构建（`--cfg srs_probe`）不装审计：它让每条语句执行前都把绑定参数展开成 SQL 文本，逐行执行的语句
            // 越多越吃亏（收段探针的 12～17%），量到的就不是 app 的耗时了。
            #[cfg(all(any(test, feature = "id_audit"), not(srs_probe)))]
            ids::audit::install(&mut writer);
            // 新库建表前定成 INCREMENTAL：升级腾出的页以后原地收缩（store/compact.rs），不用整库重写。老库上这句只
            // 是记下「下次整库重写时改成 INCREMENTAL」，由 compact 的重写换文件那一步落实。
            writer
                .execute_batch("PRAGMA auto_vacuum = INCREMENTAL;")
                .map_err(|e| e.to_string())?;
            let mode: String = writer
                .query_row("PRAGMA journal_mode = WAL", [], |r| r.get(0))
                .map_err(|e| e.to_string())?;
            if !mode.eq_ignore_ascii_case("wal") {
                return Err(format!("srs.db journal_mode is {mode}, expected wal"));
            }
            Ok(writer)
        };
        let mut writer = open_writer()?;
        schema::check_upgrade_space(&writer, free(path))?;
        schema::migrate(&mut writer)?;
        // 格式升级后的一次性整理（读连接还没开；空间不够 / 失败都不影响打开，下次再试）。重写换文件时会换掉写连接。
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_millis() as i64);
        let writer = compact::run(writer, path, free(path), now, &open_writer)?;
        let channel_live: bool = writer
            .query_row("SELECT EXISTS (SELECT 1 FROM sync2_boot)", [], |r| r.get(0))
            .map_err(|e| e.to_string())?;
        let study_hub = Arc::new(queue::StudyHub::default());
        queue::StudyHub::install(&study_hub, &writer)?;
        #[cfg(test)]
        let readers =
            read_pool::ReadPool::new(path, read_pool::read_concurrency(), open_pool_reader)?;
        #[cfg(test)]
        let query_readers =
            read_pool::ReadPool::new(path, read_pool::read_concurrency(), open_pool_reader)?;
        Ok(Self {
            writer: Mutex::new(Some(writer)),
            #[cfg(test)]
            readers,
            #[cfg(test)]
            query_readers,
            legacy_open: AtomicBool::new(false),
            path: path.to_path_buf(),
            side_conns: Mutex::new(Vec::new()),
            #[cfg(test)]
            ingest: Mutex::new(sync2::transport::IngestPhase::Idle),
            ingest_yield: sync2::transport::YieldSignal::default(),
            ingest_holds_cache: AtomicBool::new(false),
            bulk_holds_cache: AtomicBool::new(false),
            #[cfg(test)]
            bulk: Mutex::new(BulkDepth::default()),
            cache_configs: Mutex::new(std::collections::HashMap::new()),
            writer_cache: Mutex::new(mem_budget::WriterCache::new()),
            channel_live: AtomicBool::new(channel_live),
            refresh: Mutex::new(refresh::Refresh::new()),
            study_hub,
            #[cfg(test)]
            browse: Mutex::new(browse::Sessions::default()),
            #[cfg(test)]
            ingest_prepare_hook: Mutex::new(None),
            #[cfg(test)]
            ingest_commit_hook: Mutex::new(None),
            _live: LiveCore::new(),
        })
    }

    /// 取写连接（持写锁）。
    ///
    /// 锁正被别人持着时先记一个等待者再阻塞（[sync2::transport::YieldSignal]）：持锁的若是切片的命令（收段的一片、
    /// 收尾的重放），它看到有人等就当场收片。以前这个信号只来自 Dart 的写入排队（同一个副本对象的独占区），别的
    /// 副本对象的写入靠 Dart 的外层锁排进同一个队才看得见；外层锁没有了，等锁的一侧在这里自己报。
    pub(crate) fn writer(&self) -> Result<Conn<'_>, String> {
        let recover = |w: &mut Option<Connection>| match w.as_ref() {
            Some(c) => self.recover_writer(c),
            None => Ok(()),
        };
        let guard = match self.writer.try_lock() {
            Ok(g) => g,
            Err(std::sync::TryLockError::WouldBlock) => {
                let _waiting = self.ingest_yield.waiting();
                lock_recovering(&self.writer, recover)?
            }
            // 毒化：锁此刻已经在手里（`try_lock` 把守卫包在错误里交出来），就地恢复（回滚 panic 留下的事务，同
            // [lock_recovering]）。不能再去 `lock`：守卫还活着，那是自己等自己。
            Err(std::sync::TryLockError::Poisoned(poisoned)) => {
                let mut g = poisoned.into_inner();
                recover(&mut g)?;
                self.writer.clear_poison();
                g
            }
        };
        let mut w = Conn::with_hub(guard, Some(&self.study_hub))?;
        w.2 = Some(&self.ingest_holds_cache);
        w.3 = Some(&self.bulk_holds_cache);
        self.tune_writer_cache(&w);
        Ok(w)
    }

    /// 写连接页缓存上限按可用内存重算（[retune_writer_cache]）。
    fn tune_writer_cache(&self, w: &Connection) {
        retune_writer_cache(&self.writer_cache, w);
    }

    /// 批量写入期间写连接放回时留着页缓存（[SrsCore] `bulk_holds_cache`）。只由 [SrsCore::bulk_begin] /
    /// [SrsCore::bulk_end] 随深度调（测试也直接调）。
    #[cfg(test)]
    pub(crate) fn set_bulk_holds_cache(&self, on: bool) {
        self.bulk_holds_cache.store(on, Ordering::Relaxed);
    }

    /// 批量写入开始（Dart `bulkWrites`，`bulk_cache {on: true}`）：深度 +1，返回新深度。最外层（0 → 1）读下写连接现在的
    /// `wal_autocheckpoint` 记作要恢复的原值，改成 [BULK_WAL_AUTOCHECKPOINT_PAGES]，并让写连接批与批之间留着页缓存。
    ///
    /// 自动 checkpoint 在 WAL 超过阈值（缺省 1000 页）后的每次提交时跑；导入的每个批次事务都远超阈值，于是每次提交都
    /// 把同一批热页（索引、缓存表）拷回主库一遍——实测迁移 1.5 万笔记时 COMMIT 合计 37 秒，调大后 6 秒。中途崩溃也
    /// 无妨：下次打开时 SQLite 照常回放 WAL。不能整个关掉（以前设 0）：WAL 不并回就一直长，每读一页都要从新到旧逐段
    /// 查 wal-index 的哈希段，整体随规模平方增长；封顶后 WAL 最多几个哈希段。
    #[cfg(test)]
    pub fn bulk_begin(&self) -> Result<u32, String> {
        let mut b = lock_recovering(&self.bulk, |_| Ok(()))?;
        if b.depth == 0 {
            let w = self.writer()?;
            let restore: i64 = w
                .query_row("PRAGMA wal_autocheckpoint", [], |r| r.get(0))
                .map_err(|e| e.to_string())?;
            w.execute_batch(&format!(
                "PRAGMA wal_autocheckpoint = {BULK_WAL_AUTOCHECKPOINT_PAGES}"
            ))
            .map_err(|e| e.to_string())?;
            b.restore = restore;
            self.set_bulk_holds_cache(true);
        }
        b.depth += 1;
        Ok(b.depth)
    }

    /// 批量写入结束（`bulk_cache {on: false}`）：深度 -1，返回新深度。回到 0 时：先在另开的连接上把 WAL 并回
    /// （[SrsCore::wal_checkpoint]：在写连接上并回几十 MB 的 WAL 要几百毫秒，那期间本机作答全排在它后面），再收回页缓存、
    /// 把写连接的 `wal_autocheckpoint` 恢复成最外层开始时的原值——并完才恢复，免得恢复后的第一笔写入在写连接上抢先把
    /// 整份 WAL 并一遍。并回失败（库正被关 / 开不了 checkpoint 连接）也照样恢复（否则这条连接之后一直不并回，WAL 无上限
    /// 地涨到下次开库），报的是并回的错。没有配对的开始就结束是调用方的错，报错、深度不动。
    #[cfg(test)]
    pub fn bulk_end(&self) -> Result<u32, String> {
        let mut b = lock_recovering(&self.bulk, |_| Ok(()))?;
        if b.depth == 0 {
            return Err("bulk_cache: off without a matching on".into());
        }
        b.depth -= 1;
        if b.depth > 0 {
            return Ok(b.depth);
        }
        let merged = self.wal_checkpoint();
        // 先清标志：恢复阈值这一次放回写连接就把留着的页缓存收回。
        self.set_bulk_holds_cache(false);
        let restored = self.writer().and_then(|w| {
            w.execute_batch(&format!("PRAGMA wal_autocheckpoint = {}", b.restore))
                .map_err(|e| e.to_string())
        });
        merged?;
        restored?;
        Ok(0)
    }

    /// 注册 [profile] 的缓存配置（`cache_config_set`）。
    pub(crate) fn set_cache_config(
        &self,
        profile: &str,
        cfg: Arc<caches::CacheConfig>,
    ) -> Result<(), String> {
        lock_recovering(&self.cache_configs, |_| Ok(()))?.insert(profile.to_owned(), cfg);
        Ok(())
    }

    /// [profile] 注册过的缓存配置。
    pub(crate) fn cache_config(
        &self,
        profile: &str,
    ) -> Result<Option<Arc<caches::CacheConfig>>, String> {
        Ok(lock_recovering(&self.cache_configs, |_| Ok(()))?
            .get(profile)
            .cloned())
    }

    /// 写连接此刻的页缓存上限（KiB），测试 / 诊断用。
    #[cfg(test)]
    pub(crate) fn writer_cache_kib(&self) -> i64 {
        self.writer_cache.lock().map(|s| s.kib).unwrap_or(0)
    }

    /// 收段阶段唯一的转换入口：把 [slot]（持着 `ingest` 锁拿到的）换成 [next]，同时写下写连接放回时看的镜像
    /// （`ingest_holds_cache`），返回旧阶段。
    #[cfg(test)]
    pub(crate) fn set_ingest_phase(
        &self,
        slot: &mut sync2::transport::IngestPhase,
        next: sync2::transport::IngestPhase,
    ) -> sync2::transport::IngestPhase {
        self.ingest_holds_cache.store(
            !matches!(next, sync2::transport::IngestPhase::Idle),
            Ordering::Relaxed,
        );
        std::mem::replace(slot, next)
    }

    /// 收段阶段的锁。
    #[cfg(test)]
    pub(crate) fn ingest_phase(
        &self,
    ) -> Result<MutexGuard<'_, sync2::transport::IngestPhase>, String> {
        // panic 时会话停在哪一步不可知（预处理好的批已被取出、这一片的写入随写连接恢复回滚）：同投递出错时一样
        // 作废会话，Dart 下一轮重新收。
        lock_recovering(&self.ingest, |phase| {
            self.set_ingest_phase(phase, sync2::transport::IngestPhase::Idle);
            Ok(())
        })
    }

    /// 从内核读连接池借一条只读连接（用完放回；放回时还停在读事务里——命令 panic 在 `BEGIN` 与 `ROLLBACK` 之间——
    /// 就先结束它，见 store/read_pool.rs）。库已关闭报「已关闭」：关闭先关这个池并等借出的放回，所以持着它的调用
    /// （[SrsCore::register_side] 登记旁路连接）与关闭互斥。
    #[cfg(test)]
    pub(crate) fn reader(&self) -> Result<read_pool::Pooled<'_>, String> {
        self.readers.get()
    }

    /// 写连接上是否挂着跨命令的事务（只有旧库搬迁）：挂着时只读命令也必须在写连接上读，才看得见那笔事务里
    /// 未提交的行。
    #[cfg(test)]
    fn writer_tx_open(&self) -> bool {
        self.legacy_open.load(Ordering::SeqCst)
    }

    /// 只读命令的连接选择：写连接上挂着事务（[SrsCore::writer_tx_open]）时在写连接的 SAVEPOINT 里读（嵌在那笔
    /// 事务里，看得见未提交的行，结束时 RELEASE 不改动任何东西）；否则从内核读连接池借一条、在它的一个读事务里读
    /// （整段同一份已提交快照，不排写锁；读命令之间各占一条连接，不互相排队，BUG-4298）。读连接是只读打开的：[f] 里混进写语句会直接报错，不会悄悄写到别处。
    #[cfg(test)]
    pub(crate) fn read_visible<T>(
        &self,
        f: impl FnOnce(&Connection) -> Result<T, String>,
    ) -> Result<T, String> {
        self.read_visible_tx(|c, _| f(c))
    }

    /// [SrsCore::read_visible]，并告诉 [f] 它是不是在写连接上还没结束的事务里读（true = 看得见未提交的行）。
    #[cfg(test)]
    pub(crate) fn read_visible_tx<T>(
        &self,
        f: impl FnOnce(&Connection, bool) -> Result<T, String>,
    ) -> Result<T, String> {
        if self.writer_tx_open() {
            let w = self.writer()?;
            return sync2::in_savepoint(&w, |c| f(c, true));
        }
        let r = self.reader()?;
        r.execute_batch("BEGIN").map_err(|e| e.to_string())?;
        let out = f(&r, false);
        r.execute_batch("ROLLBACK").map_err(|e| e.to_string())?;
        out
    }

    /// Dart 查询道发来的只读查询命令（`read` / `read_lib`，store/reads.rs）的连接选择：同 [SrsCore::read_visible]，只是
    /// 从查询道专用的池（[SrsCore::query_readers]）借连接——那个池的上限就是 Dart 查询道的 worker 数
    /// （[SrsCore::read_concurrency]），几条长读把它借满也不占内核读命令（复习排队）的连接。整条命令在一个读事务里：
    /// 开读事务时取最新的 WAL 尾，所以调用方等到写命令返回后再发的查询一定看得见那笔写入。
    #[cfg(test)]
    pub(crate) fn read_query<T>(
        &self,
        f: impl FnOnce(&Connection) -> Result<T, String>,
    ) -> Result<T, String> {
        if self.writer_tx_open() {
            let w = self.writer()?;
            return sync2::in_savepoint(&w, f);
        }
        let r = self.query_readers.get()?;
        r.execute_batch("BEGIN").map_err(|e| e.to_string())?;
        let out = f(&r);
        r.execute_batch("ROLLBACK").map_err(|e| e.to_string())?;
        out
    }

    /// 关闭全部连接（幂等）：读连接、还开着的旁路连接、写连接。每一条都先拿它的锁再丢，所以会等
    /// 其它线程上在途的命令跑完，关闭返回时库文件已没有打开的句柄（覆盖恢复要删换
    /// srs.db）。写连接最后关：最后关的连接负责把 WAL 并回主文件并删掉 -wal。之后的命令
    /// 一律报「已关闭」。
    pub fn close(&self) {
        // 测试构建：关之前与协议 4 的新存储对拍（见 `Drop for SrsCore`）。
        #[cfg(test)]
        gen4::parity::check_core(self);
        // 先关内核读连接池（等借出的放回）：此后登记旁路连接报已关闭，下面拿到的清单就是全部。
        // 下面各把锁被 panic 毒化过也照拿：连接随即丢掉，关闭时 SQLite 回滚连接上没结束的事务。
        #[cfg(test)]
        self.readers.close();
        // 等在途的查询命令把连接放回（放回即关）。
        #[cfg(test)]
        self.query_readers.close();
        let side = std::mem::take(&mut *self.side_conns.lock().unwrap_or_else(|e| e.into_inner()));
        for s in side.iter().filter_map(Weak::upgrade) {
            s.close();
        }
        let writer = self.writer.lock().unwrap_or_else(|e| e.into_inner()).take();
        drop(writer);
    }

    fn meta(conn: &Connection, key: &str) -> Result<Option<String>, String> {
        match conn.query_row("SELECT value FROM srs_meta WHERE key = ?1", [key], |r| {
            r.get(0)
        }) {
            Ok(v) => Ok(Some(v)),
            Err(rusqlite::Error::QueryReturnedNoRows) => Ok(None),
            Err(e) => Err(e.to_string()),
        }
    }

    fn set_meta(conn: &Connection, key: &str, value: &str) -> Result<(), String> {
        conn.execute(
            "INSERT INTO srs_meta (key, value) VALUES (?1, ?2) \
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [key, value],
        )
        .map(|_| ())
        .map_err(|e| e.to_string())
    }

    // ------------------------------------------------------------ 旧库搬迁（§3）
    //
    // 协议 1 主库表的一次性搬迁：新代内核的导入命令（`store/gen4/proto1.rs`，全局命令 `gen4_proto1_import`）从 Dart 交来的
    // 导出文件里分页读出旧行，经这里写进一份新建的协议 3 库、逐行对拍后提交，之后由换代迁移（`gen4/migrate.rs`）连同它的
    // 对拍迁成新代。生产构建只编进那条命令要的 [legacy_begin] / [legacy_rows] / [legacy_readback] / [legacy_commit] /
    // [legacy_abort]；按编码页写（[legacy_page]）、查标记与「没有要搬的」标记只有测试用（旧库形态的用例、写连接 panic
    // 恢复 BUG-4297）。

    #[cfg(test)]
    /// 旧主库里的 SRS 数据是否已搬进来（或确认没有要搬的）。
    pub fn legacy_imported(&self) -> Result<bool, String> {
        let w = self.writer()?;
        Ok(Self::meta(&w, LEGACY_KEY)?.is_some())
    }

    /// 开搬迁事务：清空 9 张表（未写标记的库里不该有东西；上一次搬到一半崩溃时 SQLite 已回滚）。
    pub fn legacy_begin(&self) -> Result<(), String> {
        let w = self.writer()?;
        if Self::meta(&w, LEGACY_KEY)?.is_some() {
            return Err("legacy store already imported".into());
        }
        if self.legacy_open.swap(true, Ordering::SeqCst) {
            return Err("legacy import already in progress".into());
        }
        let mut sql = String::from("BEGIN IMMEDIATE;");
        for t in schema::TABLES {
            sql.push_str(&format!("DELETE FROM {};", t.name));
        }
        if let Err(e) = w.execute_batch(&sql) {
            let _ = w.execute_batch("ROLLBACK");
            self.legacy_open.store(false, Ordering::SeqCst);
            return Err(e.to_string());
        }
        Ok(())
    }

    #[cfg(test)]
    /// 写一页编码过的旧表行（rows.rs 编码，列序 = [schema::TABLES] 里该表的列序）：解码后交 [legacy_rows]。
    pub fn legacy_page(&self, table: &str, page: &[u8]) -> Result<usize, String> {
        let (n_cols, rows) = rows::decode(page)?;
        if !rows.is_empty() {
            let t = schema::table(table).ok_or_else(|| format!("unknown srs table {table}"))?;
            if n_cols != t.columns.len() {
                return Err(format!(
                    "{table}: page has {n_cols} columns, expected {}",
                    t.columns.len()
                ));
            }
        }
        self.legacy_rows(table, &rows)
    }

    /// 在开着的搬迁事务里写一批旧表行（每行的列序 = [schema::TABLES] 里该表的列序）。
    pub fn legacy_rows(&self, table: &str, rows: &[Vec<Value>]) -> Result<usize, String> {
        // 先取写锁再看 `legacy_open`：panic 后的恢复（[SrsCore::recover_writer]）在取锁时才跑，先看标志读到的是旧值。
        let w = self.writer()?;
        if !self.legacy_open.load(Ordering::SeqCst) {
            return Err("legacy import not started".into());
        }
        let t = schema::table(table).ok_or_else(|| format!("unknown srs table {table}"))?;
        if let Some(bad) = rows.iter().find(|r| r.len() != t.columns.len()) {
            return Err(format!(
                "{table}: row has {} columns, expected {}",
                bad.len(),
                t.columns.len()
            ));
        }
        // ID 列编码（store/ids.rs）：旧库搬来的是文本。
        let id_cols = ids::COLUMNS
            .iter()
            .find(|(n, _)| *n == t.name)
            .map_or(&[][..], |(_, c)| *c);
        let place = |i: usize| {
            if id_cols.contains(&t.columns[i]) {
                format!("srs_id(?{})", i + 1)
            } else {
                format!("?{}", i + 1)
            }
        };
        // 投影的 `json` 是生成列（store/slim.rs）：写 `jslim`，按同一行的列值瘦存。
        let (names, marks): (Vec<String>, Vec<String>) = (0..t.columns.len())
            .map(|i| match slim::insert_column(t.name, t.columns, i, place) {
                Some((name, expr)) => (name.to_owned(), expr),
                None => (t.columns[i].to_owned(), place(i)),
            })
            .unzip();
        let sql = format!(
            "INSERT INTO {} ({}) VALUES ({})",
            t.name,
            names.join(", "),
            marks.join(", ")
        );
        let mut stmt = w.prepare_cached(&sql).map_err(|e| e.to_string())?;
        for row in rows {
            stmt.execute(rusqlite::params_from_iter(row.iter()))
                .map_err(|e| format!("{table}: {e}"))?;
        }
        Ok(rows.len())
    }

    /// 在开着的搬迁事务里按写入前的形态逐行读回 [table]（看得见这笔事务里还没提交的行）：列序同 [schema::TABLES]，
    /// ID 列解码回文本（`srs_idt`），瘦存的 `json` 读生成列（逐字节还原，store/slim.rs）。导入命令拿它与来源对拍。
    pub fn legacy_readback(
        &self,
        table: &str,
        f: &mut dyn FnMut(&rusqlite::Row<'_>) -> Result<(), String>,
    ) -> Result<(), String> {
        let w = self.writer()?;
        if !self.legacy_open.load(Ordering::SeqCst) {
            return Err("legacy import not started".into());
        }
        let t = schema::table(table).ok_or_else(|| format!("unknown srs table {table}"))?;
        let id_cols = ids::COLUMNS
            .iter()
            .find(|(n, _)| *n == t.name)
            .map_or(&[][..], |(_, c)| *c);
        let cols: Vec<String> = t
            .columns
            .iter()
            .map(|c| {
                if id_cols.contains(c) {
                    format!("srs_idt({c})")
                } else {
                    (*c).to_owned()
                }
            })
            .collect();
        let mut stmt = w
            .prepare(&format!("SELECT {} FROM {}", cols.join(", "), t.name))
            .map_err(|e| e.to_string())?;
        let mut q = stmt.query([]).map_err(|e| e.to_string())?;
        while let Some(row) = q.next().map_err(|e| format!("{table}: {e}"))? {
            f(row)?;
        }
        Ok(())
    }

    /// 写标记并提交。
    pub fn legacy_commit(&self) -> Result<(), String> {
        // 先取写锁再看标志（同 [SrsCore::legacy_page]）。
        let w = self.writer()?;
        if !self.legacy_open.load(Ordering::SeqCst) {
            return Err("legacy import not started".into());
        }
        // 旧表形态没有 v13 的 `anki_id` 列：搬进来的缓存行在同一笔事务里补算。
        let result = schema::backfill_anki_ids(&w)
            .and_then(|_| Self::set_meta(&w, LEGACY_KEY, "1"))
            .and_then(|_| w.execute_batch("COMMIT").map_err(|e| e.to_string()));
        if result.is_err() {
            let _ = w.execute_batch("ROLLBACK");
        } else {
            // 搬进来的是整库的数据，分不出 profile：每个 profile 的刷新键都变。协议 3 的刷新键只编进测试构建；生产里
            // 搬完的库当场关掉、交给换代迁移，没有读者。
            #[cfg(test)]
            self.refresh_all();
        }
        self.legacy_open.store(false, Ordering::SeqCst);
        result
    }

    /// 结束搬迁事务、整笔回滚（没开着时什么都不做）。
    pub fn legacy_abort(&self) -> Result<(), String> {
        // 先取写锁再看标志（同 [SrsCore::legacy_page]）：panic 恢复已回滚并结束搬迁时这里照常成功。
        let w = self.writer()?;
        if !self.legacy_open.swap(false, Ordering::SeqCst) {
            return Ok(());
        }
        w.execute_batch("ROLLBACK").map_err(|e| e.to_string())
    }

    #[cfg(test)]
    /// 主库里本来就没有 SRS 表（新装）：直接写标记。
    pub fn legacy_mark_none(&self) -> Result<(), String> {
        let w = self.writer()?;
        Self::set_meta(&w, LEGACY_KEY, "0")
    }

    // ------------------------------------------------------------ 备份快照

    /// `VACUUM INTO` 一份一致快照（读连接上做：不挡写）。`strip_device_local` 时在快照里清空
    /// 6 张设备本地表（本机状态、发件箱元信息、留存批次、三张缓存），与通用备份的规则一致；
    /// 同步 v2 的本机身份（`sync2_self`、切段点、各位置进度、因果缓冲）也剥掉：从备份恢复出来的库是
    /// 一台新设备，打开时生成新身份，旧身份按普通远端设备续收（设计 §7.3 的预防）。
    ///
    /// 快照一律写成 `auto_vacuum = INCREMENTAL`（源库是老的 NONE 也一样）：剥表后原地收空空闲链表，不再对快照整库
    /// `VACUUM`（那是第二次整份重写：磁盘峰值翻倍、耗时翻倍）。写之前按「有效数据 + [compact::MARGIN]」查目标所在卷
    /// 的空闲空间，不够就报 [SNAPSHOT_NO_SPACE]（一个字节都不写），不让它写到一半变成 SQLITE_FULL。
    #[cfg(test)]
    pub fn snapshot_into(&self, target: &Path, strip_device_local: bool) -> Result<(), String> {
        self.snapshot_into_with_free_space(target, strip_device_local, compact::free_bytes)
    }

    /// [snapshot_into]，目标所在卷的空闲空间由 [free] 给（测试注入）。
    #[cfg(test)]
    pub(crate) fn snapshot_into_with_free_space(
        &self,
        target: &Path,
        strip_device_local: bool,
        free: impl Fn(&Path) -> Option<u64>,
    ) -> Result<(), String> {
        if target.exists() {
            return Err(format!("{} already exists", target.display()));
        }
        let target_str = target
            .to_str()
            .ok_or_else(|| "snapshot path is not UTF-8".to_string())?;
        {
            let r = self.reader()?;
            let pragma = |name: &str| -> Result<u64, String> {
                r.query_row(&format!("PRAGMA {name}"), [], |row| row.get::<_, i64>(0))
                    .map(|v| v.max(0) as u64)
                    .map_err(|e| e.to_string())
            };
            let live = pragma("page_size")?
                * pragma("page_count")?.saturating_sub(pragma("freelist_count")?);
            let need = live.saturating_add(compact::MARGIN);
            if let Some(free) = free(target).filter(|&f| f < need) {
                return Err(format!(
                    "{SNAPSHOT_NO_SPACE}{}",
                    serde_json::json!({"need": need, "free": free})
                ));
            }
            // 源库是老的 NONE：只记下「下一次 VACUUM 用 INCREMENTAL」（连接上的 nextAutovac；NONE 改 INCREMENTAL 在
            // 已建好的库上不写文件头，所以只读连接上也能设），VACUUM INTO 按它建目标文件。源库已是 INCREMENTAL / FULL
            // 时目标随源库，不用设——那时这条 PRAGMA 会去写文件头，只读的读连接上直接报错。
            if pragma("auto_vacuum")? == 0 {
                r.execute_batch("PRAGMA auto_vacuum = INCREMENTAL;")
                    .map_err(|e| e.to_string())?;
            }
            r.execute("VACUUM INTO ?1", [target_str])
                .map_err(|e| e.to_string())?;
        }
        if strip_device_local {
            let snap = Connection::open(target).map_err(|e| e.to_string())?;
            configure(&snap)?;
            snap.execute_batch(
                // srs_event_local 不删：它的 server_time 是迁移来的旧修改记录 / 外来带戳事件的排序键（S），
                // 删了恢复出来的设备会按另一种顺序解寄存器、与其它设备分叉。发件箱列早已无人读写。
                "BEGIN; UPDATE srs_event_local SET outbox_seq = NULL; DELETE FROM srs_local_state; \
                 DELETE FROM srs_sent_batches; DELETE FROM srs_notes_cache; \
                 DELETE FROM srs_cards_cache; DELETE FROM srs_stat_reviews; \
                 DELETE FROM srs_meta WHERE key = 'legacy_import'; \
                 DELETE FROM sync2_self; DELETE FROM sync2_pending; DELETE FROM sync2_segments; \
                 DELETE FROM sync2_locations; DELETE FROM sync2_rewrites; DELETE FROM sync2_obsolete; \
                 DELETE FROM srs_meta WHERE key LIKE 'sync2_digest/%'; \
                 DELETE FROM srs_meta WHERE key LIKE 'sync2_former/%'; \
                 COMMIT;",
            )
            .map_err(|e| e.to_string())?;
            // 收回清掉的页，不整库重写：快照建成时是 INCREMENTAL（见上）就原地收缩、一直 step 到空闲链表清空
            // （compact::incremental_vacuum；只 step 一次只收 1–2 页）；FULL 在上面的 COMMIT 时已自动收掉。
            let auto: i64 = snap
                .query_row("PRAGMA auto_vacuum", [], |r| r.get(0))
                .map_err(|e| e.to_string())?;
            match auto {
                2 => compact::incremental_vacuum(&snap, None).map_err(|e| e.to_string())?,
                1 => {}
                _ => {
                    return Err(format!(
                        "snapshot auto_vacuum is {auto}, expected INCREMENTAL"
                    ));
                }
            }
        }
        Ok(())
    }

    // ------------------------------------------------------------ 测试用的原始通道

    /// 测试专用的原始通道：在写连接上执行一条任意语句（测试里直接改库造场景——改缓存行、删本机状态行、装触发器；
    /// `ffsrs_store_exec` mode 4，Dart `SrsCore.debugExecRaw`）。生产代码不用它：每一笔写入都是内核命令，每一次读都是
    /// 内核的读命令。
    ///
    /// 语句跑完写连接必须回到 autocommit：BEGIN / SAVEPOINT 之类会让事务跨调用留着的语句当场回滚并报错——原始通道
    /// 也不能在写连接上留下别的命令会落进去的事务。旧库搬迁进行中（`legacy_open`）同样拒绝。
    ///
    /// 返回页：[select] 为真 = 首行列名 + 结果行（PRAGMA 之类有结果行的语句）；否则一行 `[变更行数, last_insert_rowid]`。
    ///
    /// 只在测试构建与带 cargo feature `raw_sql` 的库里有（发布构建里能写库的这段代码不在，C 入口报 [RAW_SQL_ABSENT]）。
    #[cfg(any(test, feature = "raw_sql"))]
    pub fn exec_raw(&self, sql: &str, params: &[Value], select: bool) -> Result<Vec<u8>, String> {
        // 先取写锁再看 `legacy_open`（同 [SrsCore::legacy_page]）：搬迁中 panic 后，恢复在取锁时才结束搬迁。
        let w = self.writer()?;
        if self.legacy_open.load(Ordering::SeqCst) {
            return Err("legacy import in progress".into());
        }
        let out = Self::exec_on(&w, sql, params, select);
        if !w.is_autocommit() {
            w.execute_batch("ROLLBACK")
                .map_err(|e| format!("srs: raw exec: roll back a transaction left open: {e}"))?;
            return Err(format!(
                "srs: raw exec must not leave a transaction open on the write connection: {sql}"
            ));
        }
        #[cfg(feature = "id_audit")]
        ids::audit::take(&w, sql)?;
        out
    }

    /// 读命令的并发上限（查询道只读连接池的连接数上限，store/read_pool.rs `read_concurrency`）：Dart 侧
    /// 查询道的 worker 数取它（`ffsrs_store_read_concurrency`），两边不各写一份常量。
    #[cfg(test)]
    pub fn read_concurrency(&self) -> usize {
        self.query_readers.cap()
    }

    /// 查询道的只读连接池眼下开着的连接数（空闲 + 借出），内存诊断用。
    #[cfg(test)]
    pub fn pooled_readers(&self) -> usize {
        self.query_readers.live()
    }

    /// 库文件与 `-wal` 的当前字节数（拿不到记 0），内存 / 存储诊断用。
    pub fn file_sizes(&self) -> (u64, u64) {
        let len = |p: &Path| std::fs::metadata(p).map_or(0, |m| m.len());
        let mut wal = self.path.clone().into_os_string();
        wal.push("-wal");
        (len(&self.path), len(Path::new(&wal)))
    }

    /// [SrsCore::exec_raw] 的执行体（测试也直接在别的连接上用）：只在测试构建与带 `raw_sql` 的库里有。
    #[cfg(any(test, feature = "raw_sql"))]
    fn exec_on(
        conn: &Connection,
        sql: &str,
        params: &[Value],
        select: bool,
    ) -> Result<Vec<u8>, String> {
        let mut stmt = conn
            .prepare_cached(sql)
            .map_err(|e| format!("{e} in {sql}"))?;
        if !select {
            let changes = stmt
                .execute(rusqlite::params_from_iter(params.iter()))
                .map_err(|e| format!("{e} in {sql}"))?;
            return Ok(rows::encode(
                2,
                &[vec![
                    Value::Integer(changes as i64),
                    Value::Integer(conn.last_insert_rowid()),
                ]],
            ));
        }
        let n = stmt.column_count();
        let names: Vec<Value> = stmt
            .column_names()
            .iter()
            .map(|c| Value::Text((*c).to_string()))
            .collect();
        let id_cols = ids::id_columns(&stmt);
        let mut out = Vec::with_capacity(4096);
        out.extend_from_slice(&0u32.to_le_bytes());
        out.extend_from_slice(&(n as u32).to_le_bytes());
        for v in &names {
            rows::push_value(&mut out, v.into());
        }
        let mut count: u32 = 1;
        let mut q = stmt
            .query(rusqlite::params_from_iter(params.iter()))
            .map_err(|e| format!("{e} in {sql}"))?;
        while let Some(row) = q.next().map_err(|e| e.to_string())? {
            for i in 0..n {
                let v = row.get_ref(i).map_err(|e| e.to_string())?;
                match ids::outward(&id_cols, i, v) {
                    Some(t) => rows::push_value(&mut out, ValueRef::Text(t.as_bytes())),
                    None => rows::push_value(&mut out, v),
                }
            }
            count += 1;
        }
        out[0..4].copy_from_slice(&count.to_le_bytes());
        Ok(out)
    }

    /// [SrsCore::exec_raw] 的批量版（测试专用，`ffsrs_store_exec_batch`，Dart `SrsCore.debugExecBatchRaw`）：
    /// `statements[i]` 配若干组参数，按给定顺序在**一个 SAVEPOINT** 里执行，任何一条出错整批回滚。同 [SrsCore::exec_raw]
    /// 只在测试构建与带 `raw_sql` 的库里有。
    #[cfg(any(test, feature = "raw_sql"))]
    pub fn exec_batch_raw(
        &self,
        statements: &[&str],
        applications: &[(usize, Vec<Value>)],
    ) -> Result<(), String> {
        // 先取写锁再看 `legacy_open`（同 [SrsCore::exec_raw]）。
        let w = self.writer()?;
        if self.legacy_open.load(Ordering::SeqCst) {
            return Err("legacy import in progress".into());
        }
        let out = sync2::in_savepoint(&w, |c| {
            for (index, args) in applications {
                let sql = statements
                    .get(*index)
                    .ok_or_else(|| format!("batch statement index {index} out of range"))?;
                let mut stmt = c.prepare_cached(sql).map_err(|e| format!("{e} in {sql}"))?;
                stmt.execute(rusqlite::params_from_iter(args.iter()))
                    .map_err(|e| format!("{e} in {sql}"))?;
            }
            Ok(())
        });
        #[cfg(feature = "id_audit")]
        ids::audit::take(&w, "")?;
        out
    }

    /// 写连接当前是否在事务里（测试用）。
    pub fn in_transaction(&self) -> Result<bool, String> {
        Ok(!self.writer()?.is_autocommit())
    }

    // ------------------------------------------------------------ 直读命令

    /// 卡片历史的当前状态，直接从写连接读日志：
    /// `groups[g]` 是第 g 份历史的血统（自己 + 全部前身的卡 ID）。输出布局同
    /// `history::encode_states`。日志原文与服务器时刻一条 JOIN 取出，不跨 isolate、不回 Dart。
    pub fn history_states(&self, groups: &[Vec<String>]) -> Result<Vec<u8>, String> {
        history_states_of(groups, &self.writer_logs(groups)?)
    }

    /// 有效复习投影（`srs_stat_reviews` 的行），同样直读写连接：`groups[g]` 是第 g 个归属组（归属卡在前，
    /// 再列出归它的前身卡），日志合在一起按 [crate::history::stats_from_json] 投影。归属由 Dart 按血统与
    /// 可见性定（`SrsDbStore._refreshStatProjection`）。输出见 [stat_projection_of]。
    pub fn stat_projection(&self, groups: &[Vec<String>]) -> Result<Vec<u8>, String> {
        stat_projection_of(groups, &self.writer_logs(groups)?)
    }

    /// 这些组里全部卡的日志（[LogRow]：存储值 + 服务器时刻 + 列；写连接，一条 JOIN 按块取）。
    fn writer_logs(
        &self,
        groups: &[Vec<String>],
    ) -> Result<std::collections::HashMap<String, Vec<LogRow>>, String> {
        let w = self.writer()?;
        logs_of(&w, groups)
    }
}

/// [SrsCore::history_states] 的计算：[logs] 是组里各卡的日志（卡 → 行）。协议 3 与新代（`store/gen4/cmd/training.rs`，
/// 按血统重放写回的日志）共用。
pub(crate) fn history_states_of(
    groups: &[Vec<String>],
    logs: &std::collections::HashMap<String, Vec<LogRow>>,
) -> Result<Vec<u8>, String> {
    let empty: Vec<LogRow> = Vec::new();
    let mut states = Vec::with_capacity(groups.len());
    for g in groups {
        let mut stored: Vec<crate::history::StoredLog<'_>> = Vec::new();
        for c in g {
            for (j, s, cols, order_id) in logs.get(c).unwrap_or(&empty) {
                stored.push((j, *s, cols.as_ref(), order_id.as_deref()));
            }
        }
        states.push(crate::history::state_from_stored(&stored)?);
    }
    Ok(crate::history::encode_states(&states))
}

/// [SrsCore::stat_projection] 的计算（协议 3 与新代共用，[logs] 同 [history_states_of]）。
///
/// 输出是一页行（`rows::encode`，9 列）：归属组下标, logId, occurredAt, utcOffsetMin, rating|NULL,
/// kind, durationMs, prevDueDay|NULL, maturityDelta。
pub(crate) fn stat_projection_of(
    groups: &[Vec<String>],
    logs: &std::collections::HashMap<String, Vec<LogRow>>,
) -> Result<Vec<u8>, String> {
    let empty: Vec<LogRow> = Vec::new();
    let mut out: Vec<Vec<Value>> = Vec::new();
    let opt = |v: Option<i64>| v.map_or(Value::Null, Value::Integer);
    for (gi, g) in groups.iter().enumerate() {
        let mut stored: Vec<crate::history::StoredLog<'_>> = Vec::new();
        for c in g {
            for (j, s, cols, order_id) in logs.get(c).unwrap_or(&empty) {
                stored.push((j, *s, cols.as_ref(), order_id.as_deref()));
            }
        }
        for r in crate::history::stats_from_stored(&stored)? {
            out.push(vec![
                Value::Integer(gi as i64),
                Value::Text(r.log_id),
                Value::Integer(r.occurred_at),
                Value::Integer(r.utc_off),
                opt(r.rating),
                Value::Integer(r.kind),
                Value::Integer(r.dur),
                opt(r.prev_due_day),
                Value::Integer(r.maturity_delta),
            ]);
        }
    }
    Ok(rows::encode(9, &out))
}

impl SrsCore {
    // ------------------------------------------------------------ 测试 / 诊断

    /// 在读连接上跑一条只读 SQL，结果按 [rows] 编码；第一行是列名（文本）。只给测试与诊断用：
    /// 产品代码一律走粗粒度命令。
    #[cfg(test)]
    pub fn debug_query(&self, sql: &str, params: &[Value]) -> Result<Vec<u8>, String> {
        query_rows(&*self.reader()?, sql, params)
    }

    /// 按库文件路径另开一条旁路连接（[flags] 打开、[setup] 配置）并登记（[SrsCore::close] 逐个关掉）。开的时候借着一条
    /// 内核读连接：与 [SrsCore::close]（先关内核读连接池、等借出的放回）互斥，库已关闭就报「已关闭」，不会按路径
    /// 把关库后可能已被删换的库文件重新打开。
    #[cfg(test)]
    fn register_side(
        &self,
        flags: OpenFlags,
        setup: impl FnOnce(&Connection) -> Result<(), String>,
    ) -> Result<Arc<SideConnection>, String> {
        let _open = self.reader()?;
        let conn = Connection::open_with_flags(&self.path, flags)
            .map_err(|e| format!("open side connection {}: {e}", self.path.display()))?;
        setup(&conn)?;
        let side = Arc::new(SideConnection {
            conn: Mutex::new(Some(conn)),
        });
        // 只是一张弱引用表：panic 毒化过照常用。
        let mut all = lock_recovering(&self.side_conns, |_| Ok(()))?;
        all.retain(|w| w.strong_count() > 0);
        all.push(Arc::downgrade(&side));
        Ok(side)
    }

    /// 把 WAL 并回主库（PASSIVE），在一条单独开的连接上做：不占写连接，并回期间本机作答照常写入（SQLite 的
    /// checkpoint 锁与写锁互不相干，PASSIVE 也不等读者）。大批写入暂停自动 checkpoint 之后收尾用（Dart
    /// `SrsDbStore.bulkWrites`）：在写连接上并回几十 MB 的 WAL 要几百毫秒，那期间所有写入都排在它后面。
    /// 这条连接登记成旁路连接，库关闭时等它做完再关。返回 `{busy, log, checkpointed}`（`PRAGMA wal_checkpoint` 的三列）。
    #[cfg(test)]
    pub fn wal_checkpoint(&self) -> Result<serde_json::Value, String> {
        let session = self.register_side(
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
            |conn| {
                conn.busy_timeout(Duration::from_millis(5000))
                    .map_err(|e| e.to_string())
            },
        )?;
        let out = {
            let guard = lock_recovering(&session.conn, |_| Ok(()))?;
            let conn = guard.as_ref().ok_or(CLOSED)?;
            conn.query_row("PRAGMA wal_checkpoint(PASSIVE)", [], |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, i64>(1)?,
                    r.get::<_, i64>(2)?,
                ))
            })
            .map_err(|e| e.to_string())
        };
        session.close();
        let (busy, log, checkpointed) = out?;
        Ok(serde_json::json!({"busy": busy != 0, "log": log, "checkpointed": checkpointed}))
    }
}

/// 这些组里全部卡的日志原文 + 服务器时刻（[conn] 上一条 JOIN 按块取）。
/// [logs_of] 的一条：(存储值, 服务器时刻, 瘦存时的列, 别名归一前的排序 ID)。读 `jslim` + 列（store/slim.rs `LOG_READ`），不经逐行
/// 拼回的 `json`。
pub(crate) type LogRow = (
    String,
    Option<i64>,
    Option<crate::history::LogCols>,
    Option<String>,
);

pub(crate) fn logs_of(
    conn: &rusqlite::Connection,
    groups: &[Vec<String>],
) -> Result<std::collections::HashMap<String, Vec<LogRow>>, String> {
    let mut wanted: Vec<&str> = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for g in groups {
        for c in g {
            if seen.insert(c.as_str()) {
                wanted.push(c.as_str());
            }
        }
    }
    let mut logs: std::collections::HashMap<String, Vec<LogRow>> =
        std::collections::HashMap::with_capacity(wanted.len());
    for chunk in wanted.chunks(500) {
        let marks = vec!["srs_id(?)"; chunk.len()].join(", ");
        let sql = format!(
            "SELECT srs_idt(l.card_id) AS card_id, e.server_time, {} FROM srs_review_logs l                  LEFT JOIN srs_event_local e ON e.event_id = l.id WHERE l.card_id IN ({marks})",
            slim::LOG_READ
        );
        let mut stmt = conn.prepare_cached(&sql).map_err(|e| e.to_string())?;
        let mut q = stmt
            .query(rusqlite::params_from_iter(chunk.iter()))
            .map_err(|e| e.to_string())?;
        while let Some(row) = q.next().map_err(|e| e.to_string())? {
            let card: String = row.get(0).map_err(|e| e.to_string())?;
            let st: Option<i64> = row.get(1).map_err(|e| e.to_string())?;
            let (json, cols) = slim::log_row(row, 2).map_err(|e| e.to_string())?;
            logs.entry(card).or_default().push((json, st, cols, None));
        }
    }
    Ok(logs)
}

#[cfg(test)]
mod tests_v15_upgrade;
#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ffsrs_store_{}_{}_{}",
            name,
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir.join("srs.db")
    }

    fn count(core: &SrsCore, table: &str) -> i64 {
        core.reader()
            .unwrap()
            .query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
            .unwrap()
    }

    /// `bulk_cache`（Dart `bulkWrites`）：内核按库计嵌套深度，只有最外层改写连接的 `wal_autocheckpoint`、并记下原值，
    /// 最内层结束时不动、最外层结束时恢复原值（不是缓省 1000）；没有配对的结束报错、深度不动。
    #[test]
    fn bulk_writes_nest_by_depth_and_restore_the_original_autocheckpoint() {
        let p = temp("bulk_depth");
        let core = SrsCore::open(&p).unwrap();
        let auto = |core: &SrsCore| -> i64 {
            core.writer()
                .unwrap()
                .query_row("PRAGMA wal_autocheckpoint", [], |r| r.get(0))
                .unwrap()
        };
        let bulk = |on: bool| {
            let mut blobs = Vec::new();
            let mut files = Vec::new();
            legacy3::sync2_dispatch(
                &core,
                &serde_json::json!({"op": "bulk_cache", "on": on}),
                &mut blobs,
                &mut files,
            )
            .map(|v| v["depth"].as_u64().unwrap())
        };
        core.writer()
            .unwrap()
            .execute_batch("PRAGMA wal_autocheckpoint = 777")
            .unwrap();
        assert_eq!(bulk(true), Ok(1));
        assert_eq!(auto(&core), BULK_WAL_AUTOCHECKPOINT_PAGES);
        assert!(core.bulk_holds_cache.load(Ordering::Relaxed));
        assert_eq!(bulk(true), Ok(2));
        assert_eq!(bulk(false), Ok(1));
        assert_eq!(
            auto(&core),
            BULK_WAL_AUTOCHECKPOINT_PAGES,
            "the inner end leaves the bulk threshold"
        );
        assert!(core.bulk_holds_cache.load(Ordering::Relaxed));
        assert_eq!(bulk(false), Ok(0));
        assert_eq!(
            auto(&core),
            777,
            "the outermost end restores the saved value"
        );
        assert!(!core.bulk_holds_cache.load(Ordering::Relaxed));
        let err = bulk(false).unwrap_err();
        assert!(err.contains("without a matching on"), "{err}");
        assert_eq!(bulk(true), Ok(1), "an unmatched end leaves the depth at 0");
        assert_eq!(bulk(false), Ok(0));
    }

    /// 关闭与在途调用互斥：另一线程正拿着读连接时 close 等它跑完；之后的命令报已关闭，文件可删。
    /// （回归：拥有者关库时后台 isolate 的命令还在跑，原来直接 free 结构体 → use-after-free。）
    #[test]
    fn close_waits_for_in_flight_calls_and_rejects_later_ones() {
        use std::sync::{Arc, Barrier};
        use std::time::Instant;

        let p = temp("close_inflight");
        let core = Arc::new(SrsCore::open(&p).unwrap());
        let started = Arc::new(Barrier::new(2));
        let worker = {
            let core = Arc::clone(&core);
            let started = Arc::clone(&started);
            std::thread::spawn(move || {
                let conn = core.reader().unwrap();
                started.wait();
                std::thread::sleep(Duration::from_millis(300));
                conn.query_row("SELECT COUNT(*) FROM sqlite_master", [], |r| {
                    r.get::<_, i64>(0)
                })
                .unwrap()
            })
        };
        started.wait();
        let t0 = Instant::now();
        core.close();
        assert!(
            t0.elapsed() >= Duration::from_millis(200),
            "close returned while another thread was still using the reader"
        );
        assert!(worker.join().unwrap() > 0);
        assert_eq!(core.reader().err().as_deref(), Some("srs store is closed"));
        assert_eq!(core.writer().err().as_deref(), Some("srs store is closed"));
        assert!(core.debug_query("SELECT 1", &[]).is_err());
        core.close();
        std::fs::remove_dir_all(p.parent().unwrap()).unwrap();
        // 关库后另开旁路连接（并回 WAL）同样报已关闭，不按路径把（已删掉的）库文件重新打开。
        assert_eq!(core.wal_checkpoint().err().as_deref(), Some(CLOSED));
        assert!(!p.exists(), "wal_checkpoint reopened srs.db after close");
    }

    /// 关库关掉还开着的旁路连接：旁路连接上在途的操作跑完 close 才返回，之后再用报已关闭，
    /// close 返回时库文件已无打开的连接（Windows 下可删 / 改名）。
    #[test]
    fn close_ends_open_side_connections_and_releases_the_file() {
        use std::sync::Barrier;
        use std::time::Instant;

        let p = temp("close_side");
        let core = Arc::new(SrsCore::open(&p).unwrap());
        let ro = OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let idle = core.register_side(ro, |_| Ok(())).unwrap();
        let busy = core.register_side(ro, |_| Ok(())).unwrap();
        let started = Arc::new(Barrier::new(2));
        let worker = {
            let (busy, started) = (Arc::clone(&busy), Arc::clone(&started));
            std::thread::spawn(move || {
                // 拿着旁路连接的锁做一次慢读，close 必须等它。
                let guard = busy.conn.lock().unwrap();
                started.wait();
                std::thread::sleep(Duration::from_millis(300));
                guard
                    .as_ref()
                    .unwrap()
                    .query_row("SELECT COUNT(*) FROM sqlite_master", [], |r| {
                        r.get::<_, i64>(0)
                    })
                    .unwrap()
            })
        };
        started.wait();
        let t0 = Instant::now();
        core.close();
        assert!(
            t0.elapsed() >= Duration::from_millis(200),
            "close returned while a side connection was still in use"
        );
        assert!(worker.join().unwrap() > 0);
        for s in [&idle, &busy] {
            assert!(
                s.conn.lock().unwrap().is_none(),
                "side connection left open"
            );
        }
        // 旁路连接对象还活着，但连接都没了：库文件能改名、能删。
        let moved = p.with_file_name("srs.moved.db");
        std::fs::rename(&p, &moved).unwrap();
        std::fs::remove_file(&moved).unwrap();
        idle.close();
        drop((idle, busy));
        std::fs::remove_dir_all(p.parent().unwrap()).unwrap();
    }

    #[test]
    fn open_creates_schema_and_is_idempotent() {
        let p = temp("open");
        {
            let core = SrsCore::open(&p).unwrap();
            assert!(!core.legacy_imported().unwrap());
            for t in schema::TABLES {
                assert_eq!(count(&core, t.name), 0);
            }
        }
        let core = SrsCore::open(&p).unwrap();
        let idx: i64 = core
            .reader()
            .unwrap()
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name LIKE 'idx_srs_%'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        // v1–v8 的 14 条 + v9 的 6 条队列 / 计数 / 日志索引 + v13 的 2 条 AnkiConnect 数字 id 索引 + v15 的查重索引，
        // 减去 v16 去掉的 idx_srs_review_logs_profile_time，加 v25 的按作品出卡索引。
        assert_eq!(idx, 23);
    }

    #[test]
    fn schema_v1_database_upgrades_to_v2_indexes() {
        let p = temp("schema_v1");
        {
            let core = SrsCore::open(&p).unwrap();
            core.writer()
                .unwrap()
                .execute_batch(
                    "DROP INDEX idx_srs_field_edits_profile_register; DROP INDEX idx_srs_notes_cache_type; \
                     DROP INDEX idx_srs_notes_cache_pending; UPDATE srs_meta SET value = '1' WHERE key = 'schema';",
                )
                .unwrap();
        }
        let core = SrsCore::open(&p).unwrap();
        let r = core.reader().unwrap();
        let n: i64 = r
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name IN \
                 ('idx_srs_field_edits_profile_register','idx_srs_notes_cache_type','idx_srs_notes_cache_pending')",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(n, 3);
        let v: String = r
            .query_row(
                "SELECT value FROM srs_meta WHERE key = 'schema'",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(v, schema::SCHEMA_VERSION.to_string());
    }

    #[test]
    fn legacy_import_roundtrip_and_rollback() {
        let p = temp("legacy");
        let core = SrsCore::open(&p).unwrap();
        let page = rows::encode(
            3,
            &[
                vec![
                    Value::Text("e1".into()),
                    Value::Text("p".into()),
                    Value::Text("{}".into()),
                ],
                vec![
                    Value::Text("e2".into()),
                    Value::Text("p".into()),
                    Value::Text("{\"a\":1}".into()),
                ],
            ],
        );
        core.legacy_begin().unwrap();
        assert_eq!(core.legacy_page("srs_unknown_events", &page).unwrap(), 2);
        core.legacy_abort().unwrap();
        assert_eq!(count(&core, "srs_unknown_events"), 0);
        assert!(!core.legacy_imported().unwrap());

        core.legacy_begin().unwrap();
        core.legacy_page("srs_unknown_events", &page).unwrap();
        assert!(core.legacy_page("srs_nope", &page).is_err());
        let bad_cols = rows::encode(2, &[vec![Value::Text("x".into()), Value::Null]]);
        assert!(core.legacy_page("srs_unknown_events", &bad_cols).is_err());
        core.legacy_commit().unwrap();
        assert!(core.legacy_imported().unwrap());
        assert_eq!(count(&core, "srs_unknown_events"), 2);
        assert!(core.legacy_begin().is_err());
    }

    #[test]
    fn snapshot_strips_device_local_tables() {
        let p = temp("snap");
        let core = SrsCore::open(&p).unwrap();
        core.legacy_begin().unwrap();
        // 本机状态占几百页：剥掉后腾出的页要真的从快照文件里收掉。
        let big = format!("{{\"pad\":\"{}\"}}", "x".repeat(4000));
        let local: Vec<Vec<Value>> = (0..300)
            .map(|i| vec![Value::Text(format!("p{i}")), Value::Text(big.clone())])
            .collect();
        core.legacy_page("srs_local_state", &rows::encode(2, &local))
            .unwrap();
        core.legacy_page(
            "srs_unknown_events",
            &rows::encode(
                3,
                &[vec![
                    Value::Text("e".into()),
                    Value::Text("p".into()),
                    Value::Text("{}".into()),
                ]],
            ),
        )
        .unwrap();
        core.legacy_commit().unwrap();
        let snap = p.with_file_name("snap.db");
        core.snapshot_into(&snap, true).unwrap();
        let whole = p.with_file_name("whole.db");
        core.snapshot_into(&whole, false).unwrap();
        {
            let raw = Connection::open(&snap).unwrap();
            let pragma = |n: &str| {
                raw.query_row(&format!("PRAGMA {n}"), [], |r| r.get::<_, i64>(0))
                    .unwrap()
            };
            assert_eq!(pragma("auto_vacuum"), 2, "new databases are INCREMENTAL");
            assert_eq!(pragma("freelist_count"), 0, "stripped pages reclaimed");
        }
        let (snap_len, whole_len) = (
            std::fs::metadata(&snap).unwrap().len(),
            std::fs::metadata(&whole).unwrap().len(),
        );
        assert!(
            snap_len + 200 * 4096 < whole_len,
            "stripped {snap_len} vs whole {whole_len}"
        );
        let s = SrsCore::open(&snap).unwrap();
        assert_eq!(count(&s, "srs_local_state"), 0);
        assert_eq!(count(&s, "srs_unknown_events"), 1);
        assert!(!s.legacy_imported().unwrap());
    }

    /// 老库（`auto_vacuum = NONE`，整理改版之前建的）做快照：快照文件照样建成 INCREMENTAL、剥表后原地收空，不对快照
    /// 整库 VACUUM（第二次整份重写）；源库本身不被改动。空间不够「有效数据 + 余量」就报 [SNAPSHOT_NO_SPACE]，目标
    /// 一个字节都不写。
    #[test]
    fn snapshot_of_legacy_db_is_incremental_and_checks_free_space() {
        let p = temp("snap-legacy");
        {
            let core = SrsCore::open(&p).unwrap();
            core.legacy_begin().unwrap();
            let big = format!("{{\"pad\":\"{}\"}}", "x".repeat(4000));
            let local: Vec<Vec<Value>> = (0..300)
                .map(|i| vec![Value::Text(format!("p{i}")), Value::Text(big.clone())])
                .collect();
            core.legacy_page("srs_local_state", &rows::encode(2, &local))
                .unwrap();
            core.legacy_commit().unwrap();
        }
        {
            let raw = Connection::open(&p).unwrap();
            ids::register(&raw).unwrap();
            slim::register(&raw).unwrap();
            sync2::digest::register(&raw).unwrap();
            raw.execute_batch("PRAGMA auto_vacuum = NONE; VACUUM;")
                .unwrap();
        }
        let core = SrsCore::open(&p).unwrap();
        let src_auto = |core: &SrsCore| {
            core.reader()
                .unwrap()
                .query_row("PRAGMA auto_vacuum", [], |r| r.get::<_, i64>(0))
                .unwrap()
        };
        assert_eq!(src_auto(&core), 0, "source is a legacy NONE database");

        let (live, page) = {
            let r = core.reader().unwrap();
            let pragma = |n: &str| {
                r.query_row(&format!("PRAGMA {n}"), [], |row| row.get::<_, i64>(0))
                    .unwrap() as u64
            };
            (
                pragma("page_size") * (pragma("page_count") - pragma("freelist_count")),
                pragma("page_size"),
            )
        };
        let short = p.with_file_name("short.db");
        let err = core
            .snapshot_into_with_free_space(&short, true, |_| Some(live + compact::MARGIN - 1))
            .unwrap_err();
        assert!(err.starts_with(SNAPSHOT_NO_SPACE), "{err}");
        let detail: serde_json::Value =
            serde_json::from_str(&err[SNAPSHOT_NO_SPACE.len()..]).unwrap();
        assert_eq!(detail["need"], live + compact::MARGIN);
        assert!(
            !short.exists(),
            "nothing written when there is not enough room"
        );

        let snap = p.with_file_name("snap-legacy.db");
        core.snapshot_into_with_free_space(&snap, true, |_| Some(live + compact::MARGIN))
            .unwrap();
        {
            let raw = Connection::open(&snap).unwrap();
            let pragma = |n: &str| {
                raw.query_row(&format!("PRAGMA {n}"), [], |r| r.get::<_, i64>(0))
                    .unwrap()
            };
            assert_eq!(
                pragma("auto_vacuum"),
                2,
                "snapshot of a legacy db is INCREMENTAL"
            );
            assert_eq!(
                pragma("freelist_count"),
                0,
                "stripped pages reclaimed in place"
            );
        }
        assert!(
            std::fs::metadata(&snap).unwrap().len() + 200 * page < live,
            "stripped snapshot is smaller"
        );
        assert_eq!(src_auto(&core), 0, "source database untouched");
        let s = SrsCore::open(&snap).unwrap();
        assert_eq!(count(&s, "srs_local_state"), 0);
    }

    #[test]
    fn debug_query_rejects_writes_and_encodes_header() {
        let p = temp("dbg");
        let core = SrsCore::open(&p).unwrap();
        assert!(core.debug_query("DELETE FROM srs_meta", &[]).is_err());
        let out = core
            .debug_query(
                "SELECT key, value FROM srs_meta WHERE key = ?1",
                &[Value::Text("schema".into())],
            )
            .unwrap();
        let (cols, rows) = rows::decode(&out).unwrap();
        assert_eq!(cols, 2);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0][0], Value::Text("key".into()));
        assert_eq!(rows[1][1], Value::Text(schema::SCHEMA_VERSION.to_string()));
    }
}

#[cfg(test)]
impl SrsCore {
    /// 测试：在查询道的只读连接上（[SrsCore::read_query]）取一个标量。
    pub(crate) fn query_scalar(&self, sql: &str) -> Result<Value, String> {
        self.read_query(|c| {
            c.query_row(sql, [], |r| r.get::<_, Value>(0))
                .map_err(|e| e.to_string())
        })
    }
}

#[cfg(test)]
mod exec_tests {
    use super::*;

    fn open(name: &str) -> SrsCore {
        let dir = std::env::temp_dir().join(format!("ffsrs_exec_{name}_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("srs.db");
        let _ = std::fs::remove_file(&p);
        let _ = std::fs::remove_file(dir.join("srs.db-wal"));
        let core = SrsCore::open(&p).unwrap();
        core.legacy_mark_none().unwrap();
        core
    }

    const INSERT: &str =
        "INSERT INTO srs_unknown_events (id, profile_uid, json) VALUES (srs_id(?1), 'p', '{}')";

    fn count(core: &SrsCore) -> Value {
        core.query_scalar("SELECT COUNT(*) FROM srs_unknown_events")
            .unwrap()
    }

    /// 原始通道（测试专用）：写语句返回 `[变更行数, last_insert_rowid]`，查询返回列名行 + 结果行；批量的整批一个
    /// SAVEPOINT，一条出错整批不落。
    #[test]
    fn raw_exec_runs_statements_on_the_writer_and_batches_atomically() {
        let core = open("raw");
        let r = core
            .exec_raw(INSERT, &[Value::Text("a".into())], false)
            .unwrap();
        let (_, rows) = rows::decode(&r).unwrap();
        assert_eq!(rows[0][0], Value::Integer(1));
        let s = core
            .exec_raw(
                "SELECT srs_idt(id) AS id FROM srs_unknown_events",
                &[],
                true,
            )
            .unwrap();
        let (cols, rows) = rows::decode(&s).unwrap();
        assert_eq!(cols, 1);
        assert_eq!(rows.len(), 2);
        core.exec_batch_raw(
            &[INSERT],
            &[
                (0, vec![Value::Text("b".into())]),
                (0, vec![Value::Text("c".into())]),
            ],
        )
        .unwrap();
        assert_eq!(count(&core), Value::Integer(3));
        assert!(
            core.exec_batch_raw(
                &[INSERT, "INSERT INTO nope VALUES (1)"],
                &[(0, vec![Value::Text("d".into())]), (1, vec![])],
            )
            .is_err()
        );
        assert_eq!(
            count(&core),
            Value::Integer(3),
            "the failed batch left a row"
        );
        assert!(core.exec_raw("SELECT nope", &[], true).is_err());
        assert!(!core.in_transaction().unwrap());
    }

    /// 原始通道也不能在写连接上留下跨调用的事务：BEGIN / SAVEPOINT 当场回滚并报错，之后的命令照常自己提交。
    #[test]
    fn raw_exec_refuses_to_leave_a_transaction_open() {
        let core = open("raw_tx");
        for sql in ["BEGIN", "BEGIN TRANSACTION", "SAVEPOINT s1"] {
            let err = core.exec_raw(sql, &[], true).unwrap_err();
            assert!(err.contains("must not leave a transaction open"), "{err}");
            assert!(!core.in_transaction().unwrap(), "{sql} left a transaction");
        }
        core.exec_raw(INSERT, &[Value::Text("a".into())], false)
            .unwrap();
        assert_eq!(count(&core), Value::Integer(1));
    }

    /// 查询道的连接是只读打开的：读命令里混进写语句直接报错、不执行，不会悄悄写到别处；也不在写连接上留下事务。
    #[test]
    fn the_query_lane_connection_is_read_only() {
        let core = open("readonly");
        core.exec_raw(INSERT, &[Value::Text("a".into())], false)
            .unwrap();
        for sql in [
            "INSERT INTO srs_unknown_events (id, profile_uid, json) VALUES ('r', 'p', '{}')",
            "UPDATE srs_unknown_events SET json = '[]'",
            "DELETE FROM srs_unknown_events",
        ] {
            let err = core
                .read_query(|c| c.execute(sql, []).map_err(|e| e.to_string()))
                .unwrap_err();
            assert!(err.contains("readonly"), "{sql}: {err}");
        }
        assert_eq!(count(&core), Value::Integer(1));
        assert!(!core.in_transaction().unwrap());
    }
}

#[cfg(test)]
mod read_routing_tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    fn open(name: &str) -> SrsCore {
        let dir = std::env::temp_dir().join(format!("ffsrs_route_{name}_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("srs.db");
        let _ = std::fs::remove_file(&p);
        let _ = std::fs::remove_file(dir.join("srs.db-wal"));
        let core = SrsCore::open(&p).unwrap();
        core.legacy_mark_none().unwrap();
        core
    }

    fn insert(core: &SrsCore, id: &str) {
        core.exec_raw(
            "INSERT INTO srs_unknown_events (id, profile_uid, json) VALUES (srs_id(?1), 'p', '{}')",
            &[Value::Text(id.into())],
            false,
        )
        .unwrap();
    }

    fn count(core: &SrsCore) -> Value {
        core.query_scalar("SELECT COUNT(*) FROM srs_unknown_events")
            .unwrap()
    }

    /// `last_insert_rowid()` 是每条连接自己的：写连接上刚插过行就非 0，读连接上恒为 0。用它看查询落在哪条连接上。
    fn on_writer(core: &SrsCore) -> bool {
        core.query_scalar("SELECT last_insert_rowid()").unwrap() != Value::Integer(0)
    }

    /// BUG-4013：SQLite 每条连接各映射一份主库文件。只有写连接按 [MMAP_BYTES] 映射；两个读连接池的连接
    /// 等次要连接只在 32 位进程上不映射（合计地址占用从 6–7 × 256 MB 收到 1 × 256 MB），64 位（含 iOS）照旧。
    #[test]
    fn only_primary_connections_reserve_mmap_address_space_on_32_bit() {
        let core = open("mmap_roles");
        let mmap =
            |c: &Connection| -> i64 { c.query_row("PRAGMA mmap_size", [], |r| r.get(0)).unwrap() };
        assert_eq!(mmap(&core.writer().unwrap()), MMAP_BYTES);
        let expected_secondary = if cfg!(target_pointer_width = "32") {
            0
        } else {
            MMAP_BYTES
        };
        assert_eq!(mmap(&core.reader().unwrap()), expected_secondary);
        assert_eq!(mmap_size_for(MmapRole::Secondary), expected_secondary);
        assert_eq!(
            mmap(&open_pool_reader(&core.path).unwrap()),
            expected_secondary
        );
        assert_eq!(
            core.read_query(|c| Ok(mmap(c))).unwrap(),
            expected_secondary
        );
    }

    /// 查询走读连接的已提交快照——写后立即读得到；一笔 Rust 写命令攥着写锁、事务还没提交时，
    /// 查询不排队（在写锁释放前就返回）也读不到那笔未提交的行；那笔提交后立刻读得到。
    #[test]
    fn select_reads_the_committed_snapshot_without_the_write_lock() {
        let core = Arc::new(open("outside"));
        insert(&core, "a");
        // 写后立即读（read-your-writes）：写在返回前已提交，读连接新开的读事务看得见。
        assert_eq!(count(&core), Value::Integer(1));
        assert!(!on_writer(&core), "the query ran on the writer");
        // 另一条线程攥着写锁、开着一笔没提交的写事务（Rust 写命令的形态：in_savepoint 在 autocommit 连接上自成事务）。
        let (held_tx, held_rx) = mpsc::channel::<()>();
        let (release_tx, release_rx) = mpsc::channel::<()>();
        let writer = {
            let core = Arc::clone(&core);
            std::thread::spawn(move || {
                let w = core.writer().unwrap();
                in_savepoint_for_test(&w, || {
                    w.execute("INSERT INTO srs_unknown_events (id, profile_uid, json) VALUES ('dirty', 'p', '{}')", [])
                        .unwrap();
                    held_tx.send(()).unwrap();
                    release_rx.recv().unwrap();
                });
            })
        };
        held_rx.recv().unwrap();
        let (done_tx, done_rx) = mpsc::channel::<Value>();
        let reader = {
            let core = Arc::clone(&core);
            std::thread::spawn(move || done_tx.send(count(&core)).unwrap())
        };
        // 写锁仍被攥着：查询必须自己返回（不等写锁），且看不到未提交的行。
        let seen = done_rx
            .recv_timeout(Duration::from_secs(5))
            .expect("query waited for the write lock");
        assert_eq!(seen, Value::Integer(1), "read an uncommitted row");
        reader.join().unwrap();
        release_tx.send(()).unwrap();
        writer.join().unwrap();
        // 那笔提交了：下一条查询立刻看得见。
        assert_eq!(count(&core), Value::Integer(2));
    }

    fn in_savepoint_for_test(conn: &Connection, body: impl FnOnce()) {
        conn.execute_batch("SAVEPOINT t").unwrap();
        body();
        conn.execute_batch("RELEASE t").unwrap();
    }
}

#[cfg(test)]
mod direct_tests {
    use super::*;

    #[test]
    fn history_states_reads_the_logs_on_the_writer() {
        let dir = std::env::temp_dir().join(format!("ffsrs_hist_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("srs.db");
        let _ = std::fs::remove_file(&p);
        let core = SrsCore::open(&p).unwrap();
        core.legacy_mark_none().unwrap();
        // 没有日志：新卡状态。
        let empty = core.history_states(&[vec!["c1".into()]]).unwrap();
        let expect_new =
            crate::history::encode_states(&[crate::history::state_from_json(&[], &[]).unwrap()]);
        assert_eq!(empty, expect_new);
        core.exec_raw(
            "INSERT INTO srs_review_logs (id, profile_uid, card_id, kind, rating, occurred_at, \
             review_type, origin, duration_ms, jslim) VALUES ('x', 'p', 'c1', 'k', NULL, 0, 'r', 'o', 0, 'not json')",
            &[],
            false,
        )
        .unwrap();
        // 新插的那行（坏 JSON）被读到了 → 解析报错。
        assert!(core.history_states(&[vec!["c1".into()]]).is_err());
        core.exec_raw("DELETE FROM srs_review_logs WHERE id = 'x'", &[], false)
            .unwrap();
        assert_eq!(
            core.history_states(&[vec!["c1".into()]]).unwrap(),
            expect_new
        );
    }

    fn log(id: &str, card: &str, ms: i64, rtype: &str, rating: i64, res: &str) -> String {
        format!(
            r#"{{"id":"{id}","p":"p","card":"{card}","kind":"review","hlc":"{ms}:0:w","at":{ms},"rtype":"{rtype}","rating":{rating},"dur":1500,"utcOff":540,"res":{res}}}"#
        )
    }

    #[test]
    fn stat_projection_classifies_on_the_merged_history_of_the_owner_group() {
        let dir = std::env::temp_dir().join(format!("ffsrs_stat_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("srs.db");
        let _ = std::fs::remove_file(&p);
        let core = SrsCore::open(&p).unwrap();
        core.legacy_mark_none().unwrap();
        let day = 86_400_000;
        let mature = r#"{"queue":"review","ivl":30,"dueDay":100}"#;
        let a = log("a", "old", day, "learn", 3, mature);
        let b = log(
            "b",
            "c1",
            2 * day,
            "review",
            3,
            r#"{"queue":"review","ivl":5,"dueDay":105}"#,
        );
        let c = log("c", "c1", 3 * day, "review", 1, mature);
        let undo = r#"{"id":"u","p":"p","card":"c1","kind":"undo","hlc":"260000000:0:w","at":260000000,"revokes":"c"}"#;
        for (id, card, json) in [
            ("a", "old", a.as_str()),
            ("b", "c1", b.as_str()),
            ("c", "c1", c.as_str()),
            ("u", "c1", undo),
        ] {
            core.exec_raw(
                "INSERT INTO srs_review_logs (id, profile_uid, card_id, kind, rating, occurred_at, \
                 review_type, origin, duration_ms, jslim) VALUES (srs_id(?1), 'p', srs_id(?2), 'k', NULL, 0, 'r', 'o', 0, ?3)",
                &[Value::Text(id.into()), Value::Text(card.into()), Value::Text(json.into())],
                false,
            )
            .unwrap();
        }
        let page = core
            .stat_projection(&[vec!["c1".into(), "old".into()]])
            .unwrap();
        let (cols, rows) = rows::decode(&page).unwrap();
        assert_eq!(cols, 9);
        let row = |id: &str, at: i64, rating: i64, kind: i64, prev: Value, delta: i64| {
            vec![
                Value::Integer(0),
                Value::Text(id.into()),
                Value::Integer(at),
                Value::Integer(540),
                Value::Integer(rating),
                Value::Integer(kind),
                Value::Integer(1500),
                prev,
                Value::Integer(delta),
            ]
        };
        assert_eq!(
            rows,
            vec![
                // 前身卡的学习：新卡，学完即成熟。
                row("a", day, 3, 0, Value::Null, 1),
                // 本卡：前序（合并历史里前身那条）已是 30 天间隔 → 成熟复习，带上一条到期日；掉出成熟。
                row("b", 2 * day, 3, 3, Value::Integer(100), -1),
                // 被撤销的那条不在。
            ]
        );
    }
}

#[cfg(test)]
mod close_tests {
    use super::*;

    #[test]
    fn closing_folds_the_wal_back_into_the_main_file() {
        let dir = std::env::temp_dir().join(format!("ffsrs_close_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("srs.db");
        let _ = std::fs::remove_file(&p);
        {
            let core = SrsCore::open(&p).unwrap();
            core.legacy_mark_none().unwrap();
            core.exec_raw(
                "INSERT INTO srs_unknown_events (id, profile_uid, json) VALUES ('a', 'p', '{}')",
                &[],
                false,
            )
            .unwrap();
        }
        assert!(
            !p.with_file_name("srs.db-wal").exists(),
            "WAL left behind after close"
        );
        // 只拷主文件也拿得到数据。
        let copy = dir.join("copy.db");
        std::fs::copy(&p, &copy).unwrap();
        let c = SrsCore::open(&copy).unwrap();
        let n: i64 = c
            .reader()
            .unwrap()
            .query_row("SELECT COUNT(*) FROM srs_unknown_events", [], |r| r.get(0))
            .unwrap();
        assert_eq!(n, 1);
    }
}
