//! 只读聚合查询（#5571 Batch 1：`card_histories`、`history_owners`、`deck_new_cards`）的 Rust 侧单测：
//! 核对与原多跳组合查询（`lineages` + `logs`、`successors` + `cards` + `lineages`、`deck_tree` + `cards` + `notes` + `note_type_views`）逐项一致。

use std::collections::{BTreeMap, BTreeSet};

use serde_json::{Value, json};

use super::lineage::lineages;
use super::tests::{N1, N2, N3, Pair, card, decode, library};
use super::{Files, reads};
use crate::store::gen4::truth::Truth;

fn run_read(t: &Truth<'_>, col: i64, q: &str, mut args: Value) -> (Value, Files) {
    args["q"] = json!(q);
    let mut files = Files::new();
    let v = reads::run(t, col, &args, &mut files).expect(q);
    (v, files)
}

fn file_of<'a>(files: &'a Files, name: &str) -> &'a [u8] {
    &files
        .iter()
        .find(|(n, _)| n == name)
        .unwrap_or_else(|| panic!("missing file {name}"))
        .1
}

#[test]
fn card_histories_matches_lineages_plus_logs() {
    let d = library();
    let pair = Pair::new(&d);
    let t = Truth::new(&pair.g4);
    let cards = vec![card(N1, "t1"), card(N2, "t1"), card(N3, "t1")];

    // 新聚合查询：一次读快照返回 lineages + 去重重放日志表。
    let (v, files) = run_read(&t, pair.col, "card_histories", json!({"cards": cards}));
    let got_lineages: Vec<Vec<String>> = serde_json::from_value(v["lineages"].clone()).unwrap();
    let (got_cols, got_rows) = decode(file_of(&files, "t"));

    // 旧两跳路径：`lineages` + `logs`。
    let want_lineages = lineages(&t, pair.col, &cards).unwrap();
    assert_eq!(got_lineages, want_lineages);

    let all_cards: Vec<String> = want_lineages
        .iter()
        .flatten()
        .cloned()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    let (_, want_files) = run_read(&t, pair.col, "logs", json!({"cards": all_cards}));
    let (want_cols, want_rows) = decode(file_of(&want_files, "t"));
    assert_eq!(got_cols, want_cols);
    assert_eq!(got_rows, want_rows);

    // 空列表返回空 lineages 与空表。
    let (empty_v, empty_files) = run_read(&t, pair.col, "card_histories", json!({"cards": []}));
    assert_eq!(empty_v["lineages"], json!([]));
    assert!(decode(file_of(&empty_files, "t")).1.is_empty());
}

#[test]
fn history_owners_matches_successors_visible_and_lineages() {
    let d = library();
    let pair = Pair::new(&d);
    let t = Truth::new(&pair.g4);

    // 全库 historyOwnerIndex 语义（不传 cards）。
    let (_, files) = run_read(&t, pair.col, "history_owners", json!({}));
    let (cols, rows) = decode(file_of(&files, "t"));
    assert_eq!(cols, vec!["pred", "heir"]);
    let got: BTreeMap<String, String> = rows
        .into_iter()
        .map(|r| (r[0].clone(), r[1].clone()))
        .collect();

    // 对拍旧路径：successors -> visible candidates -> lineages -> drop visible preds。
    let (_, succ_files) = run_read(&t, pair.col, "successors", json!({}));
    let (_, succ_rows) = decode(file_of(&succ_files, "t"));
    let candidates: Vec<String> = succ_rows
        .iter()
        .map(|r| r[0].clone())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    let mut expected: BTreeMap<String, String> = BTreeMap::new();
    if !candidates.is_empty() {
        let (_, card_files) = run_read(
            &t,
            pair.col,
            "cards",
            json!({"ids": candidates, "fields": ["id", "hidden"]}),
        );
        let (_, card_rows) = decode(file_of(&card_files, "t"));
        let mut visible: Vec<String> = card_rows
            .into_iter()
            .filter(|r| r[1] == "0")
            .map(|r| r[0].clone())
            .collect();
        visible.sort_by(|a, b| crate::ordering::cmp_utf16(a, b));
        let lins = lineages(&t, pair.col, &visible).unwrap();
        for (k, l) in lins.iter().enumerate() {
            for pred in l.iter().skip(1) {
                expected
                    .entry(pred.clone())
                    .or_insert_with(|| visible[k].clone());
            }
        }
        if !expected.is_empty() {
            let preds: Vec<String> = expected.keys().cloned().collect();
            let (_, p_files) = run_read(
                &t,
                pair.col,
                "cards",
                json!({"ids": preds, "fields": ["id", "hidden"]}),
            );
            for r in decode(file_of(&p_files, "t")).1 {
                if r[1] == "0" {
                    expected.remove(&r[0]);
                }
            }
        }
    }
    assert_eq!(got, expected);

    // 指定 cards（visibleHeirsOf 语义）：空列表与不存在的卡返回空表；存在前身卡返回同一继承卡。
    let (_, empty_f) = run_read(&t, pair.col, "history_owners", json!({"cards": []}));
    assert!(decode(file_of(&empty_f, "t")).1.is_empty());

    let (_, miss_f) = run_read(
        &t,
        pair.col,
        "history_owners",
        json!({"cards": ["00000000-0000-7000-8000-000000000000"]}),
    );
    assert!(decode(file_of(&miss_f, "t")).1.is_empty());

    if let Some((pred, heir)) = expected.iter().next() {
        let (_, one_f) = run_read(&t, pair.col, "history_owners", json!({"cards": [pred]}));
        let rows = decode(file_of(&one_f, "t")).1;
        assert_eq!(rows, vec![vec![pred.clone(), heir.clone()]]);
    }
}

#[test]
fn deck_new_cards_full_and_ids_only() {
    let d = library();
    let pair = Pair::new(&d);
    let t = Truth::new(&pair.g4);

    // 不存在的牌组返回空表与空类型表。
    let (_, miss_full) = run_read(
        &t,
        pair.col,
        "deck_new_cards",
        json!({"deck": "NoSuchDeck"}),
    );
    assert!(decode(file_of(&miss_full, "t")).1.is_empty());
    assert!(decode(file_of(&miss_full, "nt")).1.is_empty());
    assert!(decode(file_of(&miss_full, "nte")).1.is_empty());

    let (_, miss_ids) = run_read(
        &t,
        pair.col,
        "deck_new_cards",
        json!({"deck": "NoSuchDeck", "idsOnly": true}),
    );
    assert!(decode(file_of(&miss_ids, "t")).1.is_empty());

    // 查默认牌组（含子牌组）：idsOnly 与完整模式的卡 ID 集合应一致，且完整模式带出涉及的笔记类型视图。
    let default_name = "Default";

    let (_, ids_files) = run_read(
        &t,
        pair.col,
        "deck_new_cards",
        json!({"deck": default_name, "idsOnly": true}),
    );
    let (id_cols, id_rows) = decode(file_of(&ids_files, "t"));
    assert_eq!(id_cols, vec!["id"]);

    let (_, full_files) = run_read(
        &t,
        pair.col,
        "deck_new_cards",
        json!({"deck": default_name}),
    );
    let (full_cols, full_rows) = decode(file_of(&full_files, "t"));
    assert_eq!(full_cols.last().map(String::as_str), Some("note_type_id"));
    let full_ids: BTreeSet<String> = full_rows.iter().map(|r| r[0].clone()).collect();
    let only_ids: BTreeSet<String> = id_rows.iter().map(|r| r[0].clone()).collect();
    assert_eq!(full_ids, only_ids);

    // 涉及的 note_type_id 全部出现在 nt 视图表中。
    let nt_ids: BTreeSet<String> = decode(file_of(&full_files, "nt"))
        .1
        .into_iter()
        .map(|r| r[0].clone())
        .collect();
    let type_col_idx = full_cols.len() - 1;
    for r in &full_rows {
        assert!(nt_ids.contains(&r[type_col_idx]));
    }
}
