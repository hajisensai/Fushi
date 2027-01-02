// BUG-931 按类收口（K2 复审）：全局发出的提示（制卡链里的自动重排失败、后台制卡结果、互联
// 鉴权失败……）在视频页前台时落它的左上角 OSD，而不是底部 toast。视频页源码里不许出现
// FushiToast（video_favorite_osd_guard_test），这里守住「经 provider 发出的提示」那一半。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_stack.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

import '../../helpers/dart_decl_ast.dart';

void main() {
  test('前台宿主接管全局提示；不在前台 / 撤销登记后不接管', () {
    final List<MineNotice> mines = <MineNotice>[];
    final List<String> plain = <String>[];
    bool foreground = true;
    final MineNoticeHost host = MineNoticeHost.claim(
      isForeground: () => foreground,
      showMine: mines.add,
      show: (HostedNotice notice) => plain.add(notice.message),
    );
    addTearDown(host.release);

    FushiToast.showMine(
      msg: 'reposition failed',
      status: MineToastStatus.failed,
    );
    FushiToast.show(msg: 'hello', severity: ToastSeverity.info);
    expect(mines.single.message, 'reposition failed');
    expect(plain, <String>['hello']);

    // 被别的路由整个盖住：不接管（落回底部 toast；测试里没有 overlay，什么都不发生）。
    foreground = false;
    FushiToast.showMine(msg: 'second', status: MineToastStatus.failed);
    expect(mines, hasLength(1));
    expect(MineNoticeHost.foreground, isNull);

    foreground = true;
    host.release();
    FushiToast.showMine(msg: 'third', status: MineToastStatus.failed);
    expect(mines, hasLength(1));
  });

  test('调用点自带的配色随提示交给宿主', () {
    final List<HostedNotice> got = <HostedNotice>[];
    final MineNoticeHost host = MineNoticeHost.claim(
      isForeground: () => true,
      showMine: (MineNotice n) {},
      show: got.add,
    );
    addTearDown(host.release);
    FushiToast.show(
      msg: 'tag',
      backgroundColor: const Color(0xFF112233),
      textColor: const Color(0xFFFFFFFF),
    );
    expect(got.single.backgroundColor, const Color(0xFF112233));
    expect(got.single.textColor, const Color(0xFFFFFFFF));
    expect(got.single.hasCustomColors, isTrue);
  });

  // K2 复审第 3 轮：前台判据是「页面是当前最顶层路由」，不是 TickerMode——页面上开着对话框
  // 时页面仍在台上、TickerMode 仍开着，提示若进页面就会被压在遮罩下。
  testWidgets('页面上开着对话框时不接管，关掉后接管；页面出栈后撤销', (WidgetTester tester) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    final List<String> hosted = <String>[];
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const SizedBox.shrink()),
    );
    unawaited(
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => _HostPage(hosted)),
      ),
    );
    await tester.pumpAndSettle();
    expect(MineNoticeHost.foreground, isNotNull);
    FushiToast.show(msg: 'on page');
    expect(hosted, <String>['on page']);

    // 非不透明的弹窗路由：下面的页面仍在台上、TickerMode 仍开着。
    unawaited(
      nav.currentState!.push(
        RawDialogRoute<void>(
          pageBuilder: (_, _, _) => const SizedBox(width: 10, height: 10),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(MineNoticeHost.foreground, isNull);
    FushiToast.showMine(msg: 'under dialog', status: MineToastStatus.failed);
    expect(hosted, <String>['on page']);

    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(MineNoticeHost.foreground, isNotNull);
    FushiToast.showMine(msg: 'back', status: MineToastStatus.failed);
    expect(hosted, <String>['on page', 'mine:back']);

    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(MineNoticeHost.foreground, isNull);
  });

  // BUG-7127：视频全屏是压在本页之上的另一条**不透明**路由，OSD 跟着画面搬过去。此时本页
  // 路由不是栈顶、TickerMode 也关着，提示曾因此掉到屏幕左下角的全局大卡。
  testWidgets('画面搬到全屏路由时仍接管；全屏上再开对话框才让位', (WidgetTester tester) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    final List<String> hosted = <String>[];
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: _HostPage(hosted)),
    );
    final _HostPageState page = tester.state(find.byType(_HostPage));
    final PageRoute<void> fullscreen = PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => const SizedBox.expand(),
    );
    unawaited(nav.currentState!.push(fullscreen));
    await tester.pumpAndSettle();
    // 被不相干的整页盖住：不接管。
    expect(MineNoticeHost.foreground, isNull);

    page.surfaceRoute = fullscreen;
    FushiToast.showMine(msg: 'pending', status: MineToastStatus.pending);
    FushiToast.show(msg: 'plain');
    expect(hosted, <String>['mine:pending', 'plain']);

    unawaited(
      nav.currentState!.push(
        RawDialogRoute<void>(pageBuilder: (_, _, _) => const SizedBox()),
      ),
    );
    await tester.pumpAndSettle();
    expect(MineNoticeHost.foreground, isNull);
    // 让位期间收尾：留在页面里的那张「制卡中」也要收掉。
    FushiToast.dismissPendingMine('雪');
    expect(hosted.last, 'dismiss:雪');

    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(MineNoticeHost.foreground, isNotNull);

    page.surfaceRoute = null;
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(MineNoticeHost.foreground, isNotNull);
  });

  test('视频页把全屏路由报给提示宿主', () {
    expect(
      DartSource.file(
        'lib/src/pages/implementations/video_fushi_page.dart',
      ).bodyCode('mineNoticeSurfaceRoute'),
      contains('_videoFullscreenRoute'),
    );
  });

  test('「制卡提示」开关先于宿主裁决', () {
    final List<MineNotice> mines = <MineNotice>[];
    final MineNoticeHost host = MineNoticeHost.claim(
      isForeground: () => true,
      showMine: mines.add,
      show: (HostedNotice notice) {},
    );
    addTearDown(host.release);
    final bool Function(MineToastStatus) previous = MineNotices.filter;
    addTearDown(() => MineNotices.filter = previous);
    MineNotices.filter = (MineToastStatus s) => s != MineToastStatus.duplicate;

    FushiToast.showMine(msg: 'dup', status: MineToastStatus.duplicate);
    expect(mines, isEmpty);
  });

  test('最后登记且在前台的宿主生效', () {
    final List<String> got = <String>[];
    final MineNoticeHost a = MineNoticeHost.claim(
      isForeground: () => true,
      showMine: (MineNotice n) => got.add('a'),
      show: (HostedNotice notice) {},
    );
    addTearDown(a.release);
    bool bLive = true;
    final MineNoticeHost b = MineNoticeHost.claim(
      isForeground: () => bLive,
      showMine: (MineNotice n) => got.add('b'),
      show: (HostedNotice notice) {},
    );
    addTearDown(b.release);

    FushiToast.showMine(msg: 'x', status: MineToastStatus.failed);
    bLive = false;
    FushiToast.showMine(msg: 'y', status: MineToastStatus.failed);
    expect(got, <String>['b', 'a']);
  });
}

class _HostPage extends StatefulWidget {
  const _HostPage(this.hosted);

  final List<String> hosted;

  @override
  State<_HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<_HostPage>
    with MineNoticeHostState<_HostPage> {
  ModalRoute<Object?>? surfaceRoute;

  @override
  ModalRoute<Object?>? get mineNoticeSurfaceRoute => surfaceRoute;

  @override
  void showHostedMineNotice(MineNotice notice) =>
      widget.hosted.add('mine:${notice.message}');

  @override
  void dismissHostedPendingMine(String term) =>
      widget.hosted.add('dismiss:$term');

  @override
  void showHostedNotice(HostedNotice notice) =>
      widget.hosted.add(notice.message);

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
