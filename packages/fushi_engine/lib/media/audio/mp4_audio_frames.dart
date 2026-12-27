/// 单音轨 MP4 / M4A 的编码帧读写：把一个文件里的帧原样搬进另一个文件，不解码、不重编。
///
/// 有声书制作按句存储靠它（`docs/specs/2026-12-24-audiobook-sentence-storage-and-package.md`
/// §2）：一章 = 每句独立编码的一段整数个帧 + 停顿的静音帧；换一句只是换掉那几帧重新封装。
///
/// 只认自己与 FFmpeg 写的那种文件：一条音轨、不分片、采样表齐全、每帧样本数固定。别的一律
/// 抛 [FormatException]，不猜。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// 一个文件里的音轨：采样表摊平成每帧的位置与大小。
class Mp4AudioTrack {
  const Mp4AudioTrack({
    required this.path,
    required this.sampleEntry,
    required this.sampleRate,
    required this.samplesPerFrame,
    required this.primingSamples,
    required this.durationSamples,
    required this.offsets,
    required this.sizes,
  });

  final String path;

  /// `stsd` 里的那一条（含长度与类型），封装时原样写回：解码器配置在里面。
  final Uint8List sampleEntry;

  /// 媒体时间刻度 = 采样率。
  final int sampleRate;
  final int samplesPerFrame;

  /// 编码器前导：解码后要扣掉的样本数（编辑列表的起点）。
  final int primingSamples;

  /// 扣掉前导之后的有效样本数（最后一帧的补零不算）。
  final int durationSamples;

  final List<int> offsets;
  final List<int> sizes;

  int get frameCount => sizes.length;

  /// 编码类型（`mp4a` / `Opus`）。
  String get codec => String.fromCharCodes(sampleEntry, 4, 8);
}

/// [track] 里连续的 [count] 帧，从 [start] 起。
class Mp4FrameRun {
  const Mp4FrameRun(this.track, this.start, this.count);

  Mp4FrameRun.whole(this.track) : start = 0, count = track.frameCount;

  final Mp4AudioTrack track;
  final int start;
  final int count;
}

/// 读 [path] 的音轨。只读采样表，不读音频。
Future<Mp4AudioTrack> readMp4AudioTrack(String path) async {
  final RandomAccessFile raf = await File(path).open();
  try {
    final int length = await raf.length();
    int offset = 0;
    while (offset + 8 <= length) {
      await raf.setPosition(offset);
      final Uint8List header = await raf.read(16);
      final ByteData h = ByteData.sublistView(header);
      int size = h.getUint32(0);
      int headerLen = 8;
      if (size == 1 && header.length == 16) {
        size = h.getUint64(8);
        headerLen = 16;
      } else if (size == 0) {
        size = length - offset;
      }
      if (size < headerLen || offset + size > length) break;
      if (String.fromCharCodes(header, 4, 8) == 'moov') {
        await raf.setPosition(offset + headerLen);
        return _parseMoov(path, await raf.read(size - headerLen), length);
      }
      offset += size;
    }
  } finally {
    await raf.close();
  }
  throw FormatException('no moov box', path);
}

/// 一个盒子的内容（不含头）。
typedef _Box = ({String type, Uint8List body});

List<_Box> _children(Uint8List bytes) {
  final ByteData data = ByteData.sublistView(bytes);
  final List<_Box> out = <_Box>[];
  int offset = 0;
  while (offset + 8 <= bytes.length) {
    final int size = data.getUint32(offset);
    if (size < 8 || offset + size > bytes.length) {
      throw const FormatException('broken box size');
    }
    out.add((
      type: String.fromCharCodes(bytes, offset + 4, offset + 8),
      body: Uint8List.sublistView(bytes, offset + 8, offset + size),
    ));
    offset += size;
  }
  return out;
}

Uint8List? _childOrNull(Uint8List parent, String type) {
  for (final _Box box in _children(parent)) {
    if (box.type == type) return box.body;
  }
  return null;
}

Uint8List _child(Uint8List parent, String type) =>
    _childOrNull(parent, type) ?? (throw FormatException('no $type box'));

Mp4AudioTrack _parseMoov(String path, Uint8List moov, int fileLength) {
  final List<Uint8List> traks = <Uint8List>[
    for (final _Box box in _children(moov))
      if (box.type == 'trak') box.body,
  ];
  if (traks.length != 1) {
    throw FormatException('expected 1 track, got ${traks.length}', path);
  }
  final Uint8List mdia = _child(traks.single, 'mdia');
  if (String.fromCharCodes(_child(mdia, 'hdlr'), 8, 12) != 'soun') {
    throw FormatException('not an audio track', path);
  }
  final Uint8List mdhd = _child(mdia, 'mdhd');
  final ByteData mdhdData = ByteData.sublistView(mdhd);
  final bool longHeader = mdhd[0] == 1;
  final int sampleRate = mdhdData.getUint32(longHeader ? 20 : 12);
  if (sampleRate <= 0) throw FormatException('bad timescale', path);

  int priming = 0;
  final Uint8List? edts = _childOrNull(traks.single, 'edts');
  final Uint8List? elst = edts == null ? null : _childOrNull(edts, 'elst');
  if (elst != null) {
    final ByteData d = ByteData.sublistView(elst);
    if (d.getUint32(4) != 1) {
      throw FormatException('expected a single edit', path);
    }
    priming = elst[0] == 1 ? d.getInt64(16) : d.getInt32(12);
    if (priming < 0) throw FormatException('empty edit', path);
  }

  final Uint8List stbl = _child(_child(mdia, 'minf'), 'stbl');
  final Uint8List stsd = _child(stbl, 'stsd');
  if (ByteData.sublistView(stsd).getUint32(4) != 1) {
    throw FormatException('expected one sample description', path);
  }

  final Uint8List stsz = _child(stbl, 'stsz');
  final ByteData stszData = ByteData.sublistView(stsz);
  final int fixedSize = stszData.getUint32(4);
  final int count = stszData.getUint32(8);
  if (count == 0) throw FormatException('no frames', path);
  final List<int> sizes = <int>[
    for (int i = 0; i < count; i++)
      fixedSize != 0 ? fixedSize : stszData.getUint32(12 + i * 4),
  ];

  // 每帧样本数固定；只有最后一帧可以短（FFmpeg 把补零从它的时长里扣掉）。
  final ByteData stts = ByteData.sublistView(_child(stbl, 'stts'));
  final int samplesPerFrame = stts.getUint32(12);
  int timed = 0;
  int mediaDuration = 0;
  for (int i = 0; i < stts.getUint32(4); i++) {
    final int n = stts.getUint32(8 + i * 8);
    final int delta = stts.getUint32(12 + i * 8);
    timed += n;
    mediaDuration += n * delta;
    if (delta != samplesPerFrame && (timed != count || n != 1)) {
      throw FormatException('variable frame duration', path);
    }
  }
  if (timed != count) throw FormatException('stts/stsz mismatch', path);

  final Uint8List? stco = _childOrNull(stbl, 'stco');
  final ByteData chunks = ByteData.sublistView(stco ?? _child(stbl, 'co64'));
  final int chunkCount = chunks.getUint32(4);
  final ByteData stsc = ByteData.sublistView(_child(stbl, 'stsc'));
  final int runCount = stsc.getUint32(4);
  final List<int> offsets = <int>[];
  int run = 0;
  for (int chunk = 0; chunk < chunkCount; chunk++) {
    while (run + 1 < runCount &&
        stsc.getUint32(8 + (run + 1) * 12) <= chunk + 1) {
      run++;
    }
    int at = stco != null
        ? chunks.getUint32(8 + chunk * 4)
        : chunks.getUint64(8 + chunk * 8);
    final int inChunk = stsc.getUint32(8 + run * 12 + 4);
    for (int i = 0; i < inChunk && offsets.length < count; i++) {
      offsets.add(at);
      at += sizes[offsets.length - 1];
      if (at > fileLength) throw FormatException('truncated file', path);
    }
  }
  if (offsets.length != count) {
    throw FormatException('chunk table does not cover all frames', path);
  }
  return Mp4AudioTrack(
    path: path,
    sampleEntry: Uint8List.fromList(Uint8List.sublistView(stsd, 8)),
    sampleRate: sampleRate,
    samplesPerFrame: samplesPerFrame,
    primingSamples: priming,
    durationSamples: math.max(0, mediaDuration - priming),
    offsets: offsets,
    sizes: sizes,
  );
}

/// 每个 chunk 多少帧（约半秒）：播放器按 chunk 定位，整章一个 chunk 会拖慢跳转。
const int _kFramesPerChunk = 24;

/// 同时开着的源文件数上限（一章可能来自几百个句段文件）。
const int _kOpenSources = 8;

/// 把 [runs] 按顺序封装成 [outputPath]（先写 `.part` 再改名）。采样表写在音频之前，边下
/// 边播不用先取文件尾。
///
/// 所有来源必须是同一种编码、采样率与帧长，否则抛 [ArgumentError]。前导只在文件头扣一次
/// （编辑列表）：每段自己的前导留在时间轴里，是该段开头的一帧静音。
Future<void> writeMp4AudioFrames({
  required String outputPath,
  required List<Mp4FrameRun> runs,
}) async {
  final List<Mp4FrameRun> used = <Mp4FrameRun>[
    for (final Mp4FrameRun r in runs)
      if (r.count > 0) r,
  ];
  if (used.isEmpty) throw ArgumentError.value(runs, 'runs', 'no frames');
  final Mp4AudioTrack first = used.first.track;
  final List<int> sizes = <int>[];
  for (final Mp4FrameRun r in used) {
    final Mp4AudioTrack t = r.track;
    if (t.codec != first.codec ||
        t.sampleRate != first.sampleRate ||
        t.samplesPerFrame != first.samplesPerFrame) {
      throw ArgumentError(
        'incompatible frames: ${t.path} (${t.codec}/${t.sampleRate}) vs '
        '${first.path} (${first.codec}/${first.sampleRate})',
      );
    }
    if (r.start < 0 || r.start + r.count > t.frameCount) {
      throw RangeError.range(r.start + r.count, 0, t.frameCount, 'run');
    }
    sizes.addAll(t.sizes.getRange(r.start, r.start + r.count));
  }

  final Uint8List head = _buildHead(first, sizes);
  final File part = File('$outputPath.part');
  await part.parent.create(recursive: true);
  final RandomAccessFile out = await part.open(mode: FileMode.write);
  final LinkedHashMap<String, RandomAccessFile> sources =
      LinkedHashMap<String, RandomAccessFile>();
  bool done = false;
  try {
    await out.writeFrom(head);
    for (final Mp4FrameRun r in used) {
      final RandomAccessFile source =
          sources.remove(r.track.path) ?? await File(r.track.path).open();
      sources[r.track.path] = source;
      if (sources.length > _kOpenSources) {
        await sources.remove(sources.keys.first)!.close();
      }
      await _copyRun(source, r, out);
    }
    await out.flush();
    done = true;
  } finally {
    await out.close();
    for (final RandomAccessFile f in sources.values) {
      await f.close();
    }
    if (!done && await part.exists()) await part.delete();
  }
  final File target = File(outputPath);
  if (await target.exists()) await target.delete();
  await part.rename(outputPath);
}

/// 搬一段帧：在文件里首尾相接的一次读完。
Future<void> _copyRun(
  RandomAccessFile source,
  Mp4FrameRun run,
  RandomAccessFile out,
) async {
  final Mp4AudioTrack t = run.track;
  int i = run.start;
  final int end = run.start + run.count;
  while (i < end) {
    final int from = t.offsets[i];
    int to = from;
    while (i < end && t.offsets[i] == to && to - from < (1 << 20)) {
      to += t.sizes[i];
      i++;
    }
    await source.setPosition(from);
    final Uint8List bytes = await source.read(to - from);
    if (bytes.length != to - from) {
      throw FileSystemException('truncated audio', t.path);
    }
    await out.writeFrom(bytes);
  }
}

/// `ftyp` + `moov` + `mdat` 头。
Uint8List _buildHead(Mp4AudioTrack like, List<int> sizes) {
  int payload = 0;
  for (final int s in sizes) {
    payload += s;
  }
  final int media = sizes.length * like.samplesPerFrame;
  final Uint8List ftyp = _box('ftyp', <Object>[
    'M4A ',
    0x200,
    'M4A ',
    'isom',
    'iso2',
    'mp41',
  ]);
  // chunk 偏移只影响数值、不影响长度：先用 0 量出 moov 的大小。
  final int moovSize = _moov(like, sizes, media, 0).length;
  final int dataStart = ftyp.length + moovSize + 8;
  if (dataStart + payload > 0xFFFFFFFF) {
    throw ArgumentError('audio too large for 32-bit chunk offsets');
  }
  final BytesBuilder out = BytesBuilder(copy: false)
    ..add(ftyp)
    ..add(_moov(like, sizes, media, dataStart));
  final ByteData mdat = ByteData(8)
    ..setUint32(0, payload + 8)
    ..setUint32(4, 0x6D646174);
  out.add(mdat.buffer.asUint8List());
  return out.takeBytes();
}

Uint8List _moov(Mp4AudioTrack like, List<int> sizes, int media, int dataStart) {
  final int rate = like.sampleRate;
  final int shown = math.max(0, media - like.primingSamples);
  final List<int> chunkOffsets = <int>[];
  int at = dataStart;
  for (int i = 0; i < sizes.length; i++) {
    if (i % _kFramesPerChunk == 0) chunkOffsets.add(at);
    at += sizes[i];
  }
  final int fullChunks = sizes.length ~/ _kFramesPerChunk;
  final int rest = sizes.length % _kFramesPerChunk;
  final List<int> stsc = <int>[
    if (fullChunks > 0) ...<int>[1, _kFramesPerChunk, 1],
    if (rest > 0) ...<int>[fullChunks + 1, rest, 1],
  ];
  const List<Object> matrix = <Object>[
    0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000, //
  ];
  return _box('moov', <Object>[
    _box('mvhd', <Object>[
      0, 0, 0, rate, shown, 0x00010000, 0x01000000, 0, 0, //
      ...matrix,
      0, 0, 0, 0, 0, 0,
      2, // next track id
    ]),
    _box('trak', <Object>[
      _box('tkhd', <Object>[
        3, 0, 0, 1, 0, shown, 0, 0, 0x00000001, 0x01000000, //
        ...matrix,
        0, 0,
      ]),
      _box('edts', <Object>[
        _box('elst', <Object>[0, 1, shown, like.primingSamples, 0x00010000]),
      ]),
      _box('mdia', <Object>[
        _box('mdhd', <Object>[0, 0, 0, rate, media, 0x55C40000]),
        _box('hdlr', <Object>[
          0, 0, 'soun', 0, 0, 0, //
          Uint8List.fromList('SoundHandler\u0000'.codeUnits),
        ]),
        _box('minf', <Object>[
          _box('smhd', <Object>[0, 0]),
          _box('dinf', <Object>[
            _box('dref', <Object>[
              0,
              1,
              _box('url ', <Object>[1]),
            ]),
          ]),
          _box('stbl', <Object>[
            _box('stsd', <Object>[0, 1, like.sampleEntry]),
            _box('stts', <Object>[0, 1, sizes.length, like.samplesPerFrame]),
            _box('stsc', <Object>[0, stsc.length ~/ 3, ...stsc]),
            _box('stsz', <Object>[0, 0, sizes.length, ...sizes]),
            _box('stco', <Object>[0, chunkOffsets.length, ...chunkOffsets]),
          ]),
        ]),
      ]),
    ]),
  ]);
}

/// 一个盒子：[parts] 里的 int 写成 32 位大端，四字符串写成 ASCII，字节原样。
Uint8List _box(String type, List<Object> parts) {
  int size = 8;
  for (final Object part in parts) {
    size += part is Uint8List ? part.length : 4;
  }
  final Uint8List bytes = Uint8List(size);
  final ByteData data = ByteData.sublistView(bytes)..setUint32(0, size);
  bytes.setRange(4, 8, type.codeUnits);
  int at = 8;
  for (final Object part in parts) {
    switch (part) {
      case final Uint8List raw:
        bytes.setRange(at, at + raw.length, raw);
        at += raw.length;
      case final String tag:
        bytes.setRange(at, at + 4, tag.codeUnits);
        at += 4;
      case final int value:
        data.setUint32(at, value);
        at += 4;
      default:
        throw ArgumentError.value(part, 'parts');
    }
  }
  return bytes;
}
