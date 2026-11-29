import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 处理器里手写的横切门——只许减不许增（架构重构 C5）。
///
/// **模块门**的唯一声明是操作的 `availability`（`kit.whenModule(...)`）：HTTP 分发层
/// （`CtlShelfDispatcher`）与进程内调用器（`OpInvoker`）都在调处理器之前执行它，拒绝是
/// 同一条（`OpAvailability.toFailure()`）。处理器里再 `throw CtlFailure.rejected('…模块
/// 已关闭…')` 是第二份：文案各写各的，而且新路由忘了抄就没有门。
///
/// **只读门**（数据已迁移到新版、旧版只读）同理不该由每个处理器各抄一句。
///
/// 存量按文件记数，迁走一处就把这里的数减掉；数变大（新写了一处手写门）或文件不在表里
/// 都红。新操作要模块门：在描述 / `OpSpec.bind` 上写 `availability:`。
const Map<String, int> _handlerModuleGates = <String, int>{
  'ctl_audiobook_routes.dart': 1,
  'ctl_book_metadata_routes.dart': 1,
  'ctl_data_routes.dart': 2,
  'ctl_disc_routes.dart': 1,
  'ctl_download_support.dart': 1,
  'ctl_game_hook_code_routes.dart': 1,
  'ctl_game_routes.dart': 1,
  'ctl_library_import.dart': 1,
  'ctl_library_manage_routes.dart': 1,
  // 这一处是「没指派 AI 提供商」的提示里顺带提到模块，不是门；与真门同一个正则，记着。
  'ctl_library_organize_routes.dart': 1,
  'ctl_library_routes.dart': 2,
  'ctl_manga_ocr_routes.dart': 1,
  'ctl_media_links_routes.dart': 1,
  'ctl_music_import_routes.dart': 1,
  'ctl_music_routes.dart': 1,
  'ctl_srs_routes.dart': 1,
  'ctl_tts_support.dart': 1,
  'ctl_url_import_routes.dart': 1,
  'ctl_video_organize_routes.dart': 1,
  'ctl_video_player_routes.dart': 1,
  'ctl_video_routes.dart': 2,
  'ctl_video_subtitle_fetch_routes.dart': 1,
  'ctl_video_subtitle_fill_routes.dart': 1,
  'ctl_video_subtitle_routes.dart': 1,
  'ctl_web_routes.dart': 1,
};

const Map<String, int> _handlerReadonlyGates = <String, int>{
  'ctl_audiobook_routes.dart': 1,
  'ctl_book_metadata_routes.dart': 4,
  'ctl_collection_routes.dart': 1,
  'ctl_disc_routes.dart': 1,
  'ctl_game_routes.dart': 1,
  'ctl_library_agent_routes.dart': 1,
  'ctl_library_curate_routes.dart': 1,
  'ctl_library_manage_routes.dart': 1,
  'ctl_library_organize_routes.dart': 3,
  'ctl_library_routes.dart': 2,
  'ctl_library_scrape_routes.dart': 1,
  'ctl_manga_ocr_routes.dart': 1,
  'ctl_media_links_routes.dart': 1,
  'ctl_music_import_routes.dart': 1,
  'ctl_music_routes.dart': 1,
  'ctl_tts_support.dart': 1,
  'ctl_url_import_routes.dart': 1,
};

Map<String, int> _count(RegExp pattern) {
  final Map<String, int> found = <String, int>{};
  for (final FileSystemEntity f in Directory('lib/src/ops').listSync()) {
    if (f is! File || !f.path.endsWith('.dart')) continue;
    final String name = f.uri.pathSegments.last;
    for (final String line in f.readAsLinesSync()) {
      if (line.trimLeft().startsWith('//')) continue;
      if (pattern.hasMatch(line)) found[name] = (found[name] ?? 0) + 1;
    }
  }
  return found;
}

void _expectRatchet(String what, Map<String, int> found, Map<String, int> max) {
  final List<String> grown = <String>[
    for (final MapEntry<String, int> e in found.entries)
      if (e.value > (max[e.key] ?? 0))
        '${e.key}：${e.value}（基线 ${max[e.key] ?? 0}）',
  ];
  expect(
    grown,
    isEmpty,
    reason:
        '处理器里新写了$what。门只声明一次：模块门写在操作的 availability 上，由分发层执行。\n'
        '${grown.join('\n')}',
  );
  final List<String> stale = <String>[
    for (final MapEntry<String, int> e in max.entries)
      if ((found[e.key] ?? 0) < e.value)
        '${e.key}：${found[e.key] ?? 0}（基线 ${e.value}）',
  ];
  expect(
    stale,
    isEmpty,
    reason: '迁走了$what：把本文件里的基线减到实际数。\n${stale.join('\n')}',
  );
}

void main() {
  test('处理器里手写的模块门只许减不许增', () {
    _expectRatchet(
      '手写的模块门',
      _count(RegExp('模块已(在设置里)?关闭')),
      _handlerModuleGates,
    );
  });

  test('处理器里手写的只读门只许减不许增', () {
    _expectRatchet('手写的只读门', _count(RegExp('处于只读状态')), _handlerReadonlyGates);
  });
}
