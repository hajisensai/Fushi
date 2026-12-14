import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';
import 'sync_settings_schema_source_corpus.dart';

/// TODO-1330 源码守卫：互联配对三处修复的接线锚点，防被无意回退。
///
/// - BUG-616：互联「测试连接」必须带上该地址钉扎的证书指纹（否则对默认开 TLS 的
///   已配对 https host 恒失败）。
/// - BUG-617：pinRequired 会话 host 点「允许」后弹窗不关、常驻显示 PIN，直到 client
///   提交 confirm（onPairSessionResolved）/ 手动 / TTL 才收起。
/// - #3：失败后「重新配对」入口复用 _attemptManualPair，不必删地址重加。
///
/// 这几处是纯客户端 UI / 控制器接线，没有可低成本落地的 widget 测试守着；行为测试
/// （interconnect_test_connection_tls_test / fushi_sync_server_pair_v2_test）守住服务端
/// 与后端契约，本文件在源码切片层钉住 UI 侧接线不被删。
void main() {
  test(
    'BUG-616：_testAll 经共享的 testInterconnectClientUrl 测，它把钉扎指纹传进 testConnection',
    () {
      final String source = readSyncSettingsSchemaSource();
      final int start = source.indexOf('Future<void> _testAll() async {');
      expect(start, greaterThanOrEqualTo(0), reason: '_testAll 丢失');
      final int end = source.indexOf(
        'Widget build(BuildContext context) {',
        start,
      );
      expect(end, greaterThan(start));
      final String testAll = source.substring(start, end);
      expect(
        containsIdentifierCall(testAll, 'testInterconnectClientUrl'),
        isTrue,
        reason: '「测试连接」没走与 CLI 共用的 testInterconnectClientUrl（指纹 / 逐行凭据都在里面）。',
      );
      // 探测本体搬进了共享函数；行为见 interconnect_settings_cli_test
      // 「testInterconnectClientUrl」，这里再钉源码锚点。
      final String? shared = topLevelFunctionBody(
        readInterconnectSettingsCliSource(),
        'testInterconnectClientUrl',
      );
      expect(shared, isNotNull, reason: 'testInterconnectClientUrl 丢失');
      expect(
        shared!.contains('fingerprint: url.fingerprintSha256'),
        isTrue,
        reason: '测试连接漏传钉扎指纹——对默认开 TLS 的已配对 https host 会恒失败（BUG-616）。',
      );
    },
  );

  test('BUG-725 改判：两种角色可并存，「测试连接」不再按服务端身份藏'
      '（拍板台 review-interconnect-role-single-source 选 B）', () {
    final String source = readSyncSettingsSchemaSource();
    // 「测试连接」按钮多个后端都有（WebDav/FTP/SFTP/互联客户端），只切互联客户端
    // 配置 widget 的类区块来断言，避免误伤其它后端的同名按钮。
    final int start = source.indexOf('class _FushiServerConfigWidgetState');
    expect(
      start,
      greaterThanOrEqualTo(0),
      reason: '_FushiServerConfigWidgetState 丢失',
    );
    final int end = source.indexOf('mixin _PairingV2FlowMixin', start);
    expect(end, greaterThan(start));
    final String widgetSrc = source.substring(start, end);

    expect(
      widgetSrc.contains('t.sync_test_connection'),
      isTrue,
      reason: '互联客户端配置区应有「测试连接」按钮',
    );
    expect(
      widgetSrc.contains('lockedByServer'),
      isFalse,
      reason: '本机当主机时照样连出到已配对的 host，配对 / 编辑 / 测试连接都不能再按服务端身份上锁',
    );
  });

  test('#3：客户端地址行有「重新配对」入口，复用 _attemptManualPair', () {
    final String source = readSyncSettingsSchemaSource();
    expect(
      source.contains('t.sync_pair_repair'),
      isTrue,
      reason: '缺失「重新配对」入口——失败后只能删地址重加（TODO-1330 #3）。',
    );
    expect(
      source.contains('_attemptManualPair(u.url)'),
      isTrue,
      reason: '「重新配对」未复用现有 v2 配对编排 _attemptManualPair。',
    );
  });

  test('BUG-617：控制器审批弹窗对 pinRequired 会话常驻显示 PIN 到 confirm', () {
    final String controller = File(
      'lib/src/sync/fushi_server_controller.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    // server 的 confirm 到达信号接进控制器（收起常驻 PIN 弹窗）。
    expect(
      controller
          .replaceAll(RegExp(r'\s+'), ' ')
          .contains(
            'onPairSessionResolved: HostProvided<HostPairSessionResolved>( '
            '_dismissPendingPairPinDialog, )',
          ),
      isTrue,
      reason: 'onPairSessionResolved 未接线——client 提交 confirm 后无法收起 host PIN 弹窗。',
    );
    // 常驻弹窗收起句柄存在（点允许后不立刻 pop）。
    expect(
      controller.contains('_pendingPairPinDismiss'),
      isTrue,
      reason: '缺常驻 PIN 弹窗收起句柄——退回「点允许即关窗」会重现 BUG-617。',
    );
    // 「等对方输入此 PIN」等待态文案。
    expect(
      controller.contains('t.sync_pair_pin_waiting'),
      isTrue,
      reason: '缺「等待对方输入 PIN」等待态——host 点允许后无常驻提示。',
    );
  });
}
