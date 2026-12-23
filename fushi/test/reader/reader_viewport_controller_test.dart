import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_viewport_controller.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/adaptive/fushi_fold_posture.dart';
import 'package:fushi_core/fushi_core.dart';

/// G6：阅读器 State 拆出的视口与排版尺寸子域 [ReaderViewportController]，直接行为测试。
///
/// 页面怎么编排（回喂 inset、重下发样式、整书重载、`_syncPageSize`）由阅读器页合并语料的
/// 源码守卫钉住（`reader_window_resize_repaginate_guard_test` /
/// `reader_init_page_width_guard_static_test` 等）；这里钉对象自身的语义。
void main() {
  ReaderViewportController controller({VoidCallback? onResizeSettled}) =>
      ReaderViewportController(onResizeSettled: onResizeSettled ?? () {});

  test('系统 inset：四边安全区（含横屏左右刘海）任一变化都报告并保存', () {
    final ReaderViewportController vp = controller();
    expect(vp.adoptSystemInsets(EdgeInsets.zero), isFalse);
    expect(vp.adoptSystemInsets(const EdgeInsets.only(top: 24)), isTrue);
    expect(vp.topInset, 24);
    expect(vp.bottomInset, 0);
    expect(vp.leftInset, 0);
    expect(vp.rightInset, 0);
    // 横屏安全区（left / right）参与正文排版并透传给 WebView。
    expect(
      vp.adoptSystemInsets(const EdgeInsets.only(top: 24, left: 10)),
      isTrue,
    );
    expect(vp.leftInset, 10);
    expect(
      vp.adoptSystemInsets(const EdgeInsets.only(top: 24, left: 10, right: 44)),
      isTrue,
    );
    expect(vp.rightInset, 44);
    expect(
      vp.adoptSystemInsets(const EdgeInsets.only(top: 24, left: 10, right: 44)),
      isFalse,
    );
    expect(
      vp.adoptSystemInsets(
        const EdgeInsets.only(top: 24, bottom: 16, left: 10, right: 44),
      ),
      isTrue,
    );
    expect(vp.bottomInset, 16);
  });

  test('动效开关：默认开，变了才报告', () {
    final ReaderViewportController vp = controller();
    expect(vp.motionEnabled, isTrue);
    expect(vp.adoptMotionEnabled(true), isFalse);
    expect(vp.adoptMotionEnabled(false), isTrue);
    expect(vp.motionEnabled, isFalse);
    expect(vp.adoptMotionEnabled(false), isFalse);
  });

  test('折叠姿态：设置未就绪时只记录、不要求重载', () {
    final ReaderViewportController vp = controller();
    expect(vp.foldState, same(FushiFoldState.flat));
    expect(vp.windowSize, Size.zero);
    expect(
      vp.adoptFoldPosture(
        fold: FushiFoldState.flat,
        windowSize: const Size(800, 600),
        settings: null,
        spreadDocumentLoaded: false,
      ),
      isFalse,
    );
    expect(vp.windowSize, const Size(800, 600));
    expect(vp.spreadGutterPx, 0, reason: '无折痕没有铰链缝');
  });

  test('中缝 = 正文 content-box 中线：页边距按视口宽算，左右安全区不等时跟着偏', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setMarginLeft(5);
    await settings.setMarginRight(5);
    final ReaderViewportController vp = controller();
    expect(vp.spreadSpineX(settings, width: 1000), 500);
    vp.adoptSystemInsets(const EdgeInsets.only(left: 48));
    // 正文左缘 50 + 48、右缘 950。
    expect(vp.spreadSpineX(settings, width: 1000), 524);
  });

  test('窗口全屏镜像与串行闸', () {
    final ReaderViewportController vp = controller();
    expect(vp.windowFullscreen, isFalse);
    expect(vp.adoptWindowFullscreen(false), isFalse);
    expect(vp.adoptWindowFullscreen(true), isTrue);
    expect(vp.windowFullscreen, isTrue);
    expect(vp.beginFullscreenTransition(), isTrue);
    expect(vp.beginFullscreenTransition(), isFalse, reason: '往返在途不重入');
    vp.endFullscreenTransition();
    expect(vp.beginFullscreenTransition(), isTrue);
  });

  test('BUG-111：content-ready 基线取 JS 实际分页尺寸，settle 后的真实视口能检出差异', () {
    final ReaderViewportController vp = controller();
    // 界面缩放未 settle：setup 脚本按偏窄的 600 宽分页。
    vp.notePaginatedSize(const Size(600, 800));
    vp.adoptPaginatedBaseline();
    final ({bool width, bool height}) settled = vp.takeViewportResize(
      const Size(1000, 800),
    );
    expect(settled.width, isTrue);
    expect(settled.height, isFalse);
    // 基线已推进：同一尺寸再判不重排（两条 resize 通道去重幂等）。
    final ({bool width, bool height}) again = vp.takeViewportResize(
      const Size(1000, 800),
    );
    expect(again.width || again.height, isFalse);
  });

  test('BUG-210：sub-pixel 抖动不推进基线也不重排', () {
    final ReaderViewportController vp = controller();
    vp.notePaginatedSize(const Size(1000, 800));
    vp.adoptPaginatedBaseline();
    final ({bool width, bool height}) jitter = vp.takeViewportResize(
      const Size(1000.4, 800.3),
    );
    expect(jitter.width || jitter.height, isFalse);
    final ({bool width, bool height}) real = vp.takeViewportResize(
      const Size(1001.2, 800),
    );
    expect(real.width, isTrue);
  });

  test('布局约束通道：超阈值才武装 50ms 尾沿防抖，拖拽期不堆积', () {
    fakeAsync((FakeAsync async) {
      int settled = 0;
      final ReaderViewportController vp = controller(
        onResizeSettled: () => settled++,
      );
      vp.noteLayoutConstraints(BoxConstraints.tight(const Size(800, 600)));
      async.elapse(const Duration(milliseconds: 100));
      expect(settled, 1, reason: '首帧高从 0 变化，按纯谓词也算一次');
      vp.noteLayoutConstraints(BoxConstraints.tight(const Size(800, 600)));
      async.elapse(const Duration(milliseconds: 100));
      expect(settled, 1, reason: '同一尺寸多帧重建不起 timer');
      for (int i = 1; i <= 5; i++) {
        vp.noteLayoutConstraints(
          BoxConstraints.tight(Size(800 + i * 10.0, 600)),
        );
        async.elapse(const Duration(milliseconds: 20));
      }
      expect(settled, 1, reason: '拖拽中途每次重新计时');
      async.elapse(const Duration(milliseconds: 50));
      expect(settled, 2, reason: '停手后最终尺寸落一次');
      vp.noteLayoutConstraints(const BoxConstraints());
      async.elapse(const Duration(milliseconds: 100));
      expect(settled, 2, reason: '无界约束不参与');
    });
  });

  test('dispose 取消在途的 resize 防抖', () {
    fakeAsync((FakeAsync async) {
      int settled = 0;
      final ReaderViewportController vp = controller(
        onResizeSettled: () => settled++,
      );
      vp.armResizeDebounce();
      vp.dispose();
      async.elapse(const Duration(milliseconds: 100));
      expect(settled, 0);
    });
  });
}
