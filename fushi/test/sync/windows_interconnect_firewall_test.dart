import 'dart:convert';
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
      expect(res.blocksTcp, isTrue);
      expect(res.blocksUdp, isTrue);
      expect(res.blockingRuleIds, hasLength(2));
      expect(res.blockedProfiles, <String>{'private', 'public'});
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
      expect(res.blockingRuleIds, isEmpty);
    });
  });

  group(
    'buildWindowsFirewallRepairScript & encodePowerShellEncodedCommand',
    () {
      test('中文/特殊字符路径与规则 ID 以 Base64 编码后可无损还原', () {
        const String exe = r"C:\【内置软件】\it's $fushi\fushi.exe";
        const List<String> ids = <String>[
          r"TCP Query User{06A54B76}C:\【内置软件】\it's $fushi\fushi.exe",
        ];
        final String script = buildWindowsFirewallRepairScript(
          executablePath: exe,
          blockingRuleIds: ids,
        );
        expect(script, contains(base64Encode(utf8.encode(exe))));
        expect(script, contains(base64Encode(utf8.encode(jsonEncode(ids)))));

        final String encoded = encodePowerShellEncodedCommand(script);
        final List<int> rawBytes = base64Decode(encoded);
        final List<int> decodedUnits = <int>[
          for (int i = 0; i < rawBytes.length; i += 2)
            rawBytes[i] | (rawBytes[i + 1] << 8),
        ];
        expect(String.fromCharCodes(decodedUnits), script);
      });
    },
  );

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
      expect(
        await fw.repairInboundBlock(),
        WindowsFirewallRepairOutcome.failed,
      );
    });

    test('修复命令成功且重检无阻断规则 → repaired', () async {
      bool repaired = false;
      final WindowsInterconnectFirewall fw = WindowsInterconnectFirewall(
        isWindowsOverride: true,
        executablePathProvider: () => exe,
        ruleReader: () async => repaired
            ? <String, String>{
                'allow':
                    'v2.33|Action=Allow|Active=TRUE|Dir=In|App=$exe|Name=Fushi|',
              }
            : <String, String>{
                'blk':
                    'v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=6|App=$exe|Name=Fushi|',
              },
        repairExecutor: (String encoded) async {
          expect(encoded, isNotEmpty);
          repaired = true;
          return (exitCode: 0, stderr: '');
        },
      );
      final WindowsFirewallCheckResult before = await fw.checkInboundBlocked();
      expect(before.isBlocked, isTrue);
      expect(
        await fw.repairInboundBlock(blockingRuleIds: before.blockingRuleIds),
        WindowsFirewallRepairOutcome.repaired,
      );
    });

    test('用户在 UAC 弹窗点取消 → cancelled', () async {
      final WindowsInterconnectFirewall fw = WindowsInterconnectFirewall(
        isWindowsOverride: true,
        executablePathProvider: () => exe,
        ruleReader: () async => const <String, String>{},
        repairExecutor: (_) async => (
          exitCode: 1,
          stderr: 'Start-Process : The operation was canceled by the user.',
        ),
      );
      expect(
        await fw.repairInboundBlock(),
        WindowsFirewallRepairOutcome.cancelled,
      );
    });

    test('修复命令退出 0 但重检仍存在 Block 规则 → failed', () async {
      final WindowsInterconnectFirewall fw = WindowsInterconnectFirewall(
        isWindowsOverride: true,
        executablePathProvider: () => exe,
        ruleReader: () async => <String, String>{
          'blk':
              'v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=6|App=$exe|Name=Fushi|',
        },
        repairExecutor: (_) async => (exitCode: 0, stderr: ''),
      );
      expect(
        await fw.repairInboundBlock(),
        WindowsFirewallRepairOutcome.failed,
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
