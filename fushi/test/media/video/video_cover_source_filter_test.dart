import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/drag_drop/drop_classification.dart'
    show kDragPlaylistExtensions;
import 'package:fushi_engine/media/media_extensions.dart'
    show kPlaylistManifestExtensions;
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart'
    show ErrorLogEntry, ErrorLogService;

import '../../helpers/dart_decl_ast.dart';

/// BUG-1564 ①：封面抽帧的候选过滤。本地 m3u8/m3u 播放列表清单是**文本清单**不是
/// 媒体流本体，ffmpeg 对它必然 `Invalid data found`——不得进入抽帧队列；判定收在
/// 来源类型/扩展名抽象层（[isPlaylistManifestPath] /
/// [isLocalFrameExtractableVideoSource] + [extractVideoCover] 抽取器层拒收），
/// 不是调用点各自 if。
void main() {
  group('isPlaylistManifestPath', () {
    test('m3u8/m3u（含大写、两种分隔符）-> true', () {
      expect(isPlaylistManifestPath(r'D:\videos\k-on\k-on.m3u8'), isTrue);
      expect(isPlaylistManifestPath('/videos/k-on/k-on.m3u'), isTrue);
      expect(isPlaylistManifestPath(r'D:\v\SEASON.M3U8'), isTrue);
    });

    test('普通媒体扩展名 -> false', () {
      expect(isPlaylistManifestPath(r'D:\videos\ep1.mkv'), isFalse);
      expect(isPlaylistManifestPath('/videos/ep1.mp4'), isFalse);
      // 名字里含 m3u8 但扩展名不是清单：不误杀。
      expect(isPlaylistManifestPath('/videos/m3u8-notes.txt'), isFalse);
      expect(isPlaylistManifestPath('/videos/archive.m3u8.mkv'), isFalse);
    });

    test('与拖放分类的播放列表白名单同集（收敛守卫，禁各自漂移）', () {
      expect(
        kPlaylistManifestExtensions.map((String e) => e.substring(1)).toSet(),
        kDragPlaylistExtensions,
      );
    });
  });

  group('isLocalFrameExtractableVideoSource（回填候选判据）', () {
    test('本地媒体文件路径 -> true', () {
      expect(isLocalFrameExtractableVideoSource(r'D:\videos\ep1.mkv'), isTrue);
      expect(isLocalFrameExtractableVideoSource('/videos/ep1.mp4'), isTrue);
    });

    test('m3u8/m3u 清单不进抽帧候选', () {
      expect(
        isLocalFrameExtractableVideoSource(r'D:\videos\k-on\k-on.m3u8'),
        isFalse,
      );
      expect(isLocalFrameExtractableVideoSource('/videos/list.m3u'), isFalse);
    });

    test('空路径 / http(s) 流 URL 不进抽帧候选', () {
      expect(isLocalFrameExtractableVideoSource(''), isFalse);
      expect(isLocalFrameExtractableVideoSource('   '), isFalse);
      expect(
        isLocalFrameExtractableVideoSource('http://host/v/ep1.mkv'),
        isFalse,
      );
      expect(
        isLocalFrameExtractableVideoSource('https://host/hls/index.m3u8'),
        isFalse,
      );
    });
  });

  group('extractVideoCover 抽取器层拒收本地清单', () {
    test('本地 .m3u8 直接返回 null，不烧 ffmpeg 子进程', () async {
      // 早退发生在 AppPaths / ffmpeg 之前：本测试无 path_provider mock、无 ffmpeg，
      // 若有人删掉抽取器层的清单拒收，这里会因 MissingPluginException 立即红。
      final Directory tmp = Directory.systemTemp.createTempSync(
        'fushi_cover_filter_',
      );
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final File manifest = File(
        '${tmp.path}${Platform.pathSeparator}k-on.m3u8',
      );
      manifest.writeAsStringSync('#EXTM3U\n#EXTINF:-1,ep1\nep1.mkv\n');

      final String? cover = await extractVideoCover(
        videoPath: manifest.path,
        bookUid: 'video/playlist/k-on-1',
      );
      expect(cover, isNull);
    });
  });

  group('isHollowMediaHeaderBytes（BUG-1867 内容已落盘判据 · 纯函数）', () {
    test('空 / 全零 -> true', () {
      expect(isHollowMediaHeaderBytes(const <int>[]), isTrue);
      expect(isHollowMediaHeaderBytes(List<int>.filled(65536, 0)), isTrue);
    });

    test('任一非零字节 -> false（含只有最后一字节非零）', () {
      final List<int> tailOnly = List<int>.filled(65536, 0);
      tailOnly[65535] = 0x47;
      expect(isHollowMediaHeaderBytes(tailOnly), isFalse);
      // 真容器魔数：MPEG-TS sync / MP4 ftyp / Matroska EBML / RIFF。
      expect(
        isHollowMediaHeaderBytes(const <int>[0x47, 0x40, 0x00, 0x10]),
        isFalse,
      );
      expect(
        isHollowMediaHeaderBytes(const <int>[
          0x00,
          0x00,
          0x00,
          0x18,
          0x66,
          0x74,
          0x79,
          0x70,
        ]),
        isFalse,
      );
      expect(
        isHollowMediaHeaderBytes(const <int>[0x1A, 0x45, 0xDF, 0xA3]),
        isFalse,
      );
      expect(isHollowMediaHeaderBytes('RIFF'.codeUnits), isFalse);
    });
  });

  group('hasHollowMediaHeader（BUG-1867 · 真文件）', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fushi_hollow_');
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    File write(String name, List<int> bytes) {
      final File f = File('${tmp.path}${Platform.pathSeparator}$name');
      f.writeAsBytesSync(bytes);
      return f;
    }

    test('torrent 预分配的空洞文件（探测窗全零）-> true', () async {
      final File hollow = write(
        'preallocated.m2ts',
        List<int>.filled(kHollowMediaHeaderProbeBytes * 2, 0),
      );
      expect(await hasHollowMediaHeader(hollow.path), isTrue);
    });

    test('已下载完成的 m2ts（192 字节步长的 TS sync）-> false', () async {
      // 真 .m2ts 布局：4 字节 TP_extra_header + 0x47 sync + 187 字节负载。
      final List<int> bytes = <int>[];
      while (bytes.length < kHollowMediaHeaderProbeBytes * 2) {
        bytes.addAll(<int>[0x26, 0xF0, 0x4B, 0xE8, 0x47]);
        bytes.addAll(List<int>.filled(187, 0xFF));
      }
      final File complete = write('downloaded.m2ts', bytes);
      expect(await hasHollowMediaHeader(complete.path), isFalse);
    });

    test('内容只在探测窗之后才出现 -> 仍判 true（ffmpeg 此刻同样打不开）', () async {
      final List<int> bytes = List<int>.filled(
        kHollowMediaHeaderProbeBytes * 3,
        0,
      );
      bytes[kHollowMediaHeaderProbeBytes + 4] = 0x47;
      final File partial = write('midfile.m2ts', bytes);
      expect(await hasHollowMediaHeader(partial.path), isTrue);
    });

    test('短于探测窗的小文件按实际长度判定（不因读不满而误判）', () async {
      expect(
        await hasHollowMediaHeader(write('tiny_ok.ts', <int>[0x47, 1, 2]).path),
        isFalse,
      );
      expect(
        await hasHollowMediaHeader(
          write('tiny_hollow.ts', <int>[0, 0, 0]).path,
        ),
        isTrue,
      );
    });

    test('零长文件 -> true（打得开、内容确实是空的）', () async {
      expect(
        await hasHollowMediaHeader(write('empty.mkv', const <int>[]).path),
        isTrue,
      );
    });

    test('单字节 0x00 -> true', () async {
      expect(
        await hasHollowMediaHeader(write('one_zero.ts', const <int>[0]).path),
        isTrue,
      );
    });

    test('读不出来 != 空壳：不存在的路径 / 目录 -> false，且各留一条诊断', () async {
      // BUG-1867 审查：把「打不开」算成空壳，会让所有调用方静默拿到 null——一条
      // 日志都没有，用户主动触发的导入/换封面也查不出为什么没封面。返回 false 是
      // 把这类输入交回下游 ffmpeg，走它自己那条可诊断路径。
      final int errorsBefore = ErrorLogService.instance.entries.length;
      final int diagBefore = ErrorLogService.instance.diagnosticEntries.length;

      expect(
        await hasHollowMediaHeader(
          '${tmp.path}${Platform.pathSeparator}nope.mkv',
        ),
        isFalse,
      );
      // 根本不是普通文件（目录）：open 抛，同样按「读不出来」处理。
      expect(await hasHollowMediaHeader(tmp.path), isFalse);

      final List<ErrorLogEntry> added = ErrorLogService
          .instance
          .diagnosticEntries
          .sublist(diagBefore);
      expect(added.length, 2, reason: '每次读失败都要留痕，不能静默吞掉');
      expect(
        added.every((ErrorLogEntry e) => e.source == 'hasHollowMediaHeader'),
        isTrue,
      );
      expect(
        ErrorLogService.instance.entries.length,
        errorsBefore,
        reason: '诊断不计入用户可见错误计数',
      );
    });
  });

  group('extractVideoCover 抽取器层拒收空洞文件（BUG-1867）', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fushi_cover_hollow_');
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 真 .m2ts 布局：4 字节 TP_extra_header + 0x47 sync + 187 字节负载。
    List<int> realM2tsBytes() {
      final List<int> bytes = <int>[];
      while (bytes.length < kHollowMediaHeaderProbeBytes) {
        bytes.addAll(<int>[0x26, 0xF0, 0x4B, 0xE8, 0x47]);
        bytes.addAll(List<int>.filled(187, 0xFF));
      }
      return bytes;
    }

    test('头部全零的本地文件直接返回 null，不烧 ffmpeg 子进程', () async {
      // 与上面的清单拒收同一手法：早退发生在 AppPaths / ffmpeg 之前。若有人删掉抽取器
      // 层的空洞拒收，这里会因 path_provider 的 MissingPluginException 立即红。
      final File hollow = File(
        '${tmp.path}${Platform.pathSeparator}00014.m2ts',
      );
      hollow.writeAsBytesSync(
        List<int>.filled(kHollowMediaHeaderProbeBytes * 2, 0),
      );

      final String? cover = await extractVideoCover(
        videoPath: hollow.path,
        bookUid: 'video/local/bdmv-00014',
      );
      expect(cover, isNull);
    });

    test('正向对照：真容器头必须穿过拒收继续往下走', () async {
      // 上一条只钉住「空洞 -> null」。把 _extractVideoCoverUnlocked 改成无条件
      // `return null`，上一条照样绿。这条钉另一半：内容真实的文件不得被判据吞掉，
      // 它必须继续走到 AppPaths.videoCoversDirectory()——本测试无 path_provider
      // mock，于是抛。抛 = 判据放行了；拿到 null = 判据（或早退）把真文件也吞了。
      final File real = File('${tmp.path}${Platform.pathSeparator}00010.m2ts');
      real.writeAsBytesSync(realM2tsBytes());

      await expectLater(
        extractVideoCover(
          videoPath: real.path,
          bookUid: 'video/local/bdmv-00010',
        ),
        throwsA(anything),
        reason: '真容器头被判成空洞、或早退无条件返回 null 时，这里会拿到 null 而不是抛',
      );
    });
  });

  group('封面抽取器接线守卫（源码扫描 · BUG-1867）', () {
    late String source;
    late DartSource extractorAst;
    setUpAll(() {
      const String extractorPath =
          '../packages/fushi_engine/lib/media/video/video_cover_extractor.dart';
      source = File(extractorPath).readAsStringSync();
      extractorAst = DartSource.library(extractorPath);
    });

    test('空洞拒收是唯一一道门，且在 AppPaths / ffmpeg 之前', () {
      final int gate = source.indexOf(
        'if (!isRemoteInput && await hasHollowMediaHeader(videoPath))',
      );
      // 抽取器搬进引擎后不认识 app 的 AppPaths，建目录改经 enginePaths 装配点。
      // 仍钉同一条不变式：空洞拒收要排在建目录之前（否则为一个必然失败的输入
      // 先建目录）；只是标记要跟着换，不然 indexOf 得 -1、断言变成恒假。
      final int appPaths = source.indexOf('enginePaths.videoCoversDirectory()');
      final int embedded = source.indexOf(
        'await extractEmbeddedVideoCoverViaFfmpeg(',
      );
      expect(gate, greaterThanOrEqualTo(0), reason: '抽取器层必须有空洞拒收');
      expect(appPaths, greaterThan(gate), reason: '判据排在建目录之后 = 为一个必然失败的输入先建目录');
      expect(embedded, greaterThan(gate));
    });

    test('回填降级必须覆盖两段 ffmpeg，不能只降抽帧那一段', () {
      // 只给抽帧传 diagnosticOnly 的话，ffmpeg 缺失时内嵌封面那一段仍按错误级上报，
      // 34 条候选照样刷满用户可见错误日志——BUG-1867 只修了一半。
      final int embedded = source.indexOf(
        'await extractEmbeddedVideoCoverViaFfmpeg(',
      );
      // BUG-3044：抽帧改经 grabFirstNonBlackCoverFrame 按候选时刻跳黑帧，开关在
      // 这一层透传（首个候选沿用调用方的开关，补救候选恒为诊断级）。
      final int frame = source.indexOf('return grabFirstNonBlackCoverFrame(');
      expect(embedded, greaterThanOrEqualTo(0));
      expect(frame, greaterThan(embedded));
      final int embeddedFlag = source.indexOf(
        'diagnosticOnly: diagnosticOnly,',
        embedded,
      );
      final int frameFlag = source.indexOf(
        'diagnosticOnly: diagnosticOnly,',
        frame,
      );
      expect(embeddedFlag, greaterThan(embedded));
      expect(embeddedFlag, lessThan(frame), reason: '内嵌封面那一段没吃到开关');
      expect(frameFlag, greaterThan(frame), reason: '抽帧那一段没吃到开关');
    });

    test('hasHollowMediaHeader 读失败：记诊断 + 返回 false（不得当成空壳）', () {
      final FunctionDeclaration decl =
          extractorAst.declaration('hasHollowMediaHeader')
              as FunctionDeclaration;
      final List<FormalParameter> params =
          decl.functionExpression.parameters?.parameters ??
          const <FormalParameter>[];
      expect(params.map((FormalParameter p) => p.toSource()).toList(), <String>[
        'String path',
      ], reason: '签名变了（例如又长出 probeBytes 这种没有调用方的参数）');
      final FunctionBody fnBody = extractorAst.body('hasHollowMediaHeader');
      final List<TryStatement> tries = nodesOf<TryStatement>(fnBody);
      expect(tries, isNotEmpty, reason: 'hasHollowMediaHeader 必须有 try/catch');
      final TryStatement outerTry = tries.first;
      expect(outerTry.finallyBlock, isNotNull, reason: '必须保留 finally 关闭句柄');
      expect(outerTry.catchClauses, hasLength(1), reason: '应有读失败 catch 块');
      final String catchCode = extractorAst.code(outerTry.catchClauses.single);
      final int diag = catchCode.indexOf(
        "logDiagnostic('hasHollowMediaHeader'",
      );
      final int ret = catchCode.indexOf('return false;');
      expect(diag, greaterThanOrEqualTo(0), reason: '诊断必须落在 catch 块里');
      expect(ret, greaterThan(diag), reason: '读失败必须返回 false，不是 true');
    });

    test('hasHollowMediaHeader 不做同步文件 IO（书架回填在 UI isolate 上调它）', () {
      final String body = extractorAst.bodyCode('hasHollowMediaHeader');
      expect(
        body,
        isNot(matches(RegExp(r'\b\w+Sync\('))),
        reason: 'NAS 休眠 / 网络盘慢时同步 open / read 会逐行卡界面',
      );
    });
  });

  group('书库页与书库维护回填接线守卫（源码扫描）', () {
    late String source;
    late String page;
    late DartSource pageAst;
    setUpAll(() {
      source = File(
        '../packages/fushi_engine/lib/media/video/library/video_library_maintenance.dart',
      ).readAsStringSync();
      const String pagePath =
          'lib/src/pages/implementations/home_video_page.dart';
      page = File(pagePath).readAsStringSync();
      pageAst = DartSource.library(pagePath);
    });

    test('库页与书库维护都不自己补封面：抽帧回填是入库后增强队列的 worker（E5）', () {
      // 候选过滤、临界区重读、失败记账、诊断降级都在引擎的 VideoCoverEnrichment 里，
      // 由 packages/fushi_engine/test/media/library_enrichment/ 的行为用例钉住。
      for (final String src in <String>[source, page]) {
        for (final String gone in <String>[
          '_maybeBackfillCovers',
          '_backfillCovers',
          'CoverBackfillLedger',
          'diagnosticOnly: true',
        ]) {
          expect(src.contains(gone), isFalse, reason: '又长出了回填：$gone');
        }
      }
      // 封面落盘后书架怎么刷新：worker 写 video_books.cover_path，书库读缓存
      // （VideoLibraryProjection）按书库日志的 uid 增量自己带上，库页不另订阅完成流。
      expect(page.contains('libraryEnrichmentCompletions'), isFalse);
    });

    test('书库维护不做同步文件 IO（BUG-3756）', () {
      // 维护（封面路径自愈等）跑在库连接所在 isolate，视频 / 封面常在网络盘上，
      // 一次冷 stat 就能冻结界面与同 isolate 的互联 host 数秒。
      expect(
        source,
        isNot(matches(RegExp(r'(existsSync|statSync|lengthSync|listSync)\('))),
      );
    });

    test('库页与维护都不自己预判空洞：判据唯一真相源在抽取器层（BUG-1867）', () {
      // 同一事实两处真相源 + 同一文件两次 64KB 读。真门在
      // video_cover_extractor.dart 的 _extractVideoCoverUnlocked，所有调用方
      // （回填 / 导入 / 拆集 / host 服务）一并免疫，上层不必也不该重复。
      for (final String src in <String>[source, page]) {
        expect(
          src.contains('hasHollowMediaHeader'),
          isFalse,
          reason: '判据被复制到上层了；门只留在 video_cover_extractor.dart',
        );
      }
    });

    test('_pullToRefresh：显式刷新是唯一「重新获取」入口', () {
      final String pull = pageAst.bodyCode('_pullToRefresh');
      expect(pull, contains('retryFailedLibraryEnrichment('));
      expect(
        RegExp(r'retryFailedLibraryEnrichment\(').allMatches(page).length,
        1,
      );
    });
  });
}
