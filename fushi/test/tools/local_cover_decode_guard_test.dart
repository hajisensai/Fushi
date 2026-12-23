// tests-for-changes: fushi/lib/**

/// 本地图片两条约束（按文件记账，只减不增）：
///
/// 1. 封面走 `resizedFileImage` / `presentCoverImage`（限尺寸解码、换图能驱逐）。裸
///    `FileImage(` 与不带 `cacheWidth` / `cacheHeight` 的 `Image.file(` 是整幅解码，只有
///    真要看原图的地方才留，逐个登记理由。BUG-959：原生分辨率的封面整帧进缓存，十几张
///    就撑爆 ImageCache，滚动时反复淘汰重解。
/// 2. 返回组件 / 图源的同步函数（build 路径）里不做 `existsSync()`：读
///    `LocalCoverPresence`（或页面自己的 `AsyncFileExistenceCache`）。
@TestOn('vm')
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

import '../helpers/source_corpus.dart';

/// 允许的整幅解码：文件 → 次数。
const Map<String, int> _kFullDecode = <String, int>{
  // 看原图 / 可放大。
  'lib/src/media/audiobook/lyrics_player/lyrics_illustrations.dart': 1,
  'lib/src/reader/illustration_zoom_viewer.dart': 1,
  'lib/src/reader/reader_gallery_page.dart': 3,
  'lib/src/media/manga/audio/manga_audio_review_page.dart': 1,
  'lib/src/pages/implementations/crop_image_dialog_page.dart': 1,
  // 卡片里的图：制卡字段原图。
  'lib/src/pages/implementations/srs/srs_field_editors.dart': 1,
  'lib/src/pages/implementations/srs/srs_fushi_card_view.dart': 1,
  // 原图源交给消费端按显示尺寸包 ResizeImage（不能嵌套，所以这里不包）。
  'lib/src/pages/implementations/reader_fushi/lyrics.part.dart': 1,
  'lib/src/pages/implementations/music/music_lyrics_backdrop.dart': 1,
  'lib/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart': 1,
  // 随包素材。
  'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_assets.dart':
      1,
  // evictLocalCoverCache 用来清缓存的键。
  'lib/src/utils/cover_image.dart': 1,
};

/// 允许的 build 路径同步存在性检查：文件 → 次数。
const Map<String, int> _kSyncExists = <String, int>{
  // 页图边看边下载：「不在」随时会变成「在」，按路径记住的答案会让一览一直缺图。
  'lib/src/media/manga/reader/page/manga_reader_navigator.dart': 1,
  // 只在换歌、重取封面图源时问一次。
  'lib/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart': 1,
  // 悬停速览的后台取数函数里（每次打开一次、几条），不是 build；缺失要当场落到回退封面。
  'lib/src/pages/implementations/home_nav_peek.dart': 3,
};

class _Visitor extends RecursiveAstVisitor<void> {
  int fullDecodes = 0;
  int syncExists = 0;

  void _creation(String name, AstNode node, ArgumentList arguments) {
    if (name != 'FileImage' && name != 'Image.file') return;
    // 清缓存的键，不解码。
    if (node.parent case final MethodInvocation call
        when identical(call.realTarget, node) &&
            call.methodName.name == 'evict') {
      return;
    }
    if (RegExp(r'\bcache(Width|Height):').hasMatch(arguments.toSource())) {
      return;
    }
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is Statement || n is FunctionBody) break;
      if (RegExp(r'^(const )?ResizeImage\b').hasMatch(n.toSource())) return;
    }
    fullDecodes++;
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    super.visitInstanceCreationExpression(node);
    _creation(node.constructorName.toSource(), node, node.argumentList);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    // 未解析的 AST 里不带 new / const 的构造就是方法调用。
    final String name = <String>[
      if (node.realTarget case final Expression receiver) receiver.toSource(),
      node.methodName.name,
    ].join('.');
    _creation(name, node, node.argumentList);
    if (node.methodName.name == 'existsSync' && _inBuildPath(node)) {
      syncExists++;
    }
  }

  static bool _inBuildPath(AstNode node) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      final (TypeAnnotation?, FunctionBody)? function = switch (n) {
        final MethodDeclaration m => (m.returnType, m.body),
        final FunctionDeclaration f => (
          f.returnType,
          f.functionExpression.body,
        ),
        _ => null,
      };
      if (function == null) continue;
      if (function.$2.isAsynchronous) return false;
      if (RegExp(
        r'^(List<)?(Widget|ImageProvider)\b',
      ).hasMatch(function.$1?.toSource() ?? '')) {
        return true;
      }
    }
    return false;
  }
}

_Visitor _scan(String source) {
  final _Visitor visitor = _Visitor();
  parseString(content: source, throwIfDiagnostics: false).unit.accept(visitor);
  return visitor;
}

void main() {
  final Map<String, _Visitor> actual = <String, _Visitor>{
    for (final SourceFile f in dartSourcesUnder('lib'))
      if (f.text.contains('FileImage(') ||
          f.text.contains('Image.file(') ||
          f.text.contains('existsSync('))
        f.path: _scan(f.text),
  };

  Map<String, int> counts(int Function(_Visitor v) of) => <String, int>{
    for (final MapEntry<String, _Visitor> e in actual.entries)
      if (of(e.value) > 0) e.key: of(e.value),
  };

  test('本地图片整幅解码只在登记过的看原图处', () {
    expect(
      counts((_Visitor v) => v.fullDecodes),
      _kFullDecode,
      reason:
          '封面 / 缩略图用 resizedFileImage(file, width: …) 或 presentCoverImage(path)；'
          '真要原图才登记。减少了就同步调低。',
    );
  });

  test('build 路径不做同步 existsSync', () {
    expect(
      counts((_Visitor v) => v.syncExists),
      _kSyncExists,
      reason:
          '每张卡每次重建一次同步磁盘 IO。用 presentCoverImage(path) / '
          'LocalCoverPresence.instance.mayExist(path)，并让页面订阅它。',
    );
  });

  test('判据自检（变异）', () {
    int full(String body) => _scan('f() { $body }').fullDecodes;
    expect(full('return FileImage(x);'), 1);
    expect(full('return Image.file(x, fit: a);'), 1);
    expect(full('return Image.file(x, cacheWidth: 3);'), 0);
    expect(full('return ResizeImage(FileImage(x), width: 3);'), 0);
    expect(
      full('return ResizeImage.resizeIfNeeded(3, null, FileImage(x));'),
      0,
    );
    expect(full('FileImage(x).evict();'), 0);
    expect(full('return Image..file(x);'), 1);
    int exists(String s) => _scan(s).syncExists;
    expect(exists('class A { Widget b() => c.existsSync() ? d : e; }'), 1);
    expect(exists('ImageProvider? f() { return g.existsSync() ? h : i; }'), 1);
    expect(exists('Widget b() { x(() { y.existsSync(); }); }'), 1);
    expect(exists('Future<Widget> b() async => c.existsSync() ? d : e;'), 0);
    expect(exists('bool b() => c.existsSync();'), 0);
  });
}
