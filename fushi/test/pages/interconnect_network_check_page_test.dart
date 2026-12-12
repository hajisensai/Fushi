// 设置 › 互联 › 网络检测 与网络指南：两套设计系统下都能列出汇总 / 设备 / 本机各项，
// 「换成新地址」弹确认后才落库，指南三块按本机数据给出端口与 MAC。
//
// 设 `FUSHI_DESIGN_PREVIEW_OUT=<目录>` 时另把检测页（竖屏）与指南页（横屏）用中文字体
// 真实光栅成 PNG（MD3 + Apple 各一套），供 PR 对比。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/interconnect_network_check_page.dart';
import 'package:fushi/src/pages/implementations/interconnect_network_guide_page.dart';
import 'package:fushi/src/sync/interconnect_network_check.dart';
import 'package:fushi/src/sync/interconnect_network_probe.dart';
import 'package:fushi/src/sync/lan_discovery_service.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/models/theme_notifier.dart' show kFushiDefaultSeed;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fushi_icon_fonts.dart';
import '../helpers/test_platform_services.dart';

final String? _previewOut = Platform.environment['FUSHI_DESIGN_PREVIEW_OUT'];
const String _latin = 'NetcheckPreview';
const String _cjk = 'NetcheckPreviewCJK';

const String _pin = 'aa:bb:cc';

final FushiClientUrl _deskDead = FushiClientUrl(
  url: 'https://192.168.1.40:8766',
  hostId: 'desk',
  fingerprintSha256: _pin,
  token: 'tok',
  deviceName: '书房台式机',
);
final FushiClientUrl _deskP2p = FushiClientUrl(
  url: 'p2p://desknode',
  hostId: 'desk',
  token: 'tok',
  deviceName: '书房台式机',
  learned: true,
  addressKind: 'p2p',
);
final FushiClientUrl _macV6 = FushiClientUrl(
  url: 'https://[fd00::12]:8766',
  hostId: 'mac',
  fingerprintSha256: 'dd:ee',
  token: 'tok2',
  deviceName: 'MacBook',
  learned: true,
  addressKind: 'lanV6',
);

InterconnectLocalAddress _addr(String iface, String ip) =>
    InterconnectLocalAddress(
      interfaceName: iface,
      address: InternetAddress(ip),
    );

InterconnectNetworkCheckDeps _deps({bool hosting = true}) =>
    InterconnectNetworkCheckDeps(
      readPeers: () async => <FushiClientUrl>[_deskDead, _deskP2p, _macV6],
      isHosting: () async => hosting,
      readPort: () async => 8766,
      readLocalNetwork: () async => InterconnectLocalNetwork(
        lanV4: <InterconnectLocalAddress>[_addr('WLAN', '192.168.1.23')],
        ulaV6: <InterconnectLocalAddress>[_addr('WLAN', 'fd00::23')],
        linkLocalV6: <InterconnectLocalAddress>[_addr('WLAN', 'fe80::23')],
      ),
      readMac: (String iface) async =>
          InterconnectMacInfo(interfaceName: iface, mac: '3E:22:FB:6A:10:5C'),
      macReadable: () => true,
      probePublicIp: (InterconnectIpFamily f) async =>
          f == InterconnectIpFamily.v4
          ? const InterconnectPublicIpResult(
              InterconnectPublicIpStatus.ok,
              ip: '203.0.113.71',
            )
          : const InterconnectPublicIpResult(
              InterconnectPublicIpStatus.noRoute,
            ),
      queryUpnp: () async => '100.71.20.8',
      probeP2p: () async => InterconnectP2pState.available,
      pinger: (FushiClientUrl row, String? hostId) async =>
          row.url == _deskDead.url
          ? InterconnectAddressCheck(
              row: row,
              reachable: false,
              failure: InterconnectAddressFailure.timeout,
            )
          : InterconnectAddressCheck(
              row: row,
              reachable: true,
              latency: Duration(milliseconds: row.url == _macV6.url ? 12 : 86),
            ),
      lanLookup: (String hostId) async => <FushiDevice>[
        if (hostId == 'desk')
          FushiDevice(
            name: '书房台式机',
            host: '192.168.1.57',
            port: 8766,
            deviceId: 'desk',
            tlsEnabled: true,
          ),
      ],
      now: () => DateTime(2026, 12, 10, 21, 30),
    );

ThemeData _theme({required bool apple, bool preview = false}) =>
    buildFushiThemeData(
      scheme: ColorScheme.fromSeed(
        seedColor: kFushiDefaultSeed,
        brightness: preview ? Brightness.dark : Brightness.light,
      ),
      textTheme: preview
          ? FushiTypeScale.buildTextTheme(
              const TextStyle(
                fontFamily: _latin,
                fontFamilyFallback: <String>[_cjk],
              ),
            )
          : Typography.material2021().black,
      glass: FushiGlassMaterial.off,
      glassDesign: apple,
    );

Widget _app(Widget home, {required bool apple, bool preview = false}) =>
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => AppModel(testPlatformServices())),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _theme(apple: apple, preview: preview),
          builder: (BuildContext context, Widget? child) => RepaintBoundary(
            key: const ValueKey<String>('preview-boundary'),
            child: FushiGlassScope(child: child!),
          ),
          home: home,
        ),
      ),
    );

void main() {
  setUpAll(() async {
    if (_previewOut != null && _previewOut!.isNotEmpty) {
      await _loadPreviewFonts();
      await loadFushiIconFonts();
    }
  });
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'MD3';

    testWidgets('[$ds] 检测页列出汇总、设备逐地址结果、本机各项；换成新地址弹确认后才落库', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(900, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final List<InterconnectRelocationSuggestion> applied =
          <InterconnectRelocationSuggestion>[];
      await tester.pumpWidget(
        _app(
          InterconnectNetworkCheckPage(
            deps: _deps(),
            focusUrl: _deskDead.url,
            applyRelocation: (InterconnectRelocationSuggestion s) async {
              applied.add(s);
              return true;
            },
          ),
          apple: apple,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(t.interconnect_netcheck_summary_issues(n: 3)), findsOne);
      expect(find.text('书房台式机'), findsOne);
      expect(
        find.textContaining(
          t.interconnect_netcheck_addr_failed(
            address: '192.168.1.40',
            reason:
                '${t.interconnect_netcheck_failure_timeout} · '
                '${t.interconnect_netcheck_addr_manual}',
          ),
        ),
        findsOne,
      );
      expect(
        find.text(
          t.interconnect_netcheck_addr_ok(
            kind: t.interconnect_netcheck_kind_lan_v6,
            ms: '12',
          ),
        ),
        findsOne,
      );
      expect(
        find.text(t.interconnect_netcheck_mac_random(mac: '3E:22:FB:6A:10:5C')),
        findsOne,
      );
      expect(find.text(t.interconnect_netcheck_v6_local_only), findsOne);
      expect(
        find.text(t.interconnect_netcheck_v4_carrier_nat(ip: '203.0.113.71')),
        findsOne,
      );
      expect(find.text(t.interconnect_netcheck_remote_p2p), findsOne);
      expect(find.text(t.interconnect_netcheck_privacy_note), findsOne);

      await tester.tap(
        find.byKey(const ValueKey<String>('netcheck-relocate-apply')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(t.interconnect_netcheck_relocate_confirm_title),
        findsOne,
      );
      expect(applied, isEmpty, reason: '确认前不改');
      await tester.tap(find.text(t.interconnect_netcheck_relocate_apply).last);
      await tester.pumpAndSettle();
      expect(applied.single.newUrl, 'https://192.168.1.57:8766');
      expect(applied.single.deadRow.url, _deskDead.url);
    });

    testWidgets('[$ds] 指南三块：随机 MAC 提醒 + 复制 MAC 与 IP；IPv6 显示本机端口；公网 IPv4 端口映射', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1100, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final InterconnectNetworkReport report =
          await runInterconnectNetworkCheck(_deps());
      await tester.pumpWidget(
        _app(InterconnectNetworkGuidePage(report: report), apple: apple),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(t.interconnect_netcheck_guide_mac_random_detected),
        findsOne,
      );
      expect(
        find.text(
          t.interconnect_netcheck_guide_router_add(
            mac: '3E:22:FB:6A:10:5C',
            ip: '192.168.1.23',
          ),
        ),
        findsOne,
      );
      expect(
        find.text(
          t.interconnect_netcheck_guide_router_open(gateway: '192.168.1.1'),
        ),
        findsOne,
      );
      expect(find.byKey(const ValueKey<String>('guide-copy-mac')), findsOne);

      await tester.tap(find.text(t.interconnect_netcheck_guide_tab_ipv6));
      await tester.pumpAndSettle();
      expect(
        find.text(t.interconnect_netcheck_guide_v6_firewall(port: '8766')),
        findsOne,
      );

      await tester.tap(find.text(t.interconnect_netcheck_guide_tab_v4));
      await tester.pumpAndSettle();
      expect(
        find.text(t.interconnect_netcheck_guide_v4_port_forward(port: '8766')),
        findsOne,
      );
      expect(find.text(t.interconnect_netcheck_guide_v4_p2p), findsOne);
    });
  }

  testWidgets('读不到 MAC（手机）时不给复制按钮，只教去路由器设备列表看', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final InterconnectNetworkCheckDeps base = _deps(hosting: false);
    final InterconnectNetworkReport report = await runInterconnectNetworkCheck(
      InterconnectNetworkCheckDeps(
        readPeers: base.readPeers,
        isHosting: base.isHosting,
        readPort: base.readPort,
        readLocalNetwork: base.readLocalNetwork,
        macReadable: () => false,
        probePublicIp: base.probePublicIp,
        queryUpnp: base.queryUpnp,
        probeP2p: base.probeP2p,
        pinger: base.pinger,
        lanLookup: base.lanLookup,
      ),
    );
    expect(report.macVerdict, InterconnectMacVerdict.unreadable);
    await tester.pumpWidget(
      _app(InterconnectNetworkGuidePage(report: report), apple: false),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('guide-copy-mac')), findsNothing);
    expect(
      find.text(
        t.interconnect_netcheck_guide_router_add_mobile(ip: '192.168.1.23'),
      ),
      findsOne,
    );
    expect(
      find.text(t.interconnect_netcheck_guide_mac_unreadable_note),
      findsOne,
    );
    await tester.tap(find.text(t.interconnect_netcheck_guide_tab_ipv6));
    await tester.pumpAndSettle();
    expect(
      find.text(t.interconnect_netcheck_guide_v6_firewall_client),
      findsOne,
      reason: '不是主机时不冒充本机端口',
    );
  });

  if (_previewOut != null && _previewOut!.isNotEmpty) {
    for (final bool apple in <bool>[false, true]) {
      final String ds = apple ? 'apple' : 'md3';
      testWidgets('preview check page $ds', (WidgetTester tester) async {
        await _capture(
          tester,
          'netcheck_check_$ds.png',
          const Size(390, 1500),
          _app(
            InterconnectNetworkCheckPage(
              deps: _deps(),
              applyRelocation: (_) async => true,
            ),
            apple: apple,
            preview: true,
          ),
        );
      });
      for (final InterconnectNetworkGuideTab tab
          in InterconnectNetworkGuideTab.values) {
        testWidgets('preview guide ${tab.name} $ds', (
          WidgetTester tester,
        ) async {
          final InterconnectNetworkReport report =
              await runInterconnectNetworkCheck(_deps());
          await _capture(
            tester,
            'netcheck_guide_${tab.name}_$ds.png',
            const Size(860, 1000),
            _app(
              InterconnectNetworkGuidePage(initialTab: tab, report: report),
              apple: apple,
              preview: true,
            ),
          );
        });
      }
    }
  }
}

Future<void> _capture(
  WidgetTester tester,
  String name,
  Size size,
  Widget app,
) async {
  const double dpr = 2;
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = size * dpr;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey<String>('preview-boundary')),
      );
  final ui.Image image = (await tester.runAsync(
    () => boundary.toImage(pixelRatio: dpr),
  ))!;
  final ByteData? data = await tester.runAsync<ByteData?>(
    () => image.toByteData(format: ui.ImageByteFormat.png),
  );
  final File file = File('${_previewOut!}/$name')
    ..parent.createSync(recursive: true);
  file.writeAsBytesSync(data!.buffer.asUint8List());
}

Future<void> _loadPreviewFonts() async {
  final String? root = _flutterRoot();
  final FontLoader latin = FontLoader(_latin);
  if (root != null) {
    for (final String w in <String>['Regular', 'Medium', 'Bold']) {
      final File f = File(
        '$root/bin/cache/artifacts/material_fonts/Roboto-$w.ttf',
      );
      if (f.existsSync()) latin.addFont(_bytes(f));
    }
  }
  await latin.load();
  for (final String path in <String>[
    if (Platform.environment['FUSHI_PREVIEW_CJK_FONT'] case final String p) p,
    r'C:\Windows\Fonts\Deng.ttf',
    r'C:\Windows\Fonts\simhei.ttf',
    '/System/Library/Fonts/Supplemental/Songti.ttc',
  ]) {
    final File f = File(path);
    if (f.existsSync()) {
      await (FontLoader(_cjk)..addFont(_bytes(f))).load();
      break;
    }
  }
}

Future<ByteData> _bytes(File f) async =>
    ByteData.sublistView(f.readAsBytesSync());

String? _flutterRoot() {
  final String? env = Platform.environment['FLUTTER_ROOT'];
  if (env != null && Directory(env).existsSync()) return env;
  Directory dir = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 6; i++) {
    if (File('${dir.path}/bin/flutter').existsSync()) return dir.path;
    dir = dir.parent;
  }
  return null;
}
