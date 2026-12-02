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

import 'dart:io';

import 'package:test/test.dart';

/// 引用了这些 API 的文件就算「触碰逐页缓存」：逐页缓存的目录 / 文件推导、两种缓存
/// 格式、整卷编排 [MangaOcrVolume]，以及能拿到缓存身份的入口——引擎签名
/// （`resolveEngineSignature` / 宿主统一入口 `resolveMangaOcrEngineSignature`，拼上
/// `mangaOcrPageCacheDirectory` 就是缓存目录）与
/// 页会话的 `ocrPage`（会写逐页缓存）。页级接口本身不交出缓存路径（`ocrPage` 只回
/// 页结果），这里把入口也列上，免得新宿主拿签名自己拼路径再删。
final RegExp _pageCacheApi = RegExp(
  r'mangaOcrPageCache(Directory|Root)|kMangaOcrPagesCacheDirName|'
  r'MangaOcrFilePageCache|MangaOcrImagePageCache|MangaOcrPageCacheStore|'
  r'MangaOcrVolume\b|resolve(MangaOcr)?EngineSignature|\.ocrPage\(|'
  r'\.pageFile\(',
);

/// 删除调用及其接收者（`dir.delete(` → `dir`，`job.dir.deleteSync(` → `job.dir`）。
final RegExp _delete = RegExp(
  r'([A-Za-z_\$][\w\$]*(?:\.[A-Za-z_\$][\w\$]*)*)?\.delete(Sync)?\(',
);

/// 与逐页缓存无关的删除（文件 → 各处删除的接收者，按出现顺序）。
const Map<String, List<String>> _unrelatedDeletes = <String, List<String>>{
  // 制卡裁图的临时目录（createScratchTemp → `_deleteTempDir(dir)`），与 OCR 缓存无关。
  'lib/src/media/manga/reader/manga_fushi_page.dart': <String>['dir'],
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

Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'))
    .where((File f) => !f.path.endsWith('.g.dart'));

String _key(File f) => f.path.replaceAll(r'\', '/');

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
    List<String> receivers(String source) => <String>[
      for (final RegExpMatch m in _delete.allMatches(source))
        m.group(1) ?? '<expr>',
    ];
    expect(
      receivers('if (await dir.exists()) await dir.delete(recursive: true);'),
      <String>['dir'],
    );
    expect(receivers('job.dir.deleteSync(recursive: true);'), <String>[
      'job.dir',
    ]);
    expect(receivers('await cacheRoot.delete(recursive: true);'), <String>[
      'cacheRoot',
    ]);
    expect(receivers('(await open()).delete();'), <String>['<expr>']);
  });

  test('触碰逐页缓存的宿主文件不手写删除，只经 MangaOcrVolume 的作废入口', () {
    final Map<String, List<String>> found = <String, List<String>>{};
    for (final String root in <String>[
      'lib',
      '../packages/fushi_engine/lib',
      '../packages/fushi_server/lib',
    ]) {
      for (final File file in _dartFiles(root)) {
        final String key = _key(file);
        if (_owners.contains(key)) continue;
        // 只看代码行：注释里提到缓存类名不算触碰。
        final String source = file
            .readAsLinesSync()
            .where((String line) => !line.trimLeft().startsWith('//'))
            .join('\n');
        if (!_pageCacheApi.hasMatch(source)) continue;
        final List<String> deletes = <String>[
          for (final RegExpMatch m in _delete.allMatches(source))
            m.group(1) ?? '<expr>',
        ];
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
