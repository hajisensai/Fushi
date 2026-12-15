@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_vertical_punctuation_font.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_sources.dart';

/// 有声书跟读的两种新跟随方式（反馈 tUJsiLpL9d / GitHub #3300，所有者拍板 A+B）。
///
/// 真 Chrome 跑生产 CSS + 引擎 shell，横排 / 竖排各一遍：
/// * 分页「读到页边就翻」（方案 A）：揭示一句跨页句时 shell 量出跨页分界
///   （`audioCuePageSplit`），分界前的字在句首页的正文框里、分界那个字不在；
///   `revealAudioCueTail` 恰好前进一页并让后半截露出来；同一句再揭示停在后半截页，
///   `dropAudioCueTail` 后回到句首页；整句在一页里的句子不报分界。
/// * 分页「按行推进」（拍板 WAOxWX1qp3）：开关开着时逐句揭示，没整句落在本页的句子只
///   让出装得下它的行数——视口仍在整页网格上、整句进页、刚读完的上一句还在页内；本来就
///   整句在页内的句子一行不动；开了翻页动效时走行移快照动画；开关关掉回到整页翻。
/// * 连续「整行对齐」（方案 B）：句子不在正文带内时，句首所在行的行框起始边对齐
///   正文起始边；整句已在带内时再揭示不滚；开关关掉时仍是旧的 15% 边距跟随。
void main() {
  // 用字只取随测试入库的 CJK 子集字体（test/reader/fixtures/eink_cjk_subset.woff2，Noto Sans
  // JP）里有的字：Linux CI 没有 CJK 字体，回退字形更窄，正文排得更短——分页横排找不到跨页句、
  // 连续横排滚到文档尽头被钳住，与本机 Windows 的排版不是同一份。
  const String pool =
      'あいうえかがきくしじずそただちつてとなにのはまめもらりるれをんキメラ'
      '中何創包合囲場女姿少尽年彼成抱満狭獣痍立見言身';

  /// 互不相同的句子（每句只含会被计数的假名 / 汉字，句末一个「。」）。
  List<String> sentences() {
    final List<String> out = <String>[];
    for (int i = 0; i < 120; i++) {
      final int length = 45 + (i * 17) % 40;
      final StringBuffer b = StringBuffer();
      for (int k = 0; k < length; k++) {
        b.write(pool[(i * 7 + k * 13 + k * k) % pool.length]);
      }
      out.add(b.toString());
    }
    return out;
  }

  String dataUri(String path) =>
      'data:font/woff2;base64,${base64Encode(File(path).readAsBytesSync())}';

  Future<String> page({
    required String writingMode,
    required String viewMode,
    required bool lineAlign,
    bool lineAdvance = false,
    bool animated = false,
    int sentencesPerParagraph = 30,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setWritingMode(writingMode);
    await settings.setViewMode(ReaderViewMode.fromStored(viewMode));
    // 正文字体钉成上面的子集字体、竖排标点子集换成 data URI（与 BUG-3886 的 harness 同法）：
    // 字形宽度决定句子在哪换行、跨不跨页，必须与宿主字体无关。harness 断言子集字体已加载。
    final String css =
        ReaderContentStyles.css(
          settings: settings,
          fontFaces:
              '@font-face { font-family: "$_fixtureFamily"; '
              'src: url("${dataUri('test/reader/fixtures/eink_cjk_subset.woff2')}") '
              'format("woff2"); }',
          fontFamily: '"$_fixtureFamily"',
          paginatedLineFlow: lineAdvance,
        ).replaceAll(
          ReaderCustomFontCss.resourceUrl(
            ReaderVerticalPunctuationFont.urlPath,
          ),
          dataUri(ReaderVerticalPunctuationFont.assetKey),
        );
    final String engine = readerEngineShellScript(
      ReaderViewMode.fromStored(viewMode),
    );
    final List<String> texts = sentences();
    final List<Map<String, Object>> cues = <Map<String, Object>>[];
    final StringBuffer body = StringBuffer();
    int start = 0;
    for (int i = 0; i < texts.length; i++) {
      if (i % sentencesPerParagraph == 0) {
        body.write(i == 0 ? '<p>' : '</p><p>');
      }
      body.write('${texts[i]}。');
      cues.add(<String, Object>{
        'id': 'c$i',
        'text': texts[i],
        'start': start,
        'length': texts[i].length,
      });
      start += texts[i].length;
    }
    body.write('</p>');
    final Map<String, Object?> config = <String, Object?>{
      'viewMode': ReaderViewMode.fromStored(viewMode).storedName,
      'dartPageWidth': 1280,
      'dartPageHeight': 800,
      'chromeTopInset': 0,
      'chromeBottomInset': 0,
      'initialCharOffset': -1,
      'initialProgress': 0,
      'initialFragment': null,
      'sentenceAudioCues': cues,
      'perfTraceEnabled': false,
      'vnRevealSpeed': 0,
      'vnSentencesPerScreen': 4,
      'vnScreenMode': 'sentences',
      'vnPreserveDialogue': true,
      'vnMergeCrossScreenSentenceAudioCues': false,
      'audiobookLineAlignFollow': lineAlign,
      'audiobookPageLineAdvance': lineAdvance,
      if (animated) 'pageTurnAnimation': 'slide',
      if (animated) 'pageTurnDurationMs': 120,
      'navigationGeneration': 1,
      'revealedKeys': <String>[],
      'blurImages': false,
    };
    return '<!doctype html><html><head><meta charset="utf-8">'
        '<style id="fushi-reader-style">$css</style>'
        '<script>window.__fushiRestored = new Promise(function(r) '
        '{ window.__fushiMarkRestored = r; });'
        'window.flutter_inappwebview = { callHandler: function(name) '
        '{ if (name === "onRestoreComplete") window.__fushiMarkRestored(); '
        'return Promise.resolve(null); } };'
        'window.__fushiApplyReaderMargins = function() {};'
        'window.__cueIds = ${jsonEncode(<String>[for (final Map<String, Object> c in cues) c['id']! as String])};'
        '</script></head><body>$body'
        '$engine'
        '<script>window.__harnessConfig = ${jsonEncode(config)}; window.__fushiInstallShell(window.__harnessConfig);</script>'
        '</body></html>';
  }

  test(
    'paginated page-edge turn and continuous line align follow the cue',
    () async {
      final String? nodeExe = resolveNodeExecutable();
      if (nodeExe == null) {
        markTestSkipped('node not found on PATH; skipping JS execution');
        return;
      }
      final List<Map<String, String>> paginated = <Map<String, String>>[];
      final List<Map<String, String>> continuous = <Map<String, String>>[];
      final List<Map<String, String>> lineAdvance = <Map<String, String>>[];
      for (final String writingMode in <String>[
        'vertical-rl',
        'horizontal-tb',
      ]) {
        paginated.add(<String, String>{
          'name': '$writingMode/paginated',
          'html': await page(
            writingMode: writingMode,
            viewMode: 'paginated',
            lineAlign: true,
          ),
        });
        continuous.add(<String, String>{
          'name': '$writingMode/continuous',
          'html': await page(
            writingMode: writingMode,
            viewMode: 'continuous',
            lineAlign: true,
          ),
        });
        for (final bool animated in <bool>[false, true]) {
          lineAdvance.add(<String, String>{
            'name':
                '$writingMode/paginated line advance'
                '${animated ? ' (animated)' : ''}',
            'html': await page(
              writingMode: writingMode,
              viewMode: 'paginated',
              lineAlign: true,
              lineAdvance: true,
              animated: animated,
              // 短段落：段间距让各页行数不齐，复核 / 再挪那条路才走得到。
              sentencesPerParagraph: 4,
            ),
          });
        }
      }
      final Map<String, Object> payload = <String, Object>{
        'paginated': paginated,
        'continuous': continuous,
        'lineAdvance': lineAdvance,
      };
      // 留一份给本机直接 `node test/reader/audiobook_follow_style_harness.mjs < 它` 调试。
      File(
        '${Directory.systemTemp.path}/fushi_audiobook_follow_payload.json',
      ).writeAsStringSync(jsonEncode(payload));
      final NodeHarnessResult run = await runNodeHarness(
        nodeExe,
        'test/reader/audiobook_follow_style_harness.mjs',
        payload,
        timeout: const Duration(seconds: 200),
      );
      if (run.exitCode == 77) {
        markTestSkipped('Chrome unavailable: ${run.stdout}');
        return;
      }
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      expect(
        run.stdout,
        contains(
          'PASS 2 paginated pages, 2 continuous pages, 4 line advance pages',
        ),
      );
    },
    timeout: const Timeout(Duration(seconds: 260)),
  );
}

const String _fixtureFamily = 'Fushi Follow Fixture CJK';
