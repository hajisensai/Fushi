/// PR「英语查词 TTS 兜底出厂值为系统语音」真 app 复测（Windows 离屏 runner）。
///
/// 1. 英语查词语言、从没设过兜底声音：英语 EPUB 里键盘光标查一个任何音频源都没有的
///    词 → 弹窗 ♪ 可见；按下 ♪ 后 TtsChannel 合成出非空音频文件（lookupTtsTemp 区），
///    弹窗 `<audio>` 拿到 data:audio URL 并真的开始播放（无错误）。
/// 2. 设置 › 制卡 › 兜底声音副标题显示「系统语音」，且没有「查词不兜底」的补充行。
/// 3. 经设置页选择器（焦点驱动）手动设成「不使用」→ 同一个词 ♪ 不再兜底。
/// 4. 清掉手动值、日语查词语言 → 不兜底。
///
/// 全程焦点驱动（键盘正文光标 / FocusDriver），不用 tester.tap 与坐标点击。弹窗里的
/// ♪ 用 DOM `button.click()` 触发它自己的 onclick（与键盘光标在弹窗里按 Enter 走的
/// `fushiCaret.activate()` → `el.click()` 是同一个入口）。
///
/// Windows：tool/run_windows_itest.ps1 integration_test/en_lookup_tts_fallback_verify_itest.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/lookup/lookup_word_audio_entries.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:fushi/src/models/preference_keys.dart'
    show kMiningTtsFallbackVoicePref;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/settings/settings_home_page.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi_audio/fushi_audio.dart' show EpubBuilder;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, readyAppModel, showBooksTab;
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

typedef _RunJs = Future<dynamic> Function(String source);

const String _dictTitle = 'FushiTtsFallbackVerifyDict';
const String _enWord = 'glorptastic';
const String _jaWord = 'ぬるぽ';

Future<void> _importDictionary(AppModel appModel, Directory dir) async {
  if (appModel.dictRepo.dictionaries.any((d) => d.name == _dictTitle)) return;
  final Archive archive = Archive();
  void add(String name, Object json) {
    final List<int> bytes = utf8.encode(jsonEncode(json));
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('index.json', <String, Object>{
    'title': _dictTitle,
    'format': 3,
    'revision': 'tts-fallback-1',
    'sequenced': false,
  });
  add('term_bank_1.json', <List<dynamic>>[
    <dynamic>[
      _enWord,
      '',
      '',
      '',
      0,
      <String>['made-up word with no recorded audio anywhere'],
      0,
      '',
    ],
    <dynamic>[
      _jaWord,
      '',
      '',
      '',
      0,
      <String>['テスト用の造語'],
      0,
      '',
    ],
  ]);
  final File zip = File(p.join(dir.path, 'tts_fallback_dict.zip'));
  await zip.writeAsBytes(ZipEncoder().encode(archive)!, flush: true);
  final ValueNotifier<String> progress = ValueNotifier<String>('');
  bool ok = false;
  try {
    await appModel.dictionaryMaintenance.importDictionary(
      file: zip,
      progressNotifier: progress,
      onImportSuccess: () => ok = true,
    );
  } finally {
    progress.dispose();
  }
  expect(ok, isTrue, reason: '测试词典必须导入成功');
}

/// EpubBuilder 的 OPF 写死 `dc:language ja`；查词语言跟书走，英语书必须声明 en。
Uint8List _withOpfLanguage(Uint8List epub, String lang) {
  final Archive src = ZipDecoder().decodeBytes(epub);
  final Archive out = Archive();
  for (final ArchiveFile f in src.files) {
    List<int> bytes = f.content as List<int>;
    if (f.name.endsWith('.opf')) {
      bytes = utf8.encode(
        utf8
            .decode(bytes)
            .replaceAll(
              '<dc:language>ja</dc:language>',
              '<dc:language>$lang</dc:language>',
            ),
      );
    }
    final ArchiveFile copy = ArchiveFile(f.name, bytes.length, bytes);
    if (f.name == 'mimetype') copy.compress = false;
    out.addFile(copy);
  }
  return Uint8List.fromList(ZipEncoder().encode(out)!);
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String reason, {
  int polls = 120,
}) async {
  for (int i = 0; i < polls; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (ready()) return;
  }
  fail(reason);
}

Future<Map<String, dynamic>> _readJs(_RunJs eval, String source) async {
  final Object? raw = await eval(source);
  if (raw == null) return <String, dynamic>{};
  return raw is Map
      ? Map<String, dynamic>.from(raw)
      : jsonDecode(raw.toString()) as Map<String, dynamic>;
}

const String _caretJs = r'''
JSON.stringify((function () {
  var c = window.fushiCaret;
  var node = c && c.node ? c.node : null;
  return { active: !!(c && c.isActive && c.isActive()),
    ch: node ? node.textContent.substr(c.offset, 1) : '' };
})())
''';

const String _popupStateJs = r'''
JSON.stringify((function () {
  var a = window.__fushiWordAudio;
  return {
    fresh: !!document.querySelector('.entry-header:not([data-verify-stale])'),
    headwords: Array.from(document.querySelectorAll('.entry-header:not([data-verify-stale]) .expression'))
      .map(function (e) { return (e.textContent || '').trim(); }),
    audioSources: window.audioSources || null,
    audioButtons: document.querySelectorAll('.audio-button').length,
    audio: a ? { srcPrefix: (a.src || '').slice(0, 24), srcLength: (a.src || '').length,
      paused: a.paused, currentTime: a.currentTime, duration: a.duration,
      ended: a.ended, readyState: a.readyState } : null,
    lastError: window.__fushiWordAudioLastError === undefined
      ? null : window.__fushiWordAudioLastError,
    hint: !!document.querySelector('.audio-hint')
  };
})())
''';

const String _clickAudioJs = r'''
(function () {
  window.__fushiWordAudio = null;
  window.__fushiWordAudioLastError = undefined;
  var b = document.querySelector('.audio-button');
  if (!b) return 'no-button';
  b.click();
  return 'clicked';
})()
''';

Future<void> _markPopupStale() async {
  final _RunJs? top = ReaderFushiPage.debugEvaluateTopPopup;
  if (top == null) return;
  try {
    await top(
      "document.querySelectorAll('.entry-header').forEach(function (e) "
      "{ e.setAttribute('data-verify-stale', '1'); }); "
      'window.__fushiWordAudio = null; '
      'window.__fushiWordAudioLastError = undefined; true',
    );
  } catch (_) {
    // 还没有弹窗文档：没有旧词条可标。
  }
}

void _focusReader() {
  final Finder webView = find.byKey(const ValueKey<String>('fushi_webview'));
  expect(webView, findsOneWidget);
  bool focused = false;
  webView.evaluate().single.visitAncestorElements((Element ancestor) {
    final Widget widget = ancestor.widget;
    if (widget is Focus &&
        widget.onKeyEvent != null &&
        widget.focusNode != null) {
      widget.focusNode!.requestFocus();
      focused = true;
      return false;
    }
    return true;
  });
  expect(focused, isTrue, reason: '正文必须有可接收合成按键的焦点节点');
}

Future<void> _closeReader(WidgetTester tester) async {
  if (find.byType(ReaderFushiPage).evaluate().isEmpty) return;
  Navigator.of(tester.element(find.byType(ReaderFushiPage))).pop();
  await _waitFor(
    tester,
    () => find.byType(ReaderFushiPage).evaluate().isEmpty,
    '阅读器必须能正常关闭',
  );
}

Future<List<File>> _ttsFiles() async {
  final Directory dir = await AppPaths.areaDirectory(
    AppStorageArea.lookupTtsTemp,
  );
  if (!dir.existsSync()) return <File>[];
  return dir.listSync(recursive: true).whereType<File>().toList();
}

/// 一轮查词：开书 → 键盘光标落到 [word] 首字 → Enter 查词 → 读弹窗 → 有 ♪ 就按下 →
/// 记录播放与合成文件。返回证据。
Future<Map<String, Object?>> _lookupRound(
  WidgetTester tester,
  AppModel appModel, {
  required String label,
  required String lang,
  required String sentence,
  required String word,
}) async {
  await showBooksTab(tester);
  final Uint8List epub = _withOpfLanguage(
    EpubBuilder.assemble(
      title: 'TTS fallback $label',
      uidPrefix: 'tts-fallback-$label-',
      chapterXhtmls: <String>[
        '<?xml version="1.0" encoding="utf-8"?>'
            '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="$lang" lang="$lang">'
            '<head><title>TTS fallback</title></head>'
            '<body><p>$sentence</p></body></html>',
      ],
    ),
    lang,
  );
  final String bookKey = await EpubImporter.import(
    db: appModel.database,
    bytes: epub,
    fileName: 'tts_fallback_$label.epub',
  );
  await openBookViaProductionPath(tester, bookKey);
  await _waitFor(
    tester,
    () => find
        .byKey(const ValueKey<String>('fushi_content_ready'))
        .evaluate()
        .isNotEmpty,
    '[$label] 正文必须加载完成',
    polls: 240,
  );
  await tester.pump(const Duration(seconds: 1));
  expect(
    appModel.effectiveLookupLanguage(),
    lang,
    reason: '[$label] 查词语言必须跟书走',
  );
  final _RunJs eval = ReaderFushiPage.debugEvaluateJavascript!;
  _focusReader();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _waitFor(
    tester,
    () => ReaderFushiPage.debugCaretSurface?.call() == 'reader',
    '[$label] 进入正文光标',
  );
  final int target = sentence.indexOf(word);
  Map<String, dynamic> caret = await _readJs(eval, _caretJs);
  for (int i = 0; i < 80 && caret['ch'] != word[0]; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 60));
    caret = await _readJs(eval, _caretJs);
  }
  expect(caret['ch'], sentence[target], reason: '[$label] 光标落到词首');
  final List<String> filesBefore = (await _ttsFiles())
      .map((File f) => f.path)
      .toList();
  // 弹窗 WebView 关闭后可能保温复用：先把旧词条标成 stale，只认新渲染出来的词条。
  await _markPopupStale();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _waitFor(
    tester,
    () =>
        find.byType(DictionaryPopupWebView).evaluate().isNotEmpty &&
        ReaderFushiPage.debugCaretSurface?.call() == 'popup',
    '[$label] 查词必须打开真实词典弹窗',
  );
  Map<String, dynamic> popup = <String, dynamic>{};
  for (int i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    final _RunJs? top = ReaderFushiPage.debugEvaluateTopPopup;
    if (top == null) continue;
    try {
      popup = await _readJs(top, _popupStateJs);
    } catch (_) {
      continue;
    }
    if (popup['fresh'] == true) break;
  }
  expect(
    (popup['headwords'] as List?)?.first,
    word,
    reason: '[$label] 弹窗首条词头 $popup',
  );
  final Map<String, Object?> record = <String, Object?>{
    'label': label,
    'effectiveLookupLanguage': appModel.effectiveLookupLanguage(),
    'enabledAudioSources': appModel.enabledAudioSources,
    'fallbackPrefRaw': appModel.prefsRepo.getPref(
      kMiningTtsFallbackVoicePref,
      defaultValue: '',
    ),
    'beforeClick': Map<String, Object?>.from(popup),
  };
  final ObserveShot popupShot = await captureReaderWebView(
    'tts-fallback-$label-popup',
  );
  record['popupShot'] = popupShot.path;
  // 「查词后自动发音」出厂开着：它与 ♪ 走同一个解析点。先等它（有兜底时应出声，
  // 没兜底时什么都不播），播完再手点 ♪，免得两段互相打断（AbortError）。
  final _RunJs top0 = ReaderFushiPage.debugEvaluateTopPopup!;
  Map<String, dynamic>? autoRead;
  for (int i = 0; i < 40 && autoRead == null; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    final Map<String, dynamic> st = await _readJs(top0, _popupStateJs);
    final Map<String, dynamic>? a = st['audio'] as Map<String, dynamic>?;
    if (a != null &&
        ((a['currentTime'] as num? ?? 0) > 0 || a['ended'] == true)) {
      autoRead = st;
    }
  }
  record['autoReadEnabled'] = ReaderFushiSource.instance.autoReadOnLookup;
  record['autoRead'] = autoRead;
  if (autoRead != null) {
    for (int i = 0; i < 40; i++) {
      final Map<String, dynamic> st = await _readJs(top0, _popupStateJs);
      if ((st['audio'] as Map<String, dynamic>?)?['ended'] == true) break;
      await tester.pump(const Duration(milliseconds: 250));
    }
  }
  if ((popup['audioButtons'] as num? ?? 0) > 0) {
    final _RunJs top = ReaderFushiPage.debugEvaluateTopPopup!;
    record['click'] = await top(_clickAudioJs);
    Map<String, dynamic> after = <String, dynamic>{};
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      after = await _readJs(top, _popupStateJs);
      final Map<String, dynamic>? audio =
          after['audio'] as Map<String, dynamic>?;
      final bool played =
          audio != null &&
          ((audio['currentTime'] as num? ?? 0) > 0 || audio['ended'] == true);
      if (played ||
          after['hint'] == true ||
          after['lastError'] is String &&
              (after['lastError'] as String).isNotEmpty) {
        break;
      }
    }
    // 让播放再走一会儿，currentTime 证明真在播。
    await tester.pump(const Duration(milliseconds: 600));
    after = await _readJs(top, _popupStateJs);
    record['afterClick'] = after;
  }
  final List<File> newFiles = (await _ttsFiles())
      .where((File f) => !filesBefore.contains(f.path))
      .toList();
  record['newTtsFiles'] = <Object?>[
    for (final File f in newFiles)
      <String, Object?>{'path': f.path, 'bytes': f.lengthSync()},
  ];
  debugPrint('[tts-fallback] ${jsonEncode(record)}');

  // 只按一次 Esc 关弹窗（连按会把多余的 Esc 送给阅读器 / 主页）；书由 _closeReader 关。
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await _waitFor(
    tester,
    () => ReaderFushiPage.debugCaretSurface?.call() != 'popup',
    '[$label] Esc 必须关掉弹窗',
    polls: 40,
  );
  await tester.pump(const Duration(milliseconds: 300));
  await _closeReader(tester);
  return record;
}

String _textsUnder(Finder finder) => find
    .descendant(of: finder, matching: find.byType(Text))
    .evaluate()
    .map((Element e) {
      final Text w = e.widget as Text;
      return w.data ?? w.textSpan?.toPlainText() ?? '';
    })
    .join(' | ');

/// 打开设置 › 制卡，焦点移到「兜底声音」行，返回它的文案。
Future<String> _openFallbackRow(
  WidgetTester tester,
  FocusDriver driver,
  String shotName,
) async {
  HomePage.debugSelectTab!(HomeTab.settings);
  await tester.pump(const Duration(seconds: 2));
  final Finder home = find.byType(SettingsHomePage);
  expect(home, findsOneWidget);
  final BuildContext context = tester.element(home);
  // 导航行的标题文字（反向判定：焦点落在包住这行字的可聚焦行上即算到达）。
  final Finder row = find.text(context.t.settings_destination_card_creation);
  debugPrint(
    '[tts-fallback] nav row candidates=${row.evaluate().length} '
    'titleHits=${find.text(context.t.settings_destination_card_creation).evaluate().length}',
  );
  bool reached = await driver.focusWidget(row, maxSteps: 200);
  if (!reached) {
    // Tab 走不到时先留一帧现场，再把焦点直接交给那一行自己的焦点节点（仍是焦点驱动）。
    await captureFlutterFrame(tester, '$shotName-nav-miss');
    reached = await driver.requestFocusInside(row);
    debugPrint('[tts-fallback] nav row via requestFocusInside=$reached');
  }
  expect(reached, isTrue, reason: '设置导航里必须能焦点到「制卡」');
  await driver.activate();
  await tester.pump(const Duration(milliseconds: 800));
  final Finder item = find.byKey(
    const ValueKey<String>('models.tts_fallback_voice'),
  );
  bool itemReached = await driver.focusWidget(item, maxSteps: 300);
  if (!itemReached) {
    await captureFlutterFrame(tester, '$shotName-item-miss');
    itemReached = await driver.requestFocusInside(item);
    debugPrint('[tts-fallback] item via requestFocusInside=$itemReached');
  }
  expect(itemReached, isTrue, reason: '制卡页里必须能焦点到「兜底声音」');
  await tester.pump(const Duration(milliseconds: 500));
  final ObserveShot shot = await captureFlutterFrame(tester, shotName);
  final String text = _textsUnder(item);
  debugPrint('[tts-fallback] settings row "$text" shot=${shot.path}');
  return text;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'English lookup TTS fallback defaults to system voice',
    timeout: const Timeout(Duration(minutes: 12)),
    (WidgetTester tester) async {
      await runFushiItest(
        label: 'tts-fallback',
        body: () async {
          await launchFushiTestApp();
          expect(await waitForHome(tester), isTrue);
          final AppModel appModel = await readyAppModel(tester);
          UpdateChecker.cancelActiveCheck();
          final bool oldFocusNavigation =
              appModel.prefsRepo.experimentalFocusNavigationEnabled;
          final String oldContentLanguage =
              appModel.prefsRepo.defaultContentLanguage;
          final Object? oldFallback = appModel.prefsRepo.getPref(
            kMiningTtsFallbackVoicePref,
            defaultValue: '',
          );
          final ReaderFushiSource source = ReaderFushiSource.instance;
          final ReaderViewMode oldViewMode = source.readerViewMode;
          final Directory work = Directory.systemTemp.createTempSync(
            'tts_fallback_',
          );
          final List<Map<String, Object?>> evidence = <Map<String, Object?>>[];
          final FocusDriver driver = FocusDriver(tester);
          try {
            await enableFocusNavigation(tester);
            await source.setReaderViewMode(ReaderViewMode.paginated);
            await appModel.prefsRepo.setPref(kMiningTtsFallbackVoicePref, '');
            await _importDictionary(appModel, work);

            // ① 英语、没设过：♪ 可见，按下后系统 TTS 合成并播放。
            await appModel.prefsRepo.setDefaultContentLanguage('en');
            final Map<String, Object?> en = await _lookupRound(
              tester,
              appModel,
              label: 'en-default',
              lang: 'en',
              sentence: 'I feel $_enWord today.',
              word: _enWord,
            );
            evidence.add(en);
            final Map<String, dynamic> enBefore =
                en['beforeClick']! as Map<String, dynamic>;
            expect(
              enBefore['audioSources'],
              contains(kLookupTtsFallbackAudioEntry),
              reason: '英语没设过：弹窗音频源必须含 TTS 兜底项',
            );
            expect(enBefore['audioButtons'], greaterThan(0), reason: '♪ 必须可见');
            if (en['autoReadEnabled'] == true) {
              expect(en['autoRead'], isNotNull, reason: '自动发音也必须经系统语音出声');
            }
            final Map<String, dynamic> enAfter =
                en['afterClick']! as Map<String, dynamic>;
            final Map<String, dynamic>? audio =
                enAfter['audio'] as Map<String, dynamic>?;
            expect(audio, isNotNull, reason: '按 ♪ 后弹窗必须建出 <audio> $enAfter');
            expect(
              '${audio!['srcPrefix']}'.startsWith('data:audio/'),
              isTrue,
              reason: '播的是本地合成文件转成的 data:audio URL',
            );
            expect(enAfter['lastError'], '', reason: '播放不得报错 $enAfter');
            expect(
              (audio['currentTime'] as num) > 0 || audio['ended'] == true,
              isTrue,
              reason: '<audio> 必须真的在播 $audio',
            );
            final List<Object?> files = en['newTtsFiles']! as List<Object?>;
            expect(files, isNotEmpty, reason: 'TtsChannel 必须合成出音频文件');
            expect(
              (files.first! as Map<String, Object?>)['bytes']! as int,
              greaterThan(1000),
              reason: '合成文件非空',
            );

            // ② 设置页副标题显示系统语音。
            final String rowDefault = await _openFallbackRow(
              tester,
              driver,
              'tts-fallback-settings-default',
            );
            evidence.add(<String, Object?>{'settingsRowDefault': rowDefault});
            expect(rowDefault, contains(t.audiobook_tts_provider_system));
            expect(
              rowDefault.contains(t.models_tts_fallback_lookup_default_off),
              isFalse,
            );

            // ③ 经选择器手动设成「不使用」。
            await driver.activate();
            await tester.pump(const Duration(seconds: 1));
            final Finder offOption = find.text(t.models_tts_fallback_off);
            expect(
              await driver.focusWidget(offOption, maxSteps: 60),
              isTrue,
              reason: '选择器里必须能焦点到「不使用」',
            );
            await captureFlutterFrame(tester, 'tts-fallback-picker');
            await driver.activate();
            await tester.pump(const Duration(seconds: 1));
            expect(
              miningTtsFallbackVoiceOf(appModel.prefsRepo).kind,
              MiningTtsFallbackKind.none,
              reason: '选择器必须把偏好写成「不使用」',
            );
            final String rowOff = _textsUnder(
              find.byKey(const ValueKey<String>('models.tts_fallback_voice')),
            );
            await captureFlutterFrame(tester, 'tts-fallback-settings-off');
            evidence.add(<String, Object?>{'settingsRowOff': rowOff});
            expect(rowOff, contains(t.models_tts_fallback_off));
            HomePage.debugSelectTab!(HomeTab.books);
            await tester.pump(const Duration(seconds: 1));

            final Map<String, Object?> enOff = await _lookupRound(
              tester,
              appModel,
              label: 'en-off',
              lang: 'en',
              sentence: 'I feel $_enWord again.',
              word: _enWord,
            );
            evidence.add(enOff);
            final Map<String, dynamic> offBefore =
                enOff['beforeClick']! as Map<String, dynamic>;
            expect(
              offBefore['audioSources'] ?? const <Object?>[],
              isNot(contains(kLookupTtsFallbackAudioEntry)),
            );
            expect(enOff['newTtsFiles'], isEmpty, reason: '「不使用」不得合成');
            expect(enOff['autoRead'], isNull, reason: '「不使用」自动发音也不得出声');
            if (enOff['afterClick'] != null) {
              final Map<String, dynamic> offAfter =
                  enOff['afterClick']! as Map<String, dynamic>;
              expect(offAfter['audio'], isNull, reason: '「不使用」不得播放');
            }

            // ④ 清掉手动值，日语查词语言：不兜底。
            await appModel.prefsRepo.setPref(kMiningTtsFallbackVoicePref, '');
            await appModel.prefsRepo.setDefaultContentLanguage('ja');
            final Map<String, Object?> ja = await _lookupRound(
              tester,
              appModel,
              label: 'ja-default',
              lang: 'ja',
              sentence: '彼は$_jaWordと言った。',
              word: _jaWord,
            );
            evidence.add(ja);
            final Map<String, dynamic> jaBefore =
                ja['beforeClick']! as Map<String, dynamic>;
            expect(
              jaBefore['audioSources'] ?? const <Object?>[],
              isNot(contains(kLookupTtsFallbackAudioEntry)),
            );
            expect(ja['newTtsFiles'], isEmpty, reason: '日语没设过不得合成');
            expect(ja['autoRead'], isNull, reason: '日语没设过自动发音不得出声');
            if (ja['afterClick'] != null) {
              final Map<String, dynamic> jaAfter =
                  ja['afterClick']! as Map<String, dynamic>;
              expect(jaAfter['audio'], isNull, reason: '日语没设过不得播放');
            }
          } finally {
            File(
              p.join(observeScreenshotDir().parent.path, 'tts-fallback.json'),
            ).writeAsStringSync(
              const JsonEncoder.withIndent('  ').convert(evidence),
            );
            await _closeReader(tester);
            await source.setReaderViewMode(oldViewMode);
            await appModel.prefsRepo.setPref(
              kMiningTtsFallbackVoicePref,
              oldFallback,
            );
            await appModel.prefsRepo.setDefaultContentLanguage(
              oldContentLanguage,
            );
            await appModel.prefsRepo.setExperimentalFocusNavigationEnabled(
              oldFocusNavigation,
            );
            work.deleteSync(recursive: true);
          }
        },
      );
    },
  );
}
