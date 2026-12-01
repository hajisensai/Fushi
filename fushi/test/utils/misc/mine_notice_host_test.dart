// BUG-931 按类收口（K2 复审）：全局发出的提示（制卡链里的自动重排失败、后台制卡结果、互联
// 鉴权失败……）在视频页前台时落它的左上角 OSD，而不是底部 toast。视频页源码里不许出现
// FushiToast（video_favorite_osd_guard_test），这里守住「经 provider 发出的提示」那一半。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_stack.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

void main() {
  test('前台宿主接管全局提示；不在前台 / 撤销登记后不接管', () {
    final List<MineNotice> mines = <MineNotice>[];
    final List<String> plain = <String>[];
    bool foreground = true;
    final MineNoticeHost host = MineNoticeHost.claim(
      isForeground: () => foreground,
      showMine: mines.add,
      show: (String message, ToastSeverity severity) => plain.add(message),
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

  test('「制卡提示」开关先于宿主裁决', () {
    final List<MineNotice> mines = <MineNotice>[];
    final MineNoticeHost host = MineNoticeHost.claim(
      isForeground: () => true,
      showMine: mines.add,
      show: (String message, ToastSeverity severity) {},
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
      show: (String m, ToastSeverity s) {},
    );
    addTearDown(a.release);
    bool bLive = true;
    final MineNoticeHost b = MineNoticeHost.claim(
      isForeground: () => bLive,
      showMine: (MineNotice n) => got.add('b'),
      show: (String m, ToastSeverity s) {},
    );
    addTearDown(b.release);

    FushiToast.showMine(msg: 'x', status: MineToastStatus.failed);
    bLive = false;
    FushiToast.showMine(msg: 'y', status: MineToastStatus.failed);
    expect(got, <String>['b', 'a']);
  });
}
