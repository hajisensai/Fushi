//! 协议 1 主库表 → 新代的一次性导入（拍板 design-srs-proto1-main-db-import，BUG-5834 的后续）：全局命令
//! `gen4_proto1_import`。
//!
//! 2026-10-23 之前复习数据在主库 `fushi.db` 的 9 张 `srs_*` 表里（协议 1）。当年的版本打开复习时先把它们逐行搬进
//! 协议 3 的 `srs.db`（`SrsCore::legacy_*`，同一事务写标记），再删主库的表；那条入口删掉之后，一直没打开过复习的老用户
//! 被挡在新版外面（`SrsLegacyMainDatabasePending`）。这里把那一步接回来，接在换代迁移前面：
//!
//! 1. **Dart 读主库**：Rust 绝不打开主库（同一进程两份 SQLite 同开一个文件，POSIX 上会互相清掉文件锁）。Dart 把这 9 张
//!    表原样导出成一份独立的 SQLite 文件（[import] 的 `source`，表名、列名同主库，行按主库 rowid 顺序），这里只读它。
//! 2. **内核写入**：在库目录里新建一份协议 3 库（[STAGE_FILE]，冻结的协议 3 代码 `SrsCore::open` 建到这一版的
//!    schema），在一个写事务里按 [PAGE_ROWS] 一页地读出来源的行写进去（与当年的搬迁同一段写法 `legacy_rows`：ID 列
//!    编码、瘦存 JSON）。
//! 3. **对拍**：每张表写完，在同一个事务里把写进去的行按写入前的形态读回（`legacy_readback`：ID 解码、JSON 读生成列），
//!    与来源比行数和整表摘要（每行各列带类型的字节编码取 BLAKE3，按行求和，与行序无关）。有一张对不上就整笔回滚、删掉
//!    临时文件、报 [PARITY]，什么都不留。
//! 4. **提交**：写标记（`legacy_import`）并提交 → 关掉内核（WAL 并回主文件，确认没有残留 WAL）→ 文件落盘 → 改名成
//!    `srs.db` 并落盘（`seal::rename_durable`）。**改名就是提交点。**之后目录里是一份「要迁移」的协议 3 库，由换代迁移
//!    （`migrate.rs`，同一个页面上紧接着跑）补完协议 3 的收尾（`prepare.rs`：包成操作、去重、重放），再做它自己的对拍迁成
//!    `srs4.db`——协议 1 的数据走的就是协议 3 用户同一条有对拍的路。
//!
//! 主库的表由 Dart 在本命令成功返回之后删（[import] 只读来源）。中断与续做：
//!
//! - 提交点之前（含对拍不过）：目录里只多一份临时文件（下次开跑先删），主库的表一行没动，重来从头导。
//! - 改名之后、Dart 删表之前：目录里已有 `srs.db`，主库残留的表按「已搬过」处理（与当年的搬迁同一判据：`srs.db` 在 =
//!   搬过），不再导第二遍。
//!
//! 只在库目录里还没有任何 SRS 库（`srs.db` / `srs4.db` / 迁移临时文件都不在）时做，拿着换代锁（[GenLock]）做：别的进程
//! 在迁移 / 建库时报错，不碰任何文件。

use std::path::Path;

use rusqlite::types::{Value, ValueRef};
use rusqlite::{Connection, OpenFlags, params};
use serde_json::{Map, Value as Json, json};

use super::files::{GEN4_FILE, GEN4_TEMP, GenLock, LEGACY_FILE};
use crate::store::{SrsCore, rows, schema, seal};

/// 导入中的协议 3 库（库目录里）。提交点 = 改名成 [LEGACY_FILE]。
pub const STAGE_FILE: &str = "srs.db-proto1";

/// 一页的行数（日志行带完整 JSON，几百字节；5000 行一页约 1–3 MB，与当年的搬迁相同）。
pub const PAGE_ROWS: i64 = 5000;

/// 对拍不过的错误前缀（后面是对不上的表与两边的行数）。
pub const PARITY: &str = "gen4 proto1 import: parity check failed";

/// 换代锁被别人拿着。
pub const LOCKED: &str = "gen4 proto1 import: another process holds the generation lock";

/// 库目录里已经有 SRS 库。
pub const ALREADY: &str = "gen4 proto1 import: the library directory already holds an SRS library";

/// 一张表的对拍值：行数与整表摘要（每行摘要的和，与行序无关）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Tally {
    pub rows: u64,
    pub sum: u128,
}

impl Tally {
    /// 记一行（[row_hash]）。
    fn add<'a>(&mut self, values: impl IntoIterator<Item = ValueRef<'a>>) {
        self.rows += 1;
        self.sum = self.sum.wrapping_add(row_hash(values));
    }
}

/// 一行的摘要：各列带类型的字节编码（rows.rs 的编码）取 BLAKE3 的前 16 字节。
pub(crate) fn row_hash<'a>(values: impl IntoIterator<Item = ValueRef<'a>>) -> u128 {
    let mut buf = Vec::with_capacity(64);
    for v in values {
        rows::push_value(&mut buf, v);
    }
    let mut first = [0u8; 16];
    first.copy_from_slice(&blake3::hash(&buf).as_bytes()[..16]);
    u128::from_le_bytes(first)
}

/// [row] 的前 [n] 列（从第 [skip] 列起）。
fn refs<'r>(
    row: &'r rusqlite::Row<'_>,
    skip: usize,
    n: usize,
) -> Result<Vec<ValueRef<'r>>, String> {
    (skip..skip + n)
        .map(|i| row.get_ref(i).map_err(sql))
        .collect()
}

fn sql(e: rusqlite::Error) -> String {
    format!("gen4 proto1 import: {e}")
}

/// 删掉 [path] 与它的 -wal / -shm / -journal（不在的跳过）。
fn remove_db_files(path: &Path) -> Result<(), String> {
    for suffix in ["", "-wal", "-shm", "-journal"] {
        let p = seal::with_suffix(path, suffix);
        match std::fs::remove_file(&p) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(format!("gen4 proto1 import: remove {}: {e}", p.display())),
        }
    }
    Ok(())
}

/// 来源里有没有这张表。
fn has_table(src: &Connection, name: &str) -> Result<bool, String> {
    src.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1")
        .map_err(sql)?
        .exists([name])
        .map_err(sql)
}

/// 把 [source]（Dart 导出的协议 1 表）导进 [dir] 里新建的协议 3 库并逐表对拍（模块文件头）。回
/// `{imported: {表: 行数}}`（来源里没有的表不列）。
pub fn import(dir: &Path, source: &Path) -> Result<Json, String> {
    if !dir.is_dir() {
        return Err(format!(
            "gen4 proto1 import: {} is not a directory",
            dir.display()
        ));
    }
    let src = Connection::open_with_flags(
        source,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(|e| format!("gen4 proto1 import: open {}: {e}", source.display()))?;
    if !has_table(&src, "srs_entities")? {
        return Err(format!(
            "gen4 proto1 import: {} holds no protocol 1 tables",
            source.display()
        ));
    }
    let Some(_lock) = GenLock::try_acquire(dir)? else {
        return Err(LOCKED.to_owned());
    };
    for f in [LEGACY_FILE, GEN4_FILE, GEN4_TEMP] {
        if dir.join(f).exists() {
            return Err(format!("{ALREADY} ({f})"));
        }
    }
    let stage = dir.join(STAGE_FILE);
    remove_db_files(&stage)?;
    let imported = match stage_rows(&src, &stage) {
        Ok(v) => v,
        Err(e) => {
            // 临时文件是来源的派生物：没提交就不留（下次开跑本来也先删）。
            let _ = remove_db_files(&stage);
            return Err(e);
        }
    };
    drop(src);
    commit(&stage, &dir.join(LEGACY_FILE)).inspect_err(|_| {
        if !dir.join(LEGACY_FILE).exists() {
            let _ = remove_db_files(&stage);
        }
    })?;
    Ok(json!({ "imported": imported }))
}

/// 建 [stage]、一个写事务里逐表写入并对拍、提交、关掉。回各表的行数。
fn stage_rows(src: &Connection, stage: &Path) -> Result<Map<String, Json>, String> {
    let core = SrsCore::open(stage)?;
    let out = (|| {
        core.legacy_begin()?;
        let mut imported = Map::new();
        for t in schema::TABLES {
            if !has_table(src, t.name)? {
                continue;
            }
            let n = copy_table(src, &core, t)?;
            imported.insert(t.name.to_owned(), json!(n));
        }
        core.legacy_commit()?;
        Ok(imported)
    })();
    if out.is_err() {
        let _ = core.legacy_abort();
    }
    core.close();
    drop(core);
    out
}

/// 一张表：分页读来源、写进搬迁事务，再读回对拍。回行数。
fn copy_table(src: &Connection, core: &SrsCore, t: &schema::Table) -> Result<u64, String> {
    let n = t.columns.len();
    let mut stmt = src
        .prepare(&format!(
            "SELECT rowid, {} FROM {} WHERE rowid > ?1 ORDER BY rowid LIMIT {PAGE_ROWS}",
            t.columns.join(", "),
            t.name
        ))
        .map_err(sql)?;
    let mut source = Tally::default();
    let mut last = i64::MIN;
    loop {
        let mut page: Vec<Vec<Value>> = Vec::new();
        let mut q = stmt.query(params![last]).map_err(sql)?;
        while let Some(row) = q.next().map_err(sql)? {
            last = row.get(0).map_err(sql)?;
            let values = refs(row, 1, n)?;
            source.add(values.iter().copied());
            page.push(values.into_iter().map(Value::from).collect());
        }
        drop(q);
        if page.is_empty() {
            break;
        }
        let full = page.len() as i64 == PAGE_ROWS;
        core.legacy_rows(t.name, &page)?;
        if !full {
            break;
        }
    }
    let mut staged = Tally::default();
    core.legacy_readback(t.name, &mut |row| {
        staged.add(refs(row, 0, n)?);
        Ok(())
    })?;
    if staged != source {
        return Err(format!(
            "{PARITY}: {} (source {} rows, written {} rows{})",
            t.name,
            source.rows,
            staged.rows,
            if staged.rows == source.rows {
                ", contents differ"
            } else {
                ""
            }
        ));
    }
    Ok(source.rows)
}

/// 提交点：确认 [stage] 没有残留 WAL（关内核时已并回）、文件落盘，改名成 [to] 并落盘。
fn commit(stage: &Path, to: &Path) -> Result<(), String> {
    if seal::with_suffix(stage, "-wal").exists() {
        return Err(format!(
            "gen4 proto1 import: the WAL of {} was not checkpointed",
            stage.display()
        ));
    }
    std::fs::OpenOptions::new()
        .write(true)
        .open(stage)
        .and_then(|f| f.sync_all())
        .map_err(|e| format!("gen4 proto1 import: sync {}: {e}", stage.display()))?;
    seal::rename_durable(stage, to)?;
    remove_db_files(stage)
}

#[cfg(test)]
#[path = "proto1_tests.rs"]
mod tests;
