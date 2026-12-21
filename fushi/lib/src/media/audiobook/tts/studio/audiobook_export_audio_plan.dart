/// M4B 导出的「音频怎么进 M4B」判定：直接 `-c copy` 拼接、先重新编码再拼接、或
/// 做不到。纯函数，导出管线（`tts_audiobook_export.dart`）与界面都只认这一处的结论。
///
/// `-c copy` 经 concat 解封装器拼接时，ffmpeg 只按**第一个文件**的流参数（编码、
/// 采样率、声道、编码器配置 extradata）建输出轨，后面的文件原样搬包、不做任何
/// 检查：参数不一致时 ffmpeg 照样退出 0，写出来的 M4B 从第二个文件起解不出来
/// （BUG-6016：两个 ALAC 文件一个 16 bit 一个 24 bit，旧签名只比编码 / 采样率 /
/// 声道，判成一致）。所以「能拷贝」要求所有文件在下面每一项上都相同：
/// - 编码名（`mp4` 封装器收下的全部编码，见 [kAudiobookM4bCopyCodecs]）；
/// - 编码限定（`ffmpeg -i` 编码名后的括号：AAC 的 LC / HE-AAC / HE-AACv2 决定
///   解码器配置，混在一起同样解坏）；
/// - 采样格式（ALAC / FLAC 的位深在这里：`s16p` 与 `s32p (24 bit)`）；
/// - 采样率、声道布局。
///
/// 不满足就整本重新编码成 AAC-LC：每个源文件用**它自己的解码器**解出来（不能
/// 经 concat 解封装器解——那样后面的文件会被喂给第一个文件的解码器），统一到
/// [AudiobookReencodeTarget]（取自源文件：最高采样率、有立体声源就立体声），
/// 再走与拷贝完全相同的封装路径（章节 / 封面 / 元数据 / 字幕不分叉）。
library;

/// 一个音频文件第一条音频流的参数（来自 `ffmpeg -i` 的 `Stream … Audio:` 行）。
class AudiobookAudioStreamParams {
  const AudiobookAudioStreamParams({
    required this.codec,
    required this.qualifier,
    required this.sampleRate,
    required this.channelLayout,
    required this.sampleFormat,
  });

  /// 编码名（`aac` / `mp3` / `alac` / `pcm_s16le` …）。
  final String codec;

  /// 编码名后第一个不是编码标签（`mp4a / 0x…`）的括号内容：AAC 是档次（`LC` /
  /// `HE-AAC` / `HE-AACv2`），部分编码是解码器名（`mp3float`，同编码恒相同）。
  /// 没有为 null。
  final String? qualifier;

  final int sampleRate;

  /// 声道布局原文（`mono` / `stereo` / `5.1(side)` / `2 channels` …）。
  final String channelLayout;

  /// 采样格式原文，含位深注记（`fltp` / `s16p` / `s32p (24 bit)`）；没有为 null。
  final String? sampleFormat;

  /// 单声道（布局 `mono`，或未知布局的 `1 channels`）。
  bool get isMono => channelLayout == 'mono' || channelLayout == '1 channels';

  @override
  String toString() =>
      '$codec${qualifier == null ? '' : ' ($qualifier)'} '
      '$sampleRate Hz $channelLayout${sampleFormat == null ? '' : ' $sampleFormat'}';
}

/// 解析 `ffmpeg -i` 输出里第一条音频流的参数；没有音频流（或行里缺采样率 /
/// 声道）返回 null。行形如
/// `Stream #0:0[0x1](und): Audio: aac (LC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 127 kb/s (default)`、
/// `Stream #0:0: Audio: mp3 (mp3float), 44100 Hz, stereo, fltp, 128 kb/s`、
/// `Stream #0:0[0x1](und): Audio: alac (alac / 0x63616C61), 44100 Hz, stereo, s32p (24 bit), 850 kb/s`。
AudiobookAudioStreamParams? parseFfmpegAudioStreamParams(String output) {
  final RegExpMatch? m = RegExp(
    r'Stream #\d+:\d+[^:\n]*:\s*Audio:\s*([A-Za-z0-9_]+)((?:\s*\([^)\n]*\))*)'
    r'\s*,\s*(\d+) Hz,\s*([^,\n]+)(?:,\s*([^,\n]+))?',
  ).firstMatch(output);
  if (m == null) return null;
  String? qualifier;
  for (final RegExpMatch q in RegExp(
    r'\(([^)\n]*)\)',
  ).allMatches(m.group(2) ?? '')) {
    final String inner = q.group(1)!.trim();
    // 编码标签（`mp4a / 0x6134706D`、`[1][0][0][0] / 0x0001`）只说容器里怎么标，
    // 不影响解码参数。
    if (inner.isEmpty || inner.contains(' / 0x')) continue;
    qualifier = inner;
    break;
  }
  final String? format = m.group(5)?.trim();
  return AudiobookAudioStreamParams(
    codec: m.group(1)!,
    qualifier: qualifier,
    sampleRate: int.parse(m.group(3)!),
    channelLayout: m.group(4)!.trim(),
    // 第五列是码率（`128 kb/s`）说明这一行没有采样格式。
    sampleFormat: format == null || format.endsWith('b/s') ? null : format,
  );
}

/// 能原样（`-c copy`）拷进 M4B 的编码：统一 FFmpeg（`tool/ffmpeg-unified/recipe.env`
/// 钉的 n9.0.1）的 `mp4` 封装器按标准方式收下的**全部**音频编码，名字与 `ffmpeg -i`
/// 打印的编码名一致。来源是 `libavformat/movenc.c` 的 `codec_mp4_tags`，去掉两类：
/// - `truehd`：封装器要 `-strict experimental` 才肯写（实测 `truehd in MP4 support is
///   experimental`），写出来的文件别的播放器不保证认；
/// - `vorbis`：封装器只能用 gpac 私有的对象类型 0xDD 写（`isom.c`「nonstandard」），
///   不是 MP4 登记过的编码，ffmpeg 之外几乎没有播放器读得出。
/// 其余（WMA / APE / WavPack / TAK / TTA / Musepack / DSD / 8 位 PCM …）`mp4` 封装器
/// 根本没有标签，只能重新编码。表里的编码在本机实测过两文件 concat `-c copy` 进
/// `.m4b` 再完整解码无错（`audiobook_export_audio_plan_test.dart` 的 ffmpeg 实测组）。
///
/// 能拷贝不等于所有播放器都能放：Apple Books / iPod 系只认 [kAudiobookIpodCodecs]，
/// 其余编码封进的 M4B 交给 mpv / VLC / Fushi 自己这类通用播放器。这是用户源文件本来的
/// 编码，不替用户做有损转码。
const Set<String> kAudiobookM4bCopyCodecs = <String>{
  'aac',
  'alac',
  'mp4als',
  'mp3',
  'mp2',
  'ac3',
  'eac3',
  'dts',
  'flac',
  'opus',
  // ISO/IEC 23003-5 整数 / 浮点 PCM（`ipcm` / `fpcm`）。
  'pcm_s16le',
  'pcm_s16be',
  'pcm_s24le',
  'pcm_s24be',
  'pcm_s32le',
  'pcm_s32be',
  'pcm_f32le',
  'pcm_f32be',
  'pcm_f64le',
  'pcm_f64be',
};

/// `ipod` 封装器（Apple 系有声书播放器认的 M4B 品牌）收的音频编码（`movenc.c` 的
/// `codec_ipod_tags`）；其余能拷贝的编码走通用 `mp4` 封装器，扩展名仍是 `.m4b`。
const Set<String> kAudiobookIpodCodecs = <String>{'aac', 'alac', 'ac3'};

/// MP3 进 MP4 的最低采样率：低于它 `mp4` 封装器按标准拒绝（`muxing mp3 at …hz is
/// not standard`，`movenc.c`），只能重新编码。
const int kAudiobookMp4MinMp3SampleRate = 16000;

/// [s] 能不能原样拷进 M4B（编码在 [kAudiobookM4bCopyCodecs] 里，且不是低采样率 MP3）。
bool audiobookStreamCopyableIntoM4b(AudiobookAudioStreamParams s) =>
    kAudiobookM4bCopyCodecs.contains(s.codec) &&
    !(s.codec == 'mp3' && s.sampleRate < kAudiobookMp4MinMp3SampleRate);

/// 只能拷贝不能重新编码时缺的能力名（与 `AudiobookExportCapabilities.missing`
/// 同一口径，导出失败提示里列出来）。
const String kAudiobookAacEncoderCapability = 'aac encoder';

/// 为什么不能直接拷贝。
enum AudiobookReencodeReason {
  aacCompatibility,

  /// 有文件的编码不能放进 M4B（[AudiobookReencodeCause.values] 是这些编码名）。
  codecNotInM4b,

  /// 编码不同。
  mixedCodecs,

  /// 同编码但档次不同（AAC LC / HE-AAC …）。
  mixedQualifiers,

  /// 同编码但采样格式 / 位深不同。
  mixedSampleFormats,

  mixedSampleRates,
  mixedChannelLayouts,
}

/// 一条原因与它涉及的取值（按文件顺序去重，如 `['mp3', 'aac']`、`['22050', '44100']`）。
class AudiobookReencodeCause {
  const AudiobookReencodeCause(this.reason, this.values);

  final AudiobookReencodeReason reason;
  final List<String> values;

  @override
  bool operator ==(Object other) =>
      other is AudiobookReencodeCause &&
      other.reason == reason &&
      _listEquals(other.values, values);

  @override
  int get hashCode => Object.hash(reason, Object.hashAll(values));

  @override
  String toString() => '${reason.name}(${values.join(', ')})';
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// AAC 编码器支持、且有声书播放器普遍认的采样率（升序）。高于 48 kHz 的源降到
/// 48 kHz：再高对有声书没有意义，只是更大。
const List<int> kAudiobookAacSampleRates = <int>[
  8000,
  11025,
  12000,
  16000,
  22050,
  24000,
  32000,
  44100,
  48000,
];

/// 重新编码的目标参数（AAC-LC）。
class AudiobookReencodeTarget {
  const AudiobookReencodeTarget({
    required this.sampleRate,
    required this.channels,
    required this.bitrateKbps,
  });

  /// 由源文件推出：采样率取源里最高的（就近向上取 AAC 标准采样率，最高 48 kHz），
  /// 任何一个源不是单声道就出立体声（多声道源下混到立体声），码率每声道 64 kbps
  /// （单声道 64、立体声 128）——够人声与配乐，不按制作页的单声道人声设置走。
  factory AudiobookReencodeTarget.fromSources(
    List<AudiobookAudioStreamParams> sources,
  ) {
    int maxRate = 0;
    bool stereo = false;
    for (final AudiobookAudioStreamParams s in sources) {
      if (s.sampleRate > maxRate) maxRate = s.sampleRate;
      if (!s.isMono) stereo = true;
    }
    int rate = kAudiobookAacSampleRates.last;
    for (final int r in kAudiobookAacSampleRates) {
      if (r >= maxRate) {
        rate = r;
        break;
      }
    }
    final int channels = stereo ? 2 : 1;
    return AudiobookReencodeTarget(
      sampleRate: rate,
      channels: channels,
      bitrateKbps: 64 * channels,
    );
  }

  final int sampleRate;

  /// 1 或 2。
  final int channels;
  final int bitrateKbps;

  @override
  bool operator ==(Object other) =>
      other is AudiobookReencodeTarget &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.bitrateKbps == bitrateKbps;

  @override
  int get hashCode => Object.hash(sampleRate, channels, bitrateKbps);

  @override
  String toString() => 'aac $sampleRate Hz ${channels}ch ${bitrateKbps}k';
}

/// 判定结果。
sealed class AudiobookExportAudioPlan {
  const AudiobookExportAudioPlan();
}

/// 全部文件参数一致且编码能进 M4B：`-c copy` 拼接。
final class AudiobookExportCopy extends AudiobookExportAudioPlan {
  const AudiobookExportCopy(this.codec);

  final String codec;

  /// `ipod` 封装器收这个编码（[kAudiobookIpodCodecs]）；否则走通用 `mp4`（扩展名
  /// 仍是 `.m4b`）。
  bool get ipodCompatible => kAudiobookIpodCodecs.contains(codec);
}

/// 要先重新编码：[causes] 说明为什么（给用户看），[target] 是统一到的参数。
final class AudiobookExportReencode extends AudiobookExportAudioPlan {
  const AudiobookExportReencode({required this.causes, required this.target});

  final List<AudiobookReencodeCause> causes;
  final AudiobookReencodeTarget target;
}

/// 做不到：[missing] 是本机 ffmpeg 缺的能力（与能力探测同一口径）。
final class AudiobookExportImpossible extends AudiobookExportAudioPlan {
  const AudiobookExportImpossible({
    required this.missing,
    required this.causes,
  });

  final List<String> missing;

  /// 本来要重新编码的原因（排查用）。
  final List<AudiobookReencodeCause> causes;
}

/// 判定 [sources]（按文件顺序，至少一个）怎么进 M4B。[canEncodeAac]：本机 ffmpeg 有
/// `aac` 编码器（统一 FFmpeg 全平台都带，见 `tool/ffmpeg-unified/capabilities.json`；
/// 用户自带的精简 ffmpeg 可能没有）。
AudiobookExportAudioPlan planAudiobookExportAudio({
  required List<AudiobookAudioStreamParams> sources,
  required bool canEncodeAac,
  bool aacCompatibility = false,
}) {
  if (sources.isEmpty) {
    throw ArgumentError.value(sources, 'sources', 'no audio files');
  }
  List<String> distinct(String Function(AudiobookAudioStreamParams s) of) {
    final List<String> out = <String>[];
    for (final AudiobookAudioStreamParams s in sources) {
      final String v = of(s);
      if (!out.contains(v)) out.add(v);
    }
    return out;
  }

  final List<AudiobookReencodeCause> causes = <AudiobookReencodeCause>[];
  final List<String> codecs = distinct(
    (AudiobookAudioStreamParams s) => s.codec,
  );
  if (aacCompatibility && codecs.any((String codec) => codec != 'aac')) {
    causes.add(
      AudiobookReencodeCause(AudiobookReencodeReason.aacCompatibility, codecs),
    );
  }
  final List<String> foreign = <String>[];
  for (final AudiobookAudioStreamParams s in sources) {
    if (audiobookStreamCopyableIntoM4b(s)) continue;
    final String label = kAudiobookM4bCopyCodecs.contains(s.codec)
        ? '${s.codec} (${s.sampleRate} Hz)'
        : s.codec;
    if (!foreign.contains(label)) foreign.add(label);
  }
  if (foreign.isNotEmpty) {
    causes.add(
      AudiobookReencodeCause(AudiobookReencodeReason.codecNotInM4b, foreign),
    );
  }
  if (codecs.length > 1) {
    causes.add(
      AudiobookReencodeCause(AudiobookReencodeReason.mixedCodecs, codecs),
    );
  } else {
    // 编码相同时才比档次 / 采样格式：编码不同已经必须重新编码，再列这两项只是噪音。
    final List<String> qualifiers = distinct(
      (AudiobookAudioStreamParams s) => s.qualifier ?? '-',
    );
    if (qualifiers.length > 1) {
      causes.add(
        AudiobookReencodeCause(
          AudiobookReencodeReason.mixedQualifiers,
          qualifiers,
        ),
      );
    }
    final List<String> formats = distinct(
      (AudiobookAudioStreamParams s) => s.sampleFormat ?? '-',
    );
    if (formats.length > 1) {
      causes.add(
        AudiobookReencodeCause(
          AudiobookReencodeReason.mixedSampleFormats,
          formats,
        ),
      );
    }
  }
  final List<String> rates = distinct(
    (AudiobookAudioStreamParams s) => '${s.sampleRate}',
  );
  if (rates.length > 1) {
    causes.add(
      AudiobookReencodeCause(AudiobookReencodeReason.mixedSampleRates, rates),
    );
  }
  final List<String> layouts = distinct(
    (AudiobookAudioStreamParams s) => s.channelLayout,
  );
  if (layouts.length > 1) {
    causes.add(
      AudiobookReencodeCause(
        AudiobookReencodeReason.mixedChannelLayouts,
        layouts,
      ),
    );
  }
  if (causes.isEmpty) return AudiobookExportCopy(codecs.single);
  if (!canEncodeAac) {
    return AudiobookExportImpossible(
      missing: const <String>[kAudiobookAacEncoderCapability],
      causes: causes,
    );
  }
  return AudiobookExportReencode(
    causes: causes,
    target: AudiobookReencodeTarget.fromSources(sources),
  );
}

/// 把一个源文件重新编码成 [target] 的 AAC（`.m4a`，供随后 `-c copy` 拼接）。只取
/// 第一条音频流，丢掉封面 / 字幕 / 数据流和源文件自己的元数据与章节（整本的章节
/// 与元数据在封装那一步统一写）。
List<String> buildAudiobookReencodeArgs({
  required String inputPath,
  required AudiobookReencodeTarget target,
  required String outputPath,
}) => <String>[
  '-y',
  '-i',
  inputPath,
  '-map',
  '0:a:0',
  '-vn',
  '-sn',
  '-dn',
  '-map_metadata',
  '-1',
  '-map_chapters',
  '-1',
  '-ac',
  '${target.channels}',
  '-ar',
  '${target.sampleRate}',
  '-c:a',
  'aac',
  '-b:a',
  '${target.bitrateKbps}k',
  '-f',
  'mp4',
  outputPath,
];
