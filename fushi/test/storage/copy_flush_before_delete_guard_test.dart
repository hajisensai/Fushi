// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'package:test/test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 「复制完就删原件」必须先落盘（BUG-6404）：`File.copy` 返回时内容只在系统缓存里，此刻删掉
/// 原件再断电，两边都不完整。用 fushi_core 的 `copyFileToDisk`（单个）/ `FileFlushBatch`
/// （成批）代替裸 `.copy(`。
///
/// 只能认出「同一个接收者先 copy、随后 delete」的写法；整棵树的搬移（data_root_migrator、
/// directory_move、android_stray_library_merge）由各自的行为测试看住。
void main() {
  // 原件本身就是刚下载 / 刚生成、从没落过盘的临时文件，或能随时重新得到：落盘副本不会让
  // 断电后的结果更好。新增条目要写清为什么。
  const Map<String, String> exempt = <String, String>{
    'lib/src/media/manga/mihon/mihon_manager.dart': '刚下载的扩展 APK，可重装',
    'lib/src/media/music/metadata/music_dlsite_scraper.dart': '刚下载的封面',
    'lib/src/media/video/video_subtitle_attach.dart': '复制的是回退备份，之后删的是装失败的新文件',
    'lib/src/mining/galgame_helper_installer.dart': '刚解压的组件，可重装',
    'lib/src/sync/font_sync.dart': '刚下载的字体，落盘后还核哈希',
    'lib/src/utils/misc/log_exporter.dart': '导出的日志，原日志还在',
    'lib/src/pages/implementations/media_sources_view.dart': '导出的诊断包，可重新导出',
    '../packages/fushi_engine/lib/mining/metadata/galgame_scrape_snapshot.dart':
        '撤销刮削的暂存封面，可重新刮',
    '../packages/fushi_engine/lib/srs/sync2/srs_location_store.dart':
        '不同方法里的同名调用，不是搬移',
  };

  test('复制后删原件的地方都先落盘', () {
    final RegExp copy = RegExp(r'([\w!.]+(?:\([^()]*\))?)\s*\.copy(?:Sync)?\(');
    final Set<String> offenders = <String>{};
    for (final SourceFile file in productDartSources()) {
      final String text = file.masked;
      for (final Match match in copy.allMatches(text)) {
        final int end = match.end + 700;
        final String after = text.substring(
          match.end,
          end > text.length ? text.length : end,
        );
        final RegExp delete = RegExp(
          '${RegExp.escape(match.group(1)!)}\\s*\\.delete(?:Sync)?\\(',
        );
        if (delete.hasMatch(after)) offenders.add(file.path);
      }
    }
    expect(
      offenders,
      exempt.keys.toSet(),
      reason: '多出来的：改用 copyFileToDisk；少了的：从 exempt 删掉',
    );
  });
}
