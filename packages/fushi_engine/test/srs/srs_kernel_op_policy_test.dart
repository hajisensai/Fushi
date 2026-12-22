// 内核命令的宿主策略（srs_kernel_op_policy.dart）与内核事实（Rust `op_catalog.rs` 生成的 SrsKernelOp）之间的不变量。
//
// 命令名与内核事实的一致性不在这里查：枚举是从 Rust 目录生成的，生成物与目录相同由 Rust 测试
// `op_catalog::tests::dart_enum_is_current` 守着。这里只查两层之间不能自相矛盾的组合，与安全边界本身。
import 'package:fushi_engine/srs/srs_core_workers.dart';
import 'package:fushi_engine/srs/srs_kernel_op_policy.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

void main() {
  test('改投影的命令不可能免写锁', () {
    for (final SrsKernelOp op in SrsKernelOp.values) {
      if (!op.projecting) continue;
      expect(op.policy.lockFree, isFalse, reason: op.wire);
    }
  });

  test('放给远程复习的命令一条不多：只读的实体视图 / 归一 / 修改历史与浏览会话', () {
    final Set<String> remote = <String>{
      for (final SrsKernelOp op in SrsKernelOp.values)
        if (op.policy.remote) op.wire,
    };
    expect(remote, <String>{
      'entity_views',
      'canonical_ids',
      'history',
      'browse_query',
      'browse_rows',
      'browse_ids',
      'browse_targets',
      'browse_close',
      'browse_stats',
      'browse_counts',
      'browse_sources',
      'anki_find',
      'anki_tags',
      'anki_dupes',
    });
    for (final SrsKernelOp op in SrsKernelOp.values) {
      if (!op.policy.remote) continue;
      expect(op.projecting, isFalse, reason: '${op.wire} 改投影，不能替远程发');
    }
  });

  test('浏览会话命令全部放给远程（浏览页远程可用），统计会话命令不放', () {
    for (final SrsKernelOp op in SrsKernelOp.values) {
      switch (op.session) {
        case SrsKernelOpSession.browse:
          expect(op.policy.remote, isTrue, reason: op.wire);
        case SrsKernelOpSession.stats:
          expect(op.policy.remote, isFalse, reason: op.wire);
        case SrsKernelOpSession.none:
          break;
      }
    }
  });

  test('不进写锁的命令只限纯计算、只读已提交快照的命令与重建的分段写', () {
    expect(
      <String>{
        for (final SrsKernelOp op in SrsKernelOp.values)
          if (op.policy.lockFree) op.wire,
      },
      <String>{
        'derive_key',
        'seal',
        'open',
        'status',
        'media_known',
        'media_hash',
        'conflicts',
        'checkpoints',
        'history',
        'digest',
        // 媒体文件到文件的流式封 / 解，不碰库（审查 S-9）。新代没有摘要桶（`digest_buckets` 已删）。
        'seal_file',
        'open_file',
        // 同步一轮里只读快照的几步（G8-7b：旧根清单比对、承袭对账与打包、位置上还没收的媒体清单）。
        'oldroot_scan',
        'heritage_plan',
        'heritage_outbox',
        'media_manifests',
        // 重建清单的签名与验签：只读本机身份与信任。
        'collection_rebuild_sign',
        'collection_rebuild_offer',
        // 转发件按目标位置的钥匙重新封装（G8-7b，内核读快照）。
        'relay_outbox',
        // 查词事件按页读快照（gen4/cmd/lookups.rs）。
        'lookup_read',
        // 媒体盘点扫日志快照 / 还原点文件（gen4/cmd/media_mentions.rs）。
        'media_mentions',
        // 复习库重建的状态 / 内容 / 核对只读快照；建分成小事务，只写本副本不读的暂存集合
        // （gen4/cmd/collection_rebuild.rs「不挡作答」）。
        'collection_rebuild_begin',
        'collection_rebuild_receive',
        'collection_rebuild_abort',
        'collection_rebuild_discard',
        'collection_rebuild_sweep',
        'collection_rebuild_state',
        'collection_rebuild_check',
        'collection_content',
      },
    );
  });

  test('分道：复习页的交互命令走交互道，媒体文件命令走文件道，只读查询走查询道', () {
    Set<String> lane(SrsCoreLane l) => <String>{
      for (final SrsKernelOp op in SrsKernelOp.values)
        if (op.policy.lane == l) op.wire,
    };
    expect(lane(SrsCoreLane.interactive), <String>{
      'apply',
      'sched',
      'study',
      'preview',
      'undo_check',
      'revert_edits',
    });
    expect(lane(SrsCoreLane.file), <String>{
      'seal_file',
      'open_file',
      'media_hash',
      'media_mentions',
    });
    expect(lane(SrsCoreLane.query), <String>{
      'read',
      'read_lib',
      'lookup_read',
    });
  });

  test('线名往返：tryParse 认得每一条，认不得内核已不接的', () {
    for (final SrsKernelOp op in SrsKernelOp.values) {
      expect(SrsKernelOp.tryParse(op.wire), op);
    }
    expect(SrsKernelOp.tryParse('ingest_commit'), isNull);
    expect(SrsKernelOp.tryParse('channel_settle'), isNull);
    expect(SrsKernelOp.tryParse(null), isNull);
    expect(SrsKernelOp.tryParse(3), isNull);
  });
}
