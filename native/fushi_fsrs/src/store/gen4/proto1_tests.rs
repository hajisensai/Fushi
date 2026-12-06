//! [super]（协议 1 主库表 → 新代的导入）的测试：真实形态的协议 1 旧行（笔记、复习记录、修改记录、内置牌组行）导进
//! 协议 3 库后逐表对拍通过、紧接着的换代迁移连同它的对拍提交；对拍不过 / 目录里已有库 / 锁被拿着一律什么都不留；上次
//! 留下的临时文件先删再导。

use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags};

use super::*;
use crate::gen4_ids::rules;
use crate::store::gen4::dryrun::Stop;
use crate::store::gen4::dryrun::tests::{T0, cfg};
use crate::store::gen4::migrate::{self, Outcome};
use crate::store::sync2::tests::{Device, P, legacy_library, tempdir};
use crate::sync2::id::Id;

/// Dart 从主库导出的那份文件：9 张表、表名列名同主库、ID 是文本、JSON 是原文（主库里协议 1 的形态），按 rowid 顺序。
/// 这里从一台只写过协议 1 旧行（[legacy_library]，没有协议 3 身份）的设备读出来写成这个形态。
fn export_of(d: &Device, to: &Path) {
    let src = d.core.writer().unwrap();
    src.execute("ATTACH DATABASE ?1 AS x", [to.to_str().unwrap()])
        .unwrap();
    for t in schema::TABLES {
        let id_cols = crate::store::ids::COLUMNS
            .iter()
            .find(|(n, _)| *n == t.name)
            .map_or(&[][..], |(_, c)| *c);
        let cols: Vec<String> = t
            .columns
            .iter()
            .map(|c| {
                if id_cols.contains(c) {
                    format!("srs_idt({c}) AS {c}")
                } else {
                    (*c).to_owned()
                }
            })
            .collect();
        src.execute_batch(&format!(
            "CREATE TABLE x.{0} AS SELECT {1} FROM main.{0} ORDER BY rowid",
            t.name,
            cols.join(", ")
        ))
        .unwrap();
    }
    src.execute_batch("DETACH DATABASE x").unwrap();
}

/// 一台只有协议 1 旧行的设备导出的文件，与它的各表行数。
fn protocol_1_export(tag: &str) -> (tempdir::Dir, PathBuf, Vec<(String, i64)>) {
    let d = Device::new(tag);
    legacy_library(&d);
    let work = tempdir::new(&format!("{tag}-export"));
    let file = work.0.join("export.db");
    export_of(&d, &file);
    let counts = counts_in(&file);
    (work, file, counts)
}

fn counts_in(path: &Path) -> Vec<(String, i64)> {
    let c = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY).unwrap();
    schema::TABLES
        .iter()
        .map(|t| {
            let n: i64 = c
                .query_row(&format!("SELECT COUNT(*) FROM {}", t.name), [], |r| {
                    r.get(0)
                })
                .unwrap();
            (t.name.to_owned(), n)
        })
        .collect()
}

fn fixed_device(_profile: &str, _now: i64) -> Id {
    Id([0x51; 16])
}

fn listing(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    v.sort();
    v
}

/// 笔记、复习记录、修改记录与内置牌组行全部逐行进了协议 3 库（标记已写、临时文件已改名），换代迁移随后做完它的对拍、
/// 提交成新代库。
#[test]
fn protocol_1_rows_are_imported_with_parity_and_the_migration_commits() {
    let (_work, file, counts) = protocol_1_export("p1-ok");
    let notes = counts
        .iter()
        .find(|(t, _)| t == "srs_entities")
        .map(|(_, n)| *n)
        .unwrap();
    assert!(
        notes >= 6,
        "fixture has notes and the built-in deck row: {counts:?}"
    );
    let dir = tempdir::new("p1-ok-lib");
    let out = import(&dir.0, &file).unwrap();
    for (t, n) in &counts {
        assert_eq!(out["imported"][t], *n, "{t}: {out}");
    }
    assert!(dir.0.join(LEGACY_FILE).exists());
    assert!(!dir.0.join(STAGE_FILE).exists());
    {
        let core = SrsCore::open(&dir.0.join(LEGACY_FILE)).unwrap();
        assert!(core.legacy_imported().unwrap());
        core.close();
    }
    assert_eq!(
        migrate::status(&dir.0).unwrap(),
        migrate::GenState::NeedsMigration
    );
    let stop = Stop::new();
    let outcome = migrate::run(
        &dir.0,
        migrate::Options {
            cache_config: &cfg(),
            batch: 3,
            now_ms: T0 + 30 * 86_400_000,
            stop: &stop,
            progress: &mut |_, _, _| {},
            new_device: &fixed_device,
        },
    )
    .unwrap();
    let Outcome::Committed { report } = &outcome else {
        panic!("{outcome:?}")
    };
    let p = &report["profiles"][0];
    assert_eq!(p["verdict"], "pass", "{p:#}");
    assert_eq!(p["parity"], serde_json::json!([]));
    let gen4 = Connection::open_with_flags(dir.0.join(GEN4_FILE), OpenFlags::SQLITE_OPEN_READ_ONLY)
        .unwrap();
    let ops: i64 = gen4
        .query_row("SELECT COUNT(*) FROM ops", [], |r| r.get(0))
        .unwrap();
    // 2 条复习记录 + 2 条修改记录 + 6 条身份记录（牌组 1、笔记 5），都进了承袭日志。
    assert!(ops >= 10, "ops = {ops}");
}

/// 写进去的值与来源不同（这里是来源里一条文本形态的数字，按协议 3 的列类型会被转成整数）：整笔回滚、临时文件删掉，
/// 目录里什么都没多（换代锁文件除外）。
#[test]
fn a_parity_mismatch_leaves_nothing_behind() {
    let work = tempdir::new("p1-bad-export");
    let file = work.0.join("export.db");
    {
        let c = Connection::open(&file).unwrap();
        c.execute_batch(
            "CREATE TABLE srs_entities (id, profile_uid, kind, payload_json, created_at); \
             INSERT INTO srs_entities VALUES ('n1', 'p', 'note', '{}', '5');",
        )
        .unwrap();
    }
    let dir = tempdir::new("p1-bad-lib");
    let err = import(&dir.0, &file).unwrap_err();
    assert!(err.starts_with(PARITY), "{err}");
    assert!(err.contains("srs_entities"), "{err}");
    assert_eq!(listing(&dir.0), vec![super::super::files::GEN_LOCK_FILE]);
}

/// 目录里已经有 SRS 库（协议 3 的 `srs.db` / 新代库 / 迁移临时文件）：不导、不碰它。
#[test]
fn an_existing_library_is_never_imported_over() {
    let (_work, file, _) = protocol_1_export("p1-exists");
    for existing in [LEGACY_FILE, GEN4_FILE, GEN4_TEMP] {
        let dir = tempdir::new("p1-exists-lib");
        std::fs::write(dir.0.join(existing), b"x").unwrap();
        let err = import(&dir.0, &file).unwrap_err();
        assert!(err.starts_with(ALREADY), "{existing}: {err}");
        assert_eq!(std::fs::read(dir.0.join(existing)).unwrap(), b"x");
        assert!(!dir.0.join(STAGE_FILE).exists());
    }
}

/// 上一次导到一半（进程被杀）留下的临时文件：先删掉再从头导，结果与一次导完相同。
#[test]
fn a_leftover_stage_file_is_discarded() {
    let (_work, file, counts) = protocol_1_export("p1-leftover");
    let dir = tempdir::new("p1-leftover-lib");
    std::fs::write(dir.0.join(STAGE_FILE), b"half").unwrap();
    std::fs::write(dir.0.join(format!("{STAGE_FILE}-wal")), b"half").unwrap();
    let out = import(&dir.0, &file).unwrap();
    for (t, n) in &counts {
        assert_eq!(out["imported"][t], *n, "{t}");
    }
    assert_eq!(
        listing(&dir.0),
        vec![LEGACY_FILE, super::super::files::GEN_LOCK_FILE]
    );
}

/// 换代锁被别的句柄拿着（别的进程在迁移 / 建库）：报 [LOCKED]，什么都不碰。
#[test]
fn a_held_generation_lock_refuses() {
    let (_work, file, _) = protocol_1_export("p1-locked");
    let dir = tempdir::new("p1-locked-lib");
    let held = GenLock::try_acquire(&dir.0).unwrap().unwrap();
    assert_eq!(import(&dir.0, &file).unwrap_err(), LOCKED);
    assert!(!dir.0.join(STAGE_FILE).exists());
    assert!(!dir.0.join(LEGACY_FILE).exists());
    drop(held);
}

/// 来源里没有协议 1 的表：报错，不拿锁、不建任何文件。
#[test]
fn a_source_without_protocol_1_tables_is_rejected() {
    let work = tempdir::new("p1-empty-export");
    let file = work.0.join("export.db");
    Connection::open(&file)
        .unwrap()
        .execute_batch("CREATE TABLE other (x)")
        .unwrap();
    let dir = tempdir::new("p1-empty-lib");
    assert!(import(&dir.0, &file).is_err());
    assert!(listing(&dir.0).is_empty());
}

/// 协议 1 时代 Dart `ensureBuiltins` 按 uid 加盐写下的内置笔记类型（Lapis / Fushi 卡片）与挂在加盐 Lapis 上的一条笔记：
/// 原样（加盐 ID）进协议 3 库、逐表对拍通过；换代迁移把加盐 ID 归一到规范 ID，它自己的对拍也通过。
#[test]
fn salted_built_in_note_types_are_imported_and_the_migration_commits() {
    let d = Device::new("p1-salted");
    legacy_library(&d);
    let lapis = rules::note_type(Some(P), rules::builtin_note_type_anki_num("lapis")).text();
    {
        let w = d.core.writer().unwrap();
        for key in ["lapis", "fushi_card"] {
            let num = rules::builtin_note_type_anki_num(key);
            let nt = rules::note_type(Some(P), num).text();
            let payload = serde_json::json!({"createdAt": 1, "ankiNum": num, "ntKind": "standard", "builtin": key});
            w.execute(
                "INSERT INTO srs_entities (id, profile_uid, kind, payload_json, created_at) \
                 VALUES (srs_id(?1), srs_id(?2), 'notetype', ?3, 1)",
                rusqlite::params![nt, P, payload.to_string()],
            )
            .unwrap();
        }
        w.execute(
            "INSERT INTO srs_entities (id, profile_uid, kind, payload_json, created_at) \
             VALUES (srs_id(?1), srs_id(?2), 'note', json_object('createdAt', 3, 'guid', ?1, 'noteTypeId', ?3), 3)",
            rusqlite::params!["0193a1b2-0000-7000-8000-00000000d001", P, lapis],
        )
        .unwrap();
    }
    let work = tempdir::new("p1-salted-export");
    let file = work.0.join("export.db");
    export_of(&d, &file);
    let counts = counts_in(&file);
    let dir = tempdir::new("p1-salted-lib");
    let out = import(&dir.0, &file).unwrap();
    for (t, n) in &counts {
        assert_eq!(out["imported"][t], *n, "{t}: {out}");
    }
    let stop = Stop::new();
    let outcome = migrate::run(
        &dir.0,
        migrate::Options {
            cache_config: &cfg(),
            batch: 3,
            now_ms: T0 + 30 * 86_400_000,
            stop: &stop,
            progress: &mut |_, _, _| {},
            new_device: &fixed_device,
        },
    )
    .unwrap();
    let Outcome::Committed { report } = &outcome else {
        panic!("{outcome:?}")
    };
    let p = &report["profiles"][0];
    assert_eq!(p["verdict"], "pass", "{p:#}");
    assert_eq!(p["parity"], serde_json::json!([]));
}
