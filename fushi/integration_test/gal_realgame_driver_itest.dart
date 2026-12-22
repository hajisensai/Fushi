// ignore_for_file: avoid_print
// galgame 真机交互驱动（Windows only）。
//
// 在真实 fushi.exe 测试宿主里启动完整 App，然后轮询 `GALDRIVER_DIR/cmd.txt` 执行指令，
// 把结果追加到 `GALDRIVER_DIR/out.txt`，截图落 `GALDRIVER_DIR/shot_<n>.png`。用于让
// 代理在真游戏上逐引擎走「拉起 → 点字弹卡 → 点外关闭不推进 → Shift 悬浮 → 制卡」。
//
// 指令（一行一条，`#` 开头忽略）：
//   launch <exe路径>            拉起游戏并开始捕获（走与游戏页同一条 launchGame 路径，转区 auto）
//   launchoff <exe路径>         同上但转区档位 off（库里多数游戏的设置）
//   attach <hwnd> <pid> [title]  对已运行的游戏附着捕获
//   thread <id>                 选择文本线程
//   state                       会话状态 + 最近台词 + attached 状态
//   events [n]                  最近 n 条会话事件
//   profile                     attached 表面 profile / 风险确认请求
//   accept                      确认当前 exe 的裸左击风险（同工作台按钮）
//   calibrate <l> <t> <w> <h> [fontPerH] [lineHeight] [align] [valign]
//                               用给定归一化文本框 + 排版直接提交一份 attached 校准
//                               profile（走 handleCalibrationCommitted，跳过三点探针），
//                               让 needsCalibration → activeAttached，从而可点字/悬浮查词。
//                               align∈{left,center,right}，valign∈{top,center,bottom}。
//   mine                        对「当前会话最新台词行」制卡（走与浮窗➕同一条采集链：
//                               封面按 galMiningImageMode/格式偏好、句子音频按会话音频后端），
//                               打印 noteId 与产出的图/音字段，供 AnkiConnect 取证。
//   fakeanki                    起一个 loopback 假 AnkiConnect 并走生产「获取」路径指过去，
//                               之后的 mine / accept4 制卡都写进它，不碰用户真实集合。
//   accept4 <x> <y> [ox oy]     引擎适配验收（路线图「四条 + 真卡」）：游戏停在一句对白上、
//                               (x,y) 是这句里某个字形的屏幕坐标，依次验
//                               ① 选定线程有干净台词 ② 该句配到非 Loopback 语音
//                               ③ 点字形弹出查词卡 ④ 这一击不推进剧情
//                               ⑤ 关卡（点 (ox,oy)，缺省再点同一字形）也不推进
//                               ⑥ 关卡后再点同一字形能再次出卡（BUG-2710 回归）
//                               ⑦ 已执行 fakeanki 时在查词卡上触发「制卡」（手柄 A 同一路径），
//                                  卡里有台词、语音、图片。
//                               每条一行 PASS/FAIL + 证据，末行 verdict=full|partial。
//   dlsources                   列出发现源（id / 展示名 / 是否自配），供 dlsearch 选源
//   dlsearch <源id|*> <关键词…>  走发现页同一条 mediaDiscoveryService.load 搜游戏，
//                               结果编号暂存（只留可下载的资源条目）
//   dl <序号> <目标目录>         把 dlsearch 的第 n 条交给 app 的 discoveryDownloadQueue
//                               （发现页「下载」同一路径：下完自动解压 + 登记进游戏库），立即返回
//   dlstat                      下载队列每个任务的状态 / 字节 / 落盘路径 / 错误 / 入库结果
//   lines [n]                   最近 n 条台词
//   shot game|card|hwnd:<n>     WGC 抓窗口像素（与制卡截图同一通道）
//   windows                     枚举 FushiGlobalLookupWindow 类窗口的可见性/矩形
//   click <x> <y>               屏幕坐标左键单击（SendInput）
//   move <x> <y>                移动光标
//   shiftmove <x> <y> [ms]      按住 Shift 移到 (x,y) 抖动一下，停 ms 后松开
//   key <vk> [ms]               按下并释放虚拟键
//   wait <ms>
//   stop                        停止捕获
//   quit                        退出测试
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/media/downloads/torrent_download_actions.dart';
import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/gal_attached_text_controller.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/mining/gal_hook_mining_coordinator.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/galgame_helper_installer.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/media/discovery/media_discovery_service.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/download_actions.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/lookup/global_lookup_channel.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'support/fake_ankiconnect.dart';
import 'support/fake_ankiconnect_setup.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

// ── Win32 ────────────────────────────────────────────────────────────────────

final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');

final int Function(int, int) _setCursorPos = _user32
    .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
      'SetCursorPos',
    );
final int Function(int, Pointer<Uint8>, int) _sendInput = _user32
    .lookupFunction<
      Uint32 Function(Uint32, Pointer<Uint8>, Int32),
      int Function(int, Pointer<Uint8>, int)
    >('SendInput');
final int Function(int, int, Pointer<Utf16>, Pointer<Utf16>) _findWindowEx =
    _user32.lookupFunction<
      IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
      int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
    >('FindWindowExW');
final int Function(int) _isWindowVisible = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'IsWindowVisible',
    );
final int Function(int, Pointer<Int32>) _getWindowRect = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Int32>),
      int Function(int, Pointer<Int32>)
    >('GetWindowRect');
final int Function() _getForegroundWindow = _user32
    .lookupFunction<IntPtr Function(), int Function()>('GetForegroundWindow');
final int Function(int) _getSystemMetrics = _user32
    .lookupFunction<Int32 Function(Int32), int Function(int)>(
      'GetSystemMetrics',
    );

/// 查词窗是否**在桌面上可见**：预热 / 离屏渲染的查词窗同样 IsWindowVisible，
/// 只是停在虚拟桌面之外，必须再比一次虚拟屏矩形。
bool _onVirtualScreen(List<int> rect) {
  if (rect.length != 4) return false;
  final int left = _getSystemMetrics(76); // SM_XVIRTUALSCREEN
  final int top = _getSystemMetrics(77); // SM_YVIRTUALSCREEN
  final int right = left + _getSystemMetrics(78); // SM_CXVIRTUALSCREEN
  final int bottom = top + _getSystemMetrics(79); // SM_CYVIRTUALSCREEN
  return rect[0] < right && rect[2] > left && rect[1] < bottom && rect[3] > top;
}

bool _lookupCardOnScreen() =>
    _lookupWindows().any((w) => w.visible && _onVirtualScreen(w.rect));

/// Media names behind `<audio class="fushi-inline-audio" src=…>` in a field.
Iterable<String> _inlineClipAudioNames(String field) => RegExp(
  r'<audio class="fushi-inline-audio" src="([^"]+)"',
).allMatches(field).map((RegExpMatch m) => m.group(1)!).toList();

/// Media names behind `<video class="fushi-inline-video" src=…>` in a field —
/// the default clip cover (WebM) is written this way instead of `<img>`.
Iterable<String> _inlineClipVideoNames(String field) => RegExp(
  r'<video class="fushi-inline-video" src="([^"]+)"',
).allMatches(field).map((RegExpMatch m) => m.group(1)!).toList();

/// Whether the stored Matroska/WebM clip [name] declares a track whose
/// CodecID element (EBML id 0x86, one-byte size) value starts with [kind]
/// followed by `_` (`A` = audio, `V` = video).
bool _storedMatroskaHasTrack(String mediaDir, String name, String kind) {
  final File file = File(p.join(mediaDir, name));
  if (!file.existsSync()) return false;
  final Uint8List bytes = file.readAsBytesSync();
  final int k = kind.codeUnitAt(0);
  for (int i = 0; i + 3 < bytes.length; i++) {
    if (bytes[i] == 0x86 &&
        (bytes[i + 1] & 0x80) != 0 &&
        bytes[i + 2] == k &&
        bytes[i + 3] == 0x5F) {
      // '_'
      return true;
    }
  }
  return false;
}

bool _storedMatroskaHasAudioTrack(String mediaDir, String name) =>
    _storedMatroskaHasTrack(mediaDir, name, 'A');

bool _storedMatroskaHasVideoTrack(String mediaDir, String name) =>
    _storedMatroskaHasTrack(mediaDir, name, 'V');

const int _inputSize = 40; // x64: DWORD type + 4 pad + 32-byte union
const int _inputMouse = 0;
const int _inputKeyboard = 1;
const int _mouseMove = 0x0001;
const int _mouseLeftDown = 0x0002;
const int _mouseLeftUp = 0x0004;
const int _keyUp = 0x0002;

void _sendMouse(int flags, {int dx = 0, int dy = 0}) {
  final Pointer<Uint8> buffer = calloc<Uint8>(_inputSize);
  try {
    final ByteData view = buffer
        .asTypedListOutOfLine(_inputSize)
        .buffer
        .asByteData();
    view.setUint32(0, _inputMouse, Endian.little);
    view.setInt32(8, dx, Endian.little);
    view.setInt32(12, dy, Endian.little);
    view.setUint32(16, 0, Endian.little);
    view.setUint32(20, flags, Endian.little);
    _sendInput(1, buffer, _inputSize);
  } finally {
    calloc.free(buffer);
  }
}

void _sendKey(int vk, {required bool up}) {
  final Pointer<Uint8> buffer = calloc<Uint8>(_inputSize);
  try {
    final ByteData view = buffer
        .asTypedListOutOfLine(_inputSize)
        .buffer
        .asByteData();
    view.setUint32(0, _inputKeyboard, Endian.little);
    view.setUint16(8, vk, Endian.little);
    view.setUint16(10, 0, Endian.little);
    view.setUint32(12, up ? _keyUp : 0, Endian.little);
    _sendInput(1, buffer, _inputSize);
  } finally {
    calloc.free(buffer);
  }
}

Future<void> _clickAt(int x, int y) async {
  _setCursorPos(x, y);
  await Future<void>.delayed(const Duration(milliseconds: 60));
  _sendMouse(_mouseMove, dx: 1, dy: 0);
  await Future<void>.delayed(const Duration(milliseconds: 60));
  _sendMouse(_mouseLeftDown);
  await Future<void>.delayed(const Duration(milliseconds: 70));
  _sendMouse(_mouseLeftUp);
}

List<int> _rectOf(int hwnd) {
  final Pointer<Int32> rect = calloc<Int32>(4);
  try {
    if (_getWindowRect(hwnd, rect) == 0) return const <int>[];
    return <int>[rect[0], rect[1], rect[2], rect[3]];
  } finally {
    calloc.free(rect);
  }
}

List<({int hwnd, bool visible, List<int> rect})> _lookupWindows() {
  final List<({int hwnd, bool visible, List<int> rect})> out =
      <({int hwnd, bool visible, List<int> rect})>[];
  final Pointer<Utf16> cls = 'FushiGlobalLookupWindow'.toNativeUtf16();
  try {
    int prev = 0;
    for (int i = 0; i < 16; i++) {
      final int h = _findWindowEx(0, prev, cls, nullptr);
      if (h == 0) break;
      out.add((hwnd: h, visible: _isWindowVisible(h) != 0, rect: _rectOf(h)));
      prev = h;
    }
  } finally {
    calloc.free(cls);
  }
  return out;
}

Future<bool> _ensureInjectorFor(WidgetTester tester, bool is32Bit) {
  final BuildContext context = tester.element(find.byType(Navigator).first);
  return GalgameHelperInstaller().ensureInjector(
    is32Bit: is32Bit,
    context: context,
  );
}

// ── driver ───────────────────────────────────────────────────────────────────

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('galgame 真机交互驱动', (WidgetTester tester) async {
    final String? driverDir = Platform.environment['GALDRIVER_DIR'];
    if (driverDir == null || driverDir.isEmpty) {
      print('GALDRIVER SKIP: 缺 GALDRIVER_DIR');
      return;
    }
    final Directory dir = Directory(driverDir)..createSync(recursive: true);
    final File cmdFile = File(p.join(dir.path, 'cmd.txt'));
    final File outFile = File(p.join(dir.path, 'out.txt'));
    int seq = 0;
    int shotSeq = 0;
    void out(String message) {
      outFile.writeAsStringSync(
        '[${DateTime.now().toIso8601String()}] $message\n',
        mode: FileMode.append,
        flush: true,
      );
    }

    await launchFushiTestApp();
    final bool home = await waitForHome(tester);
    out('home=$home');
    final GalHookSessionController session = GalHookSessionController.instance;
    final TexthookerService text = TexthookerService.instance;

    String describeState() {
      final GalHookSessionState s = session.state;
      final StringBuffer sb = StringBuffer()
        ..write('phase=${s.phase.name} ')
        ..write('window=${s.boundWindow?.hwnd}/${s.boundWindow?.title} ')
        ..write('pid=${s.gamePid} audio=${s.audioBackend.name} ')
        ..write('fallback=${s.fallbackReason} err=${s.lastError} ')
        ..write(
          'attached=${GalHookTextOverlayController.instance.attachedText.status.name}'
          '/${GalHookTextOverlayController.instance.attachedText.statusReason} ',
        )
        ..write('lines=${text.entries.length}');
      return sb.toString();
    }

    String describeLines(int n) {
      final List<TexthookerLineEntry> entries = text.entries;
      final Iterable<TexthookerLineEntry> tail = entries.length > n
          ? entries.sublist(entries.length - n)
          : entries;
      return tail
          .map(
            (TexthookerLineEntry e) =>
                '${e.id} audio=${e.audioStatus.name}/${e.audioBackend}/'
                '${e.audioDurationMs}ms reason=${e.fallbackReason} '
                'ev=${e.sourceSequence} res=${e.audioResourceId} '
                'ruby=${e.rubySpans.length} '
                'text=${e.text.replaceAll('\n', '⏎')}',
          )
          .join('\n    ');
    }

    FakeAnkiConnect? fakeAnki;
    List<DiscoveryResourceItem> lastFound = <DiscoveryResourceItem>[];

    AppModel readAppModel() => ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp).first),
    ).read(appProvider);

    Future<(TexthookerLineEntry, GalHookMiningResult)?> mineLatest() async {
      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp).first),
      );
      final AppModel appModel = container.read(appProvider);
      final List<TexthookerLineEntry> lines = session.selectedSessionLines;
      if (lines.isEmpty) return null;
      final TexthookerLineEntry entry = lines.last;
      final BaseAnkiRepository repo = appModel.platformServices
          .createAnkiRepository();
      final GalHookMiningResult result = await GalHookMiningCoordinator()
          .mineLine(
            lineId: entry.id,
            fields: <String, String>{'Sentence': entry.text},
            sentenceOverride: entry.text,
            compression: MiningMediaCompression.resolve(
              imageTier: appModel.prefsRepo.miningImageQuality,
              audioTier: appModel.prefsRepo.miningAudioQuality,
              audioFormat: appModel.prefsRepo.miningAudioFormat,
              format: appModel.prefsRepo.galMiningAnimatedFormat,
            ),
            repo: repo,
            imageMode: appModel.prefsRepo.galMiningImageMode,
            animatedFormat: appModel.prefsRepo.galMiningAnimatedFormat,
            stillFormat: appModel.prefsRepo.galMiningStillFormat,
          );
      return (entry, result);
    }

    /// 轮询到 [condition] 成立或超时；期间持续 pump，让宿主通道回调照常跑。
    Future<bool> pollUntil(bool Function() condition, Duration timeout) async {
      final Stopwatch sw = Stopwatch()..start();
      while (sw.elapsed < timeout) {
        if (condition()) return true;
        await tester.pump(const Duration(milliseconds: 100));
      }
      return condition();
    }

    /// 选定线程台词列表的身份快照：条数 + 最后一句 id。剧情推进必然改变它。
    String lineSnapshot() {
      final List<TexthookerLineEntry> lines = session.selectedSessionLines;
      return '${lines.length}:${lines.isEmpty ? '-' : lines.last.id}';
    }

    Future<void> clickAndSettle(int x, int y) async {
      await _clickAt(x, y);
      await tester.pump(const Duration(milliseconds: 100));
    }

    bool quit = false;
    final Stopwatch idle = Stopwatch()..start();
    while (!quit && idle.elapsed < const Duration(minutes: 40)) {
      await tester.pump(const Duration(milliseconds: 250));
      if (!cmdFile.existsSync()) continue;
      idle.reset();
      String raw;
      try {
        raw = cmdFile.readAsStringSync();
        cmdFile.deleteSync();
      } catch (_) {
        continue;
      }
      for (final String line in raw.split('\n')) {
        final String cmd = line.trim();
        if (cmd.isEmpty || cmd.startsWith('#')) continue;
        seq++;
        final List<String> parts = cmd.split(RegExp(r'\s+'));
        final String op = parts.first;
        try {
          switch (op) {
            case 'launch':
            case 'launchoff':
            case 'launchon':
              // launch <exe> 走缺省档（kGalDefaultJapaneseLocaleMode，现为 off）；
              // launchoff <exe> 显式 off；launchon <exe> 显式 on = 用户在游戏右键菜单
              // 打开「日文转区」（BGI 等在非日语系统上按 GetSystemDefaultLangID 静默退出）。
              final GalJapaneseLocaleMode localeMode = switch (op) {
                'launchoff' => GalJapaneseLocaleMode.off,
                'launchon' => GalJapaneseLocaleMode.on,
                _ => kGalDefaultJapaneseLocaleMode,
              };
              final String exe = cmd.substring(op.length).trim();
              final bool is32 =
                  await EngineHookGalAudioSource.exeIs32Bit(exe) ?? false;
              final bool ensured = await _ensureInjectorFor(tester, is32);
              out('#$seq launch ensured=$ensured is32=$is32');
              final GalHookLaunchResult result = await session.launchGame(
                exe,
                workdir: p.dirname(exe),
                gameTitle: p.basenameWithoutExtension(exe),
                japaneseLocaleMode: localeMode,
              );
              out('#$seq launch launched=${result.launched} result=$result');
              out('#$seq ${describeState()}');
            case 'attach':
              // attach <hwnd> <pid> [title]: 对已在运行的游戏附着捕获（同游戏页「捕获窗口」）。
              final int hwnd = int.parse(parts[1]);
              final int pid = int.parse(parts[2]);
              final String title = parts.length > 3
                  ? parts.sublist(3).join(' ')
                  : 'attached';
              await session.startAttachedCapture(
                ExternalWindowInfo(hwnd: hwnd, pid: pid, title: title),
              );
              out('#$seq attach ${describeState()}');
            case 'events':
              final int n = parts.length > 1 ? int.parse(parts[1]) : 12;
              final List<GalHookEvent> events = session.events;
              final Iterable<GalHookEvent> tail = events.length > n
                  ? events.sublist(events.length - n)
                  : events;
              final String rendered = tail
                  .map(
                    (GalHookEvent e) =>
                        '${e.severity.name} ${e.stage}/${e.code} '
                        '${e.summary} ${e.details}',
                  )
                  .join('\n    ');
              out('#$seq events:\n    $rendered');
            case 'profile':
              final GalAttachedTextController attached =
                  GalHookTextOverlayController.instance.attachedText;
              out(
                '#$seq profile status=${attached.status.name} '
                'reason=${attached.statusReason} '
                'profile=${attached.profile?.toJson()} '
                'request=${attached.unsafeRiskAcceptanceRequest?.exePath}/'
                '${attached.unsafeRiskAcceptanceRequest?.exeSha256}',
              );
            case 'accept':
              final GalAttachedTextController attached =
                  GalHookTextOverlayController.instance.attachedText;
              final GalAttachedUnsafeRiskAcceptanceRequest? request =
                  attached.unsafeRiskAcceptanceRequest;
              if (request == null) {
                out('#$seq accept: no pending request');
                break;
              }
              final bool accepted = await attached.acceptUnsafeRiskAndRetry(
                request,
              );
              out('#$seq accept=$accepted ${describeState()}');
            case 'calibrate':
              // calibrate <l> <t> <w> <h> [fontPerH] [lineHeight] [align] [valign]
              // 直接提交一份 attached 校准 profile，让 needsCalibration → activeAttached。
              final GalAttachedTextController attached =
                  GalHookTextOverlayController.instance.attachedText;
              final GalAttachedSurfaceTarget? target = attached.target;
              final GalLookupReferenceClientV1? client = attached.currentClient;
              if (target == null || client == null) {
                out(
                  '#$seq calibrate: no target/client '
                  '(status=${attached.status.name})',
                );
                break;
              }
              double at(int i, double fallback) => parts.length > i
                  ? (double.tryParse(parts[i]) ?? fallback)
                  : fallback;
              String strAt(int i, String fallback) =>
                  parts.length > i ? parts[i] : fallback;
              final GalLookupNormalizedRectV1 bodyRect =
                  GalLookupNormalizedRectV1(
                    left: at(1, 0.08),
                    top: at(2, 0.68),
                    width: at(3, 0.84),
                    height: at(4, 0.24),
                  );
              final GalLookupTextLayoutV1 layout = GalLookupTextLayoutV1(
                fontFamily: 'Yu Gothic',
                fontSizePerClientHeight: at(5, 0.045),
                letterSpacingPerClientHeight: 0,
                lineHeight: at(6, 1.6),
                textAlign: strAt(7, 'left'),
                verticalAlign: strAt(8, 'top'),
              );
              await attached.handleCalibrationCommitted(
                GalAttachedCalibrationEvent(
                  target: target,
                  bodyRect: bodyRect,
                  referenceClient: client,
                  layout: layout,
                  riskAccepted: true,
                  calibrationProbeMask: 7,
                ),
              );
              await tester.pump(const Duration(milliseconds: 300));
              out(
                '#$seq calibrate committed rect=$bodyRect '
                'font=${layout.fontSizePerClientHeight} '
                'lh=${layout.lineHeight} -> ${describeState()}',
              );
              out('#$seq profile=${attached.profile?.toJson()}');
            case 'mine':
              final (TexthookerLineEntry, GalHookMiningResult)? mined =
                  await mineLatest();
              if (mined == null) {
                out('#$seq mine: no session lines');
                break;
              }
              final (TexthookerLineEntry entry, GalHookMiningResult result) =
                  mined;
              out(
                '#$seq mine lineId=${entry.id} '
                'result=${result.outcome?.result.name} '
                'note=${result.outcome?.note} '
                'aborted=${result.aborted} success=${result.success} '
                'audioMissing=${result.sentenceAudioMissing} '
                'audioWarning=${result.outcome?.audioWarning} '
                'audioFallbackDisabled=${result.audioFallbackDisabled} '
                'degradedToStill=${result.degradedToStill} '
                'failureReason=${result.failureReason} '
                'errorCode=${result.outcome?.errorCode} '
                'errorDetail=${result.outcome?.errorDetail} '
                'error=${result.outcome?.error} '
                'text=${entry.text.replaceAll('\n', '⏎')}',
              );
            case 'fakeanki':
              fakeAnki ??= await FakeAnkiConnect.start();
              await configureFakeAnkiConnect(tester, fakeAnki);
              out('#$seq fakeanki ${fakeAnki.uri} deck=${fakeAnki.deckName}');
            case 'accept4':
              final int gx = int.parse(parts[1]);
              final int gy = int.parse(parts[2]);
              final int ox = parts.length > 4 ? int.parse(parts[3]) : gx;
              final int oy = parts.length > 4 ? int.parse(parts[4]) : gy;
              final List<String> failed = <String>[];
              void verdict(String name, bool ok, String evidence) {
                if (!ok) failed.add(name);
                out('#$seq ACCEPT4 $name=${ok ? 'PASS' : 'FAIL'} $evidence');
              }

              final List<TexthookerLineEntry> lines =
                  session.selectedSessionLines;
              final TexthookerLineEntry? last = lines.isEmpty
                  ? null
                  : lines.last;
              verdict(
                'text',
                last != null && last.text.trim().isNotEmpty,
                last == null
                    ? 'no selected-thread lines (pick one with threads/thread)'
                    : 'thread=${last.textThreadKey} '
                          'text=${last.text.replaceAll('\n', '⏎')}',
              );
              final String backend = last?.audioBackend ?? '';
              verdict(
                'audio',
                // 制过卡的句子从 matched 前进到 encoded（同一份引擎资源已编码），
                // 对同一句再跑一次 accept4 时它仍是有效的引擎语音。
                last != null &&
                    (last.audioStatus == TexthookerLineAudioStatus.matched ||
                        last.audioStatus ==
                            TexthookerLineAudioStatus.encoded) &&
                    backend.isNotEmpty &&
                    !backend.toLowerCase().contains('loopback'),
                'status=${last?.audioStatus.name} backend=$backend '
                    'resource=${last?.audioResourceId} '
                    'durationMs=${last?.audioDurationMs}',
              );
              if (_lookupCardOnScreen()) {
                verdict(
                  'precondition',
                  false,
                  'a lookup card is already on screen; dismiss it first',
                );
                out('#$seq ACCEPT4 verdict=aborted');
                break;
              }
              final String before = lineSnapshot();
              await clickAndSettle(gx, gy);
              final bool shown = await pollUntil(
                _lookupCardOnScreen,
                const Duration(seconds: 5),
              );
              verdict('lookup', shown, 'click=$gx,$gy card=$shown');
              // 推进判据要等过引擎推进一句的时间，而不是一出卡就判。
              await pollUntil(() => false, const Duration(milliseconds: 1500));
              final String afterLookup = lineSnapshot();
              verdict(
                'no_advance',
                afterLookup == before,
                'lines $before -> $afterLookup',
              );
              await clickAndSettle(ox, oy);
              final bool hidden = await pollUntil(
                () => !_lookupCardOnScreen(),
                const Duration(seconds: 4),
              );
              await pollUntil(() => false, const Duration(milliseconds: 1500));
              final String afterDismiss = lineSnapshot();
              verdict(
                'dismiss_no_advance',
                hidden && afterDismiss == before,
                'click=$ox,$oy hidden=$hidden lines $before -> $afterDismiss',
              );
              await clickAndSettle(gx, gy);
              final bool reshown = await pollUntil(
                _lookupCardOnScreen,
                const Duration(seconds: 5),
              );
              verdict(
                'relookup_after_dismiss',
                reshown,
                'click=$gx,$gy card=$reshown (BUG-2710)',
              );
              // ⑦ 真卡：在还开着的查词卡上触发「制卡」。走手柄 A 键同一条生产路径
              // （DictionaryPopupGamepadRegistry → fushiPopupMineFirstEntry，等于点卡上的
              // 「+」），字段由查词卡按词条给出——驱动自拼字段会漏掉首字段（Lapis 的
              // Expression），测的就不是用户路径。
              final FakeAnkiConnect? anki = fakeAnki;
              final String lineText = last?.text.trim() ?? '';
              if (anki == null) {
                out('#$seq ACCEPT4 card=SKIP run fakeanki first');
                failed.add('card');
              } else if (!reshown) {
                verdict('card', false, 'no lookup card to mine from');
              } else {
                final int notesBefore = anki.notes.length;
                // 卡片有两种承载：位图路由画进游戏 Layer（独占手柄路由
                // GalIngameLookupGamepadRoute 持有钩子），直连路由是独立的桌面查词窗口
                // （BUG-1882，用户用鼠标点窗里的「+」）。直连时按同一个 popup.js 入口
                // fushiPopupMineFirstEntry 向桌面查词窗下发「mine」，等价于点「+」。
                final DictionaryPopupGamepadHooks? popup =
                    GalIngameLookupGamepadRoute.current ??
                    DictionaryPopupGamepadRegistry.current;
                final String mineVia = popup != null
                    ? (GalIngameLookupGamepadRoute.current != null
                          ? 'ingameRoute'
                          : 'appPopup')
                    : 'desktopLookupWindow';
                if (popup != null) {
                  await popup.mineFirstEntry();
                } else {
                  await GlobalLookupChannel.gamepadAction('mine');
                }
                await pollUntil(
                  () => anki.notes.length > notesBefore,
                  const Duration(seconds: 30),
                );
                final Map<String, Object?>? note =
                    anki.notes.length > notesBefore ? anki.notes.last : null;
                final Map<String, String> fields = note == null
                    ? const <String, String>{}
                    : Map<String, String>.from(note['fields']! as Map);
                // 句子字段会把查到的词加粗（「そろそろ<b>着きます</b>けど…」），先去标签再比。
                // 查词模型的句子保留源文本换行（Unity TMP「…だ！\n　どうも…」），
                // 文本线历史把换行折掉；两边去掉全部空白（含全角空格）后再比。
                final RegExp blank = RegExp(r'[\s　]+');
                final String lineKey = lineText.replaceAll(blank, '');
                final bool hasSentence =
                    lineKey.isNotEmpty &&
                    fields.values.any(
                      (String v) => v
                          .replaceAll(RegExp(r'<[^>]*>'), '')
                          .replaceAll(blank, '')
                          .contains(lineKey),
                    );
                // 片段封面是默认模式（PR #1717）：WebM 内嵌片段时句子音频字段只放
                // 重播按钮 + `<audio class="fushi-inline-audio" src=片段>`，不再有
                // `[sound:]`（anki_note_composer.dart）。认它时必须核实落进媒体库的
                // 那个片段真有音轨，否则无声片段也会被当成「有句子音频」。
                final bool hasAudio = fields.values.any(
                  (String v) =>
                      v.contains('[sound:') ||
                      _inlineClipAudioNames(v).any(
                        (String name) => _storedMatroskaHasAudioTrack(
                          anki.mediaDirPath,
                          name,
                        ),
                      ),
                );
                // 片段封面（默认模式）写的是 `<video class="fushi-inline-video">`
                // 而不是 `<img>`；同样要核实落进媒体库的片段真有视频轨。
                final bool hasImage = fields.values.any(
                  (String v) =>
                      v.contains('<img') ||
                      _inlineClipVideoNames(v).any(
                        (String name) => _storedMatroskaHasVideoTrack(
                          anki.mediaDirPath,
                          name,
                        ),
                      ),
                );
                verdict(
                  'card',
                  note != null && hasSentence && hasAudio && hasImage,
                  'via=$mineVia noteId=${note?['noteId']} '
                      'sentence=$hasSentence audio=$hasAudio image=$hasImage '
                      'media=${anki.mediaFileNames.length} '
                      'ankiActions=${anki.requests.map((Map<String, Object?> r) => r['action']).toSet().join('/')}',
                );
              }
              if (reshown) {
                await clickAndSettle(ox, oy);
                await pollUntil(
                  () => !_lookupCardOnScreen(),
                  const Duration(seconds: 4),
                );
              }
              out(
                '#$seq ACCEPT4 verdict='
                '${failed.isEmpty ? 'full' : 'partial missing=${failed.join(',')}'}',
              );
            case 'ankilast':
              final FakeAnkiConnect? ankiNow = fakeAnki;
              if (ankiNow == null || ankiNow.notes.isEmpty) {
                out('#$seq ankilast none');
              } else {
                final Map<String, Object?> note = ankiNow.notes.last;
                final Map<Object?, Object?> fields =
                    note['fields']! as Map<Object?, Object?>;
                out(
                  '#$seq ankilast noteId=${note['noteId']}\n    ${fields.entries.map((MapEntry<Object?, Object?> e) => '${e.key}=${e.value.toString().replaceAll('\n', '⏎')}').join('\n    ')}',
                );
              }
            case 'dlsources':
              final List<MediaDiscoverySource> sources =
                  readAppModel().discoveryHost.mediaDiscoveryService.sources;
              out(
                '#$seq dlsources n=${sources.length}\n    ${sources.map((MediaDiscoverySource s) => '${s.id} name=${s.displayName} '
                    'userConfigured=${s.isUserConfigured}').join('\n    ')}',
              );
            case 'dlsearch':
              // dlsearch <源id|*> <关键词…>
              final String sourceArg = parts.length > 1 ? parts[1] : '*';
              final String query = parts.length > 2
                  ? cmd.substring(cmd.indexOf(parts[2], op.length + 1)).trim()
                  : '';
              final DiscoveryAggregateResult found = await readAppModel()
                  .discoveryHost
                  .mediaDiscoveryService
                  .load(
                    DiscoveryRequest(
                      kind: DiscoveryMediaKind.game,
                      query: query,
                    ),
                    sourceId: sourceArg == '*' ? null : sourceArg,
                  );
              lastFound = found.entries
                  .whereType<DiscoveryResourceItem>()
                  .toList(growable: false);
              final StringBuffer sb = StringBuffer(
                '#$seq dlsearch source=$sourceArg query=$query '
                'n=${lastFound.length} failures=${found.failures.length}',
              );
              for (int i = 0; i < lastFound.length && i < 60; i++) {
                final DiscoveryResourceItem item = lastFound[i];
                final int? size = item.sizeBytes;
                sb.write(
                  '\n    [$i] ${item.sourceId} '
                  '${size == null ? '?' : (size / (1 << 30)).toStringAsFixed(2)}G '
                  '${item.title}',
                );
              }
              for (final ExternalProviderFailure f in found.failures) {
                sb.write('\n    failure ${f.providerId}: ${f.message}');
              }
              out(sb.toString());
            case 'dl':
              // dl <序号> <目标目录>
              final int index = int.parse(parts[1]);
              final String dest = cmd.substring(cmd.indexOf(parts[2])).trim();
              Directory(dest).createSync(recursive: true);
              final bool queued = readAppModel()
                  .discoveryHost
                  .discoveryDownloadQueue
                  .enqueue(lastFound[index], destinationDir: dest);
              out(
                '#$seq dl queued=$queued title=${lastFound[index].title} '
                'dest=$dest',
              );
            case 'dlt':
              // dlt <序号>：torrent 结果走与发现页同一条 pushGenericMagnet（本机后端、
              // 游戏域计划）。隔离根里预置「已看过上传说明」，否则首用弹窗会卡住驱动。
              final int tIndex = int.parse(parts[1]);
              final DiscoveryResourceItem tItem = lastFound[tIndex];
              final AppModel tModel = readAppModel();
              final MediaDiscoverySource? tSource = tModel
                  .discoveryHost
                  .mediaDiscoveryService
                  .sourceById(tItem.sourceId);
              if (tSource == null) {
                out('#$seq dlt no source ${tItem.sourceId}');
                break;
              }
              final DiscoveryPayload tPayload =
                  tItem.payload ?? await tSource.resolvePayload(tItem);
              if (tPayload is! DiscoveryTorrentPayload) {
                out('#$seq dlt unsupported payload ${tPayload.runtimeType}');
                break;
              }
              if (!tModel.prefsRepo.torrentUploadIntroShown) {
                await tModel.prefsRepo.setTorrentUploadIntroShown();
              }
              final GenericPushOutcome tOutcome = await pushGenericMagnet(
                context: tester.element(find.byType(Navigator).first),
                appModel: tModel,
                magnet: tPayload.magnetUri,
                discoveryKind: DiscoveryMediaKind.game,
                title: tItem.title,
              );
              out('#$seq dlt outcome=${tOutcome.name} title=${tItem.title}');
            case 'tstat':
              final AppModel sModel = readAppModel();
              final TorrentBackend sBackend = sModel.downloadCenter.full
                  .createTorrentBackend(
                    effectiveTorrentConfig(sModel.prefsRepo.qbConnectionConfig),
                  );
              try {
                final List<TorrentSnapshot> list = await sBackend
                    .listTorrents();
                out(
                  '#$seq tstat n=${list.length}\n    ${list.map((TorrentSnapshot t) => '${t.phase.name} ${(t.progress * 100).toStringAsFixed(1)}% '
                      'down=${t.downRateBps} left=${t.amountLeft} '
                      'path=${t.contentPath} name=${t.name}').join('\n    ')}',
                );
              } finally {
                sBackend.close();
              }
            case 'dlstat':
              final List<DiscoveryDownloadTask> tasks =
                  readAppModel().discoveryHost.discoveryDownloadQueue.tasks;
              out(
                '#$seq dlstat n=${tasks.length}\n    ${tasks.map((DiscoveryDownloadTask t) => '${t.status.name} ${t.receivedBytes}/${t.totalBytes} '
                    'file=${t.filePath} error=${t.error} '
                    'imported=${t.importOutcome?.importedCount} '
                    'summary=${t.importOutcome?.summary} '
                    'title=${t.item.title}').join('\n    ')}',
              );
            case 'thread':
              // 只传 native threadId 会让 Dart 侧 `_selectedTextThreadKey` 留空，
              // 而 `selectedSessionLines` 在 key 为空时**恒返回空表**——工作台看得见
              // 台词、attached/制卡侧却一行都拿不到。真实 UI 是连 key 一起传的，
              // 驱动必须同构，否则测的就不是用户路径。
              final int nativeId = int.parse(parts[1]);
              String? threadKey;
              for (final TexthookerTextThread thread in session.textThreads) {
                if (thread.nativeThreadId == nativeId) {
                  threadKey = thread.key;
                  break;
                }
              }
              final bool ok = await session.selectTextThread(
                nativeId,
                threadKey: threadKey,
                remember: true,
              );
              out('#$seq thread ok=$ok key=$threadKey ${describeState()}');
            case 'threads':
              final StringBuffer sb = StringBuffer('#$seq threads:');
              for (final TexthookerTextThread thread in session.textThreads) {
                sb.write(
                  '\n    key=${thread.key} '
                  'native=${thread.nativeThreadId} '
                  'lines=${thread.lineCount} '
                  'observed=${thread.observedLineCount} '
                  'code=${thread.hookCode} label=${thread.label}',
                );
              }
              out(sb.toString());
            case 'state':
              out('#$seq ${describeState()}');
            case 'shield':
              final GalAttachedTextController attached =
                  GalHookTextOverlayController.instance.attachedText;
              final GalAttachedShieldStatus sh = attached.shieldStatus;
              out(
                '#$seq shield available=${sh.available} '
                'conclusion=${sh.conclusion.name} '
                'request=${sh.requestSeq} applied=${sh.appliedSeq} '
                'requiredMask=0x${sh.requiredMask.toRadixString(16)} '
                'readyMask=0x${sh.readyMask.toRadixString(16)} '
                'observedMask=0x${sh.observedMask.toRadixString(16)} '
                'faultMask=0x${sh.faultMask.toRadixString(16)} '
                'statusFlags=0x${sh.statusFlags.toRadixString(16)} '
                'status=${attached.status.name}/${attached.statusReason}',
              );
            case 'srctext':
              final GalAttachedTextController attached =
                  GalHookTextOverlayController.instance.attachedText;
              final List<TexthookerLineEntry> selected =
                  session.selectedSessionLines;
              final TexthookerLineEntry? last = selected.isEmpty
                  ? null
                  : selected.last;
              out(
                '#$seq srctext attachedLatest='
                '"${attached.latestSourceText}" '
                'selectedCount=${selected.length} '
                'lastRuby=${last?.rubySpans.length} '
                'lastText="${last?.text}"',
              );
            case 'lines':
              final int n = parts.length > 1 ? int.parse(parts[1]) : 5;
              out('#$seq lines:\n    ${describeLines(n)}');
            case 'windows':
              final StringBuffer sb = StringBuffer(
                '#$seq windows fg=${_getForegroundWindow()}',
              );
              for (final w in _lookupWindows()) {
                sb.write(
                  '\n    hwnd=${w.hwnd} visible=${w.visible} rect=${w.rect}',
                );
              }
              out(sb.toString());
            case 'shot':
              final String target = parts.length > 1 ? parts[1] : 'game';
              int? hwnd;
              if (target == 'game') {
                hwnd = session.state.boundWindow?.hwnd;
              } else if (target == 'card') {
                for (final w in _lookupWindows()) {
                  if (w.visible && w.rect.isNotEmpty && w.rect[0] < 3000) {
                    hwnd = w.hwnd;
                  }
                }
              } else if (target.startsWith('hwnd:')) {
                hwnd = int.parse(target.substring(5));
              }
              if (hwnd == null) {
                out('#$seq shot $target: no hwnd');
                break;
              }
              final WindowCaptureResult cap =
                  await WindowCaptureChannel.captureWindow(hwnd);
              if (!cap.ok) {
                out('#$seq shot $target hwnd=$hwnd FAILED ${cap.error}');
                break;
              }
              shotSeq++;
              final File png = File(p.join(dir.path, 'shot_$shotSeq.png'));
              png.writeAsBytesSync(cap.pngBytes!, flush: true);
              out(
                '#$seq shot $target hwnd=$hwnd rect=${_rectOf(hwnd)} -> ${png.path}',
              );
            case 'click':
              await _clickAt(int.parse(parts[1]), int.parse(parts[2]));
              out('#$seq click ${parts[1]},${parts[2]}');
            case 'move':
              _setCursorPos(int.parse(parts[1]), int.parse(parts[2]));
              _sendMouse(_mouseMove, dx: 1);
              out('#$seq move');
            case 'shiftmove':
              final int ms = parts.length > 3 ? int.parse(parts[3]) : 600;
              _sendKey(0x10, up: false);
              await Future<void>.delayed(const Duration(milliseconds: 80));
              _setCursorPos(int.parse(parts[1]), int.parse(parts[2]));
              _sendMouse(_mouseMove, dx: 1);
              await Future<void>.delayed(const Duration(milliseconds: 40));
              _sendMouse(_mouseMove, dx: -1);
              await Future<void>.delayed(Duration(milliseconds: ms));
              _sendKey(0x10, up: true);
              out('#$seq shiftmove ${parts[1]},${parts[2]} held=$ms');
            case 'key':
              final int vk = int.parse(parts[1]);
              final int ms = parts.length > 2 ? int.parse(parts[2]) : 60;
              _sendKey(vk, up: false);
              await Future<void>.delayed(Duration(milliseconds: ms));
              _sendKey(vk, up: true);
              out('#$seq key $vk');
            case 'wait':
              final int ms = int.parse(parts[1]);
              final Stopwatch sw = Stopwatch()..start();
              while (sw.elapsedMilliseconds < ms) {
                await tester.pump(const Duration(milliseconds: 100));
              }
              out('#$seq waited $ms');
            case 'stop':
              await session.stopCapture();
              out('#$seq stopped ${describeState()}');
            case 'quit':
              quit = true;
              out('#$seq quit');
            default:
              out('#$seq unknown: $cmd');
          }
        } catch (error, stack) {
          out('#$seq ERROR $cmd: $error\n$stack');
        }
        File(p.join(dir.path, 'done.txt')).writeAsStringSync('$seq');
      }
    }
    try {
      await session.stopCapture();
    } catch (_) {}
    await fakeAnki?.close();
    out('exit');
  }, timeout: const Timeout(Duration(hours: 6)));
}
