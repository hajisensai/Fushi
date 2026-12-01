import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/stream_video_spec.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 流播来源（非本地传输，视频与字幕原地流播、零下载）上，外挂字幕分不出繁简时导入阶段
/// 读正文重挑：只按区间读候选开头一段（不 copyToLocal），一份候选读不出（网络异常）
/// 只让它按「书写系统未知」排，视频照样入库、挑剩下那份读得出的。
typedef _ScanResult = ({List<VideoBookRow> rows, String? error, _RemoteFs fs});

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_scan_sniff_remote_');
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
  });

  tearDown(() {
    enginePaths = const UninstalledEnginePaths();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String srt(String line) =>
      '1\n00:00:01,000 --> 00:00:03,000\n$line\n\n'
      '2\n00:00:04,000 --> 00:00:06,000\n$line\n';
  const String root = 'https://dav.example/lib';

  Future<_ScanResult> scan(
    Map<String, String> files, {
    Set<String> failing = const <String>{},
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      final _RemoteFs fs = _RemoteFs(
        <String, Uint8List>{
          for (final MapEntry<String, String> e in files.entries)
            '$root/${e.key}': Uint8List.fromList(utf8.encode(e.value)),
        },
        failing: <String>{for (final String n in failing) '$root/$n'},
      );
      final int id = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'dav',
          mediaKind: SourceLibraryKind.video.dbValue,
          rootPath: root,
          createdAt: 1,
          transport: const Value<String>('webdav'),
        ),
      );
      final SourceScanSummary summary = await SourceLibraryScanner(
        db,
        host: _ZhHantHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
      ).scan((await db.getMediaSourceById(id))!, fs: fs);
      return (rows: await db.allVideoBooks(), error: summary.error, fs: fs);
    } finally {
      await db.close();
    }
  }

  String? subtitleNameOf(VideoBookRow row) {
    final String? url = StreamVideoSpec.fromStorageJson(
      row.streamSpecJson,
    ).subtitleUrl;
    return url == null ? null : p.posix.basename(url);
  }

  test('一份候选抛网络异常：视频照样入库，挑剩下那份读得出的繁体，零下载', () async {
    final _ScanResult result = await scan(
      <String, String>{
        'movie.mkv': 'x',
        'movie.zh.srt': srt('這是繁體中文的對話，我們說話時會這樣寫。這裡還有國際電視節目。'),
        'movie.chi.srt': srt('这是简体中文的对话，我们说话时会这样写。这里还有国际电视节目。'),
      },
      failing: <String>{'movie.chi.srt'},
    );
    expect(result.error, isNull);
    expect(result.rows, hasLength(1));
    expect(subtitleNameOf(result.rows.single), 'movie.zh.srt');
    expect(result.fs.copyToLocalCalls, 0, reason: '流播来源判繁简不整份下载');
    expect(
      result.fs.rangeReads,
      everyElement(equals((0, kSubtitleScriptSniffRemoteBytes))),
    );
  });

  test('两份都读得出：只按区间读开头一段判繁简，零下载', () async {
    final _ScanResult result = await scan(<String, String>{
      'movie.mkv': 'x',
      'movie.zh.srt': srt('這是繁體中文的對話，我們說話時會這樣寫。這裡還有國際電視節目。'),
      'movie.chi.srt': srt('这是简体中文的对话，我们说话时会这样写。这里还有国际电视节目。'),
    });
    expect(result.error, isNull);
    expect(subtitleNameOf(result.rows.single), 'movie.zh.srt');
    expect(result.fs.copyToLocalCalls, 0);
    expect(result.fs.rangeReads, hasLength(2));
  });

  test('trimPartialTrailingCharacter：剥掉截断的半个 UTF-8 字符，完整字节原样交回', () {
    final Uint8List whole = Uint8List.fromList(utf8.encode('繁體中文'));
    expect(trimPartialTrailingCharacter(whole), whole);
    final Uint8List cut = Uint8List.sublistView(whole, 0, whole.length - 1);
    expect(utf8.decode(trimPartialTrailingCharacter(cut)), '繁體中');
    final Uint8List utf16 = Uint8List.fromList(<int>[
      0xFF,
      0xFE,
      0x41,
      0x00,
      0x42,
    ]);
    expect(trimPartialTrailingCharacter(utf16), hasLength(4));
  });
}

/// 非本地、能按区间读的来源替身（形同 WebDAV / SFTP / AList 的 `NetworkSourceFileSystem`）。
class _RemoteFs implements SourceFileSystem, SourceByteReader {
  _RemoteFs(this.files, {required this.failing});

  final Map<String, Uint8List> files;
  final Set<String> failing;
  int copyToLocalCalls = 0;
  final List<(int, int)> rangeReads = <(int, int)>[];

  @override
  bool get isLocal => false;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async => <SourceFileEntry>[
    for (final MapEntry<String, Uint8List> e in files.entries)
      SourceFileEntry(
        name: p.posix.basename(e.key),
        path: e.key,
        isDirectory: false,
        sizeBytes: e.value.length,
      ),
  ];

  @override
  Future<List<String>> listSiblingNames(String filePath) async => <String>[
    for (final String path in files.keys) p.posix.basename(path),
  ];

  @override
  Future<String> readText(String filePath) async =>
      utf8.decode(files[filePath]!);

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    copyToLocalCalls++;
    throw StateError('stream source must not download $filePath');
  }

  @override
  Future<Uint8List> readRange(String filePath, int offset, int length) async {
    rangeReads.add((offset, length));
    if (failing.contains(filePath)) {
      throw const SocketException('connection reset by peer');
    }
    final Uint8List all = files[filePath]!;
    final int end = offset + length < all.length ? offset + length : all.length;
    return Uint8List.sublistView(all, offset, end);
  }

  @override
  Future<Uint8List> readBytes(String filePath) async =>
      throw StateError('stream source must not read whole $filePath');
}

/// 首选字幕语言 zh-Hant 的测试宿主（其余能力按服务端形态）。
class _ZhHantHost implements LibraryScanHost {
  static final SourceScanLocks _locks = SourceScanLocks();

  @override
  LibraryHost get host => LibraryHost.server;

  @override
  bool get claimsUnsourcedRows => true;

  @override
  SourceScanActivityPort get activity => _locks;

  @override
  SourceTransportPort get transport => const LocalOnlySourceTransport();

  @override
  Future<void> beforeScan() async {}

  @override
  Future<String?> ensureSourceAccess(SourceLibraryRow source) async => null;

  @override
  String blockedMessage(SourceScanBlock block) => block.wireValue;

  @override
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind) => null;

  @override
  PdfImportPort? get pdf => null;

  @override
  PureAudioHandoffPort? get pureAudio => null;

  @override
  Future<void> Function(int collectionId, String discRootPath)?
  get applyDiscArtwork => null;

  @override
  void onVideoGrouped(List<int> collectionIds) {}

  @override
  String get preferredSubtitleLanguage => 'zh-Hant';

  @override
  SourceMissingPrune get prune => const SourceMissingPrune();
}
