// 平台通道契约的唯一源守卫（架构重构 Q3，审计 platform-channel-no-contract）。
//
// 通道名 / 平台 / Android 引擎矩阵 / 方法表只在 `tool/platform_channels/manifest.dart`
// 声明一次，各语言的常量、Android 引擎绑定（含建通道）、各端方法分发骨架由
// `tool/gen_platform_channels.dart` 生成。本守卫保证：生成物不过期；任何语言里开通道的
// 构造调用都不手写未登记的名字；清单声明的每个平台确实有原生侧；登记了方法的通道各端
// 都经生成的分发骨架收发；Android 每个 Flutter 引擎都经生成的绑定入口装通道。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/gen_platform_channels.dart';
import '../../tool/platform_channels/manifest.dart';

/// `app.fushi*/…` 前缀的名字字面量（不论出现在哪）：app 通道名只许出现在生成物里。
final RegExp _appChannelLiteral = RegExp(
  r'''['"]((?:app\.fushi[a-z.]*)/[A-Za-z0-9_/.:-]+)['"]''',
);

/// 各语言「开一条平台通道」的构造调用：Dart / Java / Kotlin 的 `MethodChannel(`、
/// Swift 的 `FlutterMethodChannel(`、C++ 的 `flutter::MethodChannel<…>(`（含
/// `make_unique<…MethodChannel<…>>(`）、GLib 的 `fl_method_channel_new(`。
final RegExp _channelCtor = RegExp(
  r'\b(?:MethodChannel|EventChannel|BasicMessageChannel|OptionalMethodChannel|'
  r'FlutterMethodChannel|FlutterEventChannel|FlutterBasicMessageChannel|'
  r'fl_method_channel_new|fl_event_channel_new|fl_basic_message_channel_new)'
  r'\b(?:<[^<>()]*(?:<[^<>()]*>[^<>()]*)*>)?>?\s*\(',
);

final RegExp _stringLiteral = RegExp(r'''["']([^"'\n]*)["']''');

const List<String> _scanRoots = <String>[
  'lib',
  'integration_test',
  'test_driver',
  'android/app/src/main',
  'ios/Runner',
  'macos/Runner',
  'apple',
  'windows/runner',
  'linux',
];

const Set<String> _scanExtensions = <String>{
  '.dart',
  '.java',
  '.kt',
  '.swift',
  '.m',
  '.mm',
  '.h',
  '.cc',
  '.cpp',
};

String _rel(File f) => f.path.replaceAll(r'\', '/');

List<File> _sources(String root) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return const <File>[];
  return dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => _scanExtensions.any((String e) => f.path.endsWith(e)))
      // `flutter/ephemeral/` 是工具链生成的插件软链与注册器，不是本仓源码。
      .where((File f) => !_rel(f).contains('/flutter/ephemeral/'))
      .toList();
}

String _upperCamel(String s) => s[0].toUpperCase() + s.substring(1);

String _upperSnake(String camel) => camel
    .replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (Match m) => '${m[1]}_${m[2]}',
    )
    .toUpperCase();

String _snake(String camel) => _upperSnake(camel).toLowerCase();

/// 去掉 `//` 行注释与 `/* … */` 块注释（字符串里的 `//`——如 URL——不受影响的近似：
/// 只认行首或空白后的 `//`）。
String _stripComments(String src) => src
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .replaceAll(RegExp(r'(^|\s)//[^\n]*', multiLine: true), r'$1');

/// 从 [open]（左括号下标）起配对到右括号，返回括号内的参数原文。
String _callArgs(String src, int open) {
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    final String c = src[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return src.substring(open + 1, i);
    }
  }
  return src.substring(open + 1);
}

int _lineOf(String src, int offset) =>
    '\n'.allMatches(src.substring(0, offset)).length + 1;

void main() {
  final Set<String> generated = kPlatformChannelOutputs.keys.toSet();
  Iterable<File> handWritten(Iterable<String> roots) =>
      roots.expand(_sources).where((File f) => !generated.contains(_rel(f)));
  String readAll(Iterable<File> files) =>
      files.map((File f) => _stripComments(f.readAsStringSync())).join('\n');

  test('清单自检通过', () {
    expect(validateChannelSpecs(kChannelSpecs), isEmpty);
    final Set<String> names = kChannelSpecs
        .map((ChannelSpec s) => s.name)
        .toSet();
    for (final String n in <String>[
      ...kPluginOwnedChannels.keys,
      ...kThirdPartyChannels.keys,
    ]) {
      expect(names.contains(n), isFalse, reason: '$n 既在清单又在豁免表');
    }
  });

  test('生成物与清单一致（过期就跑 dart tool/gen_platform_channels.dart）', () {
    for (final MapEntry<String, String Function(List<ChannelSpec>)> out
        in kPlatformChannelOutputs.entries) {
      final File file = File(out.key);
      expect(file.existsSync(), isTrue, reason: out.key);
      final String want = out.value(kChannelSpecs);
      final String have = file.readAsStringSync().replaceAll('\r\n', '\n');
      if (out.key.endsWith('.dart')) {
        expect(
          normalizeDartForCompare(have),
          normalizeDartForCompare(want),
          reason: '${out.key} 过期',
        );
      } else {
        expect(have, want, reason: '${out.key} 过期');
      }
    }
  });

  test('生成物以外不手写 app 通道名（新通道先进清单）', () {
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final File f in handWritten(_scanRoots)) {
      scanned++;
      final String src = _stripComments(f.readAsStringSync());
      for (final RegExpMatch m in _appChannelLiteral.allMatches(src)) {
        final String name = m[1]!;
        if (kPluginOwnedChannels.containsKey(name)) continue;
        offenders.add('${_rel(f)}:${_lineOf(src, m.start)}: $name');
      }
    }
    expect(scanned, greaterThan(500), reason: '扫描规模哨兵：源码确实被枚举到了');
    expect(
      offenders,
      isEmpty,
      reason:
          '改用生成的常量（FushiChannels / ChannelNames / '
          'FushiChannelName / fushi_channels::k…）',
    );
  });

  test('任何语言开通道时的名字字面量都逐条登记过（不按前缀放行）', () {
    final Set<String> allowed = <String>{
      ...kPluginOwnedChannels.keys,
      ...kThirdPartyChannels.keys,
    };
    final Set<String> seenThirdParty = <String>{};
    final List<String> offenders = <String>[];
    int ctorCalls = 0;
    for (final File f in handWritten(_scanRoots)) {
      final String src = _stripComments(f.readAsStringSync());
      for (final RegExpMatch m in _channelCtor.allMatches(src)) {
        ctorCalls++;
        final String args = _callArgs(src, m.end - 1);
        for (final RegExpMatch lit in _stringLiteral.allMatches(args)) {
          final String v = lit[1]!;
          // 通道名一定带 `/` 或 `.`；codec 之类参数里不会出现这种字面量。
          if (!v.contains('/') && !v.contains('.')) continue;
          if (allowed.contains(v)) {
            seenThirdParty.add(v);
            continue;
          }
          offenders.add('${_rel(f)}:${_lineOf(src, m.start)}: $v');
        }
      }
    }
    expect(ctorCalls, greaterThan(50), reason: '构造调用确实被扫到了');
    expect(
      offenders,
      isEmpty,
      reason:
          'app 通道进清单用生成常量；第三方插件通道在 kThirdPartyChannels '
          '逐条登记并写明理由',
    );
    expect(
      kThirdPartyChannels.keys.toSet().difference(seenThirdParty),
      isEmpty,
      reason: 'kThirdPartyChannels 里有已经没人开的条目，删掉',
    );
  });

  test('清单里每条 Dart 条目都有人用（不留死条目）', () {
    final String dart = readAll(
      handWritten(<String>['lib', 'integration_test']),
    );
    // 已知死通道（BUG-5670）：原生侧仍注册、Dart 调用方已删。修掉后从这里移除。
    const Set<String> knownDead = <String>{'cloudflareProxyBrowser'};
    final List<String> unused = <String>[
      for (final ChannelSpec s in kChannelSpecs)
        if (!knownDead.contains(s.id) &&
            !RegExp(
              '(FushiChannels|FushiPlatformViews)\\.${s.id}\\b',
            ).hasMatch(dart))
          s.id,
    ];
    expect(unused, isEmpty);
    for (final String id in knownDead) {
      expect(
        RegExp('(FushiChannels|FushiPlatformViews)\\.$id\\b').hasMatch(dart),
        isFalse,
        reason: '$id 已有 Dart 调用方，从 knownDead 移除并关 BUG-5670 对应条',
      );
    }
  });

  test('清单声明的每个平台都有原生侧', () {
    final String apple = readAll(
      handWritten(<String>['ios/Runner', 'macos/Runner', 'apple']),
    );
    final String windows = readAll(handWritten(<String>['windows/runner']));
    final String linux = readAll(handWritten(<String>['linux']));
    final List<String> missing = <String>[];
    for (final ChannelSpec s in kChannelSpecs) {
      for (final ChannelPlatform p in s.platforms) {
        final bool ok = switch (p) {
          // Android 通道由生成的 FushiEngineChannels.bind<Engine>Engine 建、handler 由
          // binder 接口方法交回，漏实现 javac / kotlinc 就拦下，这里不再查名字引用。
          ChannelPlatform.android => s.androidEngines.isNotEmpty,
          ChannelPlatform.ios || ChannelPlatform.macos =>
            apple.contains('FushiChannelName.${s.id}') ||
                // 原生侧在打过补丁的第三方插件里（ci/patches），插件包不能引用 app 常量。
                (s.id == 'contentRuleList' &&
                    File(
                      '../ci/patches/hosted/flutter_inappwebview_${p.name}-1.1.2/'
                      '${p.name}/Classes/InAppWebView/FushiContentRuleLists.swift',
                    ).readAsStringSync().contains('"${s.name}"')),
          ChannelPlatform.windows => windows.contains(
            'fushi_channels::k${_upperCamel(s.id)}',
          ),
          ChannelPlatform.linux => linux.contains(
            'fushi_channels::k${_upperCamel(s.id)}',
          ),
        };
        if (!ok) missing.add('${s.id} @ ${p.name}');
      }
    }
    expect(missing, isEmpty);
  });

  test('登记了方法的通道各端都经生成的分发骨架收发', () {
    final Map<ChannelPlatform, String> native = <ChannelPlatform, String>{
      ChannelPlatform.android: readAll(
        handWritten(<String>['android/app/src/main']),
      ),
      ChannelPlatform.ios: readAll(
        handWritten(<String>['ios/Runner', 'apple']),
      ),
      ChannelPlatform.macos: readAll(
        handWritten(<String>['macos/Runner', 'apple']),
      ),
      ChannelPlatform.windows: readAll(handWritten(<String>['windows/runner'])),
      ChannelPlatform.linux: readAll(handWritten(<String>['linux'])),
    };
    final List<String> missing = <String>[];
    for (final ChannelSpec s in kChannelSpecs) {
      if (s.methods.isEmpty) continue;
      final Set<ChannelPlatform> handled = <ChannelPlatform>{
        for (final ChannelMethod m in s.methods)
          if (!m.fromNative) ...methodPlatforms(s, m),
      };
      for (final ChannelPlatform p in handled) {
        // Android 的分发在生成的 bind<Engine>Engine 里装好，handler 是生成接口。
        final String? ref = dispatchReference(s, p);
        if (ref != null && !native[p]!.contains(ref)) {
          missing.add('${s.id} @ ${p.name}: 缺 $ref');
        }
      }
      // 原生主动发给 Dart 的方法：发送点必须用生成的方法常量。
      for (final ChannelMethod m in s.methods.where(
        (ChannelMethod m) => m.fromNative,
      )) {
        for (final ChannelPlatform p in methodPlatforms(s, m)) {
          final String want = switch (p) {
            ChannelPlatform.android =>
              '${_upperCamel(s.id)}Methods.${_upperSnake(m.name)}',
            ChannelPlatform.ios || ChannelPlatform.macos =>
              'FushiChannelMethod.${_upperCamel(s.id)}.${m.name}',
            ChannelPlatform.windows || ChannelPlatform.linux =>
              '${_snake(s.id)}_methods::k${_upperCamel(m.name)}',
          };
          if (!native[p]!.contains(want)) {
            missing.add('${s.id}.${m.name} @ ${p.name}: 缺 $want');
          }
        }
      }
    }
    expect(missing, isEmpty);
  });

  test('登记了方法的通道 Dart 侧只经类型化入口收发', () {
    final String constants = File(
      'lib/src/utils/misc/channel_constants.dart',
    ).readAsStringSync();
    final List<File> dartFiles = handWritten(<String>[
      'lib',
      'integration_test',
    ]).toList();
    final String dart = readAll(dartFiles);
    final List<String> problems = <String>[];
    for (final ChannelSpec s in kChannelSpecs) {
      if (s.methods.isEmpty) continue;
      final String type =
          'FushiContractChannel<Fushi${_upperCamel(s.id)}Method>';
      if (!RegExp(
        '${RegExp.escape(type)}\\s+${s.id}\\s*=',
      ).hasMatch(constants)) {
        problems.add('${s.id}: 生成的入口不是 $type');
      }
      for (final ChannelMethod m in s.methods) {
        if (!dart.contains('Fushi${_upperCamel(s.id)}Methods.${m.name}')) {
          problems.add('${s.id}.${m.name}: Dart 侧没经生成的方法常量收发');
        }
      }
    }
    // 生产代码不许绕开类型化入口拿底层 MethodChannel（那只给测试装 mock handler）。
    for (final File f in dartFiles) {
      if (_stripComments(
        f.readAsStringSync(),
      ).contains('.debugMethodChannel')) {
        problems.add('${_rel(f)}: 生产代码用了 debugMethodChannel');
      }
    }
    // 类型化入口本身不暴露按字符串发方法的口子。
    final String channelSrc = File(
      'lib/src/platform/fushi_channel.dart',
    ).readAsStringSync();
    final int start = channelSrc.indexOf('class FushiContractChannel');
    final int end = channelSrc.indexOf('\n}\n', start);
    final String body = channelSrc.substring(start, end);
    for (final RegExpMatch m in RegExp(
      r'^  (?!static)[\w<>?, ]+ (\w+)[<(]',
      multiLine: true,
    ).allMatches(body)) {
      if (m[1]!.toLowerCase().contains('invokemethod')) {
        problems.add('FushiContractChannel 暴露了 ${m[1]}');
      }
    }
    expect(problems, isEmpty);
  });

  test('方法级契约棘轮：没登记方法的 MethodChannel 只许减不许增', () {
    // 新通道必须带 methods 进清单；存量通道迁到方法级契约后把这个数调小。
    const int kWithoutMethodContract = 64;
    final int without = kChannelSpecs
        .where(
          (ChannelSpec s) => s.kind == ChannelKind.method && s.methods.isEmpty,
        )
        .length;
    expect(without, lessThanOrEqualTo(kWithoutMethodContract));
  });

  test('Android 每个 Flutter 引擎都经生成的绑定入口装 app 通道', () {
    // 枚举 Android 源码里所有自建 FlutterEngine 的地方（`new FlutterEngine(` /
    // Kotlin `FlutterEngine(` / FlutterEngineGroup 造引擎），外加 FlutterActivity 自己
    // 建的主引擎（configureFlutterEngine）：每处所在文件都必须调某个生成的
    // FushiEngineChannels.bind<Engine>Engine；每个 bind 入口都必须有人调。
    final RegExp construct = RegExp(
      r'(?:\bnew\s+(?:io\.flutter\.embedding\.engine\.)?FlutterEngine\s*\(|'
      r'(?<![\w.])FlutterEngine\s*\(|'
      r'\bcreateAndRunEngine\s*\(|'
      r'\bconfigureFlutterEngine\s*\()',
    );
    final RegExp bind = RegExp(r'FushiEngineChannels\.bind(\w+)Engine\(');
    final Set<String> boundEngines = <String>{};
    final List<String> unbound = <String>[];
    int sites = 0;
    for (final File f in handWritten(<String>['android/app/src/main'])) {
      final String src = _stripComments(f.readAsStringSync());
      final Iterable<RegExpMatch> binds = bind.allMatches(src);
      boundEngines.addAll(binds.map((RegExpMatch m) => m[1]!));
      for (final RegExpMatch m in construct.allMatches(src)) {
        // 方法声明 `FlutterEngine provideFlutterEngine(` 等不是构造；`(?<![\w.])`
        // 已排除 getFlutterEngine( / provideFlutterEngine(。
        sites++;
        if (binds.isEmpty) {
          unbound.add('${_rel(f)}:${_lineOf(src, m.start)}');
        }
      }
    }
    expect(sites, greaterThanOrEqualTo(AndroidEngine.values.length));
    expect(unbound, isEmpty, reason: '这些地方建了引擎却没装生成的 app 通道');
    expect(
      boundEngines,
      AndroidEngine.values
          .map((AndroidEngine e) => _upperCamel(e.name))
          .toSet(),
      reason: '清单里每种 Android 引擎都要有人调它的 bind 入口',
    );
  });
}
