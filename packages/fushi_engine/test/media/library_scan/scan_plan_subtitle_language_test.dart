import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

SourceFileEntry _file(String path) =>
    SourceFileEntry(name: p.basename(path), path: path, isDirectory: false);

/// 来源扫描给视频挑同名外挂字幕：与播放器同一条规则（`pickSidecar`：最长主干认领 + 按
/// 首选字幕语言排语言档），首选语言来自宿主端口 `LibraryScanHost.preferredSubtitleLanguage`
/// （app = 偏好，服务端 = 配置 `subtitle_language`）。
void main() {
  final String root = p.join(p.separator, 'lib');

  String? subtitleOf(List<String> names, {String subtitleLanguage = ''}) {
    final ScanPlan plan = planScanFromFileList(<SourceFileEntry>[
      for (final String n in names) _file(p.join(root, n)),
    ], subtitleLanguage: subtitleLanguage);
    final String? path = plan.videos.single.subtitlePath;
    return path == null ? null : p.basename(path);
  }

  test('首选语言决定挑哪份带标记的字幕', () {
    const List<String> dir = <String>[
      'movie.mkv',
      'movie.srt',
      'movie.ja.srt',
      'movie.en.srt',
    ];
    expect(subtitleOf(dir, subtitleLanguage: 'ja'), 'movie.ja.srt');
    expect(subtitleOf(dir, subtitleLanguage: 'en'), 'movie.en.srt');
    // 未知（服务端配置留空 = 自动）：不猜，无标记的先。
    expect(subtitleOf(dir), 'movie.srt');
  });

  test('别的语言的字幕不自动挂', () {
    expect(
      subtitleOf(<String>['movie.mkv', 'movie.en.srt'], subtitleLanguage: 'ja'),
      isNull,
    );
  });

  test('同名同档按格式优先级：srt 先于 ass', () {
    expect(
      subtitleOf(<String>['movie.mkv', 'movie.ass', 'movie.srt']),
      'movie.srt',
    );
  });

  test('最长主干认领：Movie.Eng.srt 归 Movie.Eng.mkv', () {
    expect(
      subtitleOf(<String>['Movie.Eng.mkv', 'Movie.Eng.srt', 'Movie.srt']),
      'Movie.Eng.srt',
    );
  });

  test('首选繁 / 简中文而标记分不出时，规划把候选留给导入阶段读正文', () {
    ScanPlan planOf(String subtitleLanguage) =>
        planScanFromFileList(<SourceFileEntry>[
          for (final String n in <String>[
            'EP01.mkv',
            'EP01.zh.srt',
            'EP01.chi.srt',
          ])
            _file(p.join(root, n)),
        ], subtitleLanguage: subtitleLanguage);
    final ScanSubtitleScriptSniff? sniff = planOf(
      'zh-Hant',
    ).videos.single.subtitleScriptSniff;
    expect(sniff, isNotNull);
    expect(sniff!.videoStem, 'EP01');
    expect(sniff.langCode, 'zh-Hant');
    expect(sniff.candidatePaths, <String, String>{
      'EP01.zh.srt': p.join(root, 'EP01.zh.srt'),
      'EP01.chi.srt': p.join(root, 'EP01.chi.srt'),
    });
    // 标记已够用（不是带书写系统的中文）：不读盘。
    expect(planOf('ja').videos.single.subtitleScriptSniff, isNull);
    expect(planOf('').videos.single.subtitleScriptSniff, isNull);
  });
}
