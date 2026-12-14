import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:path/path.dart' as p;

/// 制卡句子音频的编码格式（拍板 KVaud-OVEf：AnkiWeb 不播 AAC / M4A，要可选 MP3）。
///
/// 这是句子音频「文件名扩展名 ↔ 编码器」的**唯一真相源**：
/// - 产出侧只问它要扩展名（[extension]），不写字面量后缀；
/// - 编码侧只看输出路径的扩展名（[sentenceAudioCodecArgs] → [ofPath]）选编码器，
///   所以「`.mp3` 里装 AAC」这类名实不符写不出来。
///
/// [aac] 是出厂默认（行为与拍板前逐字节一致）：iOS 用 `.m4a`（AnkiMobile 只自动下载
/// 它认得的媒体 URL，裸 `.aac` 被当成文本，BUG-644），桌面 / Android 用 `.aac`（ADTS，
/// BUG-460；作为既有契约保留）。[mp3] 走 LAME（`libmp3lame`）：FFmpeg 没有内置 MP3
/// 编码器，所以它是否可用取决于这台设备的 FFmpeg（统一 FFmpeg 各平台都编入了 LAME，
/// 见 `tool/ffmpeg-unified/capabilities.json`；Linux / 无头服务端用系统或配置指定的
/// ffmpeg，不保证带）。可用性由 [SentenceAudioEncoderSupport] 实测，选了 MP3 但本机
/// 编不了时 [SentenceAudioEncoderSupport.effective] 落回 [aac]。
enum SentenceAudioFormat {
  aac('aac', 'aac'),
  mp3('mp3', 'libmp3lame');

  const SentenceAudioFormat(this.prefValue, this.ffmpegEncoder);

  /// 偏好里存的值（`mining_audio_format`）；改名会让已存的选择失效，不要改。
  final String prefValue;

  /// 这个格式用的 ffmpeg 编码器名（`-c:a`，也是 `ffmpeg -encoders` 里的名字）。
  final String ffmpegEncoder;

  /// 偏好值 → 格式；未知 / 空值 = 出厂默认 [aac]。
  static SentenceAudioFormat fromPref(String? value) {
    for (final SentenceAudioFormat format in values) {
      if (format.prefValue == value) return format;
    }
    return aac;
  }

  /// 本格式在 [isIOS] 平台上的文件扩展名（不带点）。纯函数，便于单测两个平台分支
  /// （测试宿主上 `Platform.isIOS` 恒为 false）。
  String extensionFor({required bool isIOS}) => switch (this) {
    aac => isIOS ? 'm4a' : 'aac',
    mp3 => 'mp3',
  };

  /// 当前运行平台上的扩展名（见 [extensionFor]）。
  String get extension => extensionFor(isIOS: Platform.isIOS);

  /// 按输出文件扩展名认格式：`.mp3` → [mp3]，`.aac` / `.m4a` → [aac]，其他 null。
  static SentenceAudioFormat? ofPath(String path) {
    switch (p.extension(path).toLowerCase()) {
      case '.mp3':
        return mp3;
      case '.aac':
      case '.m4a':
        return aac;
    }
    return null;
  }
}

/// 扩展名为 [extension]（不带点）的句子音频字节能不能首尾相接成一段合法流：ADTS
/// （`.aac`）与 MP3 每帧自带同步字与帧长，多段直接拼起来就是连续音频；MP4 / M4A 有全局
/// `moov` 索引，拼接只会得到废文件。决定「同一句多条语音能不能接成一段」（BUG-1605）。
bool isSelfSynchronizingSentenceAudioExtension(String extension) {
  final String ext = extension.toLowerCase();
  return ext == 'aac' || ext == 'mp3';
}

/// 句子音频编码段：`-c:a <编码器> -ac <声道> -b:a <码率>`，编码器由 [outputPath] 的
/// 扩展名决定（[SentenceAudioFormat.ofPath]；认不出的扩展名按出厂默认 AAC，与拍板前
/// 一致）。所有写句子音频的 ffmpeg 参数构造都经这里，不再各自写 `'-c:a', 'aac'`。
///
/// 采样率不用管：AAC 与 LAME 编码器都声明了支持的采样率表，ffmpeg 会自动重采样到
/// 表里最近的一档（LAME 上限 48 kHz，96 kHz 的源也能编）。
List<String> sentenceAudioCodecArgs({
  required String outputPath,
  required int channels,
  required String bitrate,
}) => <String>[
  '-c:a',
  (SentenceAudioFormat.ofPath(outputPath) ?? SentenceAudioFormat.aac)
      .ffmpegEncoder,
  '-ac',
  '$channels',
  '-b:a',
  bitrate,
];

/// 从 `ffmpeg -encoders` 的输出里取编码器名。表行形如
/// ` A....D libmp3lame           libmp3lame MP3 (MPEG audio layer 3) (codec mp3)`：
/// 前导空白 + 6 位能力标记列 + 名字。表头说明行（` V..... = Video`）的「名字」是 `=`，
/// 被排除。纯函数。
Set<String> parseFfmpegEncoderNames(String output) {
  final RegExp row = RegExp(r'^\s*[VASFXBD.]{6}\s+(\S+)');
  final Set<String> names = <String>{};
  for (final String line in output.split('\n')) {
    final RegExpMatch? m = row.firstMatch(line);
    if (m == null) continue;
    final String name = m.group(1)!;
    if (name == '=') continue;
    names.add(name);
  }
  return names;
}

/// 句子音频格式的偏好键（存 [SentenceAudioFormat.prefValue]；冻结名，改了已存的选择失效）。
const String kMiningAudioFormatPrefKey = 'mining_audio_format';

/// [prefs] 里用户**选**的句子音频格式（没设过 / 未知值 = [SentenceAudioFormat.aac]）。
SentenceAudioFormat miningAudioFormatChoiceOf(PrefStore prefs) {
  final Object? raw = prefs.getPref(kMiningAudioFormatPrefKey);
  return SentenceAudioFormat.fromPref(raw is String ? raw : null);
}

/// [prefs] 在本进程**实际生效**的句子音频格式（[SentenceAudioEncoderSupport.effective]
/// 落实本机编码器）。凡是产出会进卡片 / 本地缓存的音频调用点都只读它，不各自拼。
SentenceAudioFormat miningAudioFormatOf(PrefStore prefs) =>
    SentenceAudioEncoderSupport.instance.effective(
      miningAudioFormatChoiceOf(prefs),
    );

/// 本进程的 ffmpeg 编得出哪些句子音频格式（实测 `ffmpeg -encoders`，不按平台猜）。
///
/// 为什么实测而不按平台写死：Linux / 无头服务端用的是系统或配置指定的 ffmpeg，发行版
/// 一般带 LAME 但不保证；Android 的查词窗进程（`:popup`）与主进程各有一份 ffmpeg 运行
/// 环境。同一个判据（这台、这个进程里的 ffmpeg 有没有 `libmp3lame`）覆盖全部情况。
///
/// 成功的结果按进程缓存（一次探测几十毫秒，编码器表在进程生命周期内不会变）；[refresh]
/// 供设置页重探（用户中途换了 `FUSHI_FFMPEG` 之类）。没探过 / 探测失败时只认 [aac]：
/// 宁可这张卡是 AAC，也不能因为误判可用而让句子音频编码失败、整卡丢音。
class SentenceAudioEncoderSupport {
  SentenceAudioEncoderSupport({FfmpegBackend Function()? backend})
    : _backend = backend ?? resolveFfmpegBackend;

  /// 进程内共享的实例（制卡路径与设置页读同一份结果）。
  static SentenceAudioEncoderSupport instance = SentenceAudioEncoderSupport();

  final FfmpegBackend Function() _backend;
  Set<SentenceAudioFormat>? _available;
  Future<Set<SentenceAudioFormat>>? _inFlight;

  /// 已探明可用的格式；还没探过为 null。
  Set<SentenceAudioFormat>? get available => _available;

  /// 用户选的 [chosen] 在本进程实际生效的格式：可用就用它，否则（不可用 / 还没探明）
  /// 落回出厂默认 [SentenceAudioFormat.aac]。同步，供拼文件名的调用点直接用。
  SentenceAudioFormat effective(SentenceAudioFormat chosen) {
    if (chosen == SentenceAudioFormat.aac) return chosen;
    return (_available?.contains(chosen) ?? false)
        ? chosen
        : SentenceAudioFormat.aac;
  }

  /// 探测（已探过直接返回缓存；并发调用共用一次探测）。
  Future<Set<SentenceAudioFormat>> ensureProbed() {
    final Set<SentenceAudioFormat>? known = _available;
    if (known != null) return Future<Set<SentenceAudioFormat>>.value(known);
    return _inFlight ??= _probe().whenComplete(() => _inFlight = null);
  }

  /// 丢掉缓存重探。
  Future<Set<SentenceAudioFormat>> refresh() {
    _available = null;
    return ensureProbed();
  }

  Future<Set<SentenceAudioFormat>> _probe() async {
    try {
      final FfmpegRunResult query = await _backend().runQuery(const <String>[
        '-hide_banner',
        '-encoders',
      ], const Duration(seconds: 20));
      if (query.isSuccess) {
        final Set<String> encoders = parseFfmpegEncoderNames(query.output);
        return _available = <SentenceAudioFormat>{
          SentenceAudioFormat.aac,
          for (final SentenceAudioFormat format in SentenceAudioFormat.values)
            if (encoders.contains(format.ffmpegEncoder)) format,
        };
      } else {
        engineLog.logDiagnostic(
          'SentenceAudioEncoderSupport',
          'ffmpeg -encoders exited ${query.returnCode}',
        );
      }
    } catch (e) {
      // 没有 ffmpeg（无 ffmpeg 的进程 / 缺插件）是正常降级：只认 AAC。
      engineLog.logDiagnostic('SentenceAudioEncoderSupport', e);
    }
    // 探测失败不进缓存：下次 [ensureProbed] 再探（ffmpeg 运行环境可能稍后才就绪）；
    // 这期间 [effective] 只认 AAC。
    return const <SentenceAudioFormat>{SentenceAudioFormat.aac};
  }
}
