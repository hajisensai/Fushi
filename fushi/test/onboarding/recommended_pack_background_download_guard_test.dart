import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// BUG-2097 回归守卫：推荐包下载**不得**再由新手引导页持有。
///
/// 根因形态是结构性的，不是某一行文案：下载器、进度 notifier 和 `CancelToken`
/// 曾是 `_OnboardingWizardPageState` 的字段，而它的 `dispose()` 里有一句
/// `_packCancelToken?.cancel()`。于是「点下载 → 走下一步 → 走完向导」这条最普通
/// 的路径上，向导一 pop 就把 9.5 GB 的下载静默掐断，用户既没被告知、也没有任何
/// 地方还能看到它。所以这里守三件事：
/// 1. 向导页自己不再持有取消令牌/下载器（否则「后台下载」随时可能被 dispose 掐断）；
/// 2. 任务的所有权在 `AppModel` 上的 controller 里；
/// 3. 存在一个**不依赖向导**的可见入口（设置 → 通用 › 性能与上手那一行），否则「在后台跑」
///    等于没跑。
void main() {
  String read(String relativePath) =>
      maskCommentsAndStrings(File(relativePath).readAsStringSync());

  const String wizardPath =
      'lib/src/pages/implementations/onboarding_wizard_page.dart';
  const String appModelPath = 'lib/src/models/app_model.dart';
  const String systemSchemaPath =
      'lib/src/settings/settings_schema_system.dart';
  const String generalSchemaPath =
      'lib/src/settings/settings_schema_general.dart';
  const String schemaWidgetsPath =
      'lib/src/settings/settings_schema_widgets.dart';
  const String homePagePath = 'lib/src/pages/implementations/home_page.dart';
  const String settingsHomePath = 'lib/src/settings/settings_home_page.dart';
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
    expect(
      code.contains('_packController.start('),
      isTrue,
      reason: '下载入口必须走 app 级 controller，页面不再自己发起',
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

  test('存在一个不依赖新手引导的进度入口，且随阶段实时显隐', () {
    final String schema = read(systemSchemaPath);
    expect(
      schema.contains('RecommendedPackDownloadRow('),
      isTrue,
      reason: '「在后台下载」如果没有任何地方看得到，等于没在下载',
    );
    expect(
      schema.contains('recommendedPackDownloadController'),
      isTrue,
      reason: '设置里那一行必须读同一个 app 级 controller，不能自建状态',
    );
    // 下载阶段是异步事件：那一行所在分组经 liveListenable 声明它，分组组件
    // 自己订阅（ListenableBuilder 随组件卸载自动摘掉订阅）。不订阅那一行就停在
    // 进页面那一刻的旧状态。行的构造在系统 schema 里，挂载它的分组在通用页，
    // 所以订阅必须出现在**挂这一行的那个分组**里，而不是随便哪个分组。
    final String general = read(generalSchemaPath);
    final Match? subscribed = RegExp(
      r'liveListenable:[^;]*recommendedPackDownloadController\s*\.stage'
      r'[\s\S]*?items:[^\]]*buildRecommendedPackDownloadItem\(\)',
    ).firstMatch(general);
    expect(subscribed, isNotNull, reason: '下载阶段是异步事件，不订阅它那一行就停在进页面那一刻的旧状态');
    expect(
      subscribed!.group(0)!.contains('SettingsSection('),
      isFalse,
      reason: '订阅与推荐包那一行必须在同一个分组里',
    );
    final String widgets = read(schemaWidgetsPath);
    expect(
      widgets.contains('section.liveListenable'),
      isTrue,
      reason: '分组组件必须订阅 liveListenable，否则声明了也没人听',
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
    // 窗口取到函数体结束，不用「锚点 + 固定字符数」（注释一增删就够不到，本仓
    // 刚在 PR#1230 上因此红过一次 CI）。
    const String anchor = 'Widget _bodyWithMiniBar() {';
    final int at = home.indexOf(anchor);
    expect(at, greaterThan(0), reason: '共用点改名了，守卫需更新');
    final int end = home.indexOf('\n  }', at);
    expect(end, greaterThan(at), reason: '找不到 _bodyWithMiniBar 结尾，守卫需更新');
    final String body = home.substring(at, end);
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
    String memberBody(String anchor, String terminator) {
      final int memberAt = home.indexOf(anchor);
      expect(memberAt, greaterThan(0), reason: '$anchor 改名了，守卫需更新');
      final int memberEnd = home.indexOf(terminator, memberAt);
      expect(memberEnd, greaterThan(memberAt), reason: '找不到 $anchor 的结尾');
      return home.substring(memberAt, memberEnd);
    }

    expect(
      memberBody('Widget _buildMobileLayout() {', '\n  }\n'),
      contains('_bodyWithMiniBar()'),
      reason: '移动布局必须经共用点挂迷你条',
    );
    expect(
      memberBody('Widget _homeContentPane() =>', '\n  );\n'),
      contains('_bodyWithMiniBar()'),
      reason: '宽屏内容区必须经共用点挂迷你条',
    );
    for (final String wideLayout in <String>[
      'Widget _buildDesktopLayout(WindowSizeClass sizeClass) {',
      'Widget _appleSidebarShell({',
    ]) {
      expect(
        memberBody(wideLayout, '\n  }\n'),
        contains('_homeContentPane()'),
        reason: '$wideLayout 必须用共用的宽屏内容区，否则这套布局看不见迷你条',
      );
    }
  });

  test('设置页宽屏内联路径同样订阅下载阶段', () {
    // 宽屏（>=720，桌面主用形态）详情是内联渲染的：订阅落在两条路径共用的分组
    // 组件（SettingsSchemaSection）里，内联与 push 出去的详情页同一份订阅；宿主页
    // 不得再各自整页 setState（那会让日志 / 下载事件逐帧重建整页设置行）。
    final String settingsHome = read(settingsHomePath);
    expect(
      settingsHome.contains('MaterialSettingsRenderer'),
      isTrue,
      reason: '宽屏内联详情必须走共享渲染器（经 SettingsSchemaSection 订阅）',
    );
    expect(
      settingsHome.contains(
        'recommendedPackDownloadController.stage.addListener',
      ),
      isFalse,
      reason: '宿主页整页订阅会把每次阶段变化放大成整页重建；订阅归分组组件',
    );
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
