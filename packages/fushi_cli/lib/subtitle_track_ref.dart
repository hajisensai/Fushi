/// 字幕轨身份（H3 `SubtitleTrackRef`，审计 subtitle-slot-typed-source）。
///
/// `VideoBooks.subtitleSource` / `secondarySubtitleSource` 列、远端字幕 pref map 的
/// value、播放器控制 wire 里的 `source` 都是同一套**冻结**字符串编码：
///
/// | 编码 | 含义 | 分支 |
/// |---|---|---|
/// | `null` / 空串 | 无偏好（从未选过，自动选默认） | `null` |
/// | `off:` | 用户显式关闭（TODO-818） | [SubtitleTrackOff] |
/// | `embedded:<n>` | 容器内第 n 条字幕流（本机或互联 host 的） | [SubtitleTrackEmbedded] |
/// | `hostsidecar:<文件名>` | 互联 host 上这一集的外挂字幕（反馈 -CaVsioFhG） | [SubtitleTrackHostSidecar] |
/// | 其余 | 字幕档路径（同目录 sidecar / 导入 / 下载 / 生成） | [SubtitleTrackFile] |
/// | 前缀对但内容坏（`embedded:abc` / `embedded:-1` / `embedded:01`、`hostsidecar:`、`off:x`） | 历史畸形值，原样保留 | [SubtitleTrackUnrecognized] |
///
/// [SubtitleTrackRefCodec] 是这套编码与类型互转的**唯一实现**：app、引擎、服务端、
/// CLI 都从这里解码，别处不得再按前缀嗅字符串（守卫
/// `fushi/test/media/video/subtitle_track_ref_codec_guard_test.dart`）。放在 fushi_cli
/// 是因为它是 wire 契约、CLI 也要读（引擎依赖 fushi_cli，反过来不行）；引擎侧经
/// `package:fushi_engine/media/video/video_subtitle_source.dart` 再导出并补上按扩展名判
/// 格式（`SubtitleTrackFileFormat`）。消费方
/// `switch (SubtitleTrackRef.parse(value))`，新增一种来源加一个 sealed 分支，
/// 漏处理的 switch 编译不过。
///
/// 编码冻结：只增不改。解码对现存值完全向后兼容，包括历史 bug 写出的畸形值。
library;

/// 一条字幕选择的类型化身份（见库注释的编码表）。
sealed class SubtitleTrackRef {
  const SubtitleTrackRef();

  /// 解码一个持久化 / wire 值；`null` 与空白串（无偏好）返回 null。
  static SubtitleTrackRef? parse(String? persisted) =>
      SubtitleTrackRefCodec.decode(persisted);

  /// 本身份的持久化 / wire 编码（[SubtitleTrackRefCodec.encode]）。
  String get persisted => SubtitleTrackRefCodec.encode(this);
}

/// 用户显式关闭字幕（`off:`）。旧数据里的 `null` 仍是「无偏好」，绝不当关闭。
final class SubtitleTrackOff extends SubtitleTrackRef {
  const SubtitleTrackOff();

  @override
  bool operator ==(Object other) => other is SubtitleTrackOff;

  @override
  int get hashCode => (SubtitleTrackOff).hashCode;

  @override
  String toString() => 'SubtitleTrackOff()';
}

/// 容器内第 [streamIndex] 条字幕流（`-map 0:s:N` 的相对序号）。本机播放指本机
/// 容器，互联播放指 host 上那个容器——编码相同，由播放后端解释。codec / 语言不进
/// 编码，按序号从枚举结果里取回（BUG-3928：别凭序号自己拼一个缺 codec 的源）。
final class SubtitleTrackEmbedded extends SubtitleTrackRef {
  const SubtitleTrackEmbedded(this.streamIndex) : assert(streamIndex >= 0);

  final int streamIndex;

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrackEmbedded && other.streamIndex == streamIndex;

  @override
  int get hashCode => Object.hash(SubtitleTrackEmbedded, streamIndex);

  @override
  String toString() => 'SubtitleTrackEmbedded($streamIndex)';
}

/// 一份字幕档的路径：视频同目录 sidecar、导入 / 下载进 `video_subtitles/` 的档、
/// 管线生成的档都是它（来源不进编码）。不保证在盘上、也不保证扩展名受支持。
final class SubtitleTrackFile extends SubtitleTrackRef {
  const SubtitleTrackFile(this.path);

  final String path;

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrackFile && other.path == path;

  @override
  int get hashCode => Object.hash(SubtitleTrackFile, path);

  @override
  String toString() => 'SubtitleTrackFile($path)';
}

/// 互联 host 上这一集的一条外挂字幕，按 [fileName] 向 host 重新下载；不是本机路径。
final class SubtitleTrackHostSidecar extends SubtitleTrackRef {
  const SubtitleTrackHostSidecar(this.fileName) : assert(fileName != '');

  final String fileName;

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrackHostSidecar && other.fileName == fileName;

  @override
  int get hashCode => Object.hash(SubtitleTrackHostSidecar, fileName);

  @override
  String toString() => 'SubtitleTrackHostSidecar($fileName)';
}

/// 带保留前缀却解不出来的历史畸形值（`embedded:abc`、`embedded:-1`、
/// `hostsidecar:`、`off:x`）。不是路径、不可重放，[raw] 原样保留以便往返不丢。
final class SubtitleTrackUnrecognized extends SubtitleTrackRef {
  const SubtitleTrackUnrecognized(this.raw);

  final String raw;

  @override
  bool operator ==(Object other) =>
      other is SubtitleTrackUnrecognized && other.raw == raw;

  @override
  int get hashCode => Object.hash(SubtitleTrackUnrecognized, raw);

  @override
  String toString() => 'SubtitleTrackUnrecognized($raw)';
}

/// 字幕轨身份与冻结字符串编码互转的唯一实现（见 [SubtitleTrackRef] 库注释）。
abstract final class SubtitleTrackRefCodec {
  static const String _off = 'off:';
  static const String _embeddedPrefix = 'embedded:';
  static const String _hostSidecarPrefix = 'hostsidecar:';
  static final RegExp _digits = RegExp(r'^(0|[1-9]\d*)$');

  /// 持久化 / wire 值 → 身份。`null` 与空白串返回 null（无偏好）。
  ///
  /// 前缀判定基于去掉首尾空白的值（与库搬迁、补字幕两处既有判据一致）；路径分支
  /// 保存去空白后的路径。
  static SubtitleTrackRef? decode(String? persisted) {
    if (persisted == null) return null;
    final String value = persisted.trim();
    if (value.isEmpty) return null;
    if (value == _off) return const SubtitleTrackOff();
    if (value.startsWith(_embeddedPrefix)) {
      final String rest = value.substring(_embeddedPrefix.length);
      final int? index = _digits.hasMatch(rest) ? int.tryParse(rest) : null;
      return index == null
          ? SubtitleTrackUnrecognized(persisted)
          : SubtitleTrackEmbedded(index);
    }
    if (value.startsWith(_hostSidecarPrefix)) {
      final String name = value.substring(_hostSidecarPrefix.length);
      return name.isEmpty
          ? SubtitleTrackUnrecognized(persisted)
          : SubtitleTrackHostSidecar(name);
    }
    if (value.startsWith(_off)) return SubtitleTrackUnrecognized(persisted);
    return SubtitleTrackFile(value);
  }

  /// 身份 → 持久化 / wire 值（冻结编码）。
  static String encode(SubtitleTrackRef ref) => switch (ref) {
    SubtitleTrackOff() => _off,
    SubtitleTrackEmbedded(:final int streamIndex) =>
      '$_embeddedPrefix$streamIndex',
    SubtitleTrackFile(:final String path) => path,
    SubtitleTrackHostSidecar(:final String fileName) =>
      '$_hostSidecarPrefix$fileName',
    SubtitleTrackUnrecognized(:final String raw) => raw,
  };
}

/// CLI 人读标签：把 wire 里的字幕选择值（`null` / 字符串）渲染成一行中文。
/// 两个 CLI 命令（`online` 播放状态、`video player` 字幕状态）共用这一份。
String subtitleTrackLabel(Object? source) {
  if (source is! String) return source == null ? '未选' : '$source';
  return switch (SubtitleTrackRef.parse(source)) {
    null => '未选',
    SubtitleTrackOff() => '关闭',
    SubtitleTrackEmbedded(:final int streamIndex) => '内嵌轨 $streamIndex',
    SubtitleTrackHostSidecar(:final String fileName) => '互联外挂 $fileName',
    SubtitleTrackFile(:final String path) => path,
    SubtitleTrackUnrecognized(:final String raw) => raw,
  };
}
