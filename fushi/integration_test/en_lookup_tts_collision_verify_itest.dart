/// BUG-6180 真 app 复测：查词系统语音兜底不再写同一个文件（Windows 离屏 runner）。
///
/// 英语查词语言、从没设过兜底声音（= 系统语音）、没有任何音频源：
/// 1. 键盘光标在英语 EPUB 里连续快速查两个不同的造词：各自合成出不同文件
///    （`tts_term_<缓存键前 16 位>.wav`），两个弹窗 `<audio>` 播的 data: URL 解码后
///    与各自的文件逐字节一致（sha256），时长与各自的 WAV 头一致；第二个词合成后，
///    第一个词还在播放 / 已交出的文件字节与 mtime 不变。另经生产解析入口
///    `resolveLookupAudioUrl` 真并发要两个新词（外加同词重复）：各写各的文件，同词只
///    合成一次。
/// 2. 同一个词再查一次直接命中缓存：缓存目录里这个键没有新的 `.part`（= 没调合成）、
///    缓存与产物 mtime 不变，弹窗播的仍是同一份字节。
/// 3. 制卡链（`LocalAudioEnhancement.fetchEntryAudio`）对同一词拿到落在
///    miningTtsTemp 的正确音频文件。
/// 4. 自动发音与点 ♪ 同时触发：同一个词只合成一次、`<audio>` 真的在播、没有
///    「暂无发音」（BUG-6176 回归）。
///
/// 「有没有调合成」靠监视 `TtsAudioCache` 根目录：每次合成都先写一个独占的
/// `<key>.<微秒>.part`，按键前缀数 `.part` 就是该词的合成次数。
///
/// 全程焦点驱动（键盘正文光标），不用 tester.tap 与坐标点击；弹窗里的 ♪ 用 DOM
/// `button.click()` 触发它自己的 onclick（与键盘光标在弹窗里按 Enter 走的
/// `fushiCaret.activate()` → `el.click()` 是同一个入口）。
///
/// Windows：tool/run_windows_itest.ps1 integration_test/en_lookup_tts_collision_verify_itest.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/creator/enhancements/local_audio_enhancement.dart';
import 'package:fushi/src/creator/fields/audio_field.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi/src/lookup/lookup_word_audio_entries.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:fushi/src/models/preference_keys.dart'
    show kMiningTtsFallbackVoicePref;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';
import 'package:fushi_audio/fushi_audio.dart' show EpubBuilder;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart' show enableFocusNavigation;
import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, readyAppModel, showBooksTab;
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

typedef _RunJs = Future<dynamic> Function(String source);

const String _dictTitle = 'FushiTtsCollisionVerifyDict';
const String _wordA = 'glorptastic';
const String _wordB = 'zibblewortheration';
const String _wordC = 'quorblissimo';
const String _wordD = 'snarfwidgetry';
const String _sentence = 'I feel $_wordA and $_wordB, so $_wordA.';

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
    'revision': 'tts-collision-1',
    'sequenced': false,
  });
  add('term_bank_1.json', <List<dynamic>>[
    for (final String w in <String>[_wordA, _wordB, _wordC, _wordD])
      <dynamic>[
        w,
        '',
        '',
        '',
        0,
        <String>['made-up word "$w" with no recorded audio anywhere'],
        0,
        '',
      ],
  ]);
  final File zip = File(p.join(dir.path, 'tts_collision_dict.zip'));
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
    ch: node ? node.textContent.substr(c.offset, 1) : '',
    next: node ? node.textContent.substr(c.offset, 24) : '' };
})())
''';

/// 弹窗状态；`src` 是 `<audio>` 的完整 data: URL（解码后与磁盘文件逐字节比对）。
const String _popupStateJs = r'''
JSON.stringify((function () {
  var a = window.__fushiWordAudio;
  if (a && a.__verifyStale === true) a = null;
  return {
    fresh: !!document.querySelector('.entry-header:not([data-verify-stale])'),
    headwords: Array.from(document.querySelectorAll('.entry-header:not([data-verify-stale]) .expression'))
      .map(function (e) { return (e.textContent || '').trim(); }),
    audioSources: window.audioSources || null,
    audioButtons: document.querySelectorAll('.audio-button').length,
    audio: a ? { src: a.src || '', paused: a.paused, currentTime: a.currentTime,
      duration: a.duration, ended: a.ended, readyState: a.readyState } : null,
    lastError: window.__fushiWordAudioLastError === undefined
      ? null : window.__fushiWordAudioLastError,
    hint: !!document.querySelector('.audio-hint')
  };
})())
''';

/// 只点 ♪，不清 `__fushiWordAudio`：自动发音若已开播，♪ 的新播放照生产逻辑掐掉它。
const String _clickAudioJs = r'''
(function () {
  var b = document.querySelector('.audio-button');
  if (!b) return 'no-button';
  b.click();
  return 'clicked';
})()
''';

/// 包住自动发音的弹窗播放入口（Dart 的 playWordAudioUrl 经它驱动 `<audio>`），记调用次数
/// 与拿到的 URL；♪ 的 onclick 直接调内部 playWordAudio，不经这里。
const String _autoReadProbeJs = r'''
(function () {
  if (window.__verifyAutoReadWrapped) return 'already';
  var orig = window.__fushiPlayWordAudioUrl;
  if (!orig) return 'missing';
  window.__verifyAutoRead = { calls: 0, srcPrefix: '', srcLength: 0, srcTail: '' };
  window.__fushiPlayWordAudioUrl = function (u) {
    var s = String(u || '');
    var r = window.__verifyAutoRead;
    r.calls++; r.srcPrefix = s.slice(0, 32); r.srcLength = s.length;
    r.srcTail = s.slice(-96); r.at = Date.now();
    return orig(u);
  };
  window.__verifyAutoReadWrapped = true;
  return 'wrapped';
})()
''';

const String _autoReadStateJs = r'''
JSON.stringify(window.__verifyAutoRead || { calls: -1 })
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

Future<Map<String, dynamic>> _topPopupState() async {
  final _RunJs? top = ReaderFushiPage.debugEvaluateTopPopup;
  if (top == null) return <String, dynamic>{};
  try {
    return await _readJs(top, _popupStateJs);
  } catch (_) {
    return <String, dynamic>{};
  }
}

/// 光标前移（Tab）到 [word] 的首字，且其后正是 [word]。
Future<void> _caretToWord(WidgetTester tester, String word) async {
  final _RunJs eval = ReaderFushiPage.debugEvaluateJavascript!;
  Map<String, dynamic> caret = await _readJs(eval, _caretJs);
  for (int i = 0; i < 120; i++) {
    if ('${caret['next']}'.startsWith(word)) break;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 60));
    caret = await _readJs(eval, _caretJs);
  }
  expect(
    '${caret['next']}'.startsWith(word),
    isTrue,
    reason: '光标必须落到 $word 词首 $caret',
  );
}

/// Enter 查词，等弹窗出现并渲染出 [word] 的新词条；返回首帧弹窗状态。
Future<Map<String, dynamic>> _lookupAtCaret(
  WidgetTester tester,
  String word,
) async {
  await _markPopupStale();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await _waitFor(
    tester,
    () =>
        find.byType(DictionaryPopupWebView).evaluate().isNotEmpty &&
        ReaderFushiPage.debugCaretSurface?.call() == 'popup',
    '[$word] 查词必须打开真实词典弹窗',
  );
  Map<String, dynamic> popup = <String, dynamic>{};
  for (int i = 0; i < 80; i++) {
    popup = await _topPopupState();
    if (popup['fresh'] == true) break;
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(
    (popup['headwords'] as List?)?.first,
    word,
    reason: '[$word] 弹窗首条词头 ${_brief(popup)}',
  );
  return popup;
}

bool _isPlaying(Map<String, dynamic> st) {
  final Map<String, dynamic>? a = st['audio'] as Map<String, dynamic>?;
  return a != null &&
      '${a['src']}'.startsWith('data:audio/') &&
      ((a['currentTime'] as num? ?? 0) > 0 || a['ended'] == true);
}

/// 等弹窗 `<audio>` 真的开播（或出现「暂无发音」/ 非取消类错误）。
Future<Map<String, dynamic>> _waitPlaying(
  WidgetTester tester,
  String word,
) async {
  Map<String, dynamic> st = <String, dynamic>{};
  for (int i = 0; i < 120; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    st = await _topPopupState();
    final Object? err = st['lastError'];
    if (_isPlaying(st) ||
        st['hint'] == true ||
        (err is String && err.isNotEmpty && err != 'AbortError')) {
      break;
    }
  }
  return st;
}

Future<void> _escapePopup(WidgetTester tester, String word) async {
  // 弹窗 WebView 关闭后会保温复用：关之前把这一轮的 <audio> 与词条标成旧的，下一轮只认
  // 新建出来的（否则会把上一个词播完的 <audio> 当成这一轮的播放）。
  final _RunJs? top = ReaderFushiPage.debugEvaluateTopPopup;
  if (top != null) {
    await top(
      'if (window.__fushiWordAudio) window.__fushiWordAudio.__verifyStale = true; '
      "document.querySelectorAll('.entry-header').forEach(function (e) "
      "{ e.setAttribute('data-verify-stale', '1'); }); true",
    );
  }
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await _waitFor(
    tester,
    () => ReaderFushiPage.debugCaretSurface?.call() != 'popup',
    '[$word] Esc 必须关掉弹窗',
    polls: 40,
  );
  await tester.pump(const Duration(milliseconds: 150));
}

/// 弹窗状态里不带完整 data: URL 的摘要（证据 JSON 用）。
Map<String, Object?> _brief(Map<String, dynamic> st) {
  final Map<String, Object?> out = Map<String, Object?>.from(st);
  final Map<String, dynamic>? a = st['audio'] as Map<String, dynamic>?;
  if (a != null) {
    final String src = '${a['src']}';
    out['audio'] = <String, Object?>{
      ...Map<String, Object?>.from(a)..remove('src'),
      'srcPrefix': src.length > 32 ? src.substring(0, 32) : src,
      'srcLength': src.length,
      if (src.contains(','))
        'srcSha256': sha256
            .convert(base64Decode(src.substring(src.indexOf(',') + 1)))
            .toString(),
    };
  }
  return out;
}

String? _srcSha(Map<String, dynamic> st) =>
    (_brief(st)['audio'] as Map<String, Object?>?)?['srcSha256'] as String?;

double? _audioDuration(Map<String, dynamic> st) {
  final Object? d = (st['audio'] as Map<String, dynamic>?)?['duration'];
  return d is num && d.isFinite ? d.toDouble() : null;
}

/// WAV 头算出的时长（秒）；不是 RIFF/WAVE 返回 null。
double? _wavSeconds(Uint8List b) {
  if (b.length < 44 ||
      ascii.decode(b.sublist(0, 4)) != 'RIFF' ||
      ascii.decode(b.sublist(8, 12)) != 'WAVE') {
    return null;
  }
  final ByteData bd = ByteData.sublistView(b);
  int byteRate = 0;
  int off = 12;
  while (off + 8 <= b.length) {
    final String id = ascii.decode(b.sublist(off, off + 4));
    final int size = bd.getUint32(off + 4, Endian.little);
    if (id == 'fmt ') byteRate = bd.getUint32(off + 16, Endian.little);
    if (id == 'data') {
      if (byteRate <= 0) return null;
      final int dataBytes = size.clamp(0, b.length - off - 8);
      return dataBytes / byteRate;
    }
    off += 8 + size + (size.isOdd ? 1 : 0);
  }
  return null;
}

Map<String, Object?> _fileInfo(File f) {
  final Uint8List bytes = f.readAsBytesSync();
  return <String, Object?>{
    'path': f.path,
    'name': p.basename(f.path),
    'bytes': bytes.length,
    'sha256': sha256.convert(bytes).toString(),
    'mtime': f.lastModifiedSync().toIso8601String(),
    'wavSeconds': _wavSeconds(bytes),
  };
}

Future<List<File>> _filesIn(AppStorageArea area) async {
  final Directory dir = await AppPaths.areaDirectory(area);
  if (!dir.existsSync()) return <File>[];
  return dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => !f.path.endsWith('.part'))
      .toList();
}

/// [files] 里 sha256 等于 [sha] 的那一个（弹窗 data: URL ↔ 磁盘文件）。
File? _fileWithSha(List<File> files, String? sha) {
  if (sha == null) return null;
  for (final File f in files) {
    if (sha256.convert(f.readAsBytesSync()).toString() == sha) return f;
  }
  return null;
}

final RegExp _termFileName = RegExp(r'^tts_term_[0-9a-f]{16}\.wav$');

/// 产物文件名里的缓存键前 16 位。
String _keyPrefixOf(File f) =>
    p.basenameWithoutExtension(f.path).substring('tts_term_'.length);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'System TTS fallback files never collide (BUG-6180)',
    timeout: const Timeout(Duration(minutes: 12)),
    (WidgetTester tester) async {
      await runFushiItest(
        label: 'tts-collision',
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
            'tts_collision_',
          );
          final Directory evidenceRoot = observeScreenshotDir().parent;
          final Directory audioOut = Directory(
            p.join(evidenceRoot.path, 'audio'),
          )..createSync(recursive: true);
          final Map<String, Object?> evidence = <String, Object?>{};

          // 合成探针：每次合成都在缓存根目录写一个 `<key>.<微秒>.part`。
          final Directory cacheRoot = (await TtsServices.of(
            appModel.prefsRepo,
          ).cache()).root..createSync(recursive: true);
          final List<String> partEvents = <String>[];
          final StreamSubscription<FileSystemEvent> watch = cacheRoot
              .watch()
              .listen((FileSystemEvent e) {
                final String name = p.basename(e.path);
                if (e.type == FileSystemEvent.create &&
                    RegExp(r'^[0-9a-f]{64}\.\d+\.part$').hasMatch(name)) {
                  partEvents.add(name);
                }
              });
          Set<String> partsFor(String keyPrefix) =>
              partEvents.where((String n) => n.startsWith(keyPrefix)).toSet();
          final int errorsBefore = ErrorLogService.instance.entries.length;

          try {
            await enableFocusNavigation(tester);
            await source.setReaderViewMode(ReaderViewMode.paginated);
            await appModel.prefsRepo.setPref(kMiningTtsFallbackVoicePref, '');
            await appModel.prefsRepo.setDefaultContentLanguage('en');
            await _importDictionary(appModel, work);
            evidence['cacheRoot'] = cacheRoot.path;
            evidence['enabledAudioSources'] = appModel.enabledAudioSources;
            evidence['autoReadOnLookup'] = source.autoReadOnLookup;
            expect(
              lookupTtsFallbackVoiceOf(
                appModel.prefsRepo,
                lookupLanguage: 'en',
              ),
              const MiningTtsFallbackVoice.system(),
              reason: '英语没设过兜底声音 = 系统语音',
            );

            // 开书，键盘光标进正文。
            await showBooksTab(tester);
            final String bookKey = await EpubImporter.import(
              db: appModel.database,
              bytes: _withOpfLanguage(
                EpubBuilder.assemble(
                  title: 'TTS collision',
                  uidPrefix: 'tts-collision-',
                  chapterXhtmls: <String>[
                    '<?xml version="1.0" encoding="utf-8"?>'
                        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">'
                        '<head><title>TTS collision</title></head>'
                        '<body><p>$_sentence</p></body></html>',
                  ],
                ),
                'en',
              ),
              fileName: 'tts_collision.epub',
            );
            await openBookViaProductionPath(tester, bookKey);
            await _waitFor(
              tester,
              () => find
                  .byKey(const ValueKey<String>('fushi_content_ready'))
                  .evaluate()
                  .isNotEmpty,
              '正文必须加载完成',
              polls: 240,
            );
            await tester.pump(const Duration(seconds: 1));
            expect(appModel.effectiveLookupLanguage(), 'en');
            _focusReader();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await _waitFor(
              tester,
              () => ReaderFushiPage.debugCaretSurface?.call() == 'reader',
              '进入正文光标',
            );

            // ── ① + ④：查 A，弹窗一出现立刻点 ♪（自动发音同时在途）。
            await _caretToWord(tester, _wordA);
            final Map<String, dynamic> popupA0 = await _lookupAtCaret(
              tester,
              _wordA,
            );
            expect(
              popupA0['audioSources'],
              contains(kLookupTtsFallbackAudioEntry),
              reason: '英语没设过：音频源含 TTS 兜底项',
            );
            // 记下自动发音（Dart 解析完经 __fushiPlayWordAudioUrl 驱动弹窗播放）的调用；
            // ♪ 的 onclick 直接调内部 playWordAudio，不经这个入口，两者可区分。
            await ReaderFushiPage.debugEvaluateTopPopup!(_autoReadProbeJs);
            final Map<String, dynamic> beforeClickA = await _topPopupState();
            final Stopwatch clickClock = Stopwatch()..start();
            final Object? clickA = await ReaderFushiPage.debugEvaluateTopPopup!(
              _clickAudioJs,
            );
            final Map<String, dynamic> playingA = await _waitPlaying(
              tester,
              _wordA,
            );
            final int msClickToPlaying = clickClock.elapsedMilliseconds;
            Map<String, dynamic> autoReadA = <String, dynamic>{};
            for (int i = 0; i < 60; i++) {
              autoReadA = await _readJs(
                ReaderFushiPage.debugEvaluateTopPopup!,
                _autoReadStateJs,
              );
              if ((autoReadA['calls'] as num? ?? 0) > 0) break;
              await tester.pump(const Duration(milliseconds: 100));
            }
            final Map<String, dynamic> afterBothA = await _topPopupState();
            final ObserveShot shotA = await captureReaderWebView(
              'tts-collision-A-popup',
            );
            final List<File> lookupFilesAfterA = await _filesIn(
              AppStorageArea.lookupTtsTemp,
            );
            final File? fileA = _fileWithSha(
              lookupFilesAfterA,
              _srcSha(playingA),
            );
            final Map<String, Object?>? fileAInfo = fileA == null
                ? null
                : _fileInfo(fileA);
            evidence['A'] = <String, Object?>{
              'beforeClick': _brief(beforeClickA),
              'autoReadStartedBeforeClick':
                  beforeClickA['audio'] != null &&
                  '${(beforeClickA['audio'] as Map)['src']}'.isNotEmpty,
              'click': clickA,
              'msClickToPlaying': msClickToPlaying,
              'autoRead': autoReadA,
              'afterBoth': _brief(afterBothA),
              'playing': _brief(playingA),
              'file': fileAInfo,
              'shot': shotA.path,
            };
            expect(
              _isPlaying(playingA),
              isTrue,
              reason: 'A 必须开播 ${_brief(playingA)}',
            );
            expect(playingA['hint'], isFalse, reason: 'A 不得「暂无发音」');
            expect(
              playingA['lastError'],
              anyOf('', 'AbortError'),
              reason: 'A 播放不得报解码 / 空 URL 错',
            );
            expect(
              fileA,
              isNotNull,
              reason: 'A 弹窗播放的字节必须对应 lookupTtsTemp 里的一个文件',
            );
            expect(p.basename(fileA!.path), matches(_termFileName));
            final String keyA = _keyPrefixOf(fileA);
            expect(
              (fileAInfo!['wavSeconds']! as double) -
                  (_audioDuration(playingA) ?? -1),
              closeTo(0, 0.15),
              reason: 'A <audio> 时长 = A 文件时长',
            );
            // ④：自动发音 + ♪ 同时要 A，只合成一次。
            expect(
              partsFor(keyA),
              hasLength(1),
              reason: '自动发音与 ♪ 同时触发，A 只合成一次 $partEvents',
            );
            if (source.autoReadOnLookup) {
              expect(
                autoReadA['calls'],
                greaterThan(0),
                reason: '自动发音也必须拿到音频并驱动播放 $autoReadA',
              );
              final String clickSrc =
                  '${(playingA['audio'] as Map<String, dynamic>)['src']}';
              expect(
                '${autoReadA['srcPrefix']}',
                startsWith('data:audio/'),
                reason: '自动发音拿到的是 data: URL',
              );
              expect(
                autoReadA['srcLength'],
                clickSrc.length,
                reason: '自动发音与 ♪ 播同一份音频（长度）',
              );
              expect(
                autoReadA['srcTail'],
                clickSrc.substring(clickSrc.length - 96),
                reason: '自动发音与 ♪ 播同一份音频（尾部字节）',
              );
            }
            expect(afterBothA['hint'], isFalse, reason: '两路都触发后不得「暂无发音」');
            expect(
              afterBothA['lastError'],
              anyOf('', 'AbortError'),
              reason: '两路都触发后不得报解码 / 空 URL 错 ${_brief(afterBothA)}',
            );

            // ── ①：A 还在播就关弹窗、马上查 B。
            await _escapePopup(tester, _wordA);
            await _caretToWord(tester, _wordB);
            await _lookupAtCaret(tester, _wordB);
            Map<String, dynamic> playingB = await _waitPlaying(tester, _wordB);
            if (!_isPlaying(playingB)) {
              // 自动发音关着时手点 ♪。
              await ReaderFushiPage.debugEvaluateTopPopup!(_clickAudioJs);
              playingB = await _waitPlaying(tester, _wordB);
            }
            final ObserveShot shotB = await captureReaderWebView(
              'tts-collision-B-popup',
            );
            final List<File> lookupFilesAfterB = await _filesIn(
              AppStorageArea.lookupTtsTemp,
            );
            final File? fileB = _fileWithSha(
              lookupFilesAfterB,
              _srcSha(playingB),
            );
            final Map<String, Object?> fileAAfterB = _fileInfo(fileA);
            evidence['B'] = <String, Object?>{
              'playing': _brief(playingB),
              'file': fileB == null ? null : _fileInfo(fileB),
              'fileAAfterB': fileAAfterB,
              'shot': shotB.path,
            };
            expect(
              _isPlaying(playingB),
              isTrue,
              reason: 'B 必须开播 ${_brief(playingB)}',
            );
            expect(
              fileB,
              isNotNull,
              reason: 'B 弹窗播放的字节必须对应 lookupTtsTemp 里的一个文件',
            );
            expect(p.basename(fileB!.path), matches(_termFileName));
            expect(fileB.path, isNot(fileA.path), reason: '不同词不同文件');
            expect(_srcSha(playingB), isNot(_srcSha(playingA)));
            final double wavSecondsB =
                _fileInfo(fileB)['wavSeconds']! as double;
            expect(
              wavSecondsB - (_audioDuration(playingB) ?? -1),
              closeTo(0, 0.15),
              reason: 'B <audio> 时长 = B 文件时长',
            );
            expect(
              fileAAfterB['sha256'],
              fileAInfo['sha256'],
              reason: '合成 B 后 A 文件字节不变',
            );
            expect(
              fileAAfterB['mtime'],
              fileAInfo['mtime'],
              reason: 'A 文件未被改写',
            );
            final String keyB = _keyPrefixOf(fileB);
            expect(partsFor(keyB), hasLength(1), reason: 'B 合成一次');

            // ── ②：同一个词 A 再查一次，命中缓存。
            await _escapePopup(tester, _wordB);
            final File cacheAudioA = cacheRoot
                .listSync()
                .whereType<File>()
                .firstWhere(
                  (File f) =>
                      p.basename(f.path).startsWith(keyA) &&
                      f.path.endsWith('.audio'),
                );
            final String cacheAudioAMtime = cacheAudioA
                .lastModifiedSync()
                .toIso8601String();
            final int partsBeforeA2 = partEvents.length;
            await _caretToWord(tester, _wordA);
            final Stopwatch a2Clock = Stopwatch()..start();
            await _lookupAtCaret(tester, _wordA);
            Map<String, dynamic> playingA2 = await _waitPlaying(tester, _wordA);
            if (!_isPlaying(playingA2)) {
              await ReaderFushiPage.debugEvaluateTopPopup!(_clickAudioJs);
              playingA2 = await _waitPlaying(tester, _wordA);
            }
            a2Clock.stop();
            final Map<String, Object?> fileAAfterA2 = _fileInfo(fileA);
            evidence['A-again'] = <String, Object?>{
              'playing': _brief(playingA2),
              'msToPlaying': a2Clock.elapsedMilliseconds,
              'newPartEvents': partEvents.sublist(partsBeforeA2),
              'cacheAudio': cacheAudioA.path,
              'cacheAudioMtimeBefore': cacheAudioAMtime,
              'cacheAudioMtimeAfter': cacheAudioA
                  .lastModifiedSync()
                  .toIso8601String(),
              'fileA': fileAAfterA2,
            };
            expect(_isPlaying(playingA2), isTrue, reason: 'A 再查必须开播');
            expect(
              _srcSha(playingA2),
              fileAInfo['sha256'],
              reason: '播的仍是 A 那份字节',
            );
            expect(
              partsFor(keyA),
              hasLength(1),
              reason: 'A 再查不得再调合成 $partEvents',
            );
            expect(
              cacheAudioA.lastModifiedSync().toIso8601String(),
              cacheAudioAMtime,
              reason: '缓存音频未重写',
            );
            expect(
              fileAAfterA2['mtime'],
              fileAInfo['mtime'],
              reason: 'A 产物未重写',
            );
            await _escapePopup(tester, _wordA);
            await _closeReader(tester);

            // ── ①（真并发）：生产解析入口同时要两个新词，外加同词重复。
            WordAudioRequest req(String w) =>
                WordAudioRequest(expression: w, dictionaryName: _dictTitle);
            final List<String?> refs = await Future.wait(<Future<String?>>[
              resolveLookupAudioUrl(appModel, req(_wordC)),
              resolveLookupAudioUrl(appModel, req(_wordD)),
              resolveLookupAudioUrl(appModel, req(_wordC)),
            ]);
            expect(refs, everyElement(isNotNull), reason: '三路都必须拿到音频 $refs');
            final File fileC = File(refs[0]!);
            final File fileD = File(refs[1]!);
            final Map<String, Object?> cInfo = _fileInfo(fileC);
            final Map<String, Object?> dInfo = _fileInfo(fileD);
            final File cacheC = File(
              cacheRoot
                  .listSync()
                  .whereType<File>()
                  .firstWhere(
                    (File f) =>
                        p.basename(f.path).startsWith(_keyPrefixOf(fileC)) &&
                        f.path.endsWith('.audio'),
                  )
                  .path,
            );
            final File cacheD = File(
              cacheRoot
                  .listSync()
                  .whereType<File>()
                  .firstWhere(
                    (File f) =>
                        p.basename(f.path).startsWith(_keyPrefixOf(fileD)) &&
                        f.path.endsWith('.audio'),
                  )
                  .path,
            );
            evidence['concurrent'] = <String, Object?>{
              'refs': refs,
              'C': cInfo,
              'D': dInfo,
              'cacheCSha256': sha256
                  .convert(cacheC.readAsBytesSync())
                  .toString(),
              'cacheDSha256': sha256
                  .convert(cacheD.readAsBytesSync())
                  .toString(),
              'partsC': partsFor(_keyPrefixOf(fileC)).toList(),
              'partsD': partsFor(_keyPrefixOf(fileD)).toList(),
            };
            expect(refs[2], refs[0], reason: '同词并发拿同一个文件');
            expect(fileC.path, isNot(fileD.path), reason: '不同词并发各写各的文件');
            expect(p.basename(fileC.path), matches(_termFileName));
            expect(p.basename(fileD.path), matches(_termFileName));
            expect(cInfo['sha256'], isNot(dInfo['sha256']));
            expect(
              (evidence['concurrent']! as Map<String, Object?>)['cacheCSha256'],
              cInfo['sha256'],
              reason: 'C 产物 = C 的缓存音频（没被 D 串）',
            );
            expect(
              (evidence['concurrent']! as Map<String, Object?>)['cacheDSha256'],
              dInfo['sha256'],
              reason: 'D 产物 = D 的缓存音频（没被 C 串）',
            );
            expect(
              partsFor(_keyPrefixOf(fileC)),
              hasLength(1),
              reason: 'C 并发两次只合成一次',
            );
            expect(partsFor(_keyPrefixOf(fileD)), hasLength(1));

            // ── ③：制卡链对 A 拿到 miningTtsTemp 里的正确音频。
            final int partsBeforeMining = partEvents.length;
            final File? mined =
                await LocalAudioEnhancement(
                  field: AudioField.instance,
                ).fetchEntryAudio(
                  appModel: appModel,
                  request: const WordAudioRequest(expression: _wordA),
                );
            final Directory miningDir = await AppPaths.areaDirectory(
              AppStorageArea.miningTtsTemp,
            );
            final Map<String, Object?>? minedInfo = mined == null
                ? null
                : _fileInfo(mined);
            evidence['mining'] = <String, Object?>{
              'miningTtsTemp': miningDir.path,
              'file': minedInfo,
              'newPartEvents': partEvents.sublist(partsBeforeMining),
              'sameBytesAsLookupA': minedInfo?['sha256'] == fileAInfo['sha256'],
            };
            expect(mined, isNotNull, reason: '制卡链必须拿到单词音频');
            expect(
              p.isWithin(miningDir.path, mined!.path),
              isTrue,
              reason: '制卡产物落在 miningTtsTemp：${mined.path}',
            );
            expect(p.basename(mined.path), matches(_termFileName));
            expect(minedInfo!['wavSeconds'], isNotNull, reason: '是合法 WAV');
            expect(
              minedInfo['sha256'],
              fileAInfo['sha256'],
              reason: '制卡与查词同词同声音：同一份音频',
            );
            expect(
              partEvents.sublist(partsBeforeMining),
              isEmpty,
              reason: '制卡命中查词时的缓存，不再合成',
            );

            // 旧固定文件名不得再出现。
            final List<String> legacy = <String>[
              for (final AppStorageArea area in <AppStorageArea>[
                AppStorageArea.lookupTtsTemp,
                AppStorageArea.miningTtsTemp,
              ])
                for (final File f in await _filesIn(area))
                  if (p.basename(f.path) == 'tts_term_audio.wav') f.path,
              if (File(
                p.join(
                  (await AppPaths.platformSupportRootDirectory()).path,
                  'tts_term_audio.wav',
                ),
              ).existsSync())
                'support/tts_term_audio.wav',
            ];
            evidence['legacyFixedNameFiles'] = legacy;
            expect(legacy, isEmpty);

            // 留存音频文件当证据。
            for (final Object? info in <Object?>[
              fileAInfo,
              (evidence['B']! as Map<String, Object?>)['file'],
              cInfo,
              dInfo,
              minedInfo,
            ]) {
              final String path =
                  (info! as Map<String, Object?>)['path']! as String;
              final String sub = p.isWithin(miningDir.path, path)
                  ? 'mining_'
                  : 'lookup_';
              File(
                path,
              ).copySync(p.join(audioOut.path, '$sub${p.basename(path)}'));
            }
          } finally {
            await watch.cancel();
            evidence['allPartEvents'] = partEvents;
            evidence['newErrorLog'] = <Object?>[
              for (final ErrorLogEntry e
                  in ErrorLogService.instance.entries.skip(errorsBefore))
                <String, Object?>{'source': e.source, 'error': e.error},
            ];
            File(
              p.join(evidenceRoot.path, 'tts-collision.json'),
            ).writeAsStringSync(
              const JsonEncoder.withIndent('  ').convert(evidence),
            );
            debugPrint('[tts-collision] ${jsonEncode(evidence)}');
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
