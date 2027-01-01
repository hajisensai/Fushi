import 'dart:async';
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_ffi_view/native_call.dart'
    show NativeFn, NativeEventPort, PostCObjectNative;

import '../fushi_compute_library.dart';

/// 分析引擎事件种类（与 native/fushi_compute/src/music_analysis.rs 的 `EVENT_*` 一致）。
enum FfcManaEventKind {
  /// 出队、开始分析。
  started(1),

  /// 进度：[FfcManaEvent.stage] / [FfcManaEvent.permille]。
  progress(2),

  /// 一步做完、结果文件已更新：[FfcManaEvent.flags]。
  updated(3),

  /// 全部做完：[FfcManaEvent.flags]。
  done(4),

  /// 失败（原因见 [FushiComputeMusicAnalysis.takeLastError]）。
  failed(5),

  /// 取消。
  cancelled(6),

  /// 模型那一步失败、结果留 DSP 的（之后照常 [done]）。
  modelFailed(7),

  /// 加速执行器不行、这个模型改用 CPU（结果不受影响）：[FfcManaEvent.value] = 失败的执行器代码
  /// （同 `FfcUpscaleBackend.code`）。每进程每模型每执行器一次；原因见 [FushiComputeMusicAnalysis.takeLastError]。
  backendFallback(8);

  const FfcManaEventKind(this.code);

  final int code;

  static FfcManaEventKind? fromCode(int code) {
    for (final FfcManaEventKind k in values) {
      if (k.code == code) return k;
    }
    return null;
  }
}

/// 分析步骤（进度事件里带）。
enum FfcManaStage {
  /// DSP：包络 / 退路节拍 / HPSS 鼓点（总跑，几秒）。
  dsp(1),

  /// Beat This! 拍点（模型在时）。
  beats(2),

  /// htdemucs 分轨：鼓点 / 人声（模型在时，CPU 上约为歌长的 1/4）。
  stems(3);

  const FfcManaStage(this.code);

  final int code;

  static FfcManaStage? fromCode(int code) {
    for (final FfcManaStage s in values) {
      if (s.code == code) return s;
    }
    return null;
  }
}

/// 结果文件 flags（与 native `format::FLAG_*` 一致）。
abstract final class FfcManaFlags {
  /// 拍点来自 Beat This!。
  static const int beatsModel = 1 << 0;

  /// 鼓点来自 htdemucs 鼓轨。
  static const int drumsModel = 1 << 1;

  /// 人声来自 htdemucs 人声轨。
  static const int vocalModel = 1 << 2;

  /// 判为没鼓的歌。
  static const int drumless = 1 << 3;

  /// htdemucs 还在分：鼓点 / 人声只覆盖到结果头里的 `stems_until_ms`（之后仍是 DSP 的），文件会继续刷新。
  static const int stemsPartial = 1 << 4;
}

/// 提交标志（与 native `SUBMIT_*` 一致）。
abstract final class FfcManaSubmitFlags {
  /// 插到队头（正在播的那首）。
  static const int urgent = 1;

  /// 做完删掉输入的 PCM 临时文件。
  static const int deleteInput = 2;

  /// 只跑 DSP。
  static const int dspOnly = 4;

  /// 输入是 22.05 kHz 单声道 s16le（默认 44.1 kHz 立体声）；这种输入不跑 htdemucs。
  static const int mono22k = 8;
}

/// 衔接方案的级别（与 native `mix_plan::TIER_*` 一致）。
abstract final class FfcManaMixTier {
  static const int beatmatched = 1;
  static const int bar = 2;
  static const int ownFade = 3;
  static const int trim = 4;

  /// 没有有把握的点：照设置做普通交叉淡入，原因见 [FfcManaMixResult.reason]。
  static const int plain = 5;
}

/// 退回普通交叉淡入的原因（与 native `mix_plan::REASON_*` 一致）。
abstract final class FfcManaMixReason {
  static const int none = 0;

  /// 分析结果不全（旧布局 / 分离还在跑 / 整首静音）。
  static const int incomplete = 1;
  static const int tooShort = 2;
  static const int tooLong = 3;

  /// 分析的时长与播放器报的对不上。
  static const int durationMismatch = 4;

  /// 没有有把握的衔接点。
  static const int noPoint = 5;
}

/// [FushiComputeMusicAnalysis.planTransition] 的结果；时间是各自曲目内的毫秒。
typedef FfcManaMixResult = ({
  int tier,
  int reason,
  int exitMs,
  int entryMs,
  int overlapMs,
  int fadeInMs,
  bool keepTail,
});

final class _MixPlanStruct extends Struct {
  @Uint32()
  external int tier;
  @Uint32()
  external int reason;
  @Uint32()
  external int exitMs;
  @Uint32()
  external int entryMs;
  @Uint32()
  external int overlapMs;
  @Uint32()
  external int fadeInMs;
  @Uint32()
  external int keepTail;
}

/// `ffc_mana_cancel` 的非错误结果（错误码见 `FfiStatus.computeMana*`）。
abstract final class FfcManaCancelResult {
  /// 取消：令牌不认识（已做完 / 从没提交）。
  static const int unknownToken = 1;
}

/// 引擎事件。
class FfcManaEvent {
  const FfcManaEvent(this.kind, this.token, this.value);

  final FfcManaEventKind kind;
  final int token;
  final int value;

  /// [FfcManaEventKind.progress] 的步骤。
  FfcManaStage? get stage => FfcManaStage.fromCode(value >> 16);

  /// [FfcManaEventKind.progress] 的千分比。
  int get permille => value & 0xFFFF;

  /// [FfcManaEventKind.updated] / [FfcManaEventKind.done] 的结果 flags。
  int get flags => value;

  @override
  String toString() => 'FfcManaEvent($kind, $token, $value)';
}

typedef _VersionC = Uint32 Function();
typedef _VersionDart = int Function();
typedef _StartC =
    Int32 Function(Pointer<NativeFunction<PostCObjectNative>>, Int64);
typedef _StartDart =
    int Function(Pointer<NativeFunction<PostCObjectNative>>, int);
typedef _ConfigureC =
    Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Uint32, Uint32);
typedef _ConfigureDart =
    int Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int, int);
typedef _SubmitC = Int32 Function(Uint64, Pointer<Utf8>, Pointer<Utf8>, Uint32);
typedef _SubmitDart = int Function(int, Pointer<Utf8>, Pointer<Utf8>, int);
typedef _CancelC = Int32 Function(Uint64);
typedef _CancelDart = int Function(int);
typedef _AnalyzeC = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Uint32);
typedef _AnalyzeDart = int Function(Pointer<Utf8>, Pointer<Utf8>, int);
typedef _PlanC =
    Int32 Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Uint32,
      Uint32,
      Pointer<_MixPlanStruct>,
    );
typedef _PlanDart =
    int Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      int,
      int,
      Pointer<_MixPlanStruct>,
    );
typedef _LastErrorC = Int32 Function(Pointer<Pointer<Uint8>>, Pointer<Size>);
typedef _LastErrorDart = int Function(Pointer<Pointer<Uint8>>, Pointer<Size>);

/// 整首离线音频分析引擎的 Dart 绑定（native `ffc_mana_*`）。
///
/// 引擎在 Rust 里是进程级单例（工作线程 + 队列 + 可选 ONNX 模型）；这里只发粗粒度命令，事件经一个
/// [NativeEventPort] 回到本 isolate 的 [events]。结果是文件（`.fma`），由调用方整份读进来解析，
/// 逐帧取值不跨 FFI。只应在一个 isolate（UI isolate）里用。
class FushiComputeMusicAnalysis {
  FushiComputeMusicAnalysis._(FushiCompute lib)
    : _lib = lib,
      _formatVersion = NativeFn(
        'ffc_mana_format_version',
        (String s) => lib.library.lookupFunction<_VersionC, _VersionDart>(s),
      ),
      _pipelineVersion = NativeFn(
        'ffc_mana_pipeline_version',
        (String s) => lib.library.lookupFunction<_VersionC, _VersionDart>(s),
      ),
      _start = NativeFn(
        'ffc_mana_start',
        (String s) => lib.library.lookupFunction<_StartC, _StartDart>(s),
      ),
      _configure = NativeFn(
        'ffc_mana_configure',
        (String s) =>
            lib.library.lookupFunction<_ConfigureC, _ConfigureDart>(s),
      ),
      _submit = NativeFn(
        'ffc_mana_submit',
        (String s) => lib.library.lookupFunction<_SubmitC, _SubmitDart>(s),
      ),
      _cancel = NativeFn(
        'ffc_mana_cancel',
        (String s) => lib.library.lookupFunction<_CancelC, _CancelDart>(s),
      ),
      _analyze = NativeFn(
        'ffc_mana_analyze_file',
        (String s) => lib.library.lookupFunction<_AnalyzeC, _AnalyzeDart>(s),
      ),
      _plan = NativeFn(
        'ffc_mana_plan_transition',
        (String s) => lib.library.lookupFunction<_PlanC, _PlanDart>(s),
      ),
      _lastError = NativeFn(
        'ffc_mana_last_error',
        (String s) =>
            lib.library.lookupFunction<_LastErrorC, _LastErrorDart>(s),
      );

  final FushiCompute _lib;
  final NativeFn<_VersionDart> _formatVersion;
  final NativeFn<_VersionDart> _pipelineVersion;
  final NativeFn<_StartDart> _start;
  final NativeFn<_ConfigureDart> _configure;
  final NativeFn<_SubmitDart> _submit;
  final NativeFn<_CancelDart> _cancel;
  final NativeFn<_AnalyzeDart> _analyze;
  final NativeFn<_PlanDart> _plan;
  final NativeFn<_LastErrorDart> _lastError;

  static FushiComputeMusicAnalysis? _instance;

  /// 默认库上的绑定。库不可用或缺符号抛 [NativeLibraryUnavailableError]。
  static FushiComputeMusicAnalysis get instance =>
      _instance ??= _bind(FushiCompute.require());

  static FushiComputeMusicAnalysis _bind(FushiCompute lib) {
    try {
      return FushiComputeMusicAnalysis._(lib);
    } on ArgumentError catch (e) {
      throw lib.missingSymbols('music_analysis', e.message ?? e);
    }
  }

  final StreamController<FfcManaEvent> _events =
      StreamController<FfcManaEvent>.broadcast();

  // 进程级引擎的事件端口：建一次、永不关闭（Rust 工作线程随时可能发事件）。本 isolate 没了时
  // 发过来的事件只是丢掉，不会像 NativeCallable 那样让进程 abort（BUG-5413）。
  NativeEventPort? _port;

  /// 引擎事件（广播）。
  Stream<FfcManaEvent> get events => _events.stream;

  void _onEvent(List<int> message) {
    if (message.length != 3) return;
    final FfcManaEventKind? k = FfcManaEventKind.fromCode(message[0]);
    if (k != null) _events.add(FfcManaEvent(k, message[1], message[2]));
  }

  /// 结果文件布局版本（Dart 解析器据此拒读不认识的文件）。
  int get formatVersion => _formatVersion.fn();

  /// 分析算法版本（缓存失效判据）。
  int get pipelineVersion => _pipelineVersion.fn();

  /// 启动引擎（幂等；事件改发到本 isolate）。成功返回 null，失败返回带 `ffc_last_error` 原因的失败。
  NativeCallException? start() {
    final NativeEventPort port = _port ??= NativeEventPort(_onEvent);
    return _lib.calls.failure(_start, (f) => f(port.post, port.nativePort));
  }

  /// 配置可选模型（null = 不用）。有模型时接上 [ortPath] 那份 onnxruntime（null = 从本进程符号找，Apple）；
  /// 接不上返回 `status` 为 [FfiStatus.computeManaRuntimeUnavailable] 的失败，引擎只跑 DSP。成功返回 null。
  ///
  /// [backend] 与超分同一套代码（`FfcUpscaleBackend.code`：0 CPU / 1 DirectML / 2 CoreML / 3 XNNPACK）：
  /// 这份 ORT 里没有就静默用 CPU；建会话或跑模型失败就退回 CPU 并发一次 [FfcManaEventKind.backendFallback]。
  NativeCallException? configure({
    required String? ortPath,
    required String? beatThisModel,
    required String? htdemucsModel,
    required int threads,
    int backend = 0,
  }) => using(
    (Arena arena) => _lib.calls.failure(
      _configure,
      (f) => f(
        ortPath == null ? nullptr : ortPath.toNativeUtf8(allocator: arena),
        beatThisModel == null
            ? nullptr
            : beatThisModel.toNativeUtf8(allocator: arena),
        htdemucsModel == null
            ? nullptr
            : htdemucsModel.toNativeUtf8(allocator: arena),
        threads < 1 ? 1 : threads,
        backend,
      ),
    ),
  );

  /// 提交一首（[pcmPath] 是 44.1 kHz 立体声 s16le raw，带 [FfcManaSubmitFlags.mono22k] 时是 22.05 kHz 单声道；结果写 [outPath]）。之后必有一个带 [token] 的
  /// done / failed / cancelled 事件。成功返回 null，失败返回带 `ffc_last_error` 原因的失败（不会再有事件）。
  NativeCallException? submit({
    required int token,
    required String pcmPath,
    required String outPath,
    int flags = 0,
  }) => using(
    (Arena arena) => _lib.calls.failure(
      _submit,
      (f) => f(
        token,
        pcmPath.toNativeUtf8(allocator: arena),
        outPath.toNativeUtf8(allocator: arena),
        flags,
      ),
    ),
  );

  /// 取消（排队的立即发 cancelled；在跑的到下一个检查点停）。不认识的令牌返回
  /// [FfcManaCancelResult.unknownToken]；失败抛 [NativeCallException]。
  int cancel(int token) => _lib.calls.check(_cancel, (f) => f(token));

  /// 同步分析（不进队列、不发事件，用当前模型配置）：后台 isolate / 无头 / 测试用。成功返回 null，失败
  /// 返回带 `ffc_last_error` 原因的失败。
  NativeCallException? analyzeFileSync({
    required String pcmPath,
    required String outPath,
    int flags = 0,
  }) => using(
    (Arena arena) => _lib.calls.failure(
      _analyze,
      (f) => f(
        pcmPath.toNativeUtf8(allocator: arena),
        outPath.toNativeUtf8(allocator: arena),
        flags,
      ),
    ),
  );

  /// 两首歌之间的衔接方案：读两份 `.fma`（几百 KB）并选点，毫秒级；不在 UI isolate 上调。
  ///
  /// [fromDurationMs] = 播放器报的前一首时长（0 = 不核对）；[fallbackMs] = 设置里的交叉淡入长度。结果文件
  /// 读不了抛 [NativeCallException]。
  FfcManaMixResult planTransition({
    required String fromPath,
    required String toPath,
    required int fromDurationMs,
    required int fallbackMs,
  }) => using((Arena arena) {
    final Pointer<_MixPlanStruct> out = arena<_MixPlanStruct>();
    _lib.calls.check(
      _plan,
      (f) => f(
        fromPath.toNativeUtf8(allocator: arena),
        toPath.toNativeUtf8(allocator: arena),
        fromDurationMs,
        fallbackMs,
        out,
      ),
    );
    final _MixPlanStruct p = out.ref;
    return (
      tier: p.tier,
      reason: p.reason,
      exitMs: p.exitMs,
      entryMs: p.entryMs,
      overlapMs: p.overlapMs,
      fadeInMs: p.fadeInMs,
      keepTail: p.keepTail != 0,
    );
  });

  /// 引擎最近一条错误。
  String? takeLastError() {
    final Pointer<Pointer<Uint8>> outPtr = malloc<Pointer<Uint8>>();
    final Pointer<Size> outLen = malloc<Size>();
    try {
      _lib.calls.check(_lastError, (f) => f(outPtr, outLen));
      final Pointer<Uint8> data = outPtr.value;
      final int n = outLen.value;
      try {
        return n == 0
            ? null
            : utf8.decode(data.asTypedListOutOfLine(n), allowMalformed: true);
      } finally {
        _lib.freeBytes(data, n);
      }
    } finally {
      malloc.free(outPtr);
      malloc.free(outLen);
    }
  }
}
