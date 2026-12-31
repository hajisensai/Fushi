// 官网预览素材后期：把 site_preview_capture_itest 的原始产物整理成官网要的文件。
//
//   dart tool/site_previews/postprocess.dart --raw <原始产物目录> --site <官网仓>
//
// - overview-<页>.png（物理分辨率，M3E）→ <官网>/public/overview/<页>.jpg，1440×900
// - overview-apple-<页>.png（Apple 外观）→ <官网>/public/overview/apple/<页>.jpg，同尺寸
// - <场景>.timeline.json + 无声录屏 → <官网>/public/preview/<场景>.mp4（1280×720、
//   H.264 + AAC、faststart；尺寸取时间线的 outWidth/outHeight，漫画是竖版，按时间线把媒体原声混进去）与 <场景>-poster.jpg
//
// --master 出更新视频的母版：保留录制时的物理分辨率与 60fps、近无损，缩放留给
// tool/update_video/compose.py 只做一次（以前先缩到 810p 再放大回 1080p，字是糊的）。
//
// 录屏是变帧率的（只在画面变化时有帧），这里按时间线的 durationMs 补齐末尾静止段并重采样。
// 只用 PATH 上的 ffmpeg。--dry-run 只打印要执行的命令。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

const int _kOverviewWidth = 1440;
const int _kOverviewHeight = 900;
const int _kPreviewWidth = 1280;
const int _kPreviewHeight = 720;

/// 高清成片按 bt709 编码并标明；不标的话播放器各猜各的，紫色偏色。
const List<String> _kBt709 = <String>[
  '-colorspace', 'bt709', '-color_primaries', 'bt709', //
  '-color_trc', 'bt709', '-color_range', 'tv',
];

Future<void> main(List<String> args) async {
  final Map<String, String> opts = _parseArgs(args);
  final String? raw = opts['raw'];
  final String? site = opts['site'];
  if (raw == null || site == null) {
    stderr.writeln(
      '用法: postprocess.dart --raw <原始产物目录> --site <官网仓> [--master] [--dry-run]',
    );
    exit(64);
  }
  final bool dryRun = opts.containsKey('dry-run');
  final bool master = opts.containsKey('master');
  final Directory rawDir = Directory(raw);
  final Directory overviewOut = Directory('$site/public/overview');
  final Directory previewOut = Directory('$site/public/preview');
  int produced = 0;

  for (final FileSystemEntity e in rawDir.listSync()..sort(_byPath)) {
    final String name = e.uri.pathSegments.last;
    // 页 id 只含 \w（不含连字符），apple- 前缀因此不会被当成页 id 的一部分。
    final RegExpMatch? ov = RegExp(
      r'^overview-(apple-)?(\w+)\.png$',
    ).firstMatch(name);
    if (ov != null) {
      final Directory dir = ov.group(1) == null
          ? overviewOut
          : Directory('${overviewOut.path}/apple');
      if (!dryRun) dir.createSync(recursive: true);
      await _ffmpeg(<String>[
        '-i',
        e.path,
        '-vf',
        'scale=$_kOverviewWidth:$_kOverviewHeight:flags=lanczos',
        '-q:v',
        '3',
        '${dir.path}/${ov.group(2)}.jpg',
      ], dryRun);
      produced++;
      continue;
    }
    final RegExpMatch? tl = RegExp(
      r'^([\w-]+)\.timeline\.json$',
    ).firstMatch(name);
    if (tl != null) {
      await _encodePreview(
        tl.group(1)!,
        File(e.path),
        previewOut,
        dryRun,
        master,
      );
      produced++;
    }
  }
  if (produced == 0) {
    stderr.writeln('$raw 下没有 overview-*.png 或 *.timeline.json');
    exit(1);
  }
  stdout.writeln('完成：$produced 项 → $site/public');
}

int _byPath(FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path);

Map<String, String> _parseArgs(List<String> args) {
  final Map<String, String> out = <String, String>{};
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (!a.startsWith('--')) continue;
    final String key = a.substring(2);
    if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
      out[key] = args[++i];
    } else {
      out[key] = '';
    }
  }
  return out;
}

/// 一段场景：缩放到录制时的逻辑尺寸（默认 1280×720），按时间线混入原声，出 mp4 与封面帧。
Future<void> _encodePreview(
  String scene,
  File timelineFile,
  Directory outDir,
  bool dryRun,
  bool master,
) async {
  final Map<String, Object?> tl =
      jsonDecode(await timelineFile.readAsString()) as Map<String, Object?>;
  final String video = tl['video']! as String;
  final List<Map<String, Object?>> audio = <Map<String, Object?>>[
    for (final Object? a in (tl['audio'] as List<Object?>? ?? <Object?>[]))
      a! as Map<String, Object?>,
  ];
  final int trimStartMs = (tl['trimStartMs'] as int?) ?? 0;
  final int? trimEndMs = tl['trimEndMs'] as int?;
  final int posterMs = (tl['posterMs'] as int?) ?? trimStartMs;
  // 成片尺寸 = 录制时的逻辑客户区（漫画是竖版）；旧时间线没写就按 16:9。
  final int outW = (tl['outWidth'] as int?) ?? _kPreviewWidth;
  final int outH = (tl['outHeight'] as int?) ?? _kPreviewHeight;

  final int fps = master ? 60 : 30;
  final int? recordedMs = tl['durationMs'] as int?;
  final int? end = trimEndMs ?? recordedMs;
  if (end == null) {
    throw FormatException('${timelineFile.path} 缺 durationMs / trimEndMs');
  }
  final int endMs = end;
  // 时间线从 0 起补成定帧率、末尾静止段用最后一帧补满，再按时间裁：变帧率文件不能直接用
  // -ss / -to，裁点落在两帧之间时会从下一次画面变化才开始。
  final String timeBase =
      'fps=$fps:start_time=0,tpad=stop_mode=clone:stop_duration=3600,'
      'trim=start=${_sec(trimStartMs)}'
      ':end=${_sec(endMs)},setpts=PTS-STARTPTS';
  final List<String> args = <String>['-i', video];
  // 剪辑点（录制时间轴，毫秒）：查词等待等不进成片的段落，画面与混音同步剪掉。
  final List<String> cuts = <String>[
    for (final Object? c in (tl['cuts'] as List<Object?>? ?? <Object?>[]))
      _betweenExpr(c! as List<Object?>, trimStartMs),
  ];
  final String keep = cuts.isEmpty ? '' : "not(${cuts.join('+')})";
  final List<String> filters = <String>[
    '[0:v]$timeBase,'
        "${keep.isEmpty ? '' : "select='$keep',setpts=N/$fps/TB,"}"
        '${master ? '' : 'scale=$outW:$outH:flags=lanczos,'}'
        'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,'
        'setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709[v]',
  ];
  final List<String> mixInputs = <String>[];
  for (int i = 0; i < audio.length; i++) {
    final Map<String, Object?> a = audio[i];
    final int fromMs = (a['fromMs'] as int?) ?? 0;
    final int? durMs = a['durationMs'] as int?;
    args.addAll(<String>[
      '-ss',
      _sec(fromMs),
      if (durMs != null) ...<String>['-t', _sec(durMs)],
      '-i',
      a['file']! as String,
    ]);
    // 时间线的 atMs 以录制开始为零点；成片从 trimStartMs 起。
    final int delay = ((a['atMs']! as int) - trimStartMs).clamp(0, 1 << 30);
    filters.add(
      '[${i + 1}:a]aresample=48000,adelay=$delay|$delay,'
      'afade=t=out:st=${_sec((durMs ?? 600000) + delay - 250)}:d=0.25[a$i]',
    );
    mixInputs.add('[a$i]');
  }
  final bool hasAudio = mixInputs.isNotEmpty;
  if (hasAudio) {
    filters.add(
      '${mixInputs.join()}amix=inputs=${mixInputs.length}'
      // 原声比画面短：补静音到无穷，-shortest 再按画面长度截断。
      ':normalize=0:duration=longest,'
      '${keep.isEmpty ? '' : "aselect='$keep',asetpts=N/SR/TB,"}'
      'apad[a]',
    );
  }
  // 录像里查了哪个词、第几毫秒点的（扣掉片头和剪掉的段落），跟着文件走。
  final Map<String, Object?>? lookup = tl['lookup'] as Map<String, Object?>?;
  final int lookupAt = (lookup?['atMs'] as int?) ?? 0;
  int lookupMs = lookupAt - trimStartMs;
  for (final Object? c in (tl['cuts'] as List<Object?>? ?? <Object?>[])) {
    final List<Object?> cut = c! as List<Object?>;
    final int from = math.max(cut[0]! as int, trimStartMs);
    lookupMs -= math.max(0, math.min(cut[1]! as int, lookupAt) - from);
  }
  final String outMp4 = '${outDir.path}/$scene.mp4';
  await _ffmpeg(<String>[
    ...args,
    '-filter_complex',
    filters.join(';'),
    '-map',
    '[v]',
    if (hasAudio) ...<String>[
      '-map',
      '[a]',
      '-c:a',
      'aac',
      '-b:a',
      master ? '256k' : '96k',
    ],
    if (!hasAudio) '-an',
    '-dn',
    '-shortest',
    '-c:v',
    'libx264',
    '-preset',
    master ? 'veryfast' : 'slow',
    '-crf',
    master ? '12' : '27',
    ..._kBt709,
    '-r',
    '$fps',
    if (lookup != null) ...<String>[
      '-metadata',
      'comment=${jsonEncode(<String, Object?>{
        'lookup': <String, Object?>{...lookup, 'atMs': lookupMs},
      })}',
    ],
    '-movflags',
    '+faststart',
    outMp4,
  ], dryRun);
  await _ffmpeg(<String>[
    '-i',
    video,
    '-vf',
    'fps=30:start_time=0,tpad=stop_mode=clone:stop_duration=3600,'
        'trim=start=${_sec(math.min(posterMs, endMs - 100))},'
        'scale=$outW:$outH:flags=lanczos',
    '-frames:v',
    '1',
    '-q:v',
    '4',
    '${outDir.path}/$scene-poster.jpg',
  ], dryRun);
}

/// 一个剪辑点 [fromMs, toMs]（录制时间轴）→ 成片时间轴上的 between(t,a,b)。
String _betweenExpr(List<Object?> cut, int trimStartMs) =>
    'between(t,${_sec((cut[0]! as int) - trimStartMs)},'
    '${_sec((cut[1]! as int) - trimStartMs)})';

String _sec(int ms) => (ms / 1000).toStringAsFixed(3);

Future<void> _ffmpeg(List<String> args, bool dryRun) async {
  final List<String> full = <String>[
    '-hide_banner',
    '-v',
    'error',
    '-y',
    ...args,
  ];
  stdout.writeln('ffmpeg ${full.join(' ')}');
  if (dryRun) return;
  final File target = File(args.last);
  await target.parent.create(recursive: true);
  final ProcessResult r = await Process.run('ffmpeg', full);
  if (r.exitCode != 0) {
    stderr.writeln(r.stderr);
    throw ProcessException('ffmpeg', full, 'exit ${r.exitCode}', r.exitCode);
  }
}
