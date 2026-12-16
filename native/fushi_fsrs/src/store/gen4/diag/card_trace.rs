//! BUG-6230：卡片差异的独立匿名摘要。只输出报告内的相等关系、计数、有限的
//! 调度数值和固定枚举。绝不序列化源行、异常文本、时刻、账号或真实 ID。
use super::*;
use crate::history;
use crate::store::gen4::compare::cell;
use crate::store::gen4::derive::Index;

const MAX_CARDS: usize = 6;
const MAX_MEMBERS: usize = 4;
const TAIL: usize = 12;

#[derive(Default)]
struct Labels(HashMap<String, usize>);

impl Labels {
    fn label(&mut self, id: &str) -> usize {
        let next = self.0.len() + 1;
        *self.0.entry(id.to_owned()).or_insert(next)
    }
}

fn column(name: &str) -> usize {
    col_at(CARD_COLS, name)
}

// 只允许固定取值域的数值。字符串、异常大整数（包括时间戳）不透传。
fn count(n: i64) -> Option<i64> {
    (0..=1_000_000).contains(&n).then_some(n)
}

fn replay<'a>(
    stored: impl Iterator<Item = history::StoredLog<'a>>,
    labels: &mut Labels,
    canon: &CanonMap,
) -> Result<Value, String> {
    let mut logs = Vec::new();
    let mut outcomes = Vec::new();
    for input in stored {
        let (log, result, _) = history::parse_stored(input)?;
        logs.push(log);
        outcomes.push(result);
    }
    let selected = history::select(&logs);
    let mut event = |i: usize| {
        let l = &logs[i];
        json!({
            "log": labels.label(&canon.text(&l.id)),
            "card": labels.label(&canon.text(&l.card)),
            "kind": format!("{:?}",l.kind),
            "resultDays": outcomes[i].as_ref().and_then(|v| count(v.scheduled_days)),
        })
    };
    let mut tail = Vec::new();
    for (&i, &status) in selected
        .order
        .iter()
        .zip(&selected.status)
        .skip(selected.order.len().saturating_sub(TAIL))
    {
        let mut row = event(i);
        row["status"] = json!(history::status_names(status));
        tail.push(row);
    }
    Ok(json!({
        "input":logs.len(), "ordered":selected.order.len(),
        "effective":selected.status.iter().filter(|s| **s & history::STATUS_EFFECTIVE != 0).count(),
        "tail":tail, "lastEffective":selected.last_effective.map(&mut event),
        "schedulerFrom":selected.scheduler_from.map(event),
    }))
}

fn safe(r: Result<Value, String>) -> Value {
    r.unwrap_or_else(|_| json!({"unavailable":true}))
}

fn legacy_replay(
    src: &Connection,
    id: &str,
    labels: &mut Labels,
    canon: &CanonMap,
) -> Result<Value, String> {
    let groups = caches::lineage_ids(src, &[id.to_owned()])?;
    let logs = crate::store::logs_of(src, &groups)?;
    let stored = groups
        .iter()
        .flatten()
        .filter_map(|c| logs.get(c))
        .flatten()
        .map(|(j, s, cols, order)| (j.as_str(), *s, cols.as_ref(), order.as_deref()));
    replay(stored, labels, canon)
}

fn summary(row: &[String], labels: &mut Labels) -> Value {
    let get = |k: &str| &row[column(k)];
    json!({
        "card":labels.label(get("id")),
        "note":labels.label(get("note_id")),
        "template":labels.label(get("template_id")),
        "ord":get("cloze_ord").parse().ok().and_then(count),
        "hidden":get("hidden")=="1",
        "intervalDays":get("scheduled_days").parse().ok().and_then(count),
        "reps":get("reps").parse().ok().and_then(count),
        "lastLog": (get("last_log_id")!="∅").then(|| labels.label(get("last_log_id"))),
    })
}

fn member(
    raw: &[String],
    normalized: &[String],
    new: Option<&[String]>,
    labels: &mut Labels,
) -> Value {
    let differences: Vec<&str> = CARD_COLS
        .iter()
        .enumerate()
        .filter(|(i, _)| new.is_some_and(|n| n[*i] != normalized[*i]))
        .map(|(_, c)| c.0)
        .collect();
    // 只报调度值变化方向；真实到期日、绝对时刻及小数指纹不出库。
    let direction = |k: &str| -> Option<&'static str> {
        let read = |r: &[String]| r[column(k)].parse::<f64>().ok();
        Some(match read(new?)?.partial_cmp(&read(normalized)?)? {
            std::cmp::Ordering::Less => "lower",
            std::cmp::Ordering::Equal => "same",
            std::cmp::Ordering::Greater => "higher",
        })
    };
    json!({"raw":summary(raw,labels),"canonical":summary(normalized,labels),"changedColumns":differences,
        "stability":direction("stability"),"difficulty":direction("difficulty"),"dueDay":direction("due_day")})
}

/// 已经取得的冻结行按规范化前后逐行配对，保留同一规范卡下的所有旧行数量。
pub(crate) fn collect(
    src: &Connection,
    t: &Truth<'_>,
    col: i64,
    canon: &CanonMap,
    rows: Option<(&CacheRows, &CacheRows)>,
    diffs: &[&Diff],
    examples: usize,
) -> Value {
    let Some((raw, normalized)) = rows else {
        return Value::Null;
    };
    let mut ids = BTreeSet::new();
    for (what, old, new) in diffs.iter().flat_map(|d| d.iter()) {
        if !matches!(*what, "cards" | "canonicalCards") {
            continue;
        }
        for r in old.iter().chain(new) {
            if ids.len() >= examples.min(MAX_CARDS) {
                break;
            }
            if let Some(id) = r.split(" | ").next() {
                ids.insert(id);
            }
        }
    }
    if ids.is_empty() {
        return Value::Null;
    }
    let cols = CARD_COLS.iter().map(|c| c.0).collect::<Vec<_>>().join(", ");
    let mut labels = Labels::default();
    let mut out = Vec::new();
    for id in ids {
        let key = Ref::of(&Key::of(id));
        let current = t
            .conn()
            .query_row(
                &format!("SELECT {cols} FROM cards WHERE col=?1 AND id=?2"),
                params![col, key],
                |r| {
                    (0..CARD_COLS.len())
                        .map(|i| r.get_ref(i).map(cell))
                        .collect::<Result<Vec<_>, _>>()
                },
            )
            .optional();
        let mut members = Vec::new();
        let mut total = 0;
        for (r, n) in raw.1.iter().zip(&normalized.1).filter(|(_, n)| n[0] == id) {
            total += 1;
            if members.len() >= MAX_MEMBERS {
                continue;
            }
            let mut m = member(
                r,
                n,
                current.as_ref().ok().and_then(|v| v.as_deref()),
                &mut labels,
            );
            // 旧侧重建的临时表已经撤回。明确标成原库输入，不能当作修正 stale 后的日志。
            m["sourceReplay"] = safe(legacy_replay(src, &r[0], &mut labels, canon));
            members.push(m);
        }
        let new = match current {
            Ok(Some(row)) => {
                let mut item = summary(&row, &mut labels);
                item["replay"] = safe(Index::new(t, col).group(&key).and_then(|(logs, _)| {
                    replay(logs.iter().map(|l| l.stored()), &mut labels, canon)
                }));
                item
            }
            Ok(None) => Value::Null,
            Err(_) => json!({"unavailable":true}),
        };
        out.push(json!({"card":labels.label(id),"oldCount":total,"members":members,"new":new}));
    }
    Value::Array(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn anonymous_rows_compare_fields_without_serializing_text_or_identifiers() {
        let secret = "C:/private/secret@example.test/猫";
        let mut old = vec![secret.to_owned(); CARD_COLS.len()];
        old[column("scheduled_days")] = "40".into();
        let mut normalized = old.clone();
        normalized[0] = "canonical-secret".into();
        normalized[column("template_id")] = "template-secret".into();
        let mut new = normalized.clone();
        new[column("scheduled_days")] = "431".into();
        let mut labels = Labels::default();
        let first = member(&old, &normalized, Some(&new), &mut labels);
        old[0] = "other-secret".into();
        let second = member(&old, &normalized, Some(&new), &mut labels);
        assert_ne!(first["raw"]["card"], second["raw"]["card"]);
        assert_eq!(first["canonical"]["card"], second["canonical"]["card"]);
        assert_ne!(first["raw"]["template"], first["canonical"]["template"]);
        assert_eq!(first["changedColumns"], json!(["scheduled_days"]));
        assert_eq!(first["raw"]["intervalDays"], 40);
        assert_eq!(summary(&new, &mut labels)["intervalDays"], 431);
        assert_eq!(safe(Err(secret.into())), json!({"unavailable":true}));
        assert!(!json!([first, second]).to_string().contains("secret"));
    }
}
