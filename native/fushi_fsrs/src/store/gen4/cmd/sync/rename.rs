//! 配对身份归并后的目录改名（BUG-5720）。位置是整库的，不按当前 profile 限定。
//! 一次 write_local 处理同一批别名。只改本机记账，目录里的文件、集合与设备 ID 都不动。

use super::{Out, me_of, meta_get, out_key, round_fresh_key};
use crate::store::gen4::cmd::sync_oldroot::hrt_key;
use crate::store::gen4::{media, schema::sql, truth::Truth};
use rusqlite::{Connection, params};
use serde_json::{Value, json};
use std::collections::BTreeMap;

pub fn run(t: &Truth<'_>, req: &Value) -> Result<Value, String> {
    let pairs = req["locations"]
        .as_object()
        .ok_or("location_rename: missing locations")?;
    let mut aliases = BTreeMap::new();
    for (from, dest) in pairs {
        let to = dest.as_str().ok_or("location_rename: invalid target")?;
        // HostKeyMerge 只把非现存键归入现存键；拒绝链和环，避免依赖遍历顺序。
        if from.is_empty()
            || to.is_empty()
            || pairs.contains_key(to)
            || from.contains('\n')
            || to.contains('\n')
        {
            return Err("location_rename: invalid alias".into());
        }
        aliases.insert(from.as_str(), to);
    }
    t.write(|| {
        let c = t.conn();
        let cols: Vec<i64> = c
            .prepare_cached("SELECT col FROM collections ORDER BY col")
            .map_err(sql)?
            .query_map([], |r| r.get(0))
            .map_err(sql)?
            .collect::<rusqlite::Result<_>>()
            .map_err(sql)?;
        for (from, to) in aliases {
            c.execute(
                "UPDATE collections SET via = ?2 WHERE via = ?1",
                params![from, to],
            )
            .map_err(sql)?;
            for &col in &cols {
                rename_location(c, col, from, to)?;
                rename_metadata(t, col, from, to)?;
                rename_media(c, col, from, to)?;
            }
        }
        Ok(json!({}))
    })
}

/// 按位置原键保存的状态。目标可能已经用过，合并同一台设备时保留最新一整份 head，
/// 位置标记取并集，见过加密的目录绝不降回明文。已知的规范键密钥优先（与 app 偏好一致）。
fn rename_location(c: &Connection, col: i64, from: &str, to: &str) -> Result<(), String> {
    let statements = [
        ("loc_state", "loc_key", "INSERT INTO loc_state (col,loc_key,loc_ids,sealed,kdf,check_,last_ok)
            SELECT col,?3,loc_ids,sealed,kdf,check_,last_ok FROM loc_state WHERE col=?1 AND loc_key=?2
            ON CONFLICT(col,loc_key) DO UPDATE SET
            loc_ids=(SELECT json_group_array(value) FROM (
                SELECT value FROM json_each(loc_state.loc_ids)
                UNION SELECT value FROM json_each(excluded.loc_ids) ORDER BY value)),
            sealed=max(coalesce(sealed,0),coalesce(excluded.sealed,0)),
            kdf=coalesce(kdf,excluded.kdf),
            check_=CASE WHEN kdf IS NULL THEN excluded.check_ ELSE check_ END,
            last_ok=coalesce(max(last_ok,excluded.last_ok),last_ok,excluded.last_ok)"),
        ("loc_heads","loc_key","INSERT INTO loc_heads (col,loc_key,device,gen,seq,segs)
            SELECT col,?3,device,gen,seq,segs FROM loc_heads WHERE col=?1 AND loc_key=?2
            ON CONFLICT(col,loc_key,device) DO UPDATE SET gen=excluded.gen,seq=excluded.seq,segs=excluded.segs
            WHERE (excluded.gen,excluded.seq) > (gen,seq)"),
        ("relay_out","loc_key","INSERT INTO relay_out (col,loc_key,device,name,gen,gone)
            SELECT col,?3,device,name,gen,gone FROM relay_out WHERE col=?1 AND loc_key=?2
            ON CONFLICT(col,loc_key,device,name) DO UPDATE SET gen=excluded.gen,gone=excluded.gone
            WHERE excluded.gen>gen OR (excluded.gen=gen AND excluded.gone<gone)"),
        ("relay_park","loc_key","INSERT INTO relay_park (col,loc_key,device,name,last,wait,wait_seq,trust)
            SELECT col,?3,device,name,last,wait,wait_seq,trust FROM relay_park WHERE col=?1 AND loc_key=?2
            ON CONFLICT DO NOTHING"),
        ("oldroot_fp","loc_key","INSERT INTO oldroot_fp (col,loc_key,fp,at)
            SELECT col,?3,fp,at FROM oldroot_fp WHERE col=?1 AND loc_key=?2
            ON CONFLICT(col,loc_key) DO UPDATE SET fp=excluded.fp,at=excluded.at WHERE excluded.at>at"),
        ("media_seen","loc","INSERT INTO media_seen (col,loc,device,gen)
            SELECT col,?3,device,gen FROM media_seen WHERE col=?1 AND loc=?2 ON CONFLICT DO NOTHING"),
        ("media_gen","loc","INSERT INTO media_gen (col,loc,device,gen)
            SELECT col,?3,device,gen FROM media_gen WHERE col=?1 AND loc=?2
            ON CONFLICT(col,loc,device) DO UPDATE SET gen=max(gen,excluded.gen)"),
    ];
    for (table, key, insert) in statements {
        c.prepare_cached(insert)
            .map_err(sql)?
            .execute(params![col, from, to])
            .map_err(sql)?;
        c.prepare_cached(&format!("DELETE FROM {table} WHERE col=?1 AND {key}=?2"))
            .map_err(sql)?
            .execute(params![col, from])
            .map_err(sql)?;
    }
    Ok(())
}

fn keys(c: &Connection, query: &str, args: impl rusqlite::Params) -> Result<Vec<String>, String> {
    c.prepare_cached(query)
        .map_err(sql)?
        .query_map(args, |r| r.get(0))
        .map_err(sql)?
        .collect::<rusqlite::Result<_>>()
        .map_err(sql)
}

/// gen4_out 是实际上传水位（含链、已确认段、head 代号），与 loc_heads 分开保存。
/// 换密钥的每一份水位和承袭指纹都独立改名。旧根逐段回执以换行分隔，不能误并 URL 前缀相同的目录。
fn rename_metadata(t: &Truth<'_>, col: i64, from: &str, to: &str) -> Result<(), String> {
    let c = t.conn();
    for (old, new, delimiter) in [
        (out_key(col, from), out_key(col, to), "#e"),
        (hrt_key(col, from), hrt_key(col, to), "#e"),
        (round_fresh_key(col, from), round_fresh_key(col, to), ""),
        (
            format!("gen4_oldrun/{col}/{from}"),
            format!("gen4_oldrun/{col}/{to}"),
            "\n",
        ),
    ] {
        let hi = format!("{old}\u{10ffff}");
        for key in keys(
            c,
            "SELECT key FROM srs_meta WHERE key>=?1 AND key<?2",
            params![old, hi],
        )? {
            let suffix = &key[old.len()..];
            if !suffix.is_empty() && (delimiter.is_empty() || !suffix.starts_with(delimiter)) {
                continue;
            }
            let target = format!("{new}{suffix}");
            if let Some(current) = meta_get(t, &target)? {
                if key.starts_with("gen4_out/") {
                    let me = me_of(t, col)?.device;
                    let rank = |text: &str| {
                        serde_json::from_str::<Value>(text)
                            .ok()
                            .and_then(|v| Out::parse(&v))
                            .map(|o| (o.device == me, o.gen, o.seq, o.at))
                    };
                    let source = meta_get(t, &key)?.ok_or("location_rename: missing progress")?;
                    if rank(&source) > rank(&current) {
                        c.execute(
                            "UPDATE srs_meta SET value=?2 WHERE key=?1",
                            params![target, source],
                        )
                        .map_err(sql)?;
                    }
                }
                c.execute("DELETE FROM srs_meta WHERE key=?1", [key])
                    .map_err(sql)?;
            } else {
                c.execute(
                    "UPDATE srs_meta SET key=?2 WHERE key=?1",
                    params![key, target],
                )
                .map_err(sql)?;
            }
        }
    }
    Ok(())
}

/// 媒体目录可以是 media 或 media-e/指纹；用格式本身拆分，绝不对用户 URL 作 LIKE 匹配。
fn rename_media(c: &Connection, col: i64, from: &str, to: &str) -> Result<(), String> {
    let lo = format!("{from}/");
    let hi = format!("{from}0");
    let query = "SELECT loc_key FROM media_listed WHERE col=?1 AND loc_key>=?2 AND loc_key<?3
        UNION SELECT loc_key FROM media_at WHERE col=?1 AND loc_key>=?2 AND loc_key<?3";
    for old in keys(c, query, params![col, lo, hi])? {
        let Some((location, folder)) = media::parse_key(&old) else {
            continue;
        };
        if location != from {
            continue;
        }
        let new = media::presence_key(to, folder)?;
        c.execute(
            "INSERT INTO media_listed (col,loc_key,pend)
            SELECT col,?3,pend FROM media_listed WHERE col=?1 AND loc_key=?2
            ON CONFLICT(col,loc_key) DO UPDATE SET pend=max(pend,excluded.pend)",
            params![col, old, new],
        )
        .map_err(sql)?;
        // 两边都有同一内容时按协议的 HLC 选事实（变长数字不能按字符串排序）。
        // 非碰撞行全部交给 SQLite 批量改，不把整份媒体清单搬进内存。
        {
            let mut overlaps = c
                .prepare_cached(
                    "SELECT a.sha,a.hlc,b.hlc FROM media_at a JOIN media_at b
                ON a.col=b.col AND a.sha=b.sha WHERE a.col=?1 AND a.loc_key=?2 AND b.loc_key=?3
                AND a.hlc<>b.hlc",
                )
                .map_err(sql)?;
            let rows = overlaps
                .query_map(params![col, old, new], |r| {
                    Ok((
                        r.get::<_, Vec<u8>>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, String>(2)?,
                    ))
                })
                .map_err(sql)?;
            let mut newer = Vec::new();
            for row in rows {
                let (sha, source, target) = row.map_err(sql)?;
                if media::parse_hlc_text(&source)? > media::parse_hlc_text(&target)? {
                    newer.push(sha);
                }
            }
            let mut drop = c
                .prepare_cached("DELETE FROM media_at WHERE col=?1 AND loc_key=?2 AND sha=?3")
                .map_err(sql)?;
            for sha in newer {
                drop.execute(params![col, new, sha]).map_err(sql)?;
            }
        }
        c.execute(
            "INSERT INTO media_at (col,loc_key,sha,state,hlc,pend)
            SELECT col,?3,sha,state,hlc,pend FROM media_at WHERE col=?1 AND loc_key=?2
            ON CONFLICT(col,loc_key,sha) DO UPDATE SET pend=max(pend,excluded.pend)
            WHERE hlc=excluded.hlc",
            params![col, old, new],
        )
        .map_err(sql)?;
        c.execute(
            "DELETE FROM media_at WHERE col=?1 AND loc_key=?2",
            params![col, old],
        )
        .map_err(sql)?;
        c.execute(
            "DELETE FROM media_listed WHERE col=?1 AND loc_key=?2",
            params![col, old],
        )
        .map_err(sql)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::ffi::ffsrs_store_close;
    use crate::store::gen4::cmd::dispatch_tests::{T1, g4, open};
    use crate::store::gen4::cmd::sync::{Out, load_out, save_out};
    use crate::store::gen4::files::OpenMode;
    use crate::store::gen4::kernel::G4Core;
    use crate::store::sync2::tests::{P, tempdir};

    #[test]
    fn location_rename_merges_watermarks_and_encryption_without_downgrading() {
        let dir = tempdir::new("rename_conflict");
        let h = open(&dir.0, 0).unwrap();
        g4(h, "identity", T1, json!({}));
        ffsrs_store_close(h);
        let core = G4Core::open(&dir.0, OpenMode::Primary).unwrap();
        let old = "obfuscated:interconnect:http://a";
        let new = "obfuscated:interconnect:host";
        let req = json!({"locations":{(old):new}});
        core.write_local(|t| {
            let col = t.binding_of(P)?.unwrap().col;
            let me = me_of(t, col)?.device;
            for (loc, gen, seal, ids) in [(old, 9, 1, "[\"b\"]"), (new, 4, 0, "[\"a\"]")] {
                t.conn()
                    .execute(
                        "INSERT INTO loc_state(col,loc_key,loc_ids,sealed,last_ok)
                     VALUES(?1,?2,?3,?4,?5)",
                        params![col, loc, ids, seal, gen],
                    )
                    .unwrap();
                t.conn()
                    .execute(
                        "INSERT INTO loc_heads(col,loc_key,device,gen,seq,segs)
                     VALUES(?1,?2,x'01',?3,?3,'[]')",
                        params![col, loc, gen],
                    )
                    .unwrap();
                let hlc = format!("{}:0:{}", if loc == old { 10 } else { 9 }, me.text());
                t.conn()
                    .execute(
                        "INSERT INTO media_at(col,loc_key,sha,state,hlc,pend)
                     VALUES(?1,?2,x'01',?3,?4,1)",
                        params![col, format!("{loc}/media#sha256"), seal, hlc],
                    )
                    .unwrap();
                let mut out = Out::fresh(me);
                out.gen = gen;
                save_out(t, col, &format!("{loc}#edead"), &out)?;
                out.gen = 10 - gen;
                save_out(t, col, loc, &out)?;
            }
            Ok(())
        })
        .unwrap();
        for _ in 0..2 {
            core.write_local(|t| run(t, &req)).unwrap();
            core.read(|t| {
                let col = t.binding_of(P)?.unwrap().col;
                let me = me_of(t, col)?.device;
                assert_eq!(load_out(t, col, &format!("{new}#edead"), &me)?.gen, 9);
                assert_eq!(load_out(t, col, new, &me)?.gen, 6);
                let state: i64 = t
                    .conn()
                    .query_row(
                        "SELECT state FROM media_at WHERE col=?1 AND loc_key=?2",
                        params![col, format!("{new}/media#sha256")],
                        |r| r.get(0),
                    )
                    .unwrap();
                assert_eq!(state, 1);
                assert!(meta_get(t, &out_key(col, &format!("{old}#edead")))?.is_none());
                assert!(meta_get(t, &out_key(col, old))?.is_none());
                let status: (String, i64, i64, i64) = t
                    .conn()
                    .query_row(
                        "SELECT loc_ids,sealed,last_ok,gen FROM loc_state
                     JOIN loc_heads USING(col,loc_key) WHERE loc_key=?1",
                        [new],
                        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
                    )
                    .unwrap();
                assert_eq!(status, ("[\"a\",\"b\"]".to_owned(), 1, 9, 9));
                Ok(())
            })
            .unwrap();
        }
    }
}
