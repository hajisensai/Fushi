//! 出处的系列名由宿主的视频库按媒体身份推导（反馈 MCJLSBR5Wg，BUG-6332）。
//!
//! 出处里存的 `seriesTitle` 只在制卡那一刻写一次：更早制的卡没有，不是从播放列表打开的视频没有，合集后来改名 / 重组也
//! 不跟着变。这里的 [SeriesIndex] 是宿主给的「媒体身份 → 系列名」整表，浏览会话与统计在**读出处时**拿它定系列名：库里
//! 认得的媒体以库为准，库里没有的（文件删了、别的设备上的）才用卡上存的那个。出处寄存器、笔记缓存行的 `source_key` /
//! `source_title` 都不改、不回填。
//!
//! 传法（同 `store/browse.rs` 的 `needRecall`）：宿主的浏览 / 统计命令带 `seriesRev`（整表内容的版本）；内核手上那份
//! 不是这个版本、请求又没带 `series` 时回 `{"needSeries": true}`，宿主带整表重发同一条命令。请求不带 `seriesRev`
//! （宿主没有视频库）= 只看出处里存的。

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use serde_json::{Value, json};

/// 一份「媒体身份 → 系列名」。身份见 [media_id]。
#[derive(Debug, Default)]
pub(crate) struct SeriesIndex {
    rev: String,
    titles: HashMap<String, String>,
}

/// 视频出处在库里的身份：`video` = `mediaKey`（整文件 sha256，旧卡是库 uid）；`onlineVideo` = 在线视频的库 uid
/// （Dart `srs_miner.dart` `_onlineVideoRef` 从它拆出 `sourceId` 与 `episodeUrl`，这里原样拼回）。别的 kind 没有系列。
pub(crate) fn media_id(source: &Value) -> Option<String> {
    let s = |k: &str| {
        source
            .get(k)
            .and_then(Value::as_str)
            .filter(|x| !x.is_empty())
    };
    match source.get("kind")?.as_str()? {
        "video" => s("mediaKey").map(str::to_owned),
        "onlineVideo" => Some(format!(
            "anime-source:{}:{}",
            s("sourceId")?,
            s("episodeUrl")?
        )),
        _ => None,
    }
}

impl SeriesIndex {
    pub(crate) fn new(rev: &str, titles: impl IntoIterator<Item = (String, String)>) -> Self {
        SeriesIndex {
            rev: rev.to_owned(),
            titles: titles
                .into_iter()
                .filter(|(_, t)| !t.trim().is_empty())
                .collect(),
        }
    }

    pub(crate) fn rev(&self) -> &str {
        &self.rev
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.titles.is_empty()
    }

    /// 媒体 [id]（[media_id]）的系列名。
    pub(crate) fn title(&self, id: &str) -> Option<&str> {
        self.titles.get(id).map(String::as_str)
    }

    /// 出处 [source] 按库定好系列名（库里没有这个媒体就原样）。
    pub(crate) fn apply(&self, mut source: Value) -> Value {
        if let Some(t) = media_id(&source).and_then(|id| self.title(&id)) {
            source["seriesTitle"] = Value::String(t.to_owned());
        }
        source
    }
}

/// 一条命令用哪份系列表。
pub(crate) enum SeriesFor {
    /// 用这份；None = 宿主没有视频库。
    Use(Option<Arc<SeriesIndex>>),
    /// 手上没有请求要的那个版本：回 [need_series]，宿主带整表重发。
    Missing,
}

/// 按请求的 `seriesRev` / `series` 对上手里那份 [held]。
pub(crate) fn series_for(
    held: &Mutex<Option<Arc<SeriesIndex>>>,
    req: &Value,
) -> Result<SeriesFor, String> {
    let Some(rev) = req.get("seriesRev").and_then(Value::as_str) else {
        return Ok(SeriesFor::Use(None));
    };
    let mut held = held.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(s) = held.as_ref().filter(|s| s.rev == rev) {
        return Ok(SeriesFor::Use(Some(Arc::clone(s))));
    }
    let Some(v) = req.get("series") else {
        return Ok(SeriesFor::Missing);
    };
    let titles = v.as_object().ok_or("series: not an object")?;
    let mut pairs = Vec::with_capacity(titles.len());
    for (id, t) in titles {
        let t = t.as_str().ok_or("series: title is not a string")?;
        pairs.push((id.clone(), t.to_owned()));
    }
    let s = Arc::new(SeriesIndex::new(rev, pairs));
    *held = Some(Arc::clone(&s));
    Ok(SeriesFor::Use(Some(s)))
}

/// 向宿主要系列表的回包。
pub(crate) fn need_series() -> Value {
    json!({ "needSeries": true })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_library_title_wins_and_unknown_media_keep_the_stored_one() {
        let s = SeriesIndex::new(
            "r",
            [
                ("sha".to_owned(), "RWBY".to_owned()),
                ("anime-source:pkg:1:/ep/2".to_owned(), "Show".to_owned()),
                ("blank".to_owned(), "  ".to_owned()),
            ],
        );
        let t = |v: Value| s.apply(v).get("seriesTitle").cloned();
        assert_eq!(
            t(json!({"kind": "video", "mediaKey": "sha"})),
            Some(json!("RWBY"))
        );
        assert_eq!(
            t(json!({"kind": "video", "mediaKey": "sha", "seriesTitle": "Old name"})),
            Some(json!("RWBY"))
        );
        assert_eq!(
            t(
                json!({"kind": "onlineVideo", "sourceId": "pkg:1", "animeUrl": "", "episodeUrl": "/ep/2"})
            ),
            Some(json!("Show"))
        );
        assert_eq!(
            t(json!({"kind": "video", "mediaKey": "gone", "seriesTitle": "Kept"})),
            Some(json!("Kept"))
        );
        assert_eq!(t(json!({"kind": "video", "mediaKey": "blank"})), None);
        // 同一个字符串在别的 kind 下不是视频。
        assert_eq!(t(json!({"kind": "music", "mediaKey": "sha"})), None);
    }

    #[test]
    fn a_new_revision_is_asked_for_once() {
        let held = Mutex::new(None);
        let miss = |r: Value| matches!(series_for(&held, &r).unwrap(), SeriesFor::Missing);
        assert!(miss(json!({"seriesRev": "a"})));
        assert!(!miss(json!({"seriesRev": "a", "series": {"m": "S"}})));
        assert!(!miss(json!({"seriesRev": "a"})));
        assert!(miss(json!({"seriesRev": "b"})));
        // 没有视频库的宿主：不要表，也不沿用别人给的那份。
        assert!(matches!(
            series_for(&held, &json!({})).unwrap(),
            SeriesFor::Use(None)
        ));
    }
}
