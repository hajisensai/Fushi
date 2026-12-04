import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart' show compactCode;

/// 书架流媒体书（YouTube/直链，TODO-1157）进度写穿源码守卫。
///
/// 根因背景：流媒体书**有** VideoBooks 行却走互联远端（无行）的持久化路径，位置只写
/// prefs 不写 `lastPositionMs`/`lastPlayedAt`，观看统计采集器也被 `!_isRemote` 一刀切
/// 关掉——书架「继续观看 / 在看筛选 / 看完角标 / 合集续播选集」与观看统计对在 app 内
/// 看 YouTube 全部失明。修复统一判据 `_bookRow != null`（= 书架书）：
/// ① [_recordAndReportRemoteProgress] 与书架读同一条进度（第 3 批 H1 起进度只在 `video_progress`）；
/// ② 观看统计采集器按 `_bookRow != null` 建（互联远端仍不采集）。
///
/// 页面依赖 media_kit 原生播放器，widget 层不可离线测试 → 落最强可落地层：源码切片守卫
/// （删掉任一步即红），与 TODO-1307 守卫同构。
/// 源码扫描的归一化：压掉全部空白，并把 tall-style 拆行补出来的尾随逗号
/// （`,)`）收回 `)`。钉的是调用形态本身，不是它当天被 dart format 排成什么样。
String _flat(String v) => compactCode(v).replaceAll(',)', ')');

void main() {
  final String pageSrc = File(
    'lib/src/pages/implementations/video_fushi_page.dart',
  ).readAsStringSync().replaceAll(String.fromCharCode(13), '');

  // [_recordAndReportRemoteProgress] 函数体切片（到下一个方法 doc 注释为止的窄窗口，避免同形
  // token 在别处抢匹配）。
  String persistRemoteSlice() {
    final int start = pageSrc.indexOf(
      'Future<void> _recordAndReportRemoteProgress(',
    );
    expect(
      start,
      greaterThan(0),
      reason: '_recordAndReportRemoteProgress 必须存在',
    );
    final int end = pageSrc.indexOf('Future<void> _loadSingle', start);
    expect(end, greaterThan(start));
    return pageSrc.substring(start, end);
  }

  test('① 书架流媒体书的断点与书架读同一条进度：_recordAndReportRemoteProgress 经唯一写入口记 '
      '(keyUid, 集号)', () {
    // 第 3 批 H1：断点只在 `video_progress`，书架（经视图 `video_book_entries`）与远端
    // 续播读同一行，不再有「prefs 一份 + 行上一份」的写穿。
    final String slice = persistRemoteSlice();
    expect(
      _flat(slice),
      contains(
        _flat(
          'final int? nowMs = await _recordProgress( '
          'VideoProgressKey(keyUid, episodeIndex: episodeIndex),',
        ),
      ),
      reason: '远端 / 书架流媒体书的断点必须经 _recordProgress 落进度表',
    );
    expect(
      slice.contains('streamProgressSource('),
      isTrue,
      reason: 'BUG-996 近起点门槛与直播频道判定交给进度表的写入策略（ProgressPolicy）',
    );
    expect(
      slice.contains('if (_bookRow != null)'),
      isFalse,
      reason: '不再有第二份写穿：书架读的就是这一行',
    );
    expect(
      _flat(pageSrc),
      contains(
        _flat(
          'String get _activeBookUid => _discBookUid ?? _webEpisodeBookUid ?? widget.bookUid;',
        ),
      ),
      reason:
          'YouTube / remote entries have no disc override and keep their original row identity',
    );
  });

  test('② 观看统计采集器不按 _bookRow / _backend.remote == null 门控（BUG-2587：远端也采集）', () {
    // BUG-2587：媒体服务器 / 互联远端播放无 VideoBooks 行，旧门 `_bookRow != null`
    // 让它们一秒不进学习统计。现在采集器按本页身份 [_watchStatsIdentity] 建，
    // 书架流媒体书（有行、走远端路径）身份仍是 widget.bookUid，看完标记只对有行的书。
    expect(
      pageSrc.contains('if (_bookRow != null && _watchTracker == null)'),
      isFalse,
      reason: '不得再用 _bookRow 门控统计采集器（会把媒体服务器 / 互联远端一并关掉）',
    );
    expect(
      pageSrc.contains('if (_backend.remote == null && _watchTracker == null)'),
      isFalse,
      reason: '不得再用 _backend.remote == null 门控统计采集器（会把书架流媒体书一并关掉）',
    );
    expect(
      pageSrc.contains(
        'final (String uid, int episodeIndex) = _watchStatsIdentity;',
      ),
      isTrue,
      reason: '采集器身份只经 _watchStatsIdentity（远端 = 断点键同口径）',
    );
    expect(
      pageSrc.contains('markVideoCompleted('),
      isFalse,
      reason: 'BUG-3491：播放不再自动给库条目打「已看」勾（所有者拍板）',
    );
    // 媒体服务器的集（直接播放或 media-server:// 入库行）按服务器 ids 上报
    // （cffc64eb62 起）；本地链路上报仍只对有 VideoBooks 行的书架书。
    expect(
      _flat(pageSrc).contains(
        _flat(
          'onEpisodeCompleted: _remoteTrackingCompletion() ?? '
          // BUG-5356：本地链路的完成回调在建采集器那一刻按当时身份生成。
          '(hasLibraryRow ? _libraryTrackingCompletionFor() : null)',
        ),
      ),
      isTrue,
      reason: '单集看完的本地媒体追踪上报只对有 VideoBooks 行的书架书（含流媒体书）',
    );
  });
}
