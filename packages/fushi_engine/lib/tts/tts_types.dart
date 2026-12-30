/// TTS 引擎层的值类型：请求、结果、能力、声音、错误。
///
/// 引擎层只认「一段文本进、一个音频文件出」：分句、ruby 读音、阅读器坐标都在调用方
/// 完成，这里不碰正文结构。
library;

/// 合成产物的容器格式。时长探测与播放器 MIME 都按它分派。
enum TtsAudioFormat {
  wav('wav', 'audio/wav'),
  mp3('mp3', 'audio/mpeg');

  const TtsAudioFormat(this.extension, this.mimeType);

  final String extension;
  final String mimeType;

  static TtsAudioFormat? parse(String? raw) {
    for (final TtsAudioFormat f in values) {
      if (f.extension == raw) return f;
    }
    return null;
  }
}

/// 引擎能给出的时间粒度。`sentence` = 只有整段音频时长（调用方一段一句）。
enum TtsTimingGranularity { sentence, word }

/// 引擎静态能力，供设置页标注与调度参数使用。
class TtsCapabilities {
  const TtsCapabilities({
    required this.timing,
    required this.online,
    required this.needsCredential,
    this.maxConcurrency = 1,
    this.maxInputLength = 300,
  });

  final TtsTimingGranularity timing;

  /// 这个引擎一律把正文发到第三方服务器。自建服务不算。判断某份预设在不在线用
  /// `TtsProviderDescriptor.isOnline`，不直接读它。
  final bool online;

  /// 必须填 API key 才能用。
  final bool needsCredential;

  /// 同一时刻最多并发几个合成请求（自建 GPU 服务通常只能 1）。
  final int maxConcurrency;

  /// 单次合成文本上限（UTF-16 码元）。调用方分句时不得超过。
  final int maxInputLength;
}

/// 引擎可用的一个声音（列表展示 + 预设里存 [id]）。
class TtsVoice {
  const TtsVoice({
    required this.id,
    required this.displayName,
    required this.locale,
    this.gender,
    this.attributes = const <String, String>{},
  });

  final String id;
  final String displayName;

  /// BCP-47，如 `ja-JP`。
  final String locale;
  final String? gender;

  /// 引擎自己的附加属性（如 Unsloth Studio 声音的参考文字稿），由
  /// [TtsProviderDescriptor.paramsForPickedOption] 在选中时快照进预设。
  final Map<String, String> attributes;
}

/// 合成产物里的一个词边界：[textOffset]/[textLength] 是相对请求文本的 UTF-16
/// 偏移，[offsetMs] 相对本段音频起点。
class TtsBoundary {
  const TtsBoundary({
    required this.textOffset,
    required this.textLength,
    required this.offsetMs,
    required this.durationMs,
  });

  final int textOffset;
  final int textLength;
  final int offsetMs;
  final int durationMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'o': textOffset,
    'l': textLength,
    't': offsetMs,
    'd': durationMs,
  };

  static TtsBoundary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? o = raw['o'], l = raw['l'], t = raw['t'], d = raw['d'];
    if (o is! int || l is! int || t is! int || d is! int) return null;
    return TtsBoundary(
      textOffset: o,
      textLength: l,
      offsetMs: t,
      durationMs: d,
    );
  }
}

/// 一次合成请求。[params] 是预设里与音色有关的引擎参数（不含凭据）。
class TtsRequest {
  const TtsRequest({
    required this.text,
    required this.outputPath,
    required this.params,
    this.locale = 'ja-JP',
  });

  final String text;

  /// 引擎把音频写到这里（调用方负责原子发布，见 `TtsAudioCache`）。
  final String outputPath;
  final Map<String, Object?> params;
  final String locale;
}

/// 合成产物。
class TtsResult {
  const TtsResult({
    required this.format,
    this.boundaries = const <TtsBoundary>[],
  });

  /// 引擎声称的格式。真实格式与时长由缓存层按内容探测（不信引擎自报）。
  final TtsAudioFormat format;
  final List<TtsBoundary> boundaries;
}

/// 失败的影响范围：只坏这一句，还是坏掉整个任务。
///
/// 每个 [TtsFailureCode] 在声明处必须选一边（构造参数没有默认值），新增失败码时
/// 编译器强制作者表态，不会默认落进「单句失败」。
enum TtsFailureScope {
  /// 只影响这一句：有声书制作可以给这一句写静音占位，继续下一句。
  line,

  /// 影响整个任务（凭据 / 额度 / 套餐 / 参数配置 / 限流 / 用户取消）：继续逐句请求只会
  /// 把后面每一句都变成静音，任务应当立刻停下并提示。
  task,
}

/// 稳定错误码：UI 只按它出文案，日志也只记它，不记响应正文 / 凭据。
enum TtsFailureCode {
  notConfigured(TtsFailureScope.task),
  network(TtsFailureScope.line),
  timeout(TtsFailureScope.line),
  unauthorized(TtsFailureScope.task),

  /// 服务端对整个账号 / IP 限流，不是这一句的问题；按任务的「被限流时」等待或暂停。
  rateLimited(TtsFailureScope.task),
  serverError(TtsFailureScope.line),
  badResponse(TtsFailureScope.line),

  /// 服务端拒绝了这一句（HTTP 400/404/422：文本或参数不被接受）。重试同一句通常无用。
  rejected(TtsFailureScope.line),

  /// 服务端拒绝了请求中的参数（HTTP 400/422 的 `unsupported_parameter` 等）。不重试、不拆句；
  /// 整段开关错配会逐句都挂，必须让任务停下。
  unsupportedParameter(TtsFailureScope.task),

  /// Irodori 官方服务端已是 v5，而声音还按 v4 发请求（v5 拒绝 `caption`）。把声音的
  /// 模型版本改成 v5 才会好：不重试、不拆句。
  irodoriServerNeedsV5(TtsFailureScope.task),

  /// 服务正忙（HTTP 409：本机工作台有别的任务在跑）。稍后重试即可。
  busy(TtsFailureScope.line),

  /// app 托管的本机语音服务（GPT-SoVITS / VOICEVOX 系 / Irodori 服务端或批处理 worker）
  /// 起不来、正在安装或环境要修。每一句都会同样失败，任务停下，提示去它的设置页看日志 /
  /// 修复（BUG-6366）。detail 是原因（`LocalServiceFailure` / 环境问题的名字）。
  localServiceUnavailable(TtsFailureScope.task),

  /// 额度 / 余额用完（HTTP 402，或服务端在正文里标明额度耗尽）：免费额度当月用完、
  /// 账户余额不足。等下个计费周期或充值，重试同一句无用，整本书制作应停下。
  quotaExceeded(TtsFailureScope.task),

  /// 当前套餐不含所选的声音 / 模型 / 输出格式（如免费账户用了声音库里的声音）。额度没用完，
  /// 换一个声音 / 模型或升级套餐即可；整本书用的是同一个声音，任务应停下。
  planRequired(TtsFailureScope.task),
  unsupported(TtsFailureScope.line),

  /// 用户停了任务，不是引擎的失败。
  cancelled(TtsFailureScope.task);

  const TtsFailureCode(this.scope);

  final TtsFailureScope scope;
}

class TtsFailure implements Exception {
  const TtsFailure(this.code, [this.detail])
    : param = null,
      retryAfter = null,
      _transient = null;

  /// 参数不被服务端支持（如 `instructions`），绝不重试或拆句。
  const TtsFailure.unsupportedParameter({this.param, this.detail})
    : code = TtsFailureCode.unsupportedParameter,
      retryAfter = null,
      _transient = false;

  /// 带重试提示的失败：[retryAfter] 来自服务端 `Retry-After`；[transient] 覆盖按
  /// 错误码的默认判定（如「200 但音频为空」归 badResponse，却是服务端偶发）。
  const TtsFailure.withRetry(
    this.code, {
    this.detail,
    this.param,
    this.retryAfter,
    bool? transient,
  }) : _transient = transient;

  final TtsFailureCode code;

  /// 只放可公开的诊断（HTTP 状态码等），绝不放响应正文或密钥。
  final String? detail;

  /// 被服务端指认为不支持的请求参数名（如 `instructions`），仅限安全 ASCII 参数名。
  final String? param;

  /// 服务端要求的最短等待（HTTP `Retry-After`）。
  final Duration? retryAfter;

  final bool? _transient;

  /// 是否是外部服务 / 网络的临时失败（同一请求过一会儿重发多半能成）。
  /// `ttsWithRetry` 只重试这一类；鉴权、文本被拒、未配置、不支持一律否。
  bool get isTransient =>
      _transient ??
      switch (code) {
        TtsFailureCode.network ||
        TtsFailureCode.timeout ||
        TtsFailureCode.rateLimited ||
        TtsFailureCode.serverError ||
        TtsFailureCode.busy => true,
        _ => false,
      };

  @override
  String toString() => detail == null
      ? 'TtsFailure(${code.name})'
      : 'TtsFailure(${code.name}: $detail)';
}

/// 取消令牌：调用方 [cancel] 后，引擎尽快中止并抛 [TtsFailureCode.cancelled]。
class TtsCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final List<void Function()> listeners = List<void Function()>.of(
      _listeners,
    );
    _listeners.clear();
    for (final void Function() l in listeners) {
      l();
    }
  }

  /// 注册取消回调；已取消则立即执行。返回注销函数。
  void Function() onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  void throwIfCancelled() {
    if (_cancelled) throw const TtsFailure(TtsFailureCode.cancelled);
  }
}
