// 覆盖边界（勿误读）：本文件只验 reader 侧 JS 载荷的**语义**——生成函数返回的那个字符串
// 里有什么、行为契约对不对。它证明不了这个载荷真的被拼进最终注入 WebView 的 setup 脚本。
// 「装配完整性」（每个引擎文件都按 manifest.json 装进该 view mode 的注入脚本）由
// test/reader/reader_engine_bundle_test.dart 集中守——清单与磁盘不一致、某个 mode
// 少装 / 多装一个模块都会立刻转红，本文件不会。
// 改这里前先分清你要锁的是语义还是注入，别在本文件里重造装配断言。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';

/// TODO-1349（BUG-671，BUG-661 续）回归守卫（生成产物扫描，CI 可跑）：往前翻
/// `restoreProgress(0.99)`（章尾语义）必须落到该章**最后部分**；尾图若迟到 load，
/// 由 `_sharedInitImages` 的 load 回调按登记的语义锚重锚到真实章末（连续走
/// `scrollToChapterEnd`，分页走 `scrollToProgressPaged`）。
void main() {
  String norm(String s) => s.replaceAll(RegExp(r'\s+'), ' ');
  final String paged = norm(readerEngineModeJs(ReaderViewMode.paginated));
  final String continuous = norm(readerEngineModeJs(ReaderViewMode.continuous));

  group('BUG-671 sparse cover chapter backward-turn lands at chapter end', () {
    test(
      'continuous restoreProgress(>=0.99) registers reanchor + lands at end',
      () {
        expect(
          continuous.contains(
            'this.registerImageLateAnchor({progress: progress}); this.scrollToChapterEnd();',
          ),
          isTrue,
          reason: '连续 restoreProgress 章末分支须置重锚资格 + 落章末',
        );
      },
    );

    test('image load callback reanchors continuous via scrollToChapterEnd', () {
      // BUG-1140 第二轮：分派从 load 回调内联搬进共享的 reapplyImageLateAnchor；落法由各
      // mode 的 _alignLateAnchorProgress 回答（不在 core 里判别 shell——scrollToProgressPaged
      // 两 shell 都有，靠它判别曾让连续误走分页分支不重锚）。
      for (final String shell in <String>[paged, continuous]) {
        expect(
          shell.contains('r.reapplyImageLateAnchor()'),
          isTrue,
          reason: 'load 回调须触发语义重锚',
        );
        expect(
          shell.contains('return this._alignLateAnchorProgress(p);'),
          isTrue,
          reason: 'progress 锚交给 mode 的落法',
        );
      }
      expect(
        continuous.contains(
          '_alignLateAnchorProgress: function(progress) { '
          'if (progress >= 0.99) this.scrollToChapterEnd();',
        ),
        isTrue,
        reason: '连续重锚须在 >=0.99 时调 scrollToChapterEnd',
      );
      expect(
        paged.contains('this.scrollToProgressPaged(rctx, progress);'),
        isTrue,
        reason: '分页重锚走 scrollToProgressPaged',
      );
    });

    test('continuous paginate clears the image late anchor', () {
      final int pIdx = continuous.indexOf('paginate: function(direction) {');
      expect(pIdx, greaterThan(0));
      final String window = continuous.substring(
        pIdx,
        (pIdx + 200).clamp(0, continuous.length),
      );
      expect(
        window.contains('this.clearImageLateAnchor();'),
        isTrue,
        reason: '连续 paginate 须清重锚资格（避免尾图 late-load 拽回用户已翻走的位置）',
      );
    });
  });
}
