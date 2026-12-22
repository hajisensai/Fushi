// TODO-617 selection capture — inject Ctrl+C to grab the foreground app's
// current selection, read it from the clipboard, then restore the clipboard.
//
// This is what makes "select text in any app + press hotkey" work without the
// user copying first (yomitan-style). Pure Dart FFI over user32's keybd_event
// (a thin SendInput wrapper); no native code.
//
// CRITICAL: a global hotkey (e.g. Ctrl+Alt+D) fires while the user still
// physically holds Ctrl/Alt. RegisterHotKey does not release them, so a naive
// injected Ctrl+C arrives as Ctrl+Alt+C (not a copy). We therefore inject
// key-up for every modifier first, then a clean Ctrl+C.

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:fushi/src/lookup/global_lookup_log.dart';
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/lookup/linux_atspi_context.dart';
import 'package:fushi/src/lookup/sentence_extraction.dart';
import 'package:fushi_platform/fushi_channels.dart';

typedef _KeybdEventNative =
    Void Function(Uint8 bVk, Uint8 bScan, Uint32 dwFlags, IntPtr dwExtraInfo);
typedef _KeybdEventDart =
    void Function(int bVk, int bScan, int dwFlags, int dwExtraInfo);

/// 取前台选区**失败**的原因。「没有选中文字」不是失败：那时捕获返回 null。
enum SelectionCaptureFailure {
  /// 剪贴板一直被别的程序占着，存 / 清 / 读都做不成。
  clipboardBusy,

  /// 本机没有取词能力（user32 没装上、runner 没注册通道）。
  unavailable,

  /// 原生取词通道报错。
  native,
}

/// 取前台选区失败。与「没有选中文字」（null）分开，调用方才能给出不同的提示。
/// [cause] 是平台原始异常，只含错误码 / 说明，不含选中的正文。
class SelectionCaptureException implements Exception {
  const SelectionCaptureException(this.failure, [this.cause]);

  final SelectionCaptureFailure failure;
  final Object? cause;

  @override
  String toString() =>
      'SelectionCaptureException(${failure.name}${cause == null ? '' : ': $cause'})';
}

abstract final class SelectionCapture {
  static final DynamicLibrary? _user32 = Platform.isWindows
      ? DynamicLibrary.open('user32.dll')
      : null;
  static final _KeybdEventDart? _keybdEvent = _user32
      ?.lookupFunction<_KeybdEventNative, _KeybdEventDart>('keybd_event');

  // Virtual-key codes.
  static const int _vkShift = 0x10;
  static const int _vkControl = 0x11;
  static const int _vkMenu = 0x12; // Alt
  static const int _vkLWin = 0x5B;
  static const int _vkRWin = 0x5C;
  static const int _vkC = 0x43;
  static const int _keyUp = 0x0002; // KEYEVENTF_KEYUP

  // TODO-1030 M0 — the native UI Automation foreground-selection context
  // channel (Windows: flutter_window.cpp RegisterForegroundSelectionChannel;
  // macOS: AppDelegate.swift foreground_selection channel). A
  // MissingPluginException / any failure falls back to the clipboard capture
  // below.
  static const MethodChannel _foregroundSelectionChannel =
      FushiChannels.foregroundSelection;

  /// 剪贴板捕获的进程内串行闸门（TODO-1066 手柄/鼠标触发）。
  ///
  /// [captureForegroundSelection] 的「存旧剪贴板 → 清空 → 注入 Ctrl+C → 轮询
  /// → 还原」是一段**跨 await 的事务**，而剪贴板是全局单资源。两次重叠会互相
  /// 拆台：A 存下旧值 → A 清空 → **B 存下的是 A 刚清空的空值** → A 注入并读到
  /// 选区 → A 还原 → B 轮询超时 → B 把剪贴板「还原」成空。用户的剪贴板就这么
  /// 没了（同源事故有前科，见 BUG-707 剪贴板回声）。
  ///
  /// 上游的 route 作废机制救不了这里：它只让**已返回**的旧调用在 await 边界
  /// 自杀，而这段事务一旦开始就必须跑完（半途放弃 = 剪贴板停在被清空的状态）。
  /// 所以正确的层是这里——把事务本身串起来，而不是在调用方丢弃触发。
  ///
  /// 串行而非丢弃，是为了不破坏「再按一次总是查当前选区」的既有语义（见
  /// `global_lookup_controller._onHotKeyRouted` 的注释）：后到的那次照常执行，
  /// 只是排在前一次事务之后；它自己的 route 更新，先到的那次结果被上游丢弃。
  static Future<void> _clipboardCaptureGate = Future<void>.value();

  /// 闸门本体。用 Completer 而不是 `_gate = _gate.then(...)`，是为了让**闸门推进
  /// 与本次事务的成败无关**——事务抛异常也必须放行后来者，否则一次失败就永久
  /// 堵死这条路。
  static Future<T?> _runClipboardExclusive<T>(
    Future<T?> Function() body, {
    bool Function()? stillWanted,
  }) async {
    final Completer<void> tail = Completer<void>();
    final Future<void> previous = _clipboardCaptureGate;
    _clipboardCaptureGate = tail.future;
    await previous;
    try {
      if (stillWanted != null && !stillWanted()) {
        glog('capture: superseded while queued — skipped');
        return null;
      }
      return await body();
    } finally {
      tail.complete();
    }
  }

  /// 只给测试：在**同一道闸门**上跑一段任意事务体。
  ///
  /// 存在的理由是 [captureForegroundSelection] 本身在测试里不可调用——它会真的
  /// 注入 Ctrl+C 并改写跑测试这台机器的剪贴板。串行语义又必须有行为测试兜底
  /// （源码守卫看不出 `await previous` 是不是漏了），故把闸门单独暴露出来。
  @visibleForTesting
  static Future<T?> debugRunClipboardExclusive<T>(
    Future<T?> Function() body, {
    bool Function()? stillWanted,
  }) => _runClipboardExclusive<T>(body, stillWanted: stillWanted);

  /// 只给测试：替换 [captureForegroundSelection] 的取词动作（真实动作会对跑测试的
  /// 这台机器注入 Ctrl+C）。
  @visibleForTesting
  static Future<String?> Function()? debugCaptureOverride;

  /// Saves the clipboard, clears it, injects a clean Ctrl+C so the foreground
  /// app copies its current selection, reads it back, then restores the
  /// previous clipboard text. Returns the selected text, or null if nothing was
  /// captured (nothing selected, or the app ignored the copy). Throws
  /// [SelectionCaptureException] when the capture itself could not be done.
  ///
  /// 并发安全：多次重叠调用按到达顺序**串行**执行（见 [_clipboardCaptureGate]）。
  ///
  /// [stillWanted] 在**排队结束、事务开始前**被求值一次：返回 false 表示这次捕获
  /// 在排队期间已被更新的一次触发取代，于是直接返回 null，一次剪贴板操作都不做。
  /// 没有它，手柄连按/侧键抖动会排出一队各自最长 600ms 的事务，用户要等最后一次
  /// 才看到卡片（每一次都真的去动了剪贴板，只是结果被上游丢弃）。
  static Future<String?> captureForegroundSelection({
    bool Function()? stillWanted,
  }) async {
    final Future<String?> Function()? override = debugCaptureOverride;
    if (override != null) return override();
    if (Platform.isMacOS || Platform.isLinux) {
      // macOS: the Runner does the whole transaction natively
      // (SelectionCaptureMac.swift: AX selected text → synthetic ⌘C + pasteboard
      // restore → current pasteboard when Accessibility is not granted). Same
      // serial gate as the Windows path: the pasteboard is one global resource.
      // Linux: the runner reads the primary selection (the highlighted text of
      // whatever app owns it): the compositor's through ext-data-control-v1 on
      // a Wayland desktop, else X11 PRIMARY. No copy is injected and the
      // clipboard is never touched (linux/runner/global_lookup_channel.cc).
      return _runClipboardExclusive<String>(
        _captureForegroundSelectionNative,
        stillWanted: stillWanted,
      );
    }
    if (!Platform.isWindows || _keybdEvent == null) {
      glog(
        'capture: unsupported (windows=${Platform.isWindows} '
        'ffi=${_keybdEvent != null})',
      );
      throw const SelectionCaptureException(
        SelectionCaptureFailure.unavailable,
      );
    }
    return _runClipboardExclusive(
      () => _captureViaClipboard(_injectCleanCopy),
      stillWanted: stillWanted,
    );
  }

  /// [captureForegroundSelection] 的事务体。**只允许经那道闸门调用**——直接调它
  /// 就绕过了串行保证。
  ///
  /// 剪贴板是全局单资源，别的程序随时可能短暂占着它，这时引擎的读写抛
  /// [PlatformException]。轮询里读不到就下一拍再读——源程序正在往里写的那几毫秒
  /// 本来就读不到，旧实现在这里直接抛出，选中了也查不到词，还把用户原来的剪贴板
  /// 丢在被清空的状态（BUG-6296）。一直读不到才算失败。
  static Future<String?> _captureViaClipboard(
    void Function() injectCopy,
  ) async {
    final String? oldText;
    try {
      oldText = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      await Clipboard.setData(const ClipboardData(text: ''));
    } on PlatformException catch (e) {
      throw SelectionCaptureException(SelectionCaptureFailure.clipboardBusy, e);
    }

    injectCopy();

    String? captured;
    PlatformException? readError;
    // Bounded poll: the Windows clipboard update is async and may be briefly
    // locked by the source app (BUG-114: the copying process may still hold
    // the clipboard handle for a few ms). ~600ms ceiling.
    for (int i = 0; i < 24; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      final String? now;
      try {
        now = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        readError = null;
      } on PlatformException catch (e) {
        readError = e;
        continue;
      }
      if (now != null && now.isNotEmpty) {
        captured = now;
        break;
      }
    }
    if (oldText != null && oldText.isNotEmpty && captured != oldText) {
      try {
        await Clipboard.setData(ClipboardData(text: oldText));
      } on PlatformException catch (e) {
        // 选区已经读到（或结论已定），还原失败不改变这次取词的结果，但要留痕。
        glog('capture: clipboard restore FAILED ${e.code}');
      }
    }
    // 隐私：绝不把选中/剪贴板正文写进 glog——只记长度与成功/失败。
    glog(
      'capture: clipboard ok=${captured != null && captured.isNotEmpty} '
      'len=${captured?.length ?? 0} (oldLen=${oldText?.length ?? 0})',
    );
    if (captured == null && readError != null) {
      throw SelectionCaptureException(
        SelectionCaptureFailure.clipboardBusy,
        readError,
      );
    }
    return captured;
  }

  /// 只给测试：用 [injectCopy] 代替真实的 Ctrl+C 注入跑一遍剪贴板事务。
  @visibleForTesting
  static Future<String?> debugCaptureViaClipboard(void Function() injectCopy) =>
      _captureViaClipboard(injectCopy);

  /// TODO-1030 M0 — captures the foreground app's current selection PLUS its
  /// surrounding context (Windows UI Automation and macOS Accessibility/AX via
  /// the native foreground-selection channel; Linux AT-SPI over D-Bus, see
  /// `linux_atspi_context.dart`), then trims it to the one sentence the
  /// selection sits in (Yomitan {sentence}-style). Returns a
  /// [ForegroundSelectionContext] with the selected term, the current sentence
  /// and the term's offset inside it; or null when there is nothing (no
  /// focused text element, empty selection, unsupported platform, the native
  /// channel or the accessibility bus is unavailable) so the caller falls back
  /// to [captureForegroundSelection].
  ///
  /// Windows / macOS off-load the capture to a native worker thread; Linux is
  /// asynchronous D-Bus. Never throws: any error resolves to null (never break
  /// the existing lookup path).
  static Future<ForegroundSelectionContext?> captureForegroundContext({
    int maxExpand = 600,
  }) async {
    if (Platform.isLinux) {
      final Stopwatch watch = Stopwatch()..start();
      final AtspiSelectionContext? ctx = await captureLinuxAtspiContext(
        maxExpand: maxExpand,
        log: glog,
      );
      if (ctx == null) {
        glog(
          'context: AT-SPI miss (elapsedMs=${watch.elapsedMilliseconds}) '
          '— fall back',
        );
        return null;
      }
      return contextFromCapture(
        source: 'AT-SPI',
        contextText: ctx.contextText,
        selStart: ctx.selStart,
        selLen: ctx.selLen,
        elapsedMs: watch.elapsedMilliseconds,
        maxExpand: maxExpand,
      );
    }
    if (!Platform.isWindows && !Platform.isMacOS) {
      glog(
        'context: unsupported (windows=${Platform.isWindows} '
        'macos=${Platform.isMacOS})',
      );
      return null;
    }
    try {
      final Map<Object?, Object?>? reply = await _foregroundSelectionChannel
          .invokeMapMethod<Object?, Object?>(
            'captureContext',
            <String, Object?>{'maxExpand': maxExpand},
          );
      if (reply == null) {
        glog('context: UIA returned null — fall back to clipboard');
        return null;
      }
      return contextFromCapture(
        source: 'UIA',
        contextText: reply['contextText']?.toString() ?? '',
        selStart: (reply['selStart'] as num?)?.toInt() ?? 0,
        selLen: (reply['selLen'] as num?)?.toInt() ?? 0,
        elapsedMs: (reply['elapsedMs'] as num?)?.toInt() ?? -1,
        maxExpand: maxExpand,
      );
    } catch (e) {
      // MissingPluginException (channel not registered) or any native error:
      // fall back to the clipboard capture. Log only the error TYPE.
      glog('context: UIA EXCEPTION ${e.runtimeType} — fall back to clipboard');
      return null;
    }
  }

  /// Turns a captured context buffer (offsets in UTF-16 code units) into the
  /// selected term plus the sentence around it. Null when the buffer is empty
  /// or the offsets do not fit it (the caller then falls back).
  ///
  /// [maxExpand] is the per-side character budget the capture used: it tells
  /// the neighbour-sentence split ([splitCapturedContext]) which buffer edge was
  /// cut mid-text, so a half sentence at that edge is dropped (rf--UcsGta).
  @visibleForTesting
  static ForegroundSelectionContext? contextFromCapture({
    required String source,
    required String contextText,
    required int selStart,
    required int selLen,
    required int elapsedMs,
    int? maxExpand,
  }) {
    if (contextText.isEmpty ||
        selLen <= 0 ||
        selStart < 0 ||
        selStart + selLen > contextText.length) {
      glog(
        'context: $source empty (len=${contextText.length} selLen=$selLen '
        'elapsedMs=$elapsedMs) — fall back',
      );
      return null;
    }
    final String selectedText = contextText.substring(
      selStart,
      selStart + selLen,
    );
    final SentenceExtractionResult sentence = extractSentenceAt(
      contextText,
      selStart,
      selLen,
    );
    // 隐私：绝不记录 contextText / sentence 正文——只记长度、耗时、成功。
    glog(
      'context: $source ok ctxLen=${contextText.length} '
      'selLen=$selLen sentenceLen=${sentence.sentence.length} '
      'elapsedMs=$elapsedMs',
    );
    return ForegroundSelectionContext(
      selectedText: selectedText,
      sentence: sentence.sentence,
      sentenceSelStart: sentence.selStart,
      sentenceSelLen: sentence.selLen,
      sentences: splitCapturedContext(
        contextText: contextText,
        selStart: selStart,
        selLen: selLen,
        maxExpand: maxExpand,
      ),
    );
  }

  /// macOS / Linux body of [captureForegroundSelection] (runs inside the
  /// clipboard gate). Null = nothing selected; a native error throws
  /// [SelectionCaptureException].
  static Future<String?> _captureForegroundSelectionNative() async {
    try {
      final Map<Object?, Object?>? reply = await _foregroundSelectionChannel
          .invokeMapMethod<Object?, Object?>('captureSelection');
      final String text = reply?['text']?.toString() ?? '';
      // 隐私：只记方法/授权/长度，绝不记正文。
      glog(
        'capture(native): method=${reply?['method']} '
        'trusted=${reply?['trusted']} len=${text.length}',
      );
      return text.isEmpty ? null : text;
    } on MissingPluginException catch (e) {
      throw SelectionCaptureException(SelectionCaptureFailure.unavailable, e);
    } on PlatformException catch (e) {
      throw SelectionCaptureException(SelectionCaptureFailure.native, e);
    }
  }

  /// Whether this platform gates cross-app selection capture behind an OS
  /// permission the user must grant (macOS Accessibility / TCC). Drives the
  /// settings-page permission action's visibility.
  static bool get needsAccessibilityTrust => Platform.isMacOS;

  /// macOS only: whether the app is trusted under System Settings > Privacy &
  /// Security > Accessibility (needed to read / copy another app's selection).
  /// Other platforms report true (no such gate). Never prompts.
  static Future<bool> isAccessibilityTrusted() async {
    if (!Platform.isMacOS) return true;
    try {
      return await _foregroundSelectionChannel.invokeMethod<bool>(
            'isAccessibilityTrusted',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// macOS only: shows the system Accessibility prompt / opens the privacy
  /// pane and returns the CURRENT trust state (a grant takes effect once the
  /// user flips the switch; re-query with [isAccessibilityTrusted]). Called
  /// from the settings action and from the first explicit global-lookup
  /// trigger, never during app startup.
  static Future<bool> requestAccessibilityTrust() async {
    if (!Platform.isMacOS) return true;
    try {
      return await _foregroundSelectionChannel.invokeMethod<bool>(
            'requestAccessibilityTrust',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Releases every modifier the user may be holding from the trigger hotkey,
  /// then sends a clean Ctrl+C. Without the releases the injected copy would be
  /// polluted by the still-held Alt/Shift/Win.
  static void _injectCleanCopy() {
    final _KeybdEventDart f = _keybdEvent!;
    // Release anything held.
    f(_vkShift, 0, _keyUp, 0);
    f(_vkMenu, 0, _keyUp, 0);
    f(_vkLWin, 0, _keyUp, 0);
    f(_vkRWin, 0, _keyUp, 0);
    f(_vkControl, 0, _keyUp, 0);
    // Clean Ctrl+C.
    f(_vkControl, 0, 0, 0); // Ctrl down
    f(_vkC, 0, 0, 0); // C down
    f(_vkC, 0, _keyUp, 0); // C up
    f(_vkControl, 0, _keyUp, 0); // Ctrl up
  }
}

/// TODO-1030 M0 — the result of a UIA foreground-selection context capture: the
/// bare selected term plus the sentence it sits in and where the term lands
/// inside that sentence. Pure data (no body text ever logged by the producer).
class ForegroundSelectionContext {
  const ForegroundSelectionContext({
    required this.selectedText,
    required this.sentence,
    required this.sentenceSelStart,
    required this.sentenceSelLen,
    this.sentences,
  });

  /// The originally-selected text (the query for the dictionary lookup).
  final String selectedText;

  /// The current sentence the selection sits in (trimmed). May equal
  /// [selectedText] when the buffer had no sentence delimiters.
  final String sentence;

  /// The selection's start offset within [sentence] (UTF-16 code units).
  final int sentenceSelStart;

  /// The selection's length within [sentence] (UTF-16 code units).
  final int sentenceSelLen;

  /// The whole captured buffer cut into the current sentence plus the complete
  /// sentences around it (rf--UcsGta): feeds the advanced-mining sentence
  /// section's previous / next sentence picker. Null when the split failed.
  final CapturedSentenceContext? sentences;
}
