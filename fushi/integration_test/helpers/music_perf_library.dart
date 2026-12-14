import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:path/path.dart' as p;

/// 音乐页性能探针用的合成曲库（`music_scroll_perf_itest.dart`）。
///
/// 形状对着真实整理过的本地曲库造：`<根>/<歌手>/<专辑>/NN 标题.flac`，每张专辑
/// 6～14 首、带完整 Vorbis 标签（含 ReplayGain，免得后台响度扫描在测速期间写库）。
/// 封面一半是同目录 `folder.jpg`、一半只有内嵌封面（FLAC PICTURE 块，只写在第 1 首里，
/// 曲库按它定专辑的内嵌封面曲目）。封面图 1200×1200、叠时变噪点，jpg 体积和解码量接近
/// 真实扫描图（纯色图会被编成几 KB，低估解码成本）。音频是一段静音 FLAC 模板
/// （[_kTrackSeconds] 秒，静音帧压成常量子帧，每个文件只有几十 KB），标签与封面块由
/// 这里直接写，不必每首调一次 ffmpeg。
///
/// 造好后在根目录留 [_kMarker]（规格 JSON）；规格一致就复用，不一致就整根重造。
/// 根目录已有内容却没有标记时视为真实曲库，原样使用、不写任何东西（探针也可以指着
/// 真实曲库跑）。
class MusicPerfLibrarySpec {
  const MusicPerfLibrarySpec({this.albums = 240});

  /// 专辑数（一半 folder.jpg、一半只有内嵌封面）。
  final int albums;

  /// 第 [index] 张专辑的曲目数。
  int tracksOf(int index) => 6 + index % 9;

  int get totalTracks {
    int n = 0;
    for (int i = 0; i < albums; i++) {
      n += tracksOf(i);
    }
    return n;
  }

  Map<String, Object> toJson() => <String, Object>{
    'version': _kFixtureVersion,
    'albums': albums,
    'tracks': totalTracks,
  };
}

/// 曲库准备结果。
class MusicPerfLibrary {
  const MusicPerfLibrary({
    required this.root,
    required this.generated,
    required this.synthetic,
  });

  final Directory root;

  /// 这次是否新造（false = 复用已有的合成库或真实曲库）。
  final bool generated;

  /// 是否是本助手造的合成库（false = 真实曲库）。
  final bool synthetic;
}

const int _kFixtureVersion = 1;
const String _kMarker = '.music-perf-fixture.json';
const int _kTrackSeconds = 300;
const int _kCoverPx = 1200;

const List<String> _kArtists = <String>[
  'TRUE',
  'sumimi',
  '結束バンド',
  'スタァライト九九組',
  'Trident',
  'ClariS',
  'fhána',
  'Aimer',
  'LiSA',
  '藍井エイル',
  'ZAQ',
  'Kalafina',
  'yanaginagi',
  'nano.RIPE',
  'Roselia',
  'MyGO!!!!!',
  'Ave Mujica',
  'DECO*27',
  'Ayase',
  'Kitri',
];

const List<String> _kTitleWords = <String>[
  '夜明けのメロディ',
  'Blue Horizon',
  '君の名前を呼ぶ',
  'Starlight Parade',
  '風になる',
  'ORIGINAL SOUND TRACK',
  'Re:collection',
  '春を告げる',
  'Moonlit Memories',
  'ここから、はじまる',
  'Crystal Days',
  '花咲く旅路',
];

/// 按 [spec] 准备 [rootPath] 下的曲库（见 [MusicPerfLibrarySpec]）。
Future<MusicPerfLibrary> ensureMusicPerfLibrary(
  String rootPath, {
  MusicPerfLibrarySpec spec = const MusicPerfLibrarySpec(),
  void Function(String line)? log,
}) async {
  final Directory root = Directory(rootPath);
  final File marker = File(p.join(root.path, _kMarker));
  final String wanted = jsonEncode(spec.toJson());
  if (marker.existsSync()) {
    if (marker.readAsStringSync().trim() == wanted) {
      return MusicPerfLibrary(root: root, generated: false, synthetic: true);
    }
    log?.call('fixture spec changed, regenerating ${root.path}');
    root.deleteSync(recursive: true);
  } else if (root.existsSync() && root.listSync().isNotEmpty) {
    return MusicPerfLibrary(root: root, generated: false, synthetic: false);
  }
  root.createSync(recursive: true);
  final Directory work = Directory(
    p.join(root.parent.path, '.music-perf-work'),
  );
  if (work.existsSync()) work.deleteSync(recursive: true);
  work.createSync(recursive: true);
  try {
    final Stopwatch sw = Stopwatch()..start();
    final String template = p.join(work.path, 'silence.flac');
    await _ffmpeg(<String>[
      '-y',
      '-f',
      'lavfi',
      '-i',
      'anullsrc=r=44100:cl=stereo',
      '-t',
      '$_kTrackSeconds',
      '-c:a',
      'flac',
      '-sample_fmt',
      's16',
      template,
    ]);
    await _ffmpeg(<String>[
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=${_kCoverPx}x$_kCoverPx:rate=1',
      '-vf',
      'noise=alls=40:allf=t',
      '-frames:v',
      '${spec.albums}',
      '-q:v',
      '3',
      p.join(work.path, 'c%04d.jpg'),
    ]);
    final _FlacTemplate flac = _FlacTemplate.parse(
      File(template).readAsBytesSync(),
    );
    for (int a = 0; a < spec.albums; a++) {
      final String artist = _kArtists[a % _kArtists.length];
      final String album =
          '${_kTitleWords[(a * 7) % _kTitleWords.length]} '
          'Vol.${(a ~/ _kArtists.length) + 1} #${a + 1}';
      final Directory dir = Directory(
        p.join(root.path, _safe(artist), _safe(album)),
      )..createSync(recursive: true);
      final Uint8List cover = File(
        p.join(work.path, 'c${(a + 1).toString().padLeft(4, '0')}.jpg'),
      ).readAsBytesSync();
      final bool embedded = a.isEven;
      if (!embedded) {
        File(p.join(dir.path, 'folder.jpg')).writeAsBytesSync(cover);
      }
      final int count = spec.tracksOf(a);
      for (int t = 1; t <= count; t++) {
        final String title =
            '${_kTitleWords[(a + t * 5) % _kTitleWords.length]} $t';
        final String name =
            '${t.toString().padLeft(2, '0')} ${_safe(title)}.flac';
        File(p.join(dir.path, name)).writeAsBytesSync(
          flac.write(
            comments: <String, String>{
              'TITLE': title,
              'ARTIST': artist,
              'ALBUMARTIST': artist,
              'ALBUM': album,
              'TRACKNUMBER': '$t',
              'TRACKTOTAL': '$count',
              'DISCNUMBER': '1',
              'DATE': '${2010 + a % 15}',
              'GENRE': a % 3 == 0 ? 'Anime' : 'J-Pop',
              'REPLAYGAIN_TRACK_GAIN': '-6.50 dB',
              'REPLAYGAIN_TRACK_PEAK': '0.988',
              'REPLAYGAIN_ALBUM_GAIN': '-6.80 dB',
              'REPLAYGAIN_ALBUM_PEAK': '0.995',
            },
            frontCoverJpeg: embedded && t == 1 ? cover : null,
            coverPx: _kCoverPx,
          ),
        );
      }
    }
    marker.writeAsStringSync(wanted);
    log?.call(
      'generated ${spec.albums} albums / ${spec.totalTracks} tracks in '
      '${sw.elapsed.inSeconds}s at ${root.path}',
    );
    return MusicPerfLibrary(root: root, generated: true, synthetic: true);
  } finally {
    if (work.existsSync()) work.deleteSync(recursive: true);
  }
}

String _safe(String name) => name.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');

Future<void> _ffmpeg(List<String> args) async {
  final FfmpegRunResult r = await resolveFfmpegBackend().run(
    args,
    const Duration(minutes: 5),
  );
  if (!r.isSuccess) {
    throw StateError('ffmpeg failed: ${r.failureSummary}');
  }
}

/// 一份 FLAC 模板：保留 STREAMINFO / SEEKTABLE 与音频帧，标签块与封面块每首现写。
class _FlacTemplate {
  _FlacTemplate(this._keptBlocks, this._frames);

  /// 原样保留的元数据块（不含 4 字节块头的 last 位：写出时重算）。
  final List<(int type, Uint8List body)> _keptBlocks;
  final Uint8List _frames;

  static _FlacTemplate parse(Uint8List bytes) {
    if (bytes.length < 8 ||
        String.fromCharCodes(Uint8List.sublistView(bytes, 0, 4)) != 'fLaC') {
      throw const FormatException('not a FLAC file');
    }
    final List<(int, Uint8List)> kept = <(int, Uint8List)>[];
    int at = 4;
    while (true) {
      final int header = bytes[at];
      final bool last = header & 0x80 != 0;
      final int type = header & 0x7f;
      final int len =
          (bytes[at + 1] << 16) | (bytes[at + 2] << 8) | bytes[at + 3];
      final Uint8List body = Uint8List.sublistView(bytes, at + 4, at + 4 + len);
      // 0 = STREAMINFO、3 = SEEKTABLE；VORBIS_COMMENT(4) / PICTURE(6) / PADDING(1)
      // 等由 [write] 重写或丢掉。
      if (type == 0 || type == 3) kept.add((type, body));
      at += 4 + len;
      if (last) break;
    }
    return _FlacTemplate(kept, Uint8List.sublistView(bytes, at));
  }

  Uint8List write({
    required Map<String, String> comments,
    required Uint8List? frontCoverJpeg,
    required int coverPx,
  }) {
    final List<(int, Uint8List)> blocks = <(int, Uint8List)>[
      ..._keptBlocks,
      (4, _vorbisComment(comments)),
      if (frontCoverJpeg != null) (6, _picture(frontCoverJpeg, coverPx)),
    ];
    final BytesBuilder out = BytesBuilder(copy: false)
      ..add(ascii.encode('fLaC'));
    for (int i = 0; i < blocks.length; i++) {
      final (int type, Uint8List body) = blocks[i];
      final bool last = i == blocks.length - 1;
      out
        ..addByte((last ? 0x80 : 0) | type)
        ..addByte((body.length >> 16) & 0xff)
        ..addByte((body.length >> 8) & 0xff)
        ..addByte(body.length & 0xff)
        ..add(body);
    }
    out.add(_frames);
    return out.takeBytes();
  }

  static Uint8List _vorbisComment(Map<String, String> comments) {
    final BytesBuilder b = BytesBuilder(copy: false);
    void le32(int v) => b.add(
      (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List(),
    );
    final List<int> vendor = utf8.encode('fushi music perf fixture');
    le32(vendor.length);
    b.add(vendor);
    le32(comments.length);
    for (final MapEntry<String, String> e in comments.entries) {
      final List<int> c = utf8.encode('${e.key}=${e.value}');
      le32(c.length);
      b.add(c);
    }
    return b.takeBytes();
  }

  static Uint8List _picture(Uint8List jpeg, int px) {
    final BytesBuilder b = BytesBuilder(copy: false);
    void be32(int v) =>
        b.add((ByteData(4)..setUint32(0, v)).buffer.asUint8List());
    final List<int> mime = ascii.encode('image/jpeg');
    be32(3); // front cover
    be32(mime.length);
    b.add(mime);
    be32(0); // description
    be32(px);
    be32(px);
    be32(24);
    be32(0);
    be32(jpeg.length);
    b.add(jpeg);
    return b.takeBytes();
  }
}
