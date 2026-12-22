/// 带戳状态表的落地纪律守卫（BUG-3367 / BUG-5716 按类补到第 3 批的状态表上）。
///
/// develop 的毒戳纪律（对端戳与已存戳都按 [trustedStoredSyncStamp] 看、落地戳截到
/// [capFutureSyncStamp]、本机写不把已存毒戳续下去）原先由偏好原语持有
/// （`setPrefIfNewer` / `applyStampedIntPrefIfNewer` / `writeLocalStampedIntPref`）。第 3 批
/// 把有声书位置 / 调轴、视频进度、逐条播放设置、学习时长覆盖、TTS 断点搬进专用状态表后，
/// 各表的落地口自己比戳——防护随偏好原语一起丢了（`stampMs <= stored`、`e.at > cur.at`）。
///
/// 这里守两件事，让同类问题写不出来：
/// 1. 每张跨设备同步、带 LWW 戳的状态表都登记了它的落地口所在文件（[_owners]）；新增一张
///    经设置同步的状态表（[kStateSyncFields]）却没登记就红。
/// 2. 登记的文件里不许两只戳裸比较（`a.at > b.at`、`stampMs <= (row?.positionAt ?? 0)`、
///    `now > stored ? …`）：判定与落地戳一律经 [syncStampToLand] / [localSyncStampAfter] /
///    [trustedStoredSyncStamp]（`sync_stamp.dart`，唯一口径）。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 状态表 → 落它（判戳、写戳）的源文件（相对 `packages/`）。
const Map<String, List<String>> _owners = <String, List<String>>{
  'audiobook_progress': <String>[
    'fushi_core/lib/src/database/audiobook_state_store.dart',
  ],
  'audiobook_playback_settings': <String>[
    'fushi_core/lib/src/database/audiobook_state_store.dart',
  ],
  'video_progress': <String>[
    'fushi_engine/lib/media/video/progress/video_progress_store.dart',
  ],
  'manga_chapter_states': <String>[
    'fushi_engine/lib/media/manga/manga_progress_store.dart',
    'fushi_engine/lib/sync/manga_chapter_progress_sync.dart',
  ],
  'update_feed_entries': <String>[
    'fushi_engine/lib/updates/notice_state_ledger.dart',
    'fushi_engine/lib/sync/notice_state_sync.dart',
  ],
  kStateSyncVideoPlayback: <String>[
    'fushi_core/lib/src/database/state_sync.dart',
    'fushi_core/lib/src/database/database_state_tables.part.dart',
    'fushi_engine/lib/media/video/video_playback_settings_store.dart',
  ],
  kStateSyncCollectionPlayback: <String>[
    'fushi_core/lib/src/database/state_sync.dart',
    'fushi_core/lib/src/database/database_state_tables.part.dart',
  ],
  kStateSyncCoverage: <String>[
    'fushi_core/lib/src/database/state_sync.dart',
    'fushi_core/lib/src/database/database_state_tables.part.dart',
  ],
  kStateSyncTtsResume: <String>[
    'fushi_core/lib/src/database/state_sync.dart',
    'fushi_core/lib/src/database/database_state_tables.part.dart',
  ],
};

/// 「戳样」的操作数：以 `At` / `AtMs` / `stamp` / `stampMs` / `stampAt` / `stored` / `.at` /
/// `now` 结尾的标识符链（可带 `?.`）。
const String _stampOperand =
    r'[\w.?]*?(?:At|AtMs|[sS]tamp|[sS]tampMs|[sS]tampAt|stored|\.at|now)';

/// 两只戳的裸比较：`<戳> <op> <戳>`（右侧可带一层左括号，如 `(row?.positionAt ?? 0)`）。
final RegExp _rawStampCompare = RegExp(
  '(?<![\\w.?])($_stampOperand)\\)?\\s*(<=|>=|<|>)\\s*\\(?\\s*'
  '($_stampOperand)\\b',
);

/// 仓库的 `packages/` 目录（测试在 `packages/fushi_core` 下跑）。
Directory _packagesDir() {
  Directory dir = Directory.current;
  while (!Directory('${dir.path}/fushi_core/lib').existsSync()) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('packages/ not found from ${Directory.current.path}');
    }
    dir = parent;
  }
  return dir;
}

void main() {
  test('每张经设置同步的状态表都登记了落地口', () {
    expect(
      kStateSyncFields.keys.toSet().difference(_owners.keys.toSet()),
      isEmpty,
      reason: '新增的跨设备状态表要在本守卫登记它的落地口（并走 syncStampToLand）',
    );
  });

  test('登记的落地口文件里没有两只戳的裸比较', () {
    final Directory packages = _packagesDir();
    final List<String> offenders = <String>[];
    for (final String rel in <String>{
      for (final List<String> files in _owners.values) ...files,
    }) {
      final File file = File('${packages.path}/$rel');
      expect(file.existsSync(), isTrue, reason: '$rel 已不存在，改登记');
      final List<String> lines = file.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        if (_rawStampCompare.hasMatch(line)) {
          offenders.add('$rel:${i + 1}: $line');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '判戳 / 写戳经 syncStampToLand / localSyncStampAfter / '
          'trustedStoredSyncStamp（sync_stamp.dart）',
    );
  });

  test('守卫的匹配式认得出这类写法（自检）', () {
    for (final String bad in <String>[
      'if (stampMs <= (row?.positionAt ?? 0)) return false;',
      'positionAt: now > stored ? now : stored + 1,',
      'e.at > cur.at ||',
      'return remote.at > localAt && x;',
      'if (stampAt <= (held?.completedStampAt ?? 0)) return false;',
    ]) {
      expect(_rawStampCompare.hasMatch(bad), isTrue, reason: bad);
    }
    for (final String ok in <String>[
      'stamp(e) > stamp(cur) ||',
      'positionAt: Value<int>(at < 0 ? 0 : at),',
      'if (landed == null) return false;',
    ]) {
      expect(_rawStampCompare.hasMatch(ok), isFalse, reason: ok);
    }
  });
}
