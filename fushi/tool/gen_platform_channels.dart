// 由平台通道清单 `tool/platform_channels/manifest.dart` 生成各语言的通道契约。
//
//   dart tool/gen_platform_channels.dart          # 写出全部生成文件并 dart format
//   dart tool/gen_platform_channels.dart --check  # 只比对，过期则退出 1
//
// 生成物见 [kPlatformChannelOutputs]。守卫
// `test/platform/platform_channel_manifest_guard_test.dart` 也用这里的渲染函数比对。

import 'dart:io';

import 'platform_channels/manifest.dart';

/// 相对 `fushi/` 的生成物路径 → 渲染函数。
final Map<String, String Function(List<ChannelSpec>)>
kPlatformChannelOutputs = <String, String Function(List<ChannelSpec>)>{
  kDartOutput: renderDart,
  'android/app/src/main/java/app/fushi/reader/constants/ChannelNames.java':
      renderJavaNames,
  'android/app/src/main/java/app/fushi/reader/constants/FushiEngineChannels.java':
      renderJavaEngines,
  'apple/FushiChannelNames.swift': renderSwift,
  'windows/runner/fushi_channel_names.h': (List<ChannelSpec> s) =>
      renderCppHeader(s, ChannelPlatform.windows),
  'linux/runner/fushi_channel_names.h': (List<ChannelSpec> s) =>
      renderCppHeader(s, ChannelPlatform.linux),
};

const String kDartOutput = 'lib/src/utils/misc/channel_constants.dart';

const String _source = 'tool/platform_channels/manifest.dart';
const String _regen = 'dart tool/gen_platform_channels.dart';

Future<void> main(List<String> args) async {
  final bool check = args.contains('--check');
  final List<String> problems = validateChannelSpecs(kChannelSpecs);
  if (problems.isNotEmpty) {
    stderr.writeln('manifest 有误：\n  ${problems.join('\n  ')}');
    exit(2);
  }
  final Directory root = _fushiRoot();
  final List<String> stale = <String>[];
  for (final MapEntry<String, String Function(List<ChannelSpec>)> out
      in kPlatformChannelOutputs.entries) {
    final File file = File('${root.path}/${out.key}');
    final String want = out.value(kChannelSpecs);
    final String have = file.existsSync() ? file.readAsStringSync() : '';
    final bool same = out.key.endsWith('.dart')
        ? normalizeDartForCompare(have) == normalizeDartForCompare(want)
        : have == want;
    if (same) continue;
    stale.add(out.key);
    if (!check) {
      file.writeAsStringSync(want);
    }
  }
  if (check) {
    if (stale.isNotEmpty) {
      stderr.writeln('平台通道生成物过期（跑 $_regen）：\n  ${stale.join('\n  ')}');
      exit(1);
    }
    stdout.writeln('平台通道生成物是最新的。');
    return;
  }
  final ProcessResult fmt = await Process.run(
    'dart',
    <String>['format', kDartOutput],
    workingDirectory: root.path,
    runInShell: true,
  );
  if (fmt.exitCode != 0) {
    stderr.writeln(fmt.stderr);
    exit(fmt.exitCode);
  }
  stdout.writeln(stale.isEmpty ? '没有变化。' : '已重新生成：\n  ${stale.join('\n  ')}');
}

Directory _fushiRoot() {
  final Directory script = File.fromUri(Platform.script).parent;
  return script.parent;
}

/// dart format 只动空白与尾逗号：比对时把两者都去掉。
String normalizeDartForCompare(String src) =>
    src.replaceAll(RegExp(r'[\s,]'), '');

/// 清单自检：标识符 / 名字唯一，Android 引擎与平台一致，方法名不重复。
List<String> validateChannelSpecs(List<ChannelSpec> specs) {
  final List<String> problems = <String>[];
  final Set<String> ids = <String>{};
  final Set<String> names = <String>{};
  final RegExp idShape = RegExp(r'^[a-z][a-zA-Z0-9]*$');
  final RegExp methodShape = RegExp(r'^[a-z][a-zA-Z0-9]*$');
  for (final ChannelSpec s in specs) {
    if (!idShape.hasMatch(s.id)) problems.add('${s.id}: id 须是 lowerCamelCase');
    if (!ids.add(s.id)) problems.add('${s.id}: id 重复');
    if (!names.add(s.name)) problems.add('${s.name}: 名字重复');
    final bool android = s.platforms.contains(ChannelPlatform.android);
    if (android && s.androidEngines.isEmpty) {
      problems.add('${s.id}: Android 实现了却没声明注册到哪些引擎');
    }
    if (!android && s.androidEngines.isNotEmpty) {
      problems.add('${s.id}: 声明了 Android 引擎但 platforms 不含 android');
    }
    if (s.platforms.toSet().length != s.platforms.length) {
      problems.add('${s.id}: platforms 重复');
    }
    if (s.kind == ChannelKind.platformView && s.methods.isNotEmpty) {
      problems.add('${s.id}: 平台视图没有方法');
    }
    final Set<String> methods = <String>{};
    for (final ChannelMethod m in s.methods) {
      final String n = m.name;
      if (!methodShape.hasMatch(n)) problems.add('${s.id}.$n: 方法名形状不对');
      if (!methods.add(n)) problems.add('${s.id}.$n: 方法重复');
      for (final ChannelPlatform p in m.platforms ?? s.platforms) {
        if (!s.platforms.contains(p)) {
          problems.add('${s.id}.$n: ${p.name} 不在通道的 platforms 里');
        }
      }
    }
  }
  return problems;
}

// ---------------------------------------------------------------- 命名

String _upperSnake(String camel) => camel
    .replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (Match m) => '${m[1]}_${m[2]}',
    )
    .toUpperCase();

String _upperCamel(String camel) => camel[0].toUpperCase() + camel.substring(1);

String _cppConst(String camel) => 'k${_upperCamel(camel)}';

String _snake(String camel) => _upperSnake(camel).toLowerCase();

List<String> _docLines(String doc) => doc.split('\n');

String _platformName(ChannelPlatform p) => p.name;

// ---------------------------------------------------------------- Dart

String renderDart(List<ChannelSpec> specs) {
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: $_source')
    ..writeln('// Regenerate: $_regen')
    ..writeln()
    ..writeln("import 'package:fushi/src/platform/fushi_channel.dart';")
    ..writeln()
    ..writeln("export 'package:fushi/src/platform/fushi_channel.dart';")
    ..writeln()
    ..writeln('/// App 自有的平台通道（唯一源：`$_source`）。')
    ..writeln('abstract final class FushiChannels {');
  for (final ChannelSpec s in specs) {
    if (s.kind == ChannelKind.platformView) continue;
    for (final String line in _docLines(s.doc)) {
      b.writeln('  /// $line');
    }
    if (s.testOnly) b.writeln('  ///\n  /// 只给集成测试用。');
    final String type = s.kind == ChannelKind.event
        ? 'FushiEventChannel'
        : 'FushiMethodChannel';
    final String platforms = s.platforms
        .map((ChannelPlatform p) => 'FushiChannelPlatform.${_platformName(p)}')
        .join(', ');
    b
      ..writeln('  static const $type ${s.id} = $type(')
      ..writeln("    '${s.name}',")
      ..writeln('    platforms: <FushiChannelPlatform>{$platforms},')
      ..writeln('  );')
      ..writeln();
  }
  b.writeln('}');
  final List<ChannelSpec> views = specs
      .where((ChannelSpec s) => s.kind == ChannelKind.platformView)
      .toList();
  if (views.isNotEmpty) {
    b
      ..writeln()
      ..writeln('/// App 自有的平台视图类型（唯一源：`$_source`）。')
      ..writeln('abstract final class FushiPlatformViews {');
    for (final ChannelSpec s in views) {
      for (final String line in _docLines(s.doc)) {
        b.writeln('  /// $line');
      }
      b.writeln("  static const String ${s.id} = '${s.name}';");
    }
    b.writeln('}');
  }
  for (final ChannelSpec s in specs) {
    if (s.methods.isEmpty) continue;
    b
      ..writeln()
      ..writeln('/// `${s.name}` 的方法（唯一源：`$_source`）。')
      ..writeln('abstract final class Fushi${_upperCamel(s.id)}Methods {');
    for (final ChannelMethod m in s.methods) {
      final String platforms = methodPlatforms(s, m)
          .map(
            (ChannelPlatform p) => 'FushiChannelPlatform.${_platformName(p)}',
          )
          .join(', ');
      if (m.fromNative) b.writeln('  /// 原生发给 Dart 的回调。');
      b
        ..writeln(
          '  static const FushiChannelMethod ${m.name} = FushiChannelMethod(',
        )
        ..writeln("    '${m.name}',")
        ..writeln('    platforms: <FushiChannelPlatform>{$platforms},')
        ..writeln('  );');
    }
    b.writeln('}');
  }
  return b.toString();
}

/// [m] 在哪些平台有原生侧。
List<ChannelPlatform> methodPlatforms(ChannelSpec s, ChannelMethod m) =>
    m.platforms ?? s.platforms;

List<ChannelMethod> _methodsOn(ChannelSpec s, ChannelPlatform p) => s.methods
    .where((ChannelMethod m) => methodPlatforms(s, m).contains(p))
    .toList();

// ---------------------------------------------------------------- Java

bool _onAndroid(ChannelSpec s) =>
    s.platforms.contains(ChannelPlatform.android) &&
    s.kind != ChannelKind.platformView;

String renderJavaNames(List<ChannelSpec> specs) {
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: fushi/$_source')
    ..writeln('// Regenerate: (in fushi/) $_regen')
    ..writeln()
    ..writeln('package app.fushi.reader.constants;')
    ..writeln()
    ..writeln('/** Android 实现的平台通道名（唯一源：通道清单）。 */')
    ..writeln('public final class ChannelNames {')
    ..writeln('    private ChannelNames() {}');
  for (final ChannelSpec s in specs.where(_onAndroid)) {
    b
      ..writeln()
      ..writeln('    /**');
    for (final String line in _docLines(s.doc)) {
      b.writeln('     * ${_javaDoc(line)}');
    }
    b
      ..writeln('     */')
      ..writeln(
        '    public static final String ${_upperSnake(s.id)} = "${s.name}";',
      );
  }
  for (final ChannelSpec s in specs.where(_onAndroid)) {
    final List<ChannelMethod> methods = _methodsOn(s, ChannelPlatform.android);
    if (methods.isEmpty) continue;
    final String cls = '${_upperCamel(s.id)}Methods';
    b
      ..writeln()
      ..writeln('    /** {@code ${s.name}} 在 Android 上的方法名。 */')
      ..writeln('    public static final class $cls {')
      ..writeln('        private $cls() {}');
    for (final ChannelMethod m in methods) {
      b.writeln(
        '        public static final String ${_upperSnake(m.name)} = "${m.name}";',
      );
    }
    b.writeln('    }');
  }
  b.writeln('}');
  return b.toString();
}

String _javaDoc(String line) =>
    line.replaceAll('*/', '*&#47;').replaceAll('`', '');

String _engineInterface(AndroidEngine e) => '${_upperCamel(e.name)}Engine';

String _binder(ChannelSpec s) => '${_upperCamel(s.id)}Binder';

String _bindMethod(ChannelSpec s) => 'bind${_upperCamel(s.id)}';

String renderJavaEngines(List<ChannelSpec> specs) {
  final List<ChannelSpec> android = specs.where(_onAndroid).toList();
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: fushi/$_source')
    ..writeln('// Regenerate: (in fushi/) $_regen')
    ..writeln()
    ..writeln('package app.fushi.reader.constants;')
    ..writeln()
    ..writeln('import androidx.annotation.NonNull;')
    ..writeln()
    ..writeln('import io.flutter.embedding.engine.FlutterEngine;')
    ..writeln()
    ..writeln('/**')
    ..writeln(' * 每种 Flutter 引擎该注册哪些 app 通道（唯一源：通道清单）。')
    ..writeln(' *')
    ..writeln(' * <p>每条通道一个 {@code <Channel>Binder} 接口，每种引擎一个把它该有的')
    ..writeln(' * Binder 全部继承下来的接口：引擎入口实现该接口，清单给某引擎加了通道而实现')
    ..writeln(' * 没跟上就编译不过（BUG-865、BUG-3663 这类「副引擎漏注册」不再能写出来）。')
    ..writeln(' * 引擎入口只调对应的 {@code bind<Engine>Engine} 一处。')
    ..writeln(' */')
    ..writeln('public final class FushiEngineChannels {')
    ..writeln('    private FushiEngineChannels() {}');
  for (final ChannelSpec s in android) {
    b
      ..writeln()
      ..writeln('    /** 注册 {@code ${s.name}}。 */')
      ..writeln('    public interface ${_binder(s)} {')
      ..writeln(
        '        void ${_bindMethod(s)}(@NonNull FlutterEngine engine);',
      )
      ..writeln('    }');
  }
  for (final AndroidEngine e in AndroidEngine.values) {
    final List<ChannelSpec> on = android
        .where((ChannelSpec s) => s.androidEngines.contains(e))
        .toList();
    b
      ..writeln()
      ..writeln('    /** {@code ${e.name}} 引擎上的全部 app 通道。 */')
      ..write('    public interface ${_engineInterface(e)}');
    if (on.isNotEmpty) {
      b.writeln(' extends');
      for (int i = 0; i < on.length; i++) {
        b.writeln(
          '            ${_binder(on[i])}${i == on.length - 1 ? ' {' : ','}',
        );
      }
    } else {
      b.writeln(' {');
    }
    b
      ..writeln('    }')
      ..writeln()
      ..writeln(
        '    public static void bind${_engineInterface(e)}('
        '@NonNull FlutterEngine engine,',
      )
      ..writeln('            @NonNull ${_engineInterface(e)} binder) {');
    for (final ChannelSpec s in on) {
      b.writeln('        binder.${_bindMethod(s)}(engine);');
    }
    b.writeln('    }');
  }
  b.writeln('}');
  return b.toString();
}

// ---------------------------------------------------------------- Swift

bool _onApple(ChannelSpec s) =>
    s.platforms.contains(ChannelPlatform.ios) ||
    s.platforms.contains(ChannelPlatform.macos);

String? _swiftCondition(ChannelSpec s) {
  final bool ios = s.platforms.contains(ChannelPlatform.ios);
  final bool mac = s.platforms.contains(ChannelPlatform.macos);
  if (ios && mac) return null;
  return ios ? 'os(iOS)' : 'os(macOS)';
}

String renderSwift(List<ChannelSpec> specs) {
  final List<ChannelSpec> apple = specs.where(_onApple).toList();
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: fushi/$_source')
    ..writeln('// Regenerate: (in fushi/) $_regen')
    ..writeln()
    ..writeln('/// iOS / macOS 实现的平台通道名与平台视图类型（唯一源：通道清单）。')
    ..writeln('/// 只在一个系统上实现的包在 `#if os(...)` 里：另一个系统引用它就编译不过。')
    ..writeln('enum FushiChannelName {');
  for (final ChannelSpec s in apple) {
    _swiftMember(b, s, '  static let ${s.id} = "${s.name}"');
  }
  b.writeln('}');
  final List<ChannelSpec> withMethods = apple
      .where(
        (ChannelSpec s) =>
            _methodsOn(s, ChannelPlatform.ios).isNotEmpty ||
            _methodsOn(s, ChannelPlatform.macos).isNotEmpty,
      )
      .toList();
  if (withMethods.isNotEmpty) {
    b
      ..writeln()
      ..writeln('/// 已登记方法名的通道（唯一源：通道清单）。')
      ..writeln('enum FushiChannelMethod {');
    for (final ChannelSpec s in withMethods) {
      final StringBuffer body = StringBuffer()
        ..writeln('  enum ${_upperCamel(s.id)} {');
      for (final ChannelMethod m in s.methods) {
        final List<ChannelPlatform> on = methodPlatforms(s, m);
        final bool ios = on.contains(ChannelPlatform.ios);
        final bool mac = on.contains(ChannelPlatform.macos);
        if (!ios && !mac) continue;
        final String? cond = ios && mac
            ? null
            : (ios ? 'os(iOS)' : 'os(macOS)');
        if (cond != null) body.writeln('    #if $cond');
        body.writeln('    static let ${m.name} = "${m.name}"');
        if (cond != null) body.writeln('    #endif');
      }
      body.write('  }');
      _swiftMember(b, s, body.toString());
    }
    b.writeln('}');
  }
  return b.toString();
}

void _swiftMember(StringBuffer b, ChannelSpec s, String member) {
  final String? cond = _swiftCondition(s);
  for (final String line in _docLines(s.doc)) {
    b.writeln('  /// $line');
  }
  if (cond != null) b.writeln('  #if $cond');
  b.writeln(member);
  if (cond != null) b.writeln('  #endif');
}

// ---------------------------------------------------------------- C++

String renderCppHeader(List<ChannelSpec> specs, ChannelPlatform platform) {
  final String guard =
      'RUNNER_FUSHI_CHANNEL_NAMES_${platform.name.toUpperCase()}_H_';
  final List<ChannelSpec> on = specs
      .where((ChannelSpec s) => s.platforms.contains(platform))
      .toList();
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: fushi/$_source')
    ..writeln('// Regenerate: (in fushi/) $_regen')
    ..writeln()
    ..writeln('#ifndef $guard')
    ..writeln('#define $guard')
    ..writeln()
    ..writeln('// ${platform.name} runner 实现的平台通道名（唯一源：通道清单）。')
    ..writeln('namespace fushi_channels {');
  for (final ChannelSpec s in on) {
    b.writeln();
    for (final String line in _docLines(s.doc)) {
      b.writeln('// $line');
    }
    b.writeln('constexpr char ${_cppConst(s.id)}[] = "${s.name}";');
    final List<ChannelMethod> methods = _methodsOn(s, platform);
    if (methods.isNotEmpty) {
      b.writeln('namespace ${_snake(s.id)}_methods {');
      for (final ChannelMethod m in methods) {
        b.writeln('constexpr char ${_cppConst(m.name)}[] = "${m.name}";');
      }
      b.writeln('}  // namespace ${_snake(s.id)}_methods');
    }
  }
  b
    ..writeln()
    ..writeln('}  // namespace fushi_channels')
    ..writeln()
    ..writeln('#endif  // $guard');
  return b.toString();
}
