//! 内核命令目录：`ffsrs_store_sync2` 认识的每一条命令与它在内核里的事实，只在这里登记一次。
//!
//! - [wiring]（`dispatch.rs` 的分发按它判去向）、[is_projecting]、[session_of] 都从 [OP_CATALOG] 派生。
//! - Dart 的 `enum SrsKernelOp`（`packages/fushi_srs/lib/src/store/srs_kernel_ops.g.dart`）由本文件的 [dart_enum]
//!   生成：`bash tool/gen_srs_kernel_ops.sh` 重写它，本文件的测试 `dart_enum_is_current` 核对入库的生成物与目录
//!   逐字节相同（CI 的 `native-fsrs-gate` 跑）。Dart 不再手抄命令名与分类。
//!
//! 只登记**内核自己的事实**：去向、改不改投影、分派到哪个常驻会话、是不是读绑定本身。宿主的调度与安全策略
//! （进不进 Dart 写锁、走哪条 worker 道、能不能替远程发）不在这里，写在 Dart 的
//! `packages/fushi_engine/lib/srs/srs_kernel_op_policy.dart`，那边用穷举 switch 强制每条新命令表态。
//!
//! 加一条命令：在 [OP_CATALOG] 加一行，在 `dispatch.rs` 的 `run` 里加臂，跑 `bash tool/gen_srs_kernel_ops.sh`，
//! 再到 Dart 的策略文件里给它表态（不表态编译不过）。

/// 一条命令在新代里的去向（`dispatch.rs` 文件头）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Wiring {
    Wired,
    /// 归哪个模块接线。
    Unwired(&'static str),
    /// 为什么不需要。
    Removed(&'static str),
}

/// 命令分派到的常驻会话（`dispatch.rs` 的 `run`：浏览会话臂、统计原料缓存臂）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OpSession {
    None,
    /// 卡片浏览的常驻会话（`cmd/browse.rs`）：只读。
    Browse,
    /// 统计原料缓存（`cmd/stats.rs`）：只读。
    Stats,
}

/// 一条命令的内核事实。
#[derive(Clone, Copy, Debug)]
pub struct OpMeta {
    pub name: &'static str,
    pub wiring: Wiring,
    /// 改投影：回包带投影变化，调用方只能在本副本的独占区里发、按顺序吸收回包。= 走 `dispatch.rs` `local_write`
    /// 的本机写命令，加上不经 `Session` 落真相、回包同样改投影的 `import` 与同步一轮的 `ingest` /
    /// `ingest_finish` / `retire`。
    pub projecting: bool,
    pub session: OpSession,
    /// 读绑定本身的命令（身份、集合信息、根上 ID 的规范形）：绑定变了之后调用方靠它们重读，所以发它们之前不查
    /// 「绑定过期」，它们回包里的 `bindingChanged` 也不触发再一次重读。
    pub binding_read: bool,
    /// 同步一轮自己落的变化（收别的设备的段与收尾、退役旧段、对账时的去重 / 自愈）：宿主把这类变化报成「拉入」
    /// 而不是本机写入——界面重读，但不为它再触发一轮推送（否则同步自己唤醒自己；它产生的待发事件由下一轮带走）。
    /// 只有改投影的命令才谈得上。
    pub pulls: bool,
}

impl OpMeta {
    const fn projecting(mut self) -> Self {
        self.projecting = true;
        self
    }

    const fn browse(mut self) -> Self {
        self.session = OpSession::Browse;
        self
    }

    const fn stats(mut self) -> Self {
        self.session = OpSession::Stats;
        self
    }

    const fn binding_read(mut self) -> Self {
        self.binding_read = true;
        self
    }

    const fn pulls(mut self) -> Self {
        self.pulls = true;
        self
    }
}

/// 接到新代实现的命令。
const fn op(name: &'static str) -> OpMeta {
    OpMeta {
        name,
        wiring: Wiring::Wired,
        projecting: false,
        session: OpSession::None,
        binding_read: false,
        pulls: false,
    }
}

/// 新代不需要的命令（报 `kernel::REMOVED` 开头的错误，Dart 不发、不进生成的枚举）。
const fn gone(name: &'static str, why: &'static str) -> OpMeta {
    OpMeta {
        name,
        wiring: Wiring::Removed(why),
        projecting: false,
        session: OpSession::None,
        binding_read: false,
        pulls: false,
    }
}

/// 改投影、读完整投影之类的旧机制在新代里不存在的统一原因。
const NO_CHANNEL: &str =
    "gen4 has no ingest channel: received segments land in the truth layer directly";
const P3_REPR: &str = "a protocol 3 storage detail; the implementation is deleted with G7-6";
const NO_DIGEST_BUCKETS: &str = "gen4 has no digest buckets to bisect: the semantic digest is one hash over the derived layer (Index::digest)";
const NO_OBSOLETE_ACK: &str = "gen4 `obsolete` keeps no to-delete list: it decides from this round's listing, so failed deletes are simply offered again";
const NO_P3_MERGE: &str = "gen4 starts no protocol 3 style profile merges: linking another collection is `collection_adopt` / `collection_join`; a merge left half done before the switch is finished by `profile_merge_commit`";
const NO_REHEARSAL: &str =
    "the pre-migration rehearsal only makes sense before the generation switch; G7-6 deletes it";

/// 全部命令（模块文件头）。
pub const OP_CATALOG: &[OpMeta] = &[
    // 库级
    op("read_lib"),
    op("wal_checkpoint"),
    op("bulk_cache"),
    // 读
    op("read"),
    op("card_columns"),
    op("anki_resolve"),
    op("anki_notes_info"),
    op("lineages"),
    op("history"),
    op("conflicts"),
    op("checkpoints"),
    op("undo_check"),
    op("plan_restore"),
    op("binding_get"),
    op("profile_footprint"),
    op("status"),
    op("study"),
    op("local_state"),
    op("preview"),
    // 统计（常驻的统计原料缓存）
    op("stats_report").stats(),
    op("stats_recall").stats(),
    op("stats_rows").stats(),
    op("stats_release").stats(),
    // 每实体视图（G10-2：协议 3 没有对应命令；远程复习 V2 的主机搬它，线上形状见 `cmd/views.rs` 文件头）
    op("entity_views"),
    // 进程内刷新键（S1c，`refresh.rs`）
    op("refresh_keys"),
    // 浏览会话
    op("browse_query").browse(),
    op("browse_rows").browse(),
    op("browse_ids").browse(),
    op("browse_targets").browse(),
    op("browse_close").browse(),
    op("browse_stats").browse(),
    op("browse_counts").browse(),
    op("browse_sources").browse(),
    op("anki_find").browse(),
    op("anki_dupes").browse(),
    op("anki_tags").browse(),
    // 本机写命令（带本机状态行）
    op("apply").projecting(),
    op("import_drafts").projecting(),
    op("change").projecting(),
    op("note_fields_if").projecting(),
    op("revert_edits").projecting(),
    op("merge_notes").projecting(),
    op("sched").projecting(),
    op("deck_delete").projecting(),
    op("resolve").projecting(),
    op("purge").projecting(),
    op("checkpoint").projecting(),
    op("restore").projecting(),
    op("trust").projecting(),
    op("dedup").projecting().pulls(),
    op("digest_heal").projecting().pulls(),
    // 查词事件（`cmd/lookups.rs`；新代才有的命令）：记一条是本机写命令，读是读快照。
    op("lookup_record").projecting(),
    op("lookup_read"),
    // 其余写
    op("device_info"),
    op("device_hint"),
    op("local_state_ensure"),
    op("local_anchor"),
    op("cache_config_set"),
    op("refresh_caches"),
    op("rebuild_caches"),
    op("rwkv_last_fill"),
    // 纯加解密（不碰库）
    op("seal"),
    op("open"),
    op("seal_file"),
    op("open_file"),
    op("derive_key"),
    // 媒体回收（`cmd/media_gc.rs`）：待回收集合存在本机状态行里，存活引用读缓存层。
    op("media_gc_queue"),
    op("media_gc_collect"),
    op("media_live_refs"),
    // 媒体盘点（`cmd/media_mentions.rs`；新代才有）：只读，本库读快照，还原点 / 备份流各自打开。
    op("media_mentions"),
    // 身份（G9-4，`cmd/identity.rs`）
    op("identity").binding_read(),
    op("binding_set"),
    // 身份：新代才有的命令（协议 3 没有对应物，规划 §1.6）
    op("collection_info").binding_read(),
    op("collection_join"),
    op("collection_salts_add"),
    op("collection_adopt"),
    op("canonical_ids").binding_read(),
    op("key_evidence"),
    op("divergence"),
    // 彻底清除的字节层收尾状态（`scrub.rs`；新代才有，协议 3 没有字节层收尾）
    op("scrub_state"),
    // 互联 host 按位置目录名找 profile（G10-4，`cmd/identity.rs` `profile_of_dir`；不针对单个 profile）
    op("profile_of_dir"),
    // profile 数据（G9-5，`cmd/profile_data.rs`）：清除、无主扫描、链接记的集合、迁移带过来的半截并入的收尾。
    op("profile_uids"),
    op("orphan_sweep_done"),
    op("meta_set_edit"),
    op("profile_purge"),
    op("profile_merge_commit"),
    gone("profile_merge_mark", NO_P3_MERGE),
    // 独立复习库并进共享复习库（组合阶段 5，`cmd/collection_merge.rs`；新代才有的命令）：预览、整份并入、
    // 读 / 删并入墓碑。
    op("collection_merge_preview"),
    op("collection_merge"),
    op("collection_merges"),
    op("collection_merge_done"),
    // 复习库安全重建（拍板 pr5320-ask2，`cmd/collection_rebuild.rs`；新代才有的命令）。
    op("collection_rebuild_begin"),
    op("collection_rebuild_sign").binding_read(),
    op("collection_rebuild_offer").binding_read(),
    op("collection_rebuild_receive"),
    op("collection_rebuild_probe"),
    op("collection_rebuild_state").binding_read(),
    op("collection_rebuild_check"),
    op("collection_content"),
    op("collection_rebuild_switch"),
    op("collection_rebuild_abort"),
    op("collection_rebuild_revert"),
    op("collection_rebuild_clear"),
    op("collection_rebuild_discard"),
    op("collection_rebuild_sweep"),
    // 同步一轮（G8-7，`cmd/sync.rs`）
    op("location_root"),
    op("plan"),
    op("ingest").projecting().pulls(),
    op("ingest_finish").projecting().pulls(),
    op("outbox"),
    op("outbox_ack"),
    op("head"),
    op("obsolete"),
    op("retire").projecting().pulls(),
    op("rotate"),
    op("location_sealed"),
    op("location_seal"),
    op("location_rename"),
    op("digest"),
    // 移除位置（G8-7c，`cmd/sync.rs` `location_forget`；新代才有的命令）
    op("location_forget"),
    gone("ingest_yield", NO_CHANNEL),
    gone("ingest_commit", NO_CHANNEL),
    gone("ingest_batch", NO_CHANNEL),
    gone("ingest_prepare", NO_CHANNEL),
    gone("replay_pending", NO_CHANNEL),
    // 收段会话（G8-7b）：只在会话期间把 RWKV 刷新键攒住（`refresh.rs` `rwkv_held`），没有收段通道。
    op("ingest_begin"),
    // 不改投影（独占区外发），但会话里攒着的 RWKV 推进在这一条放出来：那也是这一轮拉入的变化。
    op("ingest_end").pulls(),
    gone("digest_buckets", NO_DIGEST_BUCKETS),
    gone("obsolete_ack", NO_OBSOLETE_ACK),
    // 旧身份目录清理（G8-7b，`cmd/sync.rs` `obsolete_former`）
    op("obsolete_former"),
    // 媒体同步（G8-7b，`cmd/media_sync.rs`；清单收发是新代才有的命令）
    op("media_known"),
    op("media_record"),
    op("media_hash"),
    op("media_scan"),
    op("media_landed"),
    op("media_doomed"),
    op("media_manifests"),
    op("media_manifest_ingest"),
    op("media_manifest_build"),
    op("media_manifest_published"),
    // 旧根接手与承袭上传（G8-7b，`cmd/sync_oldroot.rs`）
    op("oldroot_scan"),
    op("oldroot_ingest"),
    op("heritage_plan"),
    op("heritage_outbox"),
    op("heritage_ack"),
    // 转发（FRL4，G8-7b，`cmd/sync_relay.rs`）：收段时留下的作者段原文（`relay_segs`）装成中继件发到缺它的位置。
    op("relay_outbox"),
    op("relay_ack"),
    // 导入 / 导出（G11-3，`cmd/fushisrs.rs`）
    op("import").projecting(),
    op("export"),
    // 整包备份里换代之前的复习数据读入（G11-4，`cmd/backup.rs`；新代才有的命令）
    op("legacy_backup_import"),
    // 新代不需要
    gone("channel_settle", NO_CHANNEL),
    gone("migrate", P3_REPR),
    gone("replay_all", P3_REPR),
    gone("legacy_dots", P3_REPR),
    gone("backfill_dupe_norms", P3_REPR),
    gone("backfill_tag_sources", P3_REPR),
    gone("backfill_source_keys", P3_REPR),
    gone("edits_rewrite_repr", P3_REPR),
    gone("gen4_rehearse", NO_REHEARSAL),
    gone("gen4_rehearsal_report", NO_REHEARSAL),
    gone("gen4_rehearse_cancel", NO_REHEARSAL),
];

/// [op] 的登记项；不认识的命令 = None。
pub fn meta(op: &str) -> Option<&'static OpMeta> {
    OP_CATALOG.iter().find(|m| m.name == op)
}

/// [op] 的去向；不认识的命令 = None。
pub fn wiring(op: &str) -> Option<Wiring> {
    meta(op).map(|m| m.wiring)
}

/// [op] 改不改投影（[OpMeta::projecting]）。
pub fn is_projecting(op: &str) -> bool {
    meta(op).is_some_and(|m| m.projecting)
}

/// [op] 分派到的常驻会话。
pub fn session_of(op: &str) -> OpSession {
    meta(op).map_or(OpSession::None, |m| m.session)
}

/// Dart 的保留字与内建标识符里会和命令名撞上的：生成的枚举值名加 `Op` 后缀。
const DART_RESERVED: &[&str] = &["import", "export"];

/// 命令名（snake_case）→ Dart 枚举值名（lowerCamelCase）。
fn dart_name(op: &str) -> String {
    let mut out = String::new();
    let mut up = false;
    for ch in op.chars() {
        if ch == '_' {
            up = true;
        } else if up {
            out.extend(ch.to_uppercase());
            up = false;
        } else {
            out.push(ch);
        }
    }
    if DART_RESERVED.contains(&op) {
        out.push_str("Op");
    }
    out
}

/// 生成的 Dart 文件全文（模块文件头）。只收接了线的命令：其余的 Dart 不发。
pub fn dart_enum() -> String {
    let mut s = String::new();
    s.push_str("// GENERATED CODE - DO NOT MODIFY BY HAND.\n");
    s.push_str("//\n");
    s.push_str("// 源：native/fushi_fsrs/src/store/gen4/op_catalog.rs 的 OP_CATALOG。\n");
    s.push_str("// 重新生成：bash tool/gen_srs_kernel_ops.sh\n");
    s.push_str("// 一致性守卫：该文件的测试 dart_enum_is_current（生成物与目录逐字节相同）。\n");
    s.push_str("//\n");
    s.push_str("// dart format off\n\n");
    s.push_str("/// 内核命令分派到的常驻会话。\n");
    s.push_str("enum SrsKernelOpSession { none, browse, stats }\n\n");
    s.push_str("/// `ffsrs_store_sync2` 的一条命令与它在内核里的事实。宿主策略（写锁 / worker 道 / 远程白名单）\n");
    s.push_str("/// 不在这里，见 fushi_engine 的 srs_kernel_op_policy.dart。\n");
    s.push_str("enum SrsKernelOp {\n");
    let wired: Vec<&OpMeta> = OP_CATALOG
        .iter()
        .filter(|m| m.wiring == Wiring::Wired)
        .collect();
    for (i, m) in wired.iter().enumerate() {
        let mut args = format!("'{}'", m.name);
        if m.projecting {
            args.push_str(", projecting: true");
        }
        match m.session {
            OpSession::None => {}
            OpSession::Browse => args.push_str(", session: SrsKernelOpSession.browse"),
            OpSession::Stats => args.push_str(", session: SrsKernelOpSession.stats"),
        }
        if m.binding_read {
            args.push_str(", bindingRead: true");
        }
        if m.pulls {
            args.push_str(", pulls: true");
        }
        let end = if i + 1 == wired.len() { ';' } else { ',' };
        s.push_str(&format!("  {}({}){}\n", dart_name(m.name), args, end));
    }
    s.push_str("\n  const SrsKernelOp(\n");
    s.push_str("    this.wire, {\n");
    s.push_str("    this.projecting = false,\n");
    s.push_str("    this.session = SrsKernelOpSession.none,\n");
    s.push_str("    this.bindingRead = false,\n");
    s.push_str("    this.pulls = false,\n");
    s.push_str("  });\n\n");
    s.push_str("  /// 线上的命令名（请求的 `op`）。\n");
    s.push_str("  final String wire;\n\n");
    s.push_str("  /// 改投影：只能在本副本的独占区里发，回包按顺序吸收。\n");
    s.push_str("  final bool projecting;\n\n");
    s.push_str("  /// 分派到的常驻会话。\n");
    s.push_str("  final SrsKernelOpSession session;\n\n");
    s.push_str("  /// 读绑定本身的命令：发之前不查「绑定过期」，回包的 `bindingChanged` 不触发再一次重读。\n");
    s.push_str("  final bool bindingRead;\n\n");
    s.push_str("  /// 同步一轮自己落的变化（收段、收尾、退役、去重 / 自愈）：报成「拉入」，不为它再触发一轮推送。\n");
    s.push_str("  final bool pulls;\n\n");
    s.push_str("  static final Map<String, SrsKernelOp> _byWire = <String, SrsKernelOp>{\n");
    s.push_str("    for (final SrsKernelOp op in values) op.wire: op,\n");
    s.push_str("  };\n\n");
    s.push_str("  /// 线上的命令名 → 命令；不认识（或内核已不接）的为 null。\n");
    s.push_str("  static SrsKernelOp? tryParse(Object? wire) => _byWire[wire];\n");
    s.push_str("}\n");
    s
}

#[cfg(test)]
mod tests {
    use super::{OP_CATALOG, OpSession, Wiring, dart_enum, dart_name};
    use std::collections::BTreeSet;

    const DART_PATH: &str = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../packages/fushi_srs/lib/src/store/srs_kernel_ops.g.dart"
    );

    /// 目录里没有重名，生成的 Dart 值名也不重。
    #[test]
    fn names_are_unique() {
        let mut seen = BTreeSet::new();
        let mut dart = BTreeSet::new();
        for m in OP_CATALOG {
            assert!(seen.insert(m.name), "duplicate op {}", m.name);
            assert!(
                dart.insert(dart_name(m.name)),
                "duplicate dart name for {}",
                m.name
            );
        }
    }

    /// 只有接了线的命令才带事实位。
    #[test]
    fn only_wired_ops_carry_facts() {
        for m in OP_CATALOG {
            if m.wiring != Wiring::Wired {
                assert!(
                    !m.projecting && m.session == OpSession::None && !m.binding_read && !m.pulls,
                    "{}",
                    m.name
                );
            }
        }
    }

    /// 「同步一轮自己落的变化」恰好是这几条：收别的设备的段（`ingest`）与收尾（`ingest_finish`）、收段会话结束时放出
    /// 攒着的 RWKV 推进（`ingest_end`，唯一一条不改投影的）、退役（`retire`）、对账时的去重 / 自愈（`dedup` /
    /// `digest_heal`）。宿主按这一位把变化报成「拉入」、不为它再推一轮（Dart
    /// `SrsDbStore` 的变更流）：少标一条 = 每轮同步拉入都再唤醒一轮推送（BUG-3823），多标一条 = 本机写入不推。
    /// 加减这个集合必须同时改这里，并在 Dart 侧 `srs_store_changes_test.dart` 的真实两副本用例里走到那条命令。
    #[test]
    fn pulls_are_exactly_the_sync_round_landings() {
        let pulls: BTreeSet<&str> = OP_CATALOG
            .iter()
            .filter(|m| m.pulls)
            .map(|m| m.name)
            .collect();
        let want: BTreeSet<&str> = [
            "dedup",
            "digest_heal",
            "ingest",
            "ingest_end",
            "ingest_finish",
            "retire",
        ]
        .into_iter()
        .collect();
        assert_eq!(pulls, want);
        for m in OP_CATALOG.iter().filter(|m| m.pulls && !m.projecting) {
            assert_eq!(m.name, "ingest_end", "{} pulls without projecting", m.name);
        }
    }

    /// 入库的 Dart 枚举与目录逐字节相同（换行按 LF 比）。环境变量 `FUSHI_GEN_SRS_KERNEL_OPS=1` 时改为重写文件
    /// （`tool/gen_srs_kernel_ops.sh` 走这条路）。
    #[test]
    fn dart_enum_is_current() {
        let want = dart_enum();
        if std::env::var("FUSHI_GEN_SRS_KERNEL_OPS").as_deref() == Ok("1") {
            std::fs::write(DART_PATH, &want).expect("write generated dart");
            return;
        }
        let got = std::fs::read_to_string(DART_PATH)
            .expect("srs_kernel_ops.g.dart is checked in")
            .replace("\r\n", "\n");
        assert!(
            got == want,
            "srs_kernel_ops.g.dart is stale: run `bash tool/gen_srs_kernel_ops.sh`"
        );
    }
}
