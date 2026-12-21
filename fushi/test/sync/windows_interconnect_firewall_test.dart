import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart'
    show findAvailableInterconnectPort;
import 'package:fushi/src/sync/windows_interconnect_firewall.dart';

void main() {
  group('normalizeWindowsExecutablePath', () {
    test('处理大小写、正反斜杠、引号与长路径前缀', () {
      expect(
        normalizeWindowsExecutablePath(
          r' "C:/【内置软件】/【fushi】/fushi/Fushi.EXE" ',
        ),
        r'c:\【内置软件】\【fushi】\fushi\fushi.exe',
      );
      expect(
        normalizeWindowsExecutablePath(r'\\?\D:\Apps\Fushi\fushi.exe'),
        r'd:\apps\fushi\fushi.exe',
      );
    });
  });

  group('parseWindowsFirewallRuleValue', () {
    test('解析 Windows 安全警报生成的 TCP Query User 阻断规则', () {
      const String ruleId =
          r'TCP Query User{06A54B76-18F1-4F8F-840B-CBB62F570E7B}C:\【内置软件】\【fushi】\fushi\fushi.exe';
      const String raw =
          r'v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=6|Profile=Private|'
          r'App=C:\【内置软件】\【fushi】\fushi\fushi.exe|Name=Fushi|Desc=Fushi|Defer=User|';
      final WindowsFirewallRuleEntry? entry = parseWindowsFirewallRuleValue(
        ruleId,
        raw,
      );
      expect(entry, isNotNull);
      expect(entry!.ruleId, ruleId);
      expect(entry.action, 'block');
      expect(entry.active, isTrue);
      expect(entry.isInbound, isTrue);
      expect(entry.isBlock, isTrue);
      expect(entry.affectsTcp, isTrue);
      expect(entry.affectsUdp, isFalse);
      expect(entry.profiles, <String>{'private'});
      expect(entry.appPath, r'C:\【内置软件】\【fushi】\fushi\fushi.exe');
      expect(entry.displayName, 'Fushi');
    });

    test('支持同一规则携带多个 Profile 字段', () {
      const String raw =
          r'v2.33|Action=Block|Active=TRUE|Dir=In|Profile=Private|Profile=Public|'
          r'App=C:\fushi\fushi.exe|Name=Fushi|';
      final WindowsFirewallRuleEntry? entry = parseWindowsFirewallRuleValue(
        'r1',
        raw,
      );
      expect(entry, isNotNull);
      expect(entry!.profiles, <String>{'private', 'public'});
      expect(entry.affectsTcp, isTrue);
      expect(entry.affectsUdp, isTrue);
    });
  });

  group('evaluateWindowsFirewallRules', () {
    const String exe = r'C:\【内置软件】\【fushi】\fushi\fushi.exe';

    test('命中四条 Query User 显式 Block 规则，即使同时存在 Allow 规则仍报 blocked', () {
      final Map<String, String> rules = <String, String>{
        'allow-port':
            'v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=6|LPort=38766|Profile=Private|Name=Manual Allow|',
        'TCP Query User{1}$exe':
            'v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=6|Profile=Private|App=$exe|Name=Fushi|',
        'UDP Query User{2}$exe':
            'v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=17|Profile=Public|App=$exe|Name=Fushi|',
      };
      final WindowsFirewallCheckResult res = evaluateWindowsFirewallRules(
        rules,
        exe,
      );
      expect(res.status, WindowsFirewallCheckStatus.blocked);
      expect(res.isBlocked, isTrue);
      expect(
        res.rules.map((WindowsFirewallRuleEntry r) => r.description),
        <String>['Fushi · TCP · private', 'Fushi · UDP · public'],
      );
    });

    test('忽略已禁用、出站、Allow 及其他程序的规则', () {
      final Map<String, String> rules = <String, String>{
        'disabled-block':
            'v2.10|Action=Block|Active=FALSE|Dir=In|Protocol=6|App=$exe|Name=Fushi|',
        'outbound-block':
            'v2.10|Action=Block|Active=TRUE|Dir=Out|Protocol=6|App=$exe|Name=Fushi|',
        'inbound-allow':
            'v2.10|Action=Allow|Active=TRUE|Dir=In|Protocol=6|App=$exe|Name=Fushi|',
        'other-exe-block':
            r'v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=6|App=C:\other\app.exe|Name=Other|',
      };
      final WindowsFirewallCheckResult res = evaluateWindowsFirewallRules(
        rules,
        exe,
      );
      expect(res.status, WindowsFirewallCheckStatus.ok);
      expect(res.isBlocked, isFalse);
      expect(res.rules, isEmpty);
    });
  });

  group('WindowsInterconnectFirewall 状态机', () {
    const String exe = r'C:\Fushi\fushi.exe';

    test('非 Windows 平台返回 unsupported', () async {
      final WindowsInterconnectFirewall fw = WindowsInterconnectFirewall(
        isWindowsOverride: false,
      );
      expect(
        (await fw.checkInboundBlocked()).status,
        WindowsFirewallCheckStatus.unsupported,
      );
    });

    test('诊断只读，不修改规则，重新检查读取最新结果', () async {
      final Map<String, String> source = <String, String>{
        'admin': 'v2.10|Action=Block|Active=TRUE|Dir=In|App=$exe|',
      };
      final WindowsInterconnectFirewall fw = WindowsInterconnectFirewall(
        isWindowsOverride: true,
        executablePathProvider: () => exe,
        ruleReader: () async => Map<String, String>.unmodifiable(source),
      );
      expect(
        (await fw.checkInboundBlocked()).rules.single.description,
        'admin · TCP/UDP · *',
      );
      source.clear();
      expect(
        (await fw.checkInboundBlocked()).status,
        WindowsFirewallCheckStatus.ok,
      );
    });

    test('规则不可读取时不能推断为畅通', () async {
      final WindowsInterconnectFirewall fw = WindowsInterconnectFirewall(
        isWindowsOverride: true,
        ruleReader: () async => null,
      );
      expect(
        (await fw.checkInboundBlocked()).status,
        WindowsFirewallCheckStatus.unsupported,
      );
    });
    test('Windows 真机只读枚举注册表不崩溃', () async {
      final WindowsFirewallCheckResult res = await WindowsInterconnectFirewall
          .instance
          .checkInboundBlocked();
      expect(res.status, isNot(WindowsFirewallCheckStatus.unsupported));
    }, skip: !Platform.isWindows);
  });

  group('findAvailableInterconnectPort', () {
    test('首选端口被占用时自动跳过并返回相邻空闲端口', () async {
      final ServerSocket occupied = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      try {
        final int? picked = await findAvailableInterconnectPort(
          preferredStart: occupied.port,
          bindAddress: InternetAddress.loopbackIPv4,
        );
        expect(picked, isNotNull);
        expect(picked, isNot(occupied.port));
      } finally {
        await occupied.close();
      }
    });
  });
}
