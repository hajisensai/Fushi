//! `media_mentions`：给一批内容哈希（SHA-1，40 位十六进制），回答其中哪些在库里**任何地方**被提到过——媒体盘点
//! （Dart `srs_media_inventory.dart`）拿它判断「没有现行引用的文件」是不是还被可恢复的历史或同步队列指着。只读。
//!
//! # 为什么按字节找哈希，不解引用
//!
//! 存活引用（`media_gc.rs`）解的是现值里的 `<img>` / `[sound:]`，答的是「现在用不用得到」。这里答的是「能不能放心说没人
//! 要」：旧的字段值、已删笔记、被覆盖的模板、还没落进日志的操作，写法不限（纯文本里一个文件名、模板再包一层 `<img>` 也
//! 算）。本机媒体名都是内容哈希（或 `_fushi_style_<哈希>.css`），哈希在任何文本编码、任何 JSON 转义里都原样出现，所以在
//! 操作体的字节里找 40 位十六进制串就够，而且不依赖「认得出这种写法」——新增一种引用写法不会让盘点漏掉它。
//!
//! 整份文件一起扫，不分集合：别的 profile 的历史提到同一个哈希时也当成有人要（宁可多留）。
//!
//! # 扫什么
//!
//! - `history`：日志 `ops`。不看复习日志（3）、媒体绑定（8：每个同步过的文件都有一条，不是引用）与查词（16、17）。
//! - `queue`：还没进日志的操作——承袭日志的待投递 `op_pending`、分叉的另一支 `op_forks`、原生日志的因果等待 `op_wait`。
//! - `opaque`：本版本不认识的操作条数。它们的字节照样扫，但正文可能是这里看不懂的编码，调用方据此不下「没人要」的结论。
//!
//! 请求里的 `database`（一份 `srs4.db` 快照，还原点）或 `stream`（一条 `FSRS4EXP` 流，整包备份里的 `srs/<n>.bin`）给出
//! 时改扫那个文件，不看本库；快照以 `immutable` 只读打开，不在还原点目录里留 `-wal` / `-shm`。读不了一律报错，不当成
//! 「没有提到」。

use std::collections::{BTreeSet, HashSet};
use std::fs::File;
use std::io::BufReader;
use std::path::Path;

use rusqlite::{Connection, OpenFlags};
use serde_json::{Value, json};

use crate::gen4::export::{Export4Reader, ExportItem};
use crate::gen4::op::{KIND_LOG, KIND_LOOKUP, KIND_LOOKUP_PURGE, KIND_MEDIA};
use crate::store::gen4::pack::main_bytes;
use crate::store::gen4::schema::{APPLICATION_ID, GEN_FLOOR, SCHEMA, sql};

const HEX: usize = 40;
type Digest = [u8; HEX];

/// 不可能带引用的操作种类（文件头「扫什么」）。
const SKIPPED: [u16; 4] = [KIND_LOG, KIND_MEDIA, KIND_LOOKUP, KIND_LOOKUP_PURGE];

/// 要找的哈希与找到的。
struct Scan {
    want: HashSet<Digest>,
    history: BTreeSet<Digest>,
    queue: BTreeSet<Digest>,
    opaque: u64,
}

impl Scan {
    fn of(req: &Value) -> Result<Scan, String> {
        let want = req["digests"]
            .as_array()
            .ok_or("media_mentions: missing digests")?
            .iter()
            .map(|d| {
                d.as_str()
                    .and_then(|s| Digest::try_from(s.as_bytes()).ok())
                    .filter(|d| d.iter().all(|c| matches!(c, b'0'..=b'9' | b'a'..=b'f')))
                    .ok_or_else(|| format!("media_mentions: bad digest {d}"))
            })
            .collect::<Result<_, _>>()?;
        Ok(Scan {
            want,
            history: BTreeSet::new(),
            queue: BTreeSet::new(),
            opaque: 0,
        })
    }

    /// 日志里的一条操作：[body] 给出解压后的正文（要跳过的种类不解压）。
    fn op(
        &mut self,
        kind: i64,
        body: impl FnOnce() -> Result<Vec<u8>, String>,
    ) -> Result<(), String> {
        if SKIPPED.iter().any(|k| i64::from(*k) == kind) {
            return Ok(());
        }
        if kind > i64::from(KIND_LOOKUP_PURGE) {
            self.opaque += 1;
        }
        find(&body()?, &self.want, &mut self.history);
        Ok(())
    }

    fn reply(self) -> Value {
        let texts = |s: BTreeSet<Digest>| -> Vec<String> {
            s.iter()
                .map(|d| String::from_utf8_lossy(d).into_owned())
                .collect()
        };
        json!({
            "history": texts(self.history),
            "queue": texts(self.queue),
            "opaque": self.opaque,
        })
    }
}

/// [bytes] 里出现的 [want] 并进 [out]。大写十六进制按小写算；更长的十六进制串（哈希前面紧贴着别的十六进制字符）里
/// 每个位置都试。
fn find(bytes: &[u8], want: &HashSet<Digest>, out: &mut BTreeSet<Digest>) {
    for run in bytes.split(|c| !c.is_ascii_hexdigit()) {
        for w in run.windows(HEX) {
            let mut d: Digest = w.try_into().expect("windows of 40");
            d.make_ascii_lowercase();
            if want.contains(&d) {
                out.insert(d);
            }
        }
    }
}

/// 本库（[conn] 在一个读快照里）。
pub fn of_library(conn: &Connection, req: &Value) -> Result<Value, String> {
    let mut scan = Scan::of(req)?;
    scan_library(conn, &mut scan)?;
    Ok(scan.reply())
}

/// 请求点名的文件（`database` / `stream`，文件头）；都没有 = None，扫本库。
pub fn of_file(req: &Value) -> Result<Option<Value>, String> {
    let mut scan = Scan::of(req)?;
    if let Some(path) = req["database"].as_str() {
        scan_library(&open_snapshot(Path::new(path))?, &mut scan)?;
    } else if let Some(path) = req["stream"].as_str() {
        scan_stream(Path::new(path), &mut scan)?;
    } else {
        return Ok(None);
    }
    Ok(Some(scan.reply()))
}

fn scan_library(conn: &Connection, scan: &mut Scan) -> Result<(), String> {
    let mut stmt = conn
        .prepare("SELECT kind, flags, body FROM ops")
        .map_err(sql)?;
    let mut rows = stmt.query([]).map_err(sql)?;
    while let Some(r) = rows.next().map_err(sql)? {
        let kind: i64 = r.get(0).map_err(sql)?;
        scan.op(kind, || {
            let body = r.get_ref(2).map_err(sql)?.as_blob().map_err(sql)?;
            main_bytes(r.get(1).map_err(sql)?, body)
        })?;
    }
    for q in [
        "SELECT slot FROM op_pending",
        "SELECT slot FROM op_forks",
        "SELECT op FROM op_wait WHERE op IS NOT NULL",
    ] {
        let mut stmt = conn.prepare(q).map_err(sql)?;
        let mut rows = stmt.query([]).map_err(sql)?;
        while let Some(r) = rows.next().map_err(sql)? {
            let bytes = r.get_ref(0).map_err(sql)?.as_blob().map_err(sql)?;
            find(bytes, &scan.want, &mut scan.queue);
        }
    }
    Ok(())
}

fn scan_stream(path: &Path, scan: &mut Scan) -> Result<(), String> {
    let file = File::open(path).map_err(|e| format!("media_mentions: {}: {e}", path.display()))?;
    let (mut reader, _) = Export4Reader::open_reader(BufReader::new(file))?;
    while let Some(item) = reader.next_item()? {
        match item {
            ExportItem::NativeOp(op) => scan.op(i64::from(op.kind), || Ok(op.payload.to_vec()))?,
            ExportItem::Slot { slot, .. } => {
                find(&slot.encode(), &scan.want, &mut scan.history);
            }
            _ => {}
        }
    }
    Ok(())
}

/// 只读打开一份新代库快照。还原点可能是更早的新代号拍的（升级前快照），真相表的形状没变过，所以只要求魔数对、号在
/// 新代段里且不比本版本新。带着没并回去的 `-wal` 的副本 `immutable` 读不全，拒绝。
fn open_snapshot(path: &Path) -> Result<Connection, String> {
    let fail = |e: String| format!("media_mentions: {}: {e}", path.display());
    let text = path.to_str().ok_or_else(|| fail("bad path".into()))?;
    if std::fs::metadata(format!("{text}-wal")).is_ok_and(|m| m.len() > 0) {
        return Err(fail("the snapshot still has a write-ahead log".into()));
    }
    let mut uri = String::from("file:");
    let slashed = text.replace('\\', "/");
    if !slashed.starts_with('/') {
        uri.push_str("///");
    }
    for c in slashed.chars() {
        match c {
            '%' => uri.push_str("%25"),
            '?' => uri.push_str("%3f"),
            '#' => uri.push_str("%23"),
            c => uri.push(c),
        }
    }
    uri.push_str("?immutable=1");
    let conn = Connection::open_with_flags(
        uri,
        OpenFlags::SQLITE_OPEN_READ_ONLY
            | OpenFlags::SQLITE_OPEN_NO_MUTEX
            | OpenFlags::SQLITE_OPEN_URI,
    )
    .map_err(|e| fail(sql(e)))?;
    let app: i32 = conn
        .query_row("PRAGMA application_id", [], |r| r.get(0))
        .map_err(|e| fail(sql(e)))?;
    let schema: String = conn
        .query_row("SELECT value FROM srs_meta WHERE key = 'schema'", [], |r| {
            r.get(0)
        })
        .map_err(|e| fail(sql(e)))?;
    if app != APPLICATION_ID
        || !schema
            .parse::<i64>()
            .is_ok_and(|v| (GEN_FLOOR..=SCHEMA).contains(&v))
    {
        return Err(fail(format!(
            "not a generation 4 library this build can read (schema {schema})"
        )));
    }
    Ok(conn)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::gen4::heritage::HeritageSlot;
    use crate::gen4::op::{Body4, Edit4};
    use crate::store::gen4::derive::tests::{note, op};
    use crate::store::gen4::export::export_ops;
    use crate::store::gen4::truth::Truth;
    use crate::store::sync2::tests::tempdir;
    use crate::sync2::id::Id;
    use crate::sync2::op::EntKind;

    fn digest(c: char) -> String {
        c.to_string().repeat(HEX)
    }

    fn edit(value: &str) -> Body4 {
        Body4::Edit(Edit4 {
            kind: EntKind::Note,
            entity: note(),
            key: format!("f/{}", Id([4; 16]).text()),
            value: serde_json::to_string(value).unwrap(),
            machine: false,
            anchored: false,
            stamp: None,
        })
    }

    fn texts(v: &Value) -> Vec<&str> {
        v.as_array()
            .unwrap()
            .iter()
            .map(|x| x.as_str().unwrap())
            .collect()
    }

    fn library(path: &Path) -> Connection {
        let conn = Connection::open(path).unwrap();
        conn.execute_batch("BEGIN").unwrap();
        crate::store::gen4::schema::install(&conn).unwrap();
        let t = Truth::new(&conn);
        let col = t.bind("p", &Id([7; 16]), "dir").unwrap();
        // 1：长值（落库时压缩）里的旧图，2：覆盖它；3：媒体绑定，不是引用；4：纯文本里的文件名、大写。
        let long = format!("{}<img src=\"{}.png\">", "かな".repeat(400), digest('a'));
        let bodies = [
            edit(&long),
            edit("plain"),
            Body4::Media {
                name: format!("{}.png", digest('b')),
                sha256: [9; 32],
                size: 1,
            },
            edit(&format!("see {}.PNG", digest('c').to_uppercase())),
        ];
        for (i, b) in bodies.iter().enumerate() {
            let seq = i as u64 + 1;
            t.append_native(col, &op(1, seq, 100 + seq as i64, &[], b))
                .unwrap();
        }
        // 前面还缺的承袭操作：待投递。
        let parked = op(
            2,
            5,
            200,
            &[],
            &edit(&format!("[sound:{}.mp3]", digest('d'))),
        );
        t.put_pending(
            col,
            &Id([0xc0; 16]),
            &HeritageSlot::op([5; 8], parked),
            crate::gen4::translate::T_VERSION,
            None,
        )
        .unwrap();
        conn.execute_batch("COMMIT").unwrap();
        conn
    }

    fn req() -> Value {
        let digests = ['a', 'b', 'c', 'd', 'e'].map(digest);
        json!({"digests": digests})
    }

    #[test]
    fn overwritten_values_and_parked_operations_are_mentions_media_bindings_are_not() {
        let dir = tempdir::new("g4-media-mentions");
        let conn = library(&dir.0.join("srs4.db"));
        let r = of_library(&conn, &req()).unwrap();
        assert_eq!(texts(&r["history"]), [digest('a'), digest('c')]);
        assert_eq!(texts(&r["queue"]), [digest('d')]);
        assert_eq!(r["opaque"], 0);
        // 不认识的操作：条数报出来。
        conn.execute("UPDATE ops SET kind = 99 WHERE kind = 8", [])
            .unwrap();
        let r = of_library(&conn, &req()).unwrap();
        assert_eq!(r["opaque"], 1);
        assert!(texts(&r["history"]).contains(&digest('b').as_str()));
    }

    #[test]
    fn a_snapshot_and_a_backup_stream_are_read_without_touching_them() {
        let dir = tempdir::new("g4-media-mentions #1");
        let conn = library(&dir.0.join("srs4.db"));
        let shot = dir.0.join("shot");
        std::fs::create_dir(&shot).unwrap();
        let file = shot.join("srs4.db");
        conn.execute("VACUUM INTO ?1", [file.to_str().unwrap()])
            .unwrap();
        // 升级前的还原点：更早的新代号。
        Connection::open(&file)
            .unwrap()
            .execute(
                "UPDATE srs_meta SET value = '40027' WHERE key = 'schema'",
                [],
            )
            .unwrap();
        let mut q = req();
        q["database"] = json!(file.to_str().unwrap());
        let r = of_file(&q).unwrap().unwrap();
        assert_eq!(texts(&r["history"]), [digest('a'), digest('c')]);
        assert_eq!(texts(&r["queue"]), [digest('d')]);
        assert_eq!(std::fs::read_dir(&shot).unwrap().count(), 1);

        let t = Truth::new(&conn);
        let col = t.binding_of("p").unwrap().unwrap().col;
        let stream = dir.0.join("0.bin");
        std::fs::write(&stream, export_ops(&t, col, Vec::new()).unwrap().0).unwrap();
        let mut q = req();
        q["stream"] = json!(stream.to_str().unwrap());
        let r = of_file(&q).unwrap().unwrap();
        assert_eq!(texts(&r["history"]), [digest('a'), digest('c')]);
    }

    #[test]
    fn what_cannot_be_read_is_an_error_not_an_empty_answer() {
        let dir = tempdir::new("g4-media-mentions-bad");
        let junk = dir.0.join("junk");
        std::fs::write(&junk, b"not a library").unwrap();
        for k in ["database", "stream"] {
            for p in [&junk, &dir.0.join("missing")] {
                let mut q = req();
                q[k] = json!(p.to_str().unwrap());
                assert!(of_file(&q).is_err(), "{k} {}", p.display());
            }
        }
        // 比本版本新的快照。
        let path = dir.0.join("srs4.db");
        library(&path)
            .execute(
                "UPDATE srs_meta SET value = '49999' WHERE key = 'schema'",
                [],
            )
            .unwrap();
        let mut q = req();
        q["database"] = json!(path.to_str().unwrap());
        assert!(of_file(&q).unwrap_err().contains("49999"));
        assert!(of_file(&json!({"digests": ["xyz"]})).is_err());
        assert!(of_file(&req()).unwrap().is_none());
    }
}
