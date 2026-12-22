//! Explicit updates only. No external list is fed to the engine verbatim.
//! Keep immutable rule files; publish metadata only after compiling successfully.
use super::*;
use std::collections::BTreeSet;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub(super) struct Revision {
    hash: u64,
    pub(super) count: u64,
}
impl Revision {
    pub(super) fn id(&self) -> String {
        format!("custom-{:016x}", self.hash)
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub(super) struct Source {
    pub(super) current: Revision,
    previous: Option<Revision>,
    pub(super) enabled: bool,
}

fn domain(s: &str) -> bool {
    s.len() <= 253
        && s.contains('.')
        && s.split('.').all(|label| {
            !label.is_empty()
                && label.len() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
}

fn supported(line: &str) -> bool {
    if let Some(host) = line.strip_prefix("||").and_then(|s| s.strip_suffix('^')) {
        return domain(host);
    }
    let Some((host, selector)) = line.split_once("##") else {
        return false;
    };
    (host.is_empty() || domain(host))
        && (2..=128).contains(&selector.len())
        && selector.starts_with(['.', '#'])
        && (selector.as_bytes()[1].is_ascii_alphabetic() || selector.as_bytes()[1] == b'_')
        && selector[1..]
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_'))
}

fn parse(text: &str) -> Result<(String, u64, u64), String> {
    if text.len() > 4_194_304 {
        return Err("too large".into());
    }
    let mut rules = BTreeSet::new();
    let mut ignored = 0;
    for line in text.trim_start_matches('\u{feff}').lines().map(str::trim) {
        if line.is_empty() || line.starts_with(['!', '[']) {
            continue;
        }
        if supported(line) {
            rules.insert(line);
        } else {
            ignored += 1;
        }
        if rules.len() > 50000 {
            return Err("too many rules".into());
        }
    }
    if rules.is_empty() {
        return Err("no supported rules".into());
    }
    let count = rules.len() as u64;
    Ok((
        rules.into_iter().collect::<Vec<_>>().join("\n"),
        count,
        ignored,
    ))
}

impl AdblockCore {
    pub(super) fn subscription(&self, raw: &[u8]) -> Result<Value, String> {
        let msg: Value = serde_json::from_slice(raw).map_err(|e| e.to_string())?;
        let action = msg["action"].as_str().ok_or("action")?;
        let list = |items: &BTreeMap<String, Source>| {
            json!({"sources":items.iter().map(|(url,s)|json!({
            "url":url,"enabled":s.enabled,"count":s.current.count,"rollback":s.previous.is_some()
        })).collect::<Vec<_>>()})
        };
        if action == "list" {
            return Ok(list(&self.lock().persisted.custom));
        }
        let url = msg["url"].as_str().ok_or("url")?;
        let uri = url::Url::parse(url).map_err(|_| "url")?;
        if uri.scheme() != "https"
            || uri.host().is_none()
            || !uri.username().is_empty()
            || uri.password().is_some()
            || url.len() > 2048
        {
            return Err("url".into());
        }
        // Serialize revision allocation and collection, including across Dart isolates.
        static WRITER: std::sync::Mutex<()> = std::sync::Mutex::new(());
        let _writer = WRITER.lock().map_err(|_| "writer unavailable")?;
        let mut next = self.lock().persisted.custom.clone();
        let old = next.clone();
        match action {
            "preview" | "apply" => {
                let (rules, count, ignored) = parse(msg["text"].as_str().ok_or("text")?)?;
                if action == "preview" {
                    return Ok(json!({"count":count,"ignored":ignored}));
                }
                if next.len() >= 16 && !next.contains_key(url) {
                    return Err("too many sources".into());
                }
                let current = Revision {
                    hash: fnv1a64(rules.as_bytes()),
                    count,
                };
                let path = self.list_path(&current.id());
                if path.exists() && fs::read(&path).map_err(|e| e.to_string())? != rules.as_bytes()
                {
                    return Err("conflicting revision".into());
                }
                write_atomic(&path, rules.as_bytes()).map_err(|e| e.to_string())?;
                let previous = next.remove(url);
                let enabled = previous.as_ref().is_none_or(|s| s.enabled);
                let previous = previous.and_then(|s| {
                    if s.current.hash == current.hash {
                        s.previous
                    } else {
                        Some(s.current)
                    }
                });
                next.insert(
                    url.into(),
                    Source {
                        current,
                        previous,
                        enabled,
                    },
                );
            }
            "delete" => {
                next.remove(url).ok_or("missing")?;
            }
            "enable" | "disable" => {
                next.get_mut(url).ok_or("missing")?.enabled = action == "enable";
            }
            "rollback" => {
                let s = next.get_mut(url).ok_or("missing")?;
                s.current = s.previous.take().ok_or("no previous version")?;
            }
            _ => return Err("invalid action".into()),
        }
        let key = {
            let mut st = self.lock();
            if st.syncing {
                return Err("busy".into());
            }
            st.syncing = true;
            self.key_with_custom(&st, &next)
        };
        let built = key
            .map(|(k, ids)| {
                self.load_engine_isolated(&k, &ids)
                    .map(|(engine, cache)| (k, engine, cache))
            })
            .transpose();
        let mut st = self.lock();
        st.syncing = false;
        let built = built?;
        let mut persisted = st.persisted.clone();
        persisted.custom = next;
        let bytes = serde_json::to_vec_pretty(&persisted).map_err(|e| e.to_string())?;
        write_atomic(&self.dir.join("state.json"), &bytes).map_err(|e| e.to_string())?;
        st.persisted = persisted;
        if let Some((key, engine, cache)) = built {
            self.install_engine(&mut st, engine, cache, (self.clock)());
            st.engine_key = Some(key);
            st.status = EngineStatus::Ready;
        } else {
            if let Ok(mut slot) = self.engine.write() {
                *slot = None;
            }
            st.engine_key = None;
            st.status = EngineStatus::Idle;
        }
        st.error = None;
        let used = |hash| {
            st.persisted.custom.values().any(|s| {
                s.current.hash == hash || s.previous.as_ref().is_some_and(|r| r.hash == hash)
            })
        };
        for source in old.values() {
            for r in std::iter::once(&source.current).chain(source.previous.iter()) {
                if !used(r.hash) {
                    let _ = fs::remove_file(self.list_path(&r.id()));
                }
            }
        }
        Ok(list(&st.persisted.custom))
    }
}
