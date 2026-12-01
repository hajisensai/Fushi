// 平台通道契约的唯一源守卫（架构重构 Q3，审计 platform-channel-no-contract）。
//
// 通道名 / 平台 / Android 引擎矩阵只在 `tool/platform_channels/manifest.dart` 声明一次，
// 各语言的常量与 Android 引擎绑定接口由 `tool/gen_platform_channels.dart` 生成。本守卫
// 保证：生成物不过期；Dart 与原生源码里不再手写通道名；清单声明的每个平台确实有原生侧
// 引用对应常量；清单里没有死条目。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/gen_platform_channels.dart';
import '../../tool/platform_channels/manifest.dart';

/// 生成物以外不许出现的通道名字面量：`app.fushi*/…` 前缀，或清单里的任一名字。
final RegExp _channelLiteral = RegExp(
  r'''['"]((?:app\.fushi[a-z.]*)/[A-Za-z0-9_/.:-]+)['"]''',
);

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

String _readAll(Iterable<File> files) =>
    files.map((File f) => f.readAsStringSync()).join('\n');

void main() {
  final Set<String> generated = kPlatformChannelOutputs.keys.toSet();

  test('清单自检通过', () {
    expect(validateChannelSpecs(kChannelSpecs), isEmpty);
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
    final Set<String> names = kChannelSpecs
        .map((ChannelSpec s) => s.name)
        .toSet();
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final String root in _scanRoots) {
      for (final File f in _sources(root)) {
        final String path = _rel(f);
        if (generated.contains(path)) continue;
        scanned++;
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          final String trimmed = line.trimLeft();
          if (trimmed.startsWith('//') || trimmed.startsWith('*')) continue;
          for (final RegExpMatch m in _channelLiteral.allMatches(line)) {
            final String name = m[1]!;
            if (kPluginOwnedChannels.containsKey(name)) continue;
            offenders.add('$path:${i + 1}: $name');
          }
          for (final String name in names) {
            if (name.startsWith('app.fushi')) continue;
            if (line.contains("'$name'") || line.contains('"$name"')) {
              offenders.add('$path:${i + 1}: $name');
            }
          }
        }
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

  test('清单里每条 Dart 条目都有人用（不留死条目）', () {
    final String dart = _readAll(
      <File>[
        ..._sources('lib'),
        ..._sources('integration_test'),
      ].where((File f) => !generated.contains(_rel(f))),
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

  test('清单声明的每个平台都有原生侧引用对应常量', () {
    final String android = _readAll(
      _sources(
        'android/app/src/main',
      ).where((File f) => !generated.contains(_rel(f))),
    );
    final String apple = _readAll(
      <File>[
        ..._sources('ios/Runner'),
        ..._sources('macos/Runner'),
        ..._sources('apple'),
      ].where((File f) => !generated.contains(_rel(f))),
    );
    final String windows = _readAll(
      _sources(
        'windows/runner',
      ).where((File f) => !generated.contains(_rel(f))),
    );
    final String linux = _readAll(
      _sources('linux').where((File f) => !generated.contains(_rel(f))),
    );
    final List<String> missing = <String>[];
    for (final ChannelSpec s in kChannelSpecs) {
      for (final ChannelPlatform p in s.platforms) {
        final bool ok = switch (p) {
          ChannelPlatform.android => android.contains(
            'ChannelNames.${_upperSnake(s.id)}',
          ),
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
      for (final ChannelMethod m in s.methods) {
        for (final ChannelPlatform p in methodPlatforms(s, m)) {
          final bool ok = switch (p) {
            ChannelPlatform.android => android.contains(
              '${_upperCamel(s.id)}Methods.${_upperSnake(m.name)}',
            ),
            ChannelPlatform.ios || ChannelPlatform.macos => apple.contains(
              'FushiChannelMethod.${_upperCamel(s.id)}.${m.name}',
            ),
            ChannelPlatform.windows => windows.contains(
              '${_snake(s.id)}_methods::k${_upperCamel(m.name)}',
            ),
            ChannelPlatform.linux => linux.contains(
              '${_snake(s.id)}_methods::k${_upperCamel(m.name)}',
            ),
          };
          if (!ok) missing.add('${s.id}.${m.name} @ ${p.name}');
        }
      }
    }
    expect(missing, isEmpty);
  });

  test('登记了的方法 Dart 侧都经生成的常量收发', () {
    final String dart = _readAll(
      _sources('lib').where((File f) => !generated.contains(_rel(f))),
    );
    final List<String> unused = <String>[
      for (final ChannelSpec s in kChannelSpecs)
        for (final ChannelMethod m in s.methods)
          if (!dart.contains('Fushi${_upperCamel(s.id)}Methods.${m.name}'))
            '${s.id}.${m.name}',
    ];
    expect(unused, isEmpty);
  });

  test('方法级契约棘轮：没登记方法的 MethodChannel 只许减不许增', () {
    // 新通道必须带 methods 进清单；存量通道迁到方法级契约后把这个数调小。
    const int kWithoutMethodContract = 66;
    final int without = kChannelSpecs
        .where(
          (ChannelSpec s) => s.kind == ChannelKind.method && s.methods.isEmpty,
        )
        .length;
    expect(without, lessThanOrEqualTo(kWithoutMethodContract));
  });

  test('Android 副引擎只经生成的绑定接口注册 app 通道', () {
    // 引擎入口：主引擎 / :popup / 第二块屏面板 / 无界面复习写入。每处都必须调对应的
    // FushiEngineChannels.bind<Engine>Engine，接口方法缺实现由 javac / kotlinc 拦下。
    const Map<String, String> entries = <String, String>{
      'MainActivity.java': 'FushiEngineChannels.bindMainEngine(',
      'PopupEngineHolder.kt': 'FushiEngineChannels.bindPopupEngine(',
      'SecondScreenActivity.java':
          'FushiEngineChannels.bindSecondScreenEngine(',
      'SrsWriteRelay.java': 'FushiEngineChannels.bindSrsWriteHostEngine(',
    };
    for (final MapEntry<String, String> e in entries.entries) {
      final String src = File(
        'android/app/src/main/java/app/fushi/reader/${e.key}',
      ).readAsStringSync();
      expect(src, contains(e.value), reason: e.key);
    }
    expect(AndroidEngine.values, hasLength(entries.length));
  });
}
