import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// 反馈 HQss48Y3jl：有声书阅读器底栏顶上 Fushi 自己的「跟随音频」四个字能被查词。
///
/// 根因：歌词模式的「回到当前行」胶囊是注入阅读器 WebView 的 `<button>`，文字就在页面
/// 文本流里；选区脚本的命中链 / walker 只排除 ruby 注释与不渲染元素
/// （`isNonBodyText`），把按钮文字当正文照样解析成可查的字。
///
/// 按类修：宿主注入页面的界面元素统一标 `data-fushi-chrome`，`isNonBodyText` 一处判据把
/// 这类子树整体排除（命中、选词、句子上下文共用）。① 行为：node 真执行 selection.js；
/// ② 接线：歌词 HTML 里每个 `<button>` / `<label>` 都必须带该属性，新增 UI 元素漏标就红。
void main() {
  test(
    'selection.js treats data-fushi-chrome subtrees as non-body text',
    () async {
      final ProcessResult result = await Process.run('node', <String>[
        'test/reader/reader_chrome_not_lookup_behavior_test.js',
      ], workingDirectory: Directory.current.path);
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(result.stdout.toString(), contains('all assertions passed'));
    },
  );

  test('every injected UI element in lyrics html is marked chrome', () {
    final String html = LyricsModeHtml.generate(
      documentId: 1,
      cues: <AudioCue>[
        AudioCue()
          ..id = 1
          ..bookKey = 'book'
          ..chapterHref = 'chapter'
          ..sentenceIndex = 0
          ..textFragmentId = ''
          ..text = 'cue'
          ..startMs = 0
          ..endMs = 900
          ..audioFileIndex = 0,
      ],
      currentIndex: 0,
      backgroundColor: 'rgba(255,255,255,1.00)',
      textColor: 'rgba(0,0,0,1.00)',
      accentColor: 'rgba(255,220,0,1.00)',
      fontSize: 20,
      followLabel: '跟随音频',
    );
    final Iterable<RegExpMatch> tags = RegExp(
      r'<(button|label)\b[^>]*>',
    ).allMatches(html.split('<script>').first);
    expect(tags, isNotEmpty);
    for (final RegExpMatch m in tags) {
      expect(m.group(0), contains('data-fushi-chrome'), reason: m.group(0));
    }
  });
}
