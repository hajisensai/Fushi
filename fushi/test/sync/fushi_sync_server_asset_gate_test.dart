import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource;
import 'fushi_sync_server_source_corpus.dart';

/// HBK-AUDIT-012 路径穿越闸门 + 资产包端点骨架的收敛守卫（TODO-2120）。
///
/// 背景——「按名字取/存/删一个资产包」这层此前在词典 / 书 / 本地音频 / 有声书四个域
/// 里逐字复制了四份（各约 60 行），路径穿越判断更是连同 position/progress 子路由一共
/// 抄了 7 遍。这段代码里含导出缓存 + ETag/Range 续传、上传临时目录的必清理、IOSink
/// 双重关闭保护，以及那道**安全闸门**——靠复制粘贴维持，加一个新媒体域就要再抄一遍，
/// 抄漏任何一处都是真事故（泄漏临时目录 / 续传验证器失效 / 或者直接是路径穿越漏洞）。
///
/// 行为层面的 403 断言已由 `fushi_sync_server_audio_test.dart`（localaudio /
/// audiobooks 两域的 GET/DELETE `%2e%2e%2fevil`）端到端覆盖。本文件锁的是**结构**：
/// 闸门只有一处实现、四个域都真的走它、视频域按设计不接入。
void main() {
  // B3 拆分后闸门与四域 handler 在 library.part.dart、视频域在 video.part.dart：
  // 「只有一处实现」这类计数断言必须扫主库 + 全部 part 的合并语料。
  final String src = readFushiSyncServerSource();

  test('路径穿越闸门只有一处实现', () {
    expect(
      RegExp(
        r'shelf\.Response\? _rejectUnsafeAssetId\(',
      ).allMatches(src).length,
      1,
      reason: '闸门必须唯一；再出现第二份实现就意味着有人又抄了一遍',
    );
    // 穿越判断（`..` 段 / 反斜杠）只有 _isTraversalId 一份，资产闸门与视频 id 的两处校验都
    // 调它；`contains('..')` 会把 `Wait... What` 这类名字当成穿越，任何地方都不许再写。
    expect(
      RegExp(r'bool _isTraversalId\(').allMatches(src).length,
      1,
      reason: '穿越判断必须唯一',
    );
    expect(
      RegExp(r'_isTraversalId\(').allMatches(src).length,
      4,
      reason: '定义 1 处 + 资产闸门 1 处 + 视频 id 2 处',
    );
    expect(
      RegExp(r"contains\('\.\.'\)").hasMatch(src),
      isFalse,
      reason: '有人在新端点里手抄了穿越判断，请改调 _rejectUnsafeAssetId',
    );
  });

  test('四个资产域都经过共享闸门', () {
    for (final String label in <String>[
      "'dictionary name'",
      "'book title'",
      "'displayName'",
      "'bookKey'",
    ]) {
      // 容忍 dart format 把实参拆成多行（`_rejectUnsafeAssetId(\n  name,\n  'x',\n)`）。
      expect(
        src.contains('_rejectUnsafeAssetId($label)') ||
            RegExp(
              '_rejectUnsafeAssetId\\(\\s*[^,]+,\\s*$label,?\\s*\\)',
            ).hasMatch(src),
        isTrue,
        reason: '$label 域必须经共享闸门校验资产名',
      );
    }
  });

  test('资产包 GET/PUT/DELETE 骨架只有一处实现，四个域都走它', () {
    expect(
      RegExp(
        r'Future<shelf\.Response> _serveAssetPackage\(',
      ).allMatches(src).length,
      1,
      reason: '资产包端点骨架必须唯一',
    );
    expect(
      RegExp(r'return _serveAssetPackage\(').allMatches(src).length,
      4,
      reason:
          '词典 / 书 / 本地音频 / 有声书四域都必须走共享骨架；'
          '新增媒体域也应走它，而不是再抄一份 switch',
    );
  });

  test('骨架保住三条易抄漏的约束：导出缓存 ETag、临时目录必清、IOSink 双重关闭', () {
    final DartSource server = DartSource.files(fushiSyncServerFiles());
    // 发包那一半（GET）与有声书增量包共用，单独成函数；骨架必须经它发。
    expect(
      server.bodyCode('_serveAssetPackage'),
      contains('return _serveExportedPackage('),
    );
    final String body =
        server.bodyCode('_serveAssetPackage') +
        server.bodyCode('_serveExportedPackage');

    expect(
      body.contains('ExportPackageCache.etagFor(file)'),
      isTrue,
      reason: '包下载必须带 ETag 作 If-Range 验证器，否则续传会拼错字节',
    );
    expect(
      body.contains(
            'final ExportPackageCache exportCache = _exportCache.value;',
          ) &&
          body.contains('exportCache.obtain('),
      isTrue,
      reason: '包导出必须经进程级缓存（按库连接身份建，见 library_generation.dart；否则每次请求重新打包）',
    );
    // 清理改成 async delete（BUG-3756：host 路径上不留同步文件 IO），约束本身不变。
    expect(
      body.contains('await tmpDir.delete(recursive: true)'),
      isTrue,
      reason: '上传临时目录必须在 finally 里清理，否则每次导入泄漏一个目录',
    );
    expect(
      body.contains('} finally {'),
      isTrue,
      reason: '临时目录清理必须在 finally，不能只在成功路径',
    );
    expect(
      body.contains(r"'$id$tempExtension'"),
      isFalse,
      reason:
          '上传临时文件必须使用固定安全名，不得直接拼接原始 URL id（Windows 上含 `?` `:` 等非法字符必报 errno 123）',
    );
    expect(
      body.contains(r"'upload$tempExtension'"),
      isTrue,
      reason: '上传临时文件应在独占 tmpDir 内使用固定安全名 upload<ext>',
    );
    expect(
      body.contains('await sink.addStream(request.read())'),
      isTrue,
      reason: '上传流必须经 sink.addStream 写入（保留背压并避免写失败时继续空读）',
    );
  });

  test('视频域按设计不接入共享闸门（视频 id 合法含 /）', () {
    // 视频 bookUid 形如 `video/xxx`，走共享闸门会把全部视频端点判成 403。
    expect(
      src.contains(r'_rejectUnsafeAssetId(videoId'),
      isFalse,
      reason: '视频 id 合法含 /，不得接入禁止 / 的资产闸门',
    );
    expect(src.contains('_extractVideoId'), isTrue, reason: '视频 id 有自己的专用校验');
  });
}
