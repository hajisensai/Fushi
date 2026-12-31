import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// TODO-1361 guards: three Netflix browser-extension fixes, asserted in BOTH
/// extension mirrors (bundled assets/ + real source tools/). Byte-identity of
/// these files is enforced separately by
/// browser_extension_dict_media_mirror_guard_test.dart; here we lock the
/// behaviour presence so a regression that silently drops any fix turns red.
///
/// flutter test cwd is the fushi package root.
void main() {
  const Map<String, String> mirrors = <String, String>{
    'assets': 'assets/browser_extension',
    'tools': '../tools/browser-extension',
  };

  mirrors.forEach((String name, String root) {
    // ① BUG-674：隐藏网飞剧末「下一集」按钮（options 开关门控，缺省隐藏）。
    test('[$name] hides Netflix next-episode button gated by a setting', () {
      final String content = File('$root/content.js').readAsStringSync();
      expect(
        content.contains('fushi-nf-hide-next'),
        isTrue,
        reason: '$root content.js missing next-episode hide style id',
      );
      expect(
        content.contains('[data-uia="next-episode-seamless-button"]'),
        isTrue,
        reason: '$root content.js missing the seamless next-episode selector',
      );
      expect(
        content.contains('netflixHideNextEpisode'),
        isTrue,
        reason: '$root content.js must gate the hide on netflixHideNextEpisode',
      );
      expect(
        content.contains('display:none!important'),
        isTrue,
        reason: '$root content.js next-episode hide must use display:none',
      );
      // 缺省=隐藏（仅显式 false 才显示）。缺省值只写在 settings-manifest.js 一处
      // （复审 PR #4724），content.js 读开关一律经 FUSHI_CS_SETTINGS.toggle /
      // toggleDefault，不再自带 `=== false` 字面回落。这里只守两件事：
      // ① 描述表里这一项的缺省值是 true（按 JSON 解析，不是找字符串）；
      // ② content.js 里两种经描述表的读法（toggle 读存储值 / 变更值，toggleDefault
      //    读不到存储时回落）都在，且没有 `===` / `!==` 比较的字面回落。
      // 「每一处取值都经描述表」（含 `!!r.x`、`r.x ?? true` 之类写法）不在这里判，由
      // tools/browser-extension/settings-manifest-runtime-reads.test.js 逐开关守，
      // 那一步每个 PR 都跑。
      final Map<String, Object?> toggles = _manifestToggles(root);
      expect(
        toggles['netflixHideNextEpisode'],
        isA<Map<String, Object?>>().having(
          (Map<String, Object?> spec) => spec['default'],
          'default',
          isTrue,
        ),
        reason:
            '$root settings-manifest.js: netflixHideNextEpisode default must '
            'be true (hide unless the user explicitly turns it off)',
      );
      final Set<String> readers = RegExp(
        r'FUSHI_CS_SETTINGS\.(toggle|toggleDefault)\(\s*(?:[^()]*?,\s*)?'
        r"'netflixHideNextEpisode'",
      ).allMatches(content).map((RegExpMatch m) => m.group(1)!).toSet();
      expect(
        readers,
        <String>{'toggle', 'toggleDefault'},
        reason:
            '$root content.js must read netflixHideNextEpisode via the '
            'settings manifest (toggle for stored / changed values, '
            'toggleDefault when storage is unavailable)',
      );
      expect(
        RegExp(
          r'netflixHideNextEpisode\s*[!=]==|[!=]==\s*\S*netflixHideNextEpisode',
        ).hasMatch(content),
        isFalse,
        reason:
            '$root content.js must not hard-code a literal fallback for '
            'netflixHideNextEpisode (the default lives in settings-manifest.js)',
      );

      final String html = File('$root/options.html').readAsStringSync();
      final String js = File('$root/options.js').readAsStringSync();
      expect(
        html.contains('id="nfHideNext"'),
        isTrue,
        reason: '$root options.html missing the next-episode hide toggle',
      );
      expect(
        js.contains('netflixHideNextEpisode'),
        isTrue,
        reason: '$root options.js must persist netflixHideNextEpisode',
      );
    });

    // ② BUG-675：批量结束不再一律报「全部完成」，残留（录制失败）项 >0 时明确告知可重试。
    test('[$name] surfaces un-generated Netflix cards at batch completion', () {
      final String content = File('$root/content.js').readAsStringSync();
      expect(
        content.contains('张录制失败未生成，可再点生成重试'),
        isTrue,
        reason: '$root content.js must surface the leftover/failed count',
      );
      expect(
        content.contains(
          "it && it.site === 'netflix' && st.episodes.indexOf(it.netflixId) >= 0",
        ),
        isTrue,
        reason:
            '$root content.js must count remaining netflix items for the run',
      );
    });

    // ③ BUG-676：网飞制卡带剧名 documentTitle（Anki 视频名字段），不再回落字面「Netflix」。
    test('[$name] Netflix mining carries the show title (documentTitle)', () {
      final String adapters = File(
        '$root/subtitle-adapters.js',
      ).readAsStringSync();
      expect(
        adapters.contains('function netflixDocumentTitle'),
        isTrue,
        reason: '$root subtitle-adapters.js missing netflixDocumentTitle',
      );
      expect(
        adapters.contains('[data-uia="video-title"]'),
        isTrue,
        reason:
            '$root subtitle-adapters.js must read the Netflix title bar element',
      );

      final String content = File('$root/content.js').readAsStringSync();
      // 入队即抓剧名并随卡持久化。
      expect(
        content.contains('documentTitle: documentTitle'),
        isTrue,
        reason: '$root content.js must persist documentTitle on the queue item',
      );
      // 生成时把剧名发进 mineClip（旧项回落到录制时现抓）。
      expect(
        content.contains(
          'q.documentTitle || (typeof fushiCardSourceTitle === \'function\' ? fushiCardSourceTitle() : \'\')',
        ),
        isTrue,
        reason:
            '$root content.js mineClip must send documentTitle (with live fallback)',
      );

      final String background = File('$root/background.js').readAsStringSync();
      expect(
        background.contains(
          '...fushiMineSourceBody(msg, { sender: _sender, study: clipStudy })',
        ),
        isTrue,
        reason: '$root background.js mineClip must forward documentTitle',
      );
    });
  });
}

/// `settings-manifest.js` 里 BEGIN / END 标记之间的纯 JSON（文件头约定，生成器同样按
/// JSON 解析）中的 `toggles` 表。
Map<String, Object?> _manifestToggles(String root) {
  final String src = File('$root/settings-manifest.js').readAsStringSync();
  const String begin = '/* FUSHI_SETTINGS_MANIFEST_BEGIN */';
  const String end = '/* FUSHI_SETTINGS_MANIFEST_END */';
  final int from = src.indexOf(begin);
  final int to = src.indexOf(end);
  expect(from, isNonNegative, reason: '$root settings-manifest.js: no BEGIN');
  expect(to, greaterThan(from), reason: '$root settings-manifest.js: no END');
  final String payload = balancedBlockFrom(
    src,
    src.indexOf('{', from + begin.length),
    lexicon: SourceLexicon.js,
  );
  expect(src.indexOf(payload, from) + payload.length, lessThanOrEqualTo(to));
  final Object? decoded = jsonDecode(payload);
  return ((decoded! as Map<String, Object?>)['toggles']!
      as Map<String, Object?>);
}
