//! Clean collection rebuild (`collection_rebuild`):
//!
//! Creates a brand-new collection for `profile` from the current effective projection
//! (`ent_ix` / `reg_ix` / `tag_ix` / `log_ix`), excluding purged entities and held
//! deletes/purges from untrusted/rejected devices. Used when a peer's accidental
//! mass-deletes/purges are held by `trust` and the intact device wants to establish
//! a clean collection without the rejected device's history.

use std::collections::{BTreeMap, BTreeSet, HashSet};

use rusqlite::params;
use serde_json::{Value, json};

use super::identity::Emitting;
use crate::gen4::op::{Body4, Edit4, Log4};
use crate::gen4::translate::applied_body;
use crate::store::gen4::derive::{Index, R_LIVE, Ref};
use crate::store::gen4::discard::discard_collection;
use crate::store::gen4::identity::BindingChanged;
use crate::store::gen4::ingest::{Settle, ingest_settle};
use crate::store::gen4::local;
use crate::store::gen4::migrate::random_device;
use crate::store::gen4::native::Native;
use crate::store::gen4::refresh::{TALLY_KEY, Tally};
use crate::store::gen4::schema::sql;
use crate::store::gen4::truth::Truth;
use crate::sync2::id::{Id, Key};
use crate::sync2::keys::DeviceKey;
use crate::sync2::op::EntKind;

struct Snapshot {
    old_col: i64,
    old_dir: String,
    salts: BTreeSet<String>,
    derive_cfg: Vec<(String, String)>,
    entities: Vec<(EntKind, Key, String)>,
    edits: Vec<Edit4>,
    tags: Vec<(Key, String)>,
    media: Vec<(String, [u8; 32], u64)>,
    logs: Vec<Log4>,
}

fn read_snapshot(t: &Truth<'_>, profile: &str) -> Result<Snapshot, String> {
    let binding = t
        .binding_of(profile)?
        .ok_or_else(|| format!("collection_rebuild: profile {profile} is not bound"))?;
    let col = binding.col;

    let derive_cfg: Vec<(String, String)> = {
        let mut stmt = t
            .conn()
            .prepare_cached("SELECT key, value FROM derive_cfg WHERE col = ?1 ORDER BY key")
            .map_err(sql)?;
        let rows = stmt
            .query_map([col], |r| Ok((r.get(0)?, r.get(1)?)))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)?
    };

    let mut ix = Index::new(t, col);

    // Purged entities (only effective/trusted purges have state = R_LIVE).
    let purged_raw: Vec<(i64, Ref)> = {
        let mut stmt = t
            .conn()
            .prepare_cached("SELECT ekind, ent FROM purge_ix WHERE col = ?1 AND state = ?2")
            .map_err(sql)?;
        let rows = stmt
            .query_map(params![col, R_LIVE], |r| Ok((r.get(0)?, r.get(1)?)))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)?
    };
    let mut purged: HashSet<(i64, Ref)> = HashSet::with_capacity(purged_raw.len());
    for (ekind, ent) in purged_raw {
        purged.insert((ekind, ix.canonical(&ent)?));
    }

    // Winning entities from ent_ix.
    let ent_rows: Vec<(Ref, i64, i64)> = {
        let mut stmt = t
            .conn()
            .prepare_cached(
                "SELECT id, k, kind FROM ent_ix WHERE col = ?1 AND win = 1 ORDER BY kind, id, k",
            )
            .map_err(sql)?;
        let rows = stmt
            .query_map([col], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)?
    };

    let mut kept_entities: BTreeMap<(i64, Ref), (EntKind, String, bool)> = BTreeMap::new();
    let mut reg_targets: BTreeSet<(i64, Ref)> = BTreeSet::new();
    for (id_ref, k, kind_i) in ent_rows {
        let canon = ix.canonical(&id_ref)?;
        if purged.contains(&(kind_i, canon.clone())) {
            continue;
        }
        reg_targets.insert((kind_i, canon.clone()));
        let Some(entry) = t.entry_by_key(k)? else {
            continue;
        };
        let body = match entry.slot() {
            Some(slot) => applied_body(&slot),
            None => entry.op().and_then(|op| op.body().ok()),
        };
        let Some(Body4::Entity { kind, data, .. }) = body else {
            continue;
        };
        let is_canon = id_ref == canon;
        match kept_entities.get(&(kind_i, canon.clone())) {
            Some((_, _, true)) => {}
            _ => {
                kept_entities.insert((kind_i, canon), (kind, data, is_canon));
            }
        }
    }

    // Also include entities that have register/tag writes without an ent_ix row.
    let reg_ents: Vec<(i64, Ref)> = {
        let mut stmt = t
            .conn()
            .prepare_cached("SELECT DISTINCT ekind, ent FROM reg_ix WHERE col = ?1")
            .map_err(sql)?;
        let rows = stmt
            .query_map([col], |r| Ok((r.get(0)?, r.get(1)?)))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)?
    };
    for (ekind, ent_ref) in reg_ents {
        let canon = ix.canonical(&ent_ref)?;
        if !purged.contains(&(ekind, canon.clone())) {
            reg_targets.insert((ekind, canon));
        }
    }

    let mut entities = Vec::with_capacity(kept_entities.len());
    let mut edits = Vec::new();
    let mut tags = Vec::new();

    for ((_, canon), (kind, data, _)) in &kept_entities {
        let entity_key = Key::of(&canon.text());
        entities.push((*kind, entity_key.clone(), data.clone()));
    }

    for (kind_i, canon) in &reg_targets {
        let Some(kind) = EntKind::ALL.into_iter().find(|k| *k as i64 == *kind_i) else {
            continue;
        };
        let entity_key = Key::of(&canon.text());
        let winners = ix.class_winners(kind, canon)?;
        for w in winners {
            let (machine, anchored) = match t.entry_by_key(w.k)? {
                Some(entry) => {
                    let body = match entry.slot() {
                        Some(slot) => applied_body(&slot),
                        None => entry.op().and_then(|op| op.body().ok()),
                    };
                    match body {
                        Some(Body4::Edit(e)) => (e.machine, e.anchored),
                        _ => (false, false),
                    }
                }
                None => (false, false),
            };
            edits.push(Edit4 {
                kind,
                entity: entity_key.clone(),
                key: w.key,
                value: w.value,
                machine,
                anchored,
                stamp: None,
            });
        }

        if kind == EntKind::Note {
            for tag in ix.class_tags(canon)? {
                tags.push((entity_key.clone(), tag));
            }
        }
    }

    // Winning media bindings (including remote-only media not yet downloaded locally).
    let media = ix.media()?;

    // Winning non-voided review logs.
    let log_keys: Vec<i64> = {
        let mut stmt = t
            .conn()
            .prepare_cached("SELECT k FROM log_ix WHERE col = ?1 AND win = 1 ORDER BY at, k")
            .map_err(sql)?;
        let rows = stmt.query_map([col], |r| r.get(0)).map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)?
    };
    let mut logs = Vec::with_capacity(log_keys.len());
    for k in log_keys {
        let Some(entry) = t.entry_by_key(k)? else {
            continue;
        };
        let body = match entry.slot() {
            Some(slot) => applied_body(&slot),
            None => entry.op().and_then(|op| op.body().ok()),
        };
        let Some(Body4::Log(mut log)) = body else {
            continue;
        };
        log.card = Key::of(&ix.canonical(&Ref::of(&log.card))?.text());
        if let Some(n) = &log.note {
            log.note = Some(Key::of(&ix.canonical(&Ref::of(n))?.text()));
        }
        logs.push(log);
    }

    Ok(Snapshot {
        old_col: col,
        old_dir: binding.dir,
        salts: binding.salts,
        derive_cfg,
        entities,
        edits,
        tags,
        media,
        logs,
    })
}

/// `collection_rebuild {profile, now, anchor?}`: rebuilds the profile's SRS collection
/// into a fresh collection ID & directory from the current effective projection.
pub fn collection_rebuild(t: &Truth<'_>, profile: &str, req: &Value) -> Result<Emitting, String> {
    if profile.is_empty() {
        return Err("collection_rebuild: empty profile uid".to_owned());
    }
    let now = req
        .get("now")
        .and_then(Value::as_i64)
        .ok_or_else(|| "collection_rebuild: missing now".to_owned())?;
    let anchor = crate::store::local_state::anchor_of(req)?;

    let snap = read_snapshot(t, profile)?;
    discard_collection(t, snap.old_col)?;

    let new_collection = Id::new_v7(now.max(0) as u64);
    let new_dir = new_collection.text();
    let new_col = t.bind(profile, &new_collection, &new_dir)?;

    for (k, v) in &snap.derive_cfg {
        t.conn()
            .prepare_cached(
                "INSERT OR REPLACE INTO derive_cfg (col, key, value) VALUES (?1, ?2, ?3)",
            )
            .map_err(sql)?
            .execute(params![new_col, k, v])
            .map_err(sql)?;
    }

    let dev = random_device(profile, now);
    let sk = DeviceKey::generate().seed();
    t.create_self(new_col, &dev, &sk, None, now)?;

    let mut nat = Native::open(t, new_col)?;
    let mut new_ix = Index::new(t, new_col);
    if !snap.salts.is_empty() {
        nat.write_salts(&mut new_ix, &snap.salts, now)?;
    }
    let n_entities = snap.entities.len();
    for (kind, id, data) in snap.entities {
        nat.write(&mut new_ix, Body4::Entity { kind, id, data }, now)?;
    }
    let n_edits = snap.edits.len();
    for edit in snap.edits {
        nat.write(&mut new_ix, Body4::Edit(edit), now)?;
    }
    let n_tags = snap.tags.len();
    for (note, tag) in snap.tags {
        nat.write(&mut new_ix, Body4::TagAdd { note, tag }, now)?;
    }
    let n_media = snap.media.len();
    for (name, sha256, size) in snap.media {
        nat.write(&mut new_ix, Body4::Media { name, sha256, size }, now)?;
    }
    let n_logs = snap.logs.len();
    for log in snap.logs {
        nat.write(&mut new_ix, Body4::Log(log), now)?;
    }
    let settled = ingest_settle(t, &mut new_ix, new_col, Settle::Rebuild)?;
    drop(new_ix);
    let mut probe = json!({"changed": [Value::Null]});
    local::persist(t, profile, anchor.as_ref(), &mut probe)?;

    let mut v = json!({
        "collection": new_collection.text(),
        "dir": new_dir,
        "oldDir": snap.old_dir,
        "device": dev.text(),
        "entities": n_entities,
        "edits": n_edits,
        "tags": n_tags,
        "media": n_media,
        "logs": n_logs,
        "settled": {
            "cacheNotes": settled.cache_notes,
            "cacheCards": settled.cache_cards,
            "cacheStats": settled.cache_stats,
        },
        "localRevision": probe["localRevision"].clone(),
        "localEpoch": probe["localEpoch"].clone(),
    });
    v[TALLY_KEY] = Tally::all().json();

    Ok((
        v,
        Some(BindingChanged {
            profile: profile.to_owned(),
            col: new_col,
        }),
    ))
}
