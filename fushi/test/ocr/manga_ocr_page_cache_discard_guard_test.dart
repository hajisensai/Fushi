// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

/// 守卫：漫画 OCR 逐页缓存的作废只许经 `MangaOcrVolume.discardPageCaches` /
/// `discardCachedPages` 这一个入口。
///
/// 历史（BUG-2813 及其同类）：重新识别前「删哪些签名目录」原先各处手写——app 的
/// 向导、阅读器、服务端 `ocr manga --redo` 各删一遍，服务端那份只删当前签名，
/// 漏了「只缺行几何」的同源旧签名目录，整卷任务随后拿旧目录只补几何、文字一个不
/// 重认。现判据收进 `manga_ocr_volume_runner.dart`；凡触碰逐页缓存的宿主文件
/// （引用了逐页缓存 API 的文件）不得自己 `.delete(`。
///
/// 账本只记与逐页缓存无关、但同文件里确有的删除（键 = 文件，值 = 每处删除的接收者
/// 表达式，按出现顺序，附理由）；必须与现状逐项相等。只记次数时，把一处允许的删除
/// 换成删缓存目录、次数不变就查不出来，所以记到接收者：新增删除或换了删的对象都会
/// 红，要么改走入口，要么在这里写明理由。
library;

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// 引用了这些 API 的文件就算「触碰逐页缓存」：逐页缓存的目录 / 文件推导、两种缓存
/// 格式、整卷编排 [MangaOcrVolume]，以及能拿到缓存身份的入口——引擎签名
/// （`resolveEngineSignature` / 宿主统一入口 `resolveMangaOcrEngineSignature`，拼上
/// `mangaOcrPageCacheDirectory` 就是缓存目录）与
/// 页会话的 `ocrPage`（会写逐页缓存）。页级接口本身不交出缓存路径（`ocrPage` 只回
/// 页结果），这里把入口也列上，免得新宿主拿签名自己拼路径再删。
final RegExp _pageCacheApi = RegExp(
  r'mangaOcrPageCache(?:Directory|Root)|kMangaOcrPagesCacheDirName|'
  r'MangaOcrFilePageCache|MangaOcrImagePageCache|MangaOcrPageCacheStore|'
  r'MangaOcrVolume\b|resolve(?:MangaOcr)?EngineSignature|\.ocrPage\(|'
  r'\.pageFile\(',
);

/// 接收者标识符链（`dir` → `dir`，`job.dir` → `job.dir`，`open().dir` → `<expr>.dir`，
/// 其它复杂表达式 → `<expr>`）。链尾的成员名必须留着：都记成 `<expr>` 就认不出换了
/// 删的对象。
String _receiverChain(Expression target) {
  if (target is ThisExpression) return 'this';
  if (target is SimpleIdentifier) return target.name;
  if (target is PrefixedIdentifier) {
    return '${target.prefix.name}.${target.identifier.name}';
  }
  if (target is PropertyAccess) {
    final Expression? inner = receiverOf(target);
    if (inner != null) {
      return '${_receiverChain(inner)}.${target.propertyName.name}';
    }
  }
  return '<expr>';
}

/// 按语法树提取 [unit] 中所有 `.delete(` / `.deleteSync(` 调用的接收者（含级联段）。
List<String> _deleteReceiversInUnit(CompilationUnit unit) {
  final List<String> receivers = <String>[];
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    final String name = call.methodName.name;
    if (name != 'delete' && name != 'deleteSync') continue;
    final Expression? target = receiverOf(call);
    if (target == null) continue;
    receivers.add(_receiverChain(target));
  }
  return receivers;
}

/// 自检用：解析一段语句或完整源码并提取删除接收者。
List<String> _deleteReceiversInSnippet(String source) {
  final ParseStringResult direct = parseString(
    content: source,
    throwIfDiagnostics: false,
  );
  if (direct.errors.isEmpty) return _deleteReceiversInUnit(direct.unit);
  final ParseStringResult wrapped = parseString(
    content: 'Future<void> _() async {\n$source\n}',
    throwIfDiagnostics: false,
  );
  return _deleteReceiversInUnit(
    wrapped.errors.length < direct.errors.length ? wrapped.unit : direct.unit,
  );
}

/// 与逐页缓存无关的删除（文件 → 各处删除的接收者，按出现顺序）。
const Map<String, List<String>> _unrelatedDeletes = <String, List<String>>{
  // 删本地 OCR 模型目录（deleteModels），不是逐页缓存。
  '../packages/fushi_engine/lib/ocr/manga_ocr_service_impl.dart': <String>[
    'dir',
  ],
  // `ocr models rm` / status 校验不过时删模型文件，不是逐页缓存。
  '../packages/fushi_server/lib/src/commands/ocr_commands.dart': <String>[
    'model',
  ],
  // 互联 host 只拿签名做内容去重（MangaOcrContentCache）；删的依次是上传暂存文件
  // （`_deleteQuietly(file)`）、任务卷目录里的页图、过期任务目录与孤儿卷目录，都是
  // host 自己的临时目录。
  '../packages/fushi_engine/lib/sync/fushi_manga_ocr_host.dart': <String>[
    'file',
    'entity',
    'job.dir',
    'entity',
  ],
};

/// 入口本身（及逐页缓存的格式定义）可以删。
const Set<String> _owners = <String>{
  '../packages/fushi_engine/lib/ocr/manga_ocr_volume_runner.dart',
  '../packages/fushi_engine/lib/ocr/manga_ocr_page_cache_store.dart',
};

void main() {
  test('能拿到缓存身份的入口都算触碰逐页缓存（只调页会话 / 只拿签名也算）', () {
    for (final String source in <String>[
      "await session.ocrPage('p1.png');",
      'final String sig = await service.resolveEngineSignature();',
      'await resolveMangaOcrEngineSignature(service)',
      'MangaOcrVolume.open(engine: e, imageDirPath: d, engineSignature: s)',
      'mangaOcrPageCacheDirectory(dir, sig)',
      'mangaOcrPageCacheRoot(dir)',
    ]) {
      expect(_pageCacheApi.hasMatch(source), isTrue, reason: source);
    }
    expect(
      _pageCacheApi.hasMatch('MangaOcrVolumeEvent event'),
      isFalse,
      reason: '整卷事件类型不碰缓存',
    );
  });

  test('删除按接收者记账：换了删的对象次数不变也认得出来', () {
    expect(
      _deleteReceiversInSnippet(
        'if (await dir.exists()) await dir.delete(recursive: true);',
      ),
      <String>['dir'],
    );
    expect(
      _deleteReceiversInSnippet('job.dir.deleteSync(recursive: true);'),
      <String>['job.dir'],
    );
    expect(
      _deleteReceiversInSnippet('await cacheRoot.delete(recursive: true);'),
      <String>['cacheRoot'],
    );
    expect(_deleteReceiversInSnippet('(await open()).delete();'), <String>[
      '<expr>',
    ]);
    expect(
      _deleteReceiversInSnippet('open().cacheDir.delete(); this.dir.delete();'),
      <String>['<expr>.cacheDir', 'this.dir'],
    );
  });

  test('触碰逐页缓存的宿主文件不手写删除，只经 MangaOcrVolume 的作废入口', () {
    final Map<String, List<String>> found = <String, List<String>>{};
    for (final String root in <String>[
      'lib',
      '../packages/fushi_engine/lib',
      '../packages/fushi_server/lib',
    ]) {
      for (final SourceFile file in dartSourcesUnder(root)) {
        final String key = file.path;
        if (_owners.contains(key)) continue;
        // 只看代码：注释（行注释、行尾注释、块注释）里提到缓存类名不算触碰。
        final String source = file.masked;
        if (!_pageCacheApi.hasMatch(source)) continue;
        final List<String> deletes = _deleteReceiversInUnit(file.unit);
        if (deletes.isNotEmpty) found[key] = deletes;
      }
    }
    expect(
      found,
      _unrelatedDeletes,
      reason:
          '逐页缓存的作废改走 MangaOcrVolume.discardPageCaches / '
          'discardCachedPages（含同源旧签名，BUG-2813）；与缓存无关的删除'
          '写进 _unrelatedDeletes 并附理由',
    );
  });
}
