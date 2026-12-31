// 官网（fushi.moe）预览 / 更新视频的录制件：找到本测试自己的 Flutter 主窗口，用 ffmpeg 的
// gfxcapture（Windows Graphics Capture，按窗口句柄）录它的客户区，在 app 根 Overlay 上画一枚假指针。
//
// 为什么录窗口而不是 captureFlutterFrame：查词弹窗是 WebView2 纹理，
// OffsetLayer.toImage 抓不到（见 helpers/observe_capture.dart）。WGC 拿的是
// DWM 合成后的真像素，弹窗 / 对话框 / 视频纹理都在里面。
//
// 为什么不录桌面（ddagrab）：那要把窗口置顶停在屏上、不能被挡，录制期间用户没法用电脑，
// 窗口不在预期位置时还会把用户桌面录进去。按句柄录只会有这个窗口；窗口经
// FUSHI_TEST_CLOAKED 在屏内隐形（停屏外会被 DWM 裁成黑帧，实测），全程不占桌面。
//
// 为什么指针是画出来的：用户拍板录制时不动真鼠标（2026-10-27），capture_cursor=0，
// 指针由 [SitePreviewCursor] 画在 app 自己的根 Overlay 最上层，与画面天然同步。
import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// 被录的窗口：句柄 + 客户区物理像素尺寸。
@immutable
class RecordingWindow {
  const RecordingWindow(this.hwnd, this.width, this.height);

  final int hwnd;
  final int width;
  final int height;

  @override
  String toString() => 'hwnd=$hwnd ${width}x$height';
}

typedef _FindWindowExNative =
    IntPtr Function(
      IntPtr parent,
      IntPtr after,
      Pointer<Utf16> cls,
      Pointer<Utf16> title,
    );
typedef _FindWindowExDart =
    int Function(
      int parent,
      int after,
      Pointer<Utf16> cls,
      Pointer<Utf16> title,
    );
typedef _GetPidNative = Uint32 Function(IntPtr hwnd, Pointer<Uint32> pid);
typedef _GetPidDart = int Function(int hwnd, Pointer<Uint32> pid);
typedef _RectNative = Int32 Function(IntPtr hwnd, Pointer<Int32> rect);
typedef _RectDart = int Function(int hwnd, Pointer<Int32> rect);
typedef _IsVisibleNative = Int32 Function(IntPtr hwnd);
typedef _IsVisibleDart = int Function(int hwnd);

/// 本进程可见的 `FLUTTER_RUNNER_WIN32_WINDOW` 主窗口。
///
/// 只认类名为 FLUTTER_RUNNER_WIN32_WINDOW 且属于本进程的可见窗口——同类名的还有
/// 用户自己开着的安装版 / 热重载实例，按进程号筛掉。找不到返回 null。
RecordingWindow? findOwnMainWindow() {
  if (!Platform.isWindows) return null;
  final DynamicLibrary user32 = DynamicLibrary.open('user32.dll');
  final _FindWindowExDart findWindowEx = user32
      .lookupFunction<_FindWindowExNative, _FindWindowExDart>('FindWindowExW');
  final _GetPidDart getPid = user32.lookupFunction<_GetPidNative, _GetPidDart>(
    'GetWindowThreadProcessId',
  );
  final _RectDart getClientRect = user32.lookupFunction<_RectNative, _RectDart>(
    'GetClientRect',
  );
  final _IsVisibleDart isVisible = user32
      .lookupFunction<_IsVisibleNative, _IsVisibleDart>('IsWindowVisible');

  final Pointer<Utf16> cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  final Pointer<Uint32> pidOut = calloc<Uint32>();
  final Pointer<Int32> rect = calloc<Int32>(4);
  try {
    int hwnd = 0;
    while (true) {
      hwnd = findWindowEx(0, hwnd, cls, nullptr);
      if (hwnd == 0) return null;
      getPid(hwnd, pidOut);
      if (pidOut.value != pid || isVisible(hwnd) == 0) continue;
      if (getClientRect(hwnd, rect) == 0) continue;
      return RecordingWindow(hwnd, rect[2] - rect[0], rect[3] - rect[1]);
    }
  } finally {
    calloc.free(cls);
    calloc.free(pidOut);
    calloc.free(rect);
  }
}

/// 录制用的 ffmpeg（要带 gfxcapture，即 8.1 以上）与编码器，由
/// tool/site_previews/record_site_previews.ps1 核对过再传进来。
const String _kFfmpeg = String.fromEnvironment(
  'SITE_PREVIEW_FFMPEG',
  defaultValue: 'ffmpeg',
);
const String _kEncoder = String.fromEnvironment(
  'SITE_PREVIEW_ENCODER',
  defaultValue: 'nvenc',
);

/// 一段窗口录屏。[stop] 经 stdin 发 `q` 让 ffmpeg 正常收尾（写完 moov）。
///
/// 产物是**变帧率**的：WGC 只在窗口出新画面时给一帧，时间戳是真实时刻。后期按
/// [durationMs] 补齐末尾静止段并重采样成定帧率（tool/site_previews/postprocess.dart）。
class SitePreviewRecording {
  SitePreviewRecording._(this._process, this.output, this._log);

  final Process _process;
  final File output;
  final StringBuffer _log;

  /// 录屏第一帧对应的墙钟时刻；场景时间线（剪辑点、音轨对齐）以它为零点。
  ///
  /// 由滤镜图在第一帧经过时打印墙钟（`print(time(0))`），不靠「发命令的时刻」或
  /// 编码进度反推：那两种都会差出启动 / 编码延迟，剪辑点整体错位。
  late final DateTime startedAt;

  /// 停录那一刻相对第一帧的毫秒数。画面静止时文件会短于它。
  int durationMs = 0;

  /// 开录 [window]。编码近无损（后期再缩放 / 压缩）。
  static Future<SitePreviewRecording> start({
    required RecordingWindow window,
    required File output,
  }) async {
    await output.parent.create(recursive: true);
    final StringBuffer log = StringBuffer();
    final Process process = await Process.start(_kFfmpeg, <String>[
      '-hide_banner',
      '-y',
      '-f',
      'lavfi',
      '-i',
      // max_framerate 是两帧最小间隔的节流，设成 60 会和 vsync 错拍、实得 40 帧上下；
      // 放开上限，由后期重采样。宽高向下取偶（yuv420p 要求）。
      'gfxcapture=hwnd=${window.hwnd}:capture_cursor=0:capture_border=0'
          ':display_border=0:max_framerate=240:width=-2:height=-2'
          ",setpts='if(eq(N,0),0*print(time(0)),0)+PTS-STARTPTS'"
          '${_kEncoder == 'nvenc' ? '' : ',hwdownload,format=bgra'}',
      ...switch (_kEncoder) {
        'nvenc' => const <String>[
          '-c:v', 'h264_nvenc', '-preset', 'p4', //
          '-rc', 'constqp', '-qp', '14', '-bf', '0',
        ],
        'x264' => const <String>[
          '-c:v', 'libx264', '-preset', 'ultrafast', //
          '-crf', '12', '-pix_fmt', 'yuv420p',
        ],
        _ => throw ArgumentError.value(_kEncoder, 'SITE_PREVIEW_ENCODER'),
      },
      '-fps_mode',
      'passthrough',
      output.path,
    ]);
    final SitePreviewRecording rec = SitePreviewRecording._(
      process,
      output,
      log,
    );
    final RegExp firstFrame = RegExp(r'\[Eval @ [^\]]*\]\s*(\d{9,}\.\d+)\s');
    final Completer<DateTime> anchor = Completer<DateTime>();
    process.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((
      String s,
    ) {
      log.write(s);
      if (anchor.isCompleted) return;
      final RegExpMatch? m = firstFrame.firstMatch(log.toString());
      if (m == null) return;
      anchor.complete(
        DateTime.fromMicrosecondsSinceEpoch(
          (double.parse(m.group(1)!) * 1000000).round(),
        ),
      );
    });
    process.stdout.drain<void>().ignore();
    try {
      rec.startedAt = await anchor.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      process.kill();
      throw StateError('gfxcapture 10 秒内没有出帧（$window）：$log');
    }
    // 场景半路失败也要写完 moov：失败现场的录像是最直接的证据。
    addTearDown(rec.stop);
    debugPrint('[site-preview] recording ${output.path} $window');
    return rec;
  }

  /// 停录并等 ffmpeg 退出；返回退出码（0 = 文件完整）。
  /// 可重复调用（正常收尾之后 tearDown 再调一次是空操作）。
  Future<int> stop() => _stopped ??= _stop();

  Future<int>? _stopped;

  Future<int> _stop() async {
    durationMs = DateTime.now().difference(startedAt).inMilliseconds;
    _process.stdin.write('q');
    await _process.stdin.flush();
    await _process.stdin.close();
    final int code = await _process.exitCode.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        _process.kill();
        return -1;
      },
    );
    if (code != 0) {
      debugPrint('[site-preview] ffmpeg exit=$code\n$_log');
    }
    return code;
  }
}

/// 画在根 Overlay 最上层的假指针。弹窗 / 对话框也是后插入的 Overlay 条目，
/// 每次动作前 [raise] 一次，指针始终压在它们上面。
class SitePreviewCursor {
  SitePreviewCursor._(this._overlay);

  final OverlayState _overlay;
  bool _inserted = false;
  final ValueNotifier<Offset> _position = ValueNotifier<Offset>(Offset.zero);
  final ValueNotifier<double> _press = ValueNotifier<double>(0);
  final ValueNotifier<bool> _visible = ValueNotifier<bool>(false);
  late final OverlayEntry _entry = OverlayEntry(
    builder: (BuildContext context) => IgnorePointer(
      child: ValueListenableBuilder<bool>(
        valueListenable: _visible,
        builder: (BuildContext context, bool visible, Widget? child) =>
            visible ? child! : const SizedBox.shrink(),
        child: AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[_position, _press]),
          builder: (BuildContext context, Widget? child) => CustomPaint(
            size: Size.infinite,
            // 位置记的是全局坐标；Overlay 不一定贴着窗口左上（app 自绘标题栏下方才是
            // Navigator），界面缩放时 Overlay 还整个被放大；画之前换回 Overlay 自己的
            // 坐标，否则指针偏一个标题栏高、或按缩放倍数跑偏。
            painter: _CursorPainter(_toOverlay(_position.value), _press.value),
          ),
        ),
      ),
    ),
  );

  static SitePreviewCursor attach(WidgetTester tester) {
    final OverlayState overlay = tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .overlay!;
    final SitePreviewCursor cursor = SitePreviewCursor._(overlay);
    overlay.insert(cursor._entry);
    cursor._inserted = true;
    return cursor;
  }

  /// 位置（全局逻辑坐标）。
  Offset get position => _position.value;

  Offset _toOverlay(Offset global) {
    final RenderObject? box = _overlay.context.findRenderObject();
    return box is RenderBox && box.hasSize ? box.globalToLocal(global) : global;
  }

  /// 把指针条目挪回最上层（新弹出的弹窗 / 路由会压住它）。
  void raise() {
    // entry.mounted 要到下一帧才变真，刚插入就再挪会撞「已在 Overlay 里」，按自己的账判断。
    if (_inserted) _entry.remove();
    _overlay.insert(_entry);
    _inserted = true;
  }

  void show(Offset at) {
    _position.value = at;
    _visible.value = true;
    raise();
  }

  void hide() => _visible.value = false;

  /// 以缓动曲线把指针在 [duration] 内移到 [target]（真实时间，逐帧 pump）。
  Future<void> moveTo(
    WidgetTester tester,
    Offset target, {
    Duration duration = const Duration(milliseconds: 650),
  }) async {
    raise();
    final Offset from = _position.value;
    final Stopwatch sw = Stopwatch()..start();
    while (sw.elapsed < duration) {
      final double t = Curves.easeInOutCubic.transform(
        sw.elapsedMicroseconds / duration.inMicroseconds,
      );
      _position.value = Offset.lerp(from, target, t)!;
      await tester.pump(const Duration(milliseconds: 16));
    }
    _position.value = target;
    await tester.pump(const Duration(milliseconds: 16));
  }

  /// 按下-抬起的视觉反馈（指针缩一下 + 一圈涟漪）。[onDown] 在按下那一刻执行真动作。
  Future<void> click(
    WidgetTester tester, {
    Future<void> Function()? onDown,
  }) async {
    raise();
    final Stopwatch sw = Stopwatch()..start();
    bool fired = false;
    const Duration total = Duration(milliseconds: 420);
    while (sw.elapsed < total) {
      final double t = sw.elapsedMicroseconds / total.inMicroseconds;
      _press.value = t;
      if (!fired && t >= 0.25) {
        fired = true;
        if (onDown != null) await onDown();
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    if (!fired && onDown != null) await onDown();
    _press.value = 0;
    await tester.pump(const Duration(milliseconds: 16));
  }

  /// 按住拖到 [target]：全程呈按下态（略缩），逐帧把这一帧的位移交给 [onDelta]
  /// （喂给控件自己的拖动回调，与真指针拖动同一条连续路径）。
  Future<void> drag(
    WidgetTester tester,
    Offset target, {
    required void Function(Offset delta) onDelta,
    Duration duration = const Duration(milliseconds: 1200),
  }) async {
    raise();
    final Offset from = _position.value;
    _press.value = 0.3;
    final Stopwatch sw = Stopwatch()..start();
    Offset last = from;
    while (true) {
      final double t = math.min(
        1,
        sw.elapsedMicroseconds / duration.inMicroseconds,
      );
      final Offset at = Offset.lerp(
        from,
        target,
        Curves.easeInOutCubic.transform(t),
      )!;
      _position.value = at;
      if (at != last) onDelta(at - last);
      last = at;
      await tester.pump(const Duration(milliseconds: 16));
      if (t >= 1) break;
    }
    _press.value = 0;
    await tester.pump(const Duration(milliseconds: 16));
  }

  void dispose() {
    if (_inserted) _entry.remove();
    _inserted = false;
  }
}

class _CursorPainter extends CustomPainter {
  _CursorPainter(this.at, this.press);

  final Offset at;

  /// 0 = 未按；(0,1) = 一次点击的进度。
  final double press;

  @override
  void paint(Canvas canvas, Size size) {
    if (press > 0) {
      final double r = 10 + 34 * press;
      canvas.drawCircle(
        at,
        r,
        Paint()
          ..color = const Color(0xFF3B82F6).withValues(alpha: 0.6 * (1 - press))
          ..style = PaintingStyle.fill,
      );
    }
    // 标准箭头指针（Windows 外形），按下时略缩。
    final double s = press > 0 && press < 0.5 ? 0.88 : 1.0;
    final Path arrow = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 17)
      ..lineTo(4.2, 13.2)
      ..lineTo(7.2, 20)
      ..lineTo(10, 18.8)
      ..lineTo(7.1, 12.2)
      ..lineTo(12.6, 12.2)
      ..close();
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.scale(s * 1.6); // 比系统指针大：成片缩到手机上也要看得见点了哪
    canvas.drawPath(
      arrow.shift(const Offset(0.6, 1.2)),
      Paint()
        ..color = const Color(0x55000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6),
    );
    canvas.drawPath(arrow, Paint()..color = const Color(0xFFFFFFFF));
    canvas.drawPath(
      arrow,
      Paint()
        ..color = const Color(0xFF111111)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CursorPainter old) => old.at != at || old.press != press;
}

/// 场景时间线：记下每条需要后期混进成片的音频（录屏本身无声），
/// 写成 JSON 给 tool/site_previews/postprocess 读。
class SitePreviewTimeline {
  SitePreviewTimeline(this.recording);

  final SitePreviewRecording recording;
  final List<Map<String, Object>> audio = <Map<String, Object>>[];

  /// 后期参数（posterMs / trimStartMs / trimEndMs），原样写进 JSON。
  final Map<String, Object> extra = <String, Object>{};

  /// 从现在起，成片里播放 [file] 的 [fromMs] 起 [durationMs] 长的一段。
  void playAudio(String file, {int fromMs = 0, int? durationMs}) {
    audio.add(<String, Object>{
      'atMs': DateTime.now().difference(recording.startedAt).inMilliseconds,
      'file': file,
      'fromMs': fromMs,
      if (durationMs != null) 'durationMs': durationMs,
    });
  }

  /// 此刻在画面 [at] 处（0～1，相对窗口）点了 [word] 查词。后期把这三样写进成片文件，
  /// 更新视频核对飞出来的立体字与录像里查的是不是同一个词、点击圈对没对准。
  void markLookup(String word, Offset at) {
    extra['lookup'] = <String, Object>{
      'word': word,
      'atMs': DateTime.now().difference(recording.startedAt).inMilliseconds,
      'x': at.dx,
      'y': at.dy,
    };
  }

  /// 后期剪掉录制时间轴上 [fromMs, toMs) 这段（画面与混音同步剪）。
  void cut(int fromMs, int toMs) {
    if (toMs <= fromMs) return;
    final List<Object> cuts = (extra['cuts'] as List<Object>?) ?? <Object>[];
    cuts.add(<int>[fromMs, toMs]);
    extra['cuts'] = cuts;
  }

  /// 截断最后一条仍在播放的音频到此刻（例如查词时视频暂停）。
  void stopAudio() {
    if (audio.isEmpty) return;
    final Map<String, Object> last = audio.last;
    final int now = DateTime.now()
        .difference(recording.startedAt)
        .inMilliseconds;
    final int at = last['atMs']! as int;
    final int? dur = last['durationMs'] as int?;
    if (dur == null || at + dur > now) last['durationMs'] = now - at;
  }

  Future<void> write(File file) => file.writeAsString(
    const JsonEncoder.withIndent('  ').convert(<String, Object>{
      'video': recording.output.path,
      'durationMs': recording.durationMs,
      'audio': audio,
      ...extra,
    }),
  );
}
