import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource;
import '../helpers/source_guard.dart';

/// BUG-2097 回归守卫：推荐包下载**不得**再由新手引导页持有。
///
/// 根因形态是结构性的，不是某一行文案：下载器、进度 notifier 和 `CancelToken`
/// 曾是 `_OnboardingWizardPageState` 的字段，而它的 `dispose()` 里有一句
/// `_packCancelToken?.cancel()`。于是「点下载 → 走下一步 → 走完向导」这条最普通
/// 的路径上，向导一 pop 就把 9.5 GB 的下载静默掐断，用户既没被告知、也没有任何
/// 地方还能看到它。所以这里守三件事：
/// 1. 向导页自己不持有取消令牌/下载器（否则「后台下载」随时可能被 dispose 掐断）；
/// 2. 任务的所有权在 `AppModel` 上的 controller 里；
/// 3. 存在一个**不依赖向导**的可见入口（首页迷你条），否则「在后台跑」等于没跑。
///
/// 2026-12-10 用户拍板：推荐包走整份备份导入、不安全，新手引导里的推荐包步骤、
/// 设置 › 通用里的下载行、CLI / 控制通道的 dict pack-* 全部下线（代码留着以备加回）；
/// 向导页从此不再碰推荐包下载，第 1 条照样守着，防止将来加回时重走 BUG-2097 的形状。
void main() {
  String read(String relativePath) =>
      maskCommentsAndStrings(File(relativePath).readAsStringSync());

  const String wizardPath =
      'lib/src/pages/implementations/onboarding_wizard_page.dart';
  const String appModelPath = 'lib/src/models/app_model.dart';
  const String homePagePath = 'lib/src/pages/implementations/home_page.dart';
  const String controllerPath =
      'lib/src/onboarding/recommended_pack_download_controller.dart';

  test('新手引导页不再持有推荐包下载的取消令牌与下载器', () {
    final String code = read(wizardPath);
    expect(
      code.contains('CancelToken'),
      isFalse,
      reason:
          '向导页一旦自己拿着取消令牌，它的 dispose 就能把后台下载掐断'
          '——BUG-2097 的根因就是这个形状',
    );
    expect(
      code.contains('RecommendedPackDownloader('),
      isFalse,
      reason: '下载器实例必须由 app 级 controller 持有，页面只是视图',
    );
  });

  test('推荐包下载任务的所有权挂在 AppModel 上', () {
    final String code = read(appModelPath);
    expect(
      code.contains('RecommendedPackDownloadController('),
      isTrue,
      reason: '任务生命周期必须与 app 一致，不能与某个页面的 State 同生共死',
    );
    expect(
      code.contains('recommendedPackDownloadController.dispose()'),
      isTrue,
      reason: 'app 级 controller 必须在 AppModel.dispose 里收口',
    );
  });

  // ── BUG-2165 ──────────────────────────────────────────────────────────
  //
  // BUG-2097 的三条守住了「任务不被掐断」，但用户又报了一次同一件事：
  // 「会不会好像不会在后台下载，如果后台下载的话需要给个地方看进度」。因为唯一的
  // 可见入口埋在「设置 tab → 系统分类 → 通用第 5 项」，而新用户走完引导落在首页，
  // 屏幕上一个像素都不说明它还在下。

  test('存在跨全部 home tab 的常驻进度入口', () {
    final String home = read(homePagePath);
    expect(
      home.contains('RecommendedPackDownloadMiniBar('),
      isTrue,
      reason:
          '设置里那一行要三步才够得着、且不在任何必经路径上；'
          '「能看到进度」必须有一个用户不用去找的地方',
    );
    // 光断言这两个串各自出现过是**恒真**的：`_bodyWithMiniBar` 在本条 bug 之前
    // 就存在，把 `RecommendedPackDownloadMiniBar()` 挪进只有移动端那一支，两条
    // 断言照样全绿。真正要钉的是「迷你条在那个共用点的函数体**里**」。
    // 成员按语法树取（BUG-5876；改名 / 挪走时报出新落点），注释与字符串掩成空白。
    final DartSource homePage = DartSource.library(homePagePath);
    String memberBody(String name) => maskCommentsAndStrings(
      homePage.declarationCode(name, owner: '_HomePageState'),
    );
    final String body = memberBody('_bodyWithMiniBar');
    expect(
      body.contains('RecommendedPackDownloadMiniBar('),
      isTrue,
      reason:
          '迷你条必须挂在两套布局（移动底栏 / 桌面 rail）的共用点里，'
          '否则换个平台就看不见',
    );
    // 每套布局都得走这个共用点，否则「共用」本身是假的。原来按「出现次数 ≥ 4」
    // 数（一处定义 + 移动 / 桌面 rail / 隐藏的 macOS 原生侧栏壳各一处）；隐藏
    // 设计系统整删后只数次数既对不上、也说明不了是哪套布局漏了，改成逐个布局
    // 钉调用链：移动布局直接调共用点；两套宽屏布局（MD3 rail、Apple 侧栏壳）都
    // 经 `_homeContentPane()`，后者调共用点。
    expect(
      memberBody('_buildMobileLayout'),
      contains('_bodyWithMiniBar()'),
      reason: '移动布局必须经共用点挂迷你条',
    );
    expect(
      memberBody('_homeContentPane'),
      contains('_bodyWithMiniBar()'),
      reason: '宽屏内容区必须经共用点挂迷你条',
    );
    for (final String wideLayout in <String>[
      '_buildDesktopLayout',
      '_appleSidebarShell',
    ]) {
      expect(
        memberBody(wideLayout),
        contains('_homeContentPane()'),
        reason: '$wideLayout 必须用共用的宽屏内容区，否则这套布局看不见迷你条',
      );
    }
  });

  test('状态机认得「盘上有半截但没在下」这一态', () {
    final String controller = read(controllerPath);
    expect(
      controller.contains('paused'),
      isTrue,
      reason:
          '磁盘有四种状态。把 paused 折回 idle，'
          '「躺着 3 GB 半截」就与「什么都没有」不可区分：'
          '判据是 isActive 的可见入口全部不渲染，那 3 GB 既看不见也续不上',
    );
    expect(
      controller.contains('partialBytesIn('),
      isTrue,
      reason:
          '半截也是进度：不读它，暂停态报不出「已下 3.2 GB」，'
          '续传还会从 0 起跳',
    );
  });
}
