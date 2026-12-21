import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:meta/meta.dart';

/// Windows Defender 防火墙入站检测结论（反馈 AykJlGhUea）。
enum WindowsFirewallCheckStatus {
  /// 未检测到阻断当前可执行文件的入站防火墙规则。
  ok,

  /// 检测到已启用的显式入站 Block 规则（例如 Windows 安全警报点取消后自动生成的
  /// `TCP/UDP Query User{...}` 规则）。在 Windows 防火墙中显式 Block 优先级高于
  /// Allow，即使用户手动添加了端口放行规则仍会被拦死。
  blocked,

  /// 非 Windows 平台或读取注册表失败（不误报阻断）。
  unsupported,
}

/// 一条解析自 Windows 防火墙持久化规则存储（`FirewallRules` 注册表项）的规则摘要。
@immutable
class WindowsFirewallRuleEntry {
  const WindowsFirewallRuleEntry({
    required this.ruleId,
    required this.action,
    required this.active,
    required this.direction,
    this.protocol,
    this.profiles = const <String>{},
    this.appPath,
    this.displayName,
  });

  /// 注册表值名。
  final String ruleId;

  /// 小写动作名，例如 `block` / `allow`。
  final String action;

  final bool active;

  /// 小写方向名，例如 `in` / `out`。
  final String direction;

  /// 协议号或名称（小写）：`6` = TCP、`17` = UDP、null = Any。
  final String? protocol;

  /// 小写配置文件集合（`private` / `public` / `domain`）；空集合表示全部配置（Any）。
  final Set<String> profiles;

  final String? appPath;
  final String? displayName;

  bool get isInbound => direction == 'in';
  bool get isBlock => action == 'block';
  bool get affectsTcp =>
      protocol == null || protocol == '6' || protocol == 'tcp';
  bool get affectsUdp =>
      protocol == null || protocol == '17' || protocol == 'udp';

  /// 保留规则、协议和网络配置之间的对应关系，未限定的字段用通配符表示。
  String get description {
    final String transport = affectsTcp && affectsUdp
        ? 'TCP/UDP'
        : affectsTcp
        ? 'TCP'
        : 'UDP';
    final String scope = profiles.isEmpty ? '*' : profiles.join(', ');
    return '${displayName ?? ruleId} · $transport · $scope';
  }
}

/// Windows 防火墙入站检测结果。
@immutable
class WindowsFirewallCheckResult {
  const WindowsFirewallCheckResult({
    required this.status,
    this.rules = const <WindowsFirewallRuleEntry>[],
  });

  const WindowsFirewallCheckResult.ok()
    : this(status: WindowsFirewallCheckStatus.ok);

  const WindowsFirewallCheckResult.unsupported()
    : this(status: WindowsFirewallCheckStatus.unsupported);

  final WindowsFirewallCheckStatus status;

  final List<WindowsFirewallRuleEntry> rules;

  bool get isBlocked => status == WindowsFirewallCheckStatus.blocked;
}

/// 规范化 Windows 可执行文件路径用于不区分大小写的精确比对。
String normalizeWindowsExecutablePath(String rawPath) {
  String p = rawPath.trim();
  if (p.length >= 2 && p.startsWith('"') && p.endsWith('"')) {
    p = p.substring(1, p.length - 1).trim();
  }
  p = p.replaceAll('/', r'\');
  if (p.startsWith(r'\\?\')) {
    p = p.substring(4);
  }
  while (p.length > 3 && p.endsWith(r'\')) {
    p = p.substring(0, p.length - 1);
  }
  return p.toLowerCase();
}

/// 解析 Windows 注册表 `FirewallRules` 中的单条规则串。
///
/// 典型格式：
/// `v2.10|Action=Block|Active=TRUE|Dir=In|Protocol=6|Profile=Private|App=C:\...\fushi.exe|Name=Fushi|`
WindowsFirewallRuleEntry? parseWindowsFirewallRuleValue(
  String ruleId,
  String rawValue,
) {
  if (rawValue.isEmpty) return null;
  String? action;
  bool active = false;
  String? direction;
  String? protocol;
  final Set<String> profiles = <String>{};
  String? appPath;
  String? displayName;

  for (final String token in rawValue.split('|')) {
    final int eq = token.indexOf('=');
    if (eq <= 0) continue;
    final String key = token.substring(0, eq).trim().toLowerCase();
    final String value = token.substring(eq + 1).trim();
    switch (key) {
      case 'action':
        action = value.toLowerCase();
      case 'active':
        active = value.toLowerCase() == 'true';
      case 'dir':
        direction = value.toLowerCase();
      case 'protocol':
        if (value.isNotEmpty) protocol = value.toLowerCase();
      case 'profile':
        if (value.isNotEmpty) profiles.add(value.toLowerCase());
      case 'app':
        if (value.isNotEmpty) appPath = value;
      case 'name':
        if (value.isNotEmpty) displayName = value;
    }
  }

  if (action == null || direction == null) return null;
  return WindowsFirewallRuleEntry(
    ruleId: ruleId,
    action: action,
    active: active,
    direction: direction,
    protocol: protocol,
    profiles: Set<String>.unmodifiable(profiles),
    appPath: appPath,
    displayName: displayName,
  );
}

/// 从一组注册表规则中分析当前可执行文件是否被入站 Block 规则阻断。
WindowsFirewallCheckResult evaluateWindowsFirewallRules(
  Map<String, String> rawRules,
  String executablePath,
) {
  final String target = normalizeWindowsExecutablePath(executablePath);
  if (target.isEmpty) return const WindowsFirewallCheckResult.unsupported();

  final List<WindowsFirewallRuleEntry> matches = <WindowsFirewallRuleEntry>[];

  for (final MapEntry<String, String> kv in rawRules.entries) {
    final WindowsFirewallRuleEntry? entry = parseWindowsFirewallRuleValue(
      kv.key,
      kv.value,
    );
    if (entry == null || !entry.active || !entry.isInbound || !entry.isBlock) {
      continue;
    }
    final String? app = entry.appPath;
    if (app == null || normalizeWindowsExecutablePath(app) != target) {
      continue;
    }
    if (!entry.affectsTcp && !entry.affectsUdp) continue;

    matches.add(entry);
  }

  if (matches.isEmpty) {
    return const WindowsFirewallCheckResult.ok();
  }
  return WindowsFirewallCheckResult(
    status: WindowsFirewallCheckStatus.blocked,
    rules: List<WindowsFirewallRuleEntry>.unmodifiable(matches),
  );
}

/// 读取 Windows 防火墙注册表规则表的函数签名（便于测试注入）。
typedef WindowsFirewallRuleReader = Future<Map<String, String>?> Function();

/// Windows 互联防火墙只读诊断。
class WindowsInterconnectFirewall {
  WindowsInterconnectFirewall({
    WindowsFirewallRuleReader? ruleReader,
    String Function()? executablePathProvider,
    bool? isWindowsOverride,
  }) : _ruleReader = ruleReader ?? _readRegistryRulesInIsolate,
       _executablePathProvider =
           executablePathProvider ?? (() => Platform.resolvedExecutable),
       _isWindowsOverride = isWindowsOverride;

  static final WindowsInterconnectFirewall instance =
      WindowsInterconnectFirewall();

  final WindowsFirewallRuleReader _ruleReader;
  final String Function() _executablePathProvider;
  final bool? _isWindowsOverride;

  bool get isSupported => _isWindowsOverride ?? Platform.isWindows;

  /// 只读检测当前 `fushi.exe` 是否被 Windows 防火墙显式入站 Block 规则拦截。
  /// 不需要管理员权限；在后台 isolate 读注册表，不阻塞 UI。
  Future<WindowsFirewallCheckResult> checkInboundBlocked() async {
    if (!isSupported) return const WindowsFirewallCheckResult.unsupported();
    try {
      final Map<String, String>? rawRules = await _ruleReader();
      if (rawRules == null) {
        return const WindowsFirewallCheckResult.unsupported();
      }
      return evaluateWindowsFirewallRules(rawRules, _executablePathProvider());
    } catch (e, st) {
      ErrorLogService.instance.log('WindowsFirewall.check', e, st);
      return const WindowsFirewallCheckResult.unsupported();
    }
  }
}

Future<Map<String, String>?> _readRegistryRulesInIsolate() =>
    runIsolateWithRoots(_readWindowsFirewallRulesFromRegistrySync);

// ── Win32 advapi32 注册表只读枚举（零外部进程、免管理员权限）────────────────

// (HKEY)(ULONG_PTR)(LONG)0x80000002
const int _hkeyLocalMachine = -2147483646;
const int _keyRead = 0x20019;
const int _errorSuccess = 0;
const int _errorMoreData = 234;
const int _errorNoMoreItems = 259;
const int _regSz = 1;
const int _regExpandSz = 2;

const String _firewallRulesSubKey =
    r'SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules';

typedef _RegOpenKeyExWNative =
    Int32 Function(
      IntPtr hKey,
      Pointer<Utf16> lpSubKey,
      Uint32 ulOptions,
      Uint32 samDesired,
      Pointer<IntPtr> phkResult,
    );
typedef _RegOpenKeyExWDart =
    int Function(
      int hKey,
      Pointer<Utf16> lpSubKey,
      int ulOptions,
      int samDesired,
      Pointer<IntPtr> phkResult,
    );

typedef _RegEnumValueWNative =
    Int32 Function(
      IntPtr hKey,
      Uint32 dwIndex,
      Pointer<Utf16> lpValueName,
      Pointer<Uint32> lpcchValueName,
      Pointer<Uint32> lpReserved,
      Pointer<Uint32> lpType,
      Pointer<Uint8> lpData,
      Pointer<Uint32> lpcbData,
    );
typedef _RegEnumValueWDart =
    int Function(
      int hKey,
      int dwIndex,
      Pointer<Utf16> lpValueName,
      Pointer<Uint32> lpcchValueName,
      Pointer<Uint32> lpReserved,
      Pointer<Uint32> lpType,
      Pointer<Uint8> lpData,
      Pointer<Uint32> lpcbData,
    );

typedef _RegCloseKeyNative = Int32 Function(IntPtr hKey);
typedef _RegCloseKeyDart = int Function(int hKey);

Map<String, String>? _readWindowsFirewallRulesFromRegistrySync() {
  if (!Platform.isWindows) return null;
  final DynamicLibrary advapi32 = DynamicLibrary.open('advapi32.dll');
  final _RegOpenKeyExWDart regOpenKeyExW = advapi32
      .lookupFunction<_RegOpenKeyExWNative, _RegOpenKeyExWDart>(
        'RegOpenKeyExW',
      );
  final _RegEnumValueWDart regEnumValueW = advapi32
      .lookupFunction<_RegEnumValueWNative, _RegEnumValueWDart>(
        'RegEnumValueW',
      );
  final _RegCloseKeyDart regCloseKey = advapi32
      .lookupFunction<_RegCloseKeyNative, _RegCloseKeyDart>('RegCloseKey');

  final Pointer<Utf16> subKeyPtr = _firewallRulesSubKey.toNativeUtf16();
  final Pointer<IntPtr> hKeyPtr = calloc<IntPtr>();
  try {
    final int openResult = regOpenKeyExW(
      _hkeyLocalMachine,
      subKeyPtr,
      0,
      _keyRead,
      hKeyPtr,
    );
    if (openResult != _errorSuccess) return null;
    final int hKey = hKeyPtr.value;

    int nameCapacity = 1024;
    int dataCapacity = 4096;
    Pointer<Utf16> nameBuf = calloc<Uint16>(nameCapacity).cast<Utf16>();
    Pointer<Uint8> dataBuf = calloc<Uint8>(dataCapacity);
    final Pointer<Uint32> nameLenPtr = calloc<Uint32>();
    final Pointer<Uint32> dataLenPtr = calloc<Uint32>();
    final Pointer<Uint32> typePtr = calloc<Uint32>();

    try {
      final Map<String, String> rules = <String, String>{};
      int index = 0;
      while (true) {
        nameLenPtr.value = nameCapacity;
        dataLenPtr.value = dataCapacity;
        typePtr.value = 0;

        final int status = regEnumValueW(
          hKey,
          index,
          nameBuf,
          nameLenPtr,
          nullptr,
          typePtr,
          dataBuf,
          dataLenPtr,
        );
        if (status == _errorNoMoreItems) break;
        if (status == _errorMoreData) {
          // 按需扩容缓冲区后重试当前索引（不递增 index）。
          final int neededData = dataLenPtr.value;
          if (neededData > dataCapacity) {
            calloc.free(dataBuf);
            dataCapacity = neededData + 256;
            dataBuf = calloc<Uint8>(dataCapacity);
          } else {
            // RegEnumValueW 遇到名称缓冲区不足时不会回写精确长度，翻倍扩容。
            calloc.free(nameBuf);
            nameCapacity *= 2;
            nameBuf = calloc<Uint16>(nameCapacity).cast<Utf16>();
          }
          continue;
        }
        if (status != _errorSuccess) return null;

        final int type = typePtr.value;
        if (type == _regSz || type == _regExpandSz) {
          final String name = nameBuf.toDartString(length: nameLenPtr.value);
          final int byteLen = dataLenPtr.value;
          if (byteLen >= 2) {
            final int charLen = byteLen ~/ 2;
            final String raw = dataBuf.cast<Utf16>().toDartString(
              length: charLen,
            );
            // 去掉 REG_SZ 尾部的 NUL 终止符。
            final String cleaned = raw.endsWith('\u0000')
                ? raw.substring(0, raw.length - 1)
                : raw;
            rules[name] = cleaned;
          }
        }
        index++;
      }
      return rules;
    } finally {
      calloc.free(nameBuf);
      calloc.free(dataBuf);
      calloc.free(nameLenPtr);
      calloc.free(dataLenPtr);
      calloc.free(typePtr);
      regCloseKey(hKey);
    }
  } finally {
    calloc.free(subKeyPtr);
    calloc.free(hKeyPtr);
  }
}
