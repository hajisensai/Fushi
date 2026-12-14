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

/// Dart 契约生成进 app 与第一方包（如 `fushi_anki`）都依赖的 `fushi_platform`，经
/// `package:fushi_platform/fushi_channels.dart` 导出：第一方包不必、也不许手写通道名。
const String kDartOutput =
    '../packages/fushi_platform/lib/src/channels/channel_constants.dart';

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

/// 清单自检：标识符 / 名字唯一，至少一个平台有原生侧，Android 引擎与平台一致，方法名不重复。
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
    if (s.platforms.isEmpty) {
      problems.add('${s.id}: platforms 为空（没有原生侧的通道不登记，连 Dart 半边一起删）');
    }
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
    if (s.kind != ChannelKind.method && s.methods.isNotEmpty) {
      problems.add('${s.id}: 只有 MethodChannel 能登记方法');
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

/// [m] 在哪些平台有原生侧。
List<ChannelPlatform> methodPlatforms(ChannelSpec s, ChannelMethod m) =>
    m.platforms ?? s.platforms;

List<ChannelMethod> _methodsOn(ChannelSpec s, ChannelPlatform p) => s.methods
    .where((ChannelMethod m) => methodPlatforms(s, m).contains(p))
    .toList();

/// [p] 上原生侧要实现（Dart 发过来）的方法：分发骨架里每个一项。
List<ChannelMethod> handledMethodsOn(ChannelSpec s, ChannelPlatform p) =>
    _methodsOn(s, p).where((ChannelMethod m) => !m.fromNative).toList();

/// 登记了方法级契约的通道：Dart 侧生成类型化入口，原生侧生成分发骨架。
bool hasMethodContract(ChannelSpec s) => s.methods.isNotEmpty;

/// 原生分发骨架里一个方法实现的名字（lowerCamel；C++ 再转 UpperCamel）：通道 id +
/// 方法名，同一个类实现多条通道时不会撞名。
String handlerMethodName(ChannelSpec s, ChannelMethod m) =>
    '${s.id}${_upperCamel(m.name)}';

/// 各平台引用分发骨架的写法（守卫据此检查原生侧确实经骨架分发）。Android 为 null：
/// 那边的通道由生成的 `bind<Engine>Engine` 创建、handler 类型就是生成的
/// `<Channel>MethodHandler`，不经骨架根本编不过。
String? dispatchReference(ChannelSpec s, ChannelPlatform p) => switch (p) {
  ChannelPlatform.android => null,
  ChannelPlatform.ios || ChannelPlatform.macos =>
    'FushiChannelMethod.${_upperCamel(s.id)}.dispatch(to:',
  ChannelPlatform.windows ||
  ChannelPlatform.linux => 'fushi_channels::Dispatch${_upperCamel(s.id)}(',
};

// ---------------------------------------------------------------- Dart

String _dartMethodType(ChannelSpec s) => 'Fushi${_upperCamel(s.id)}Method';

String _dartMethodsClass(ChannelSpec s) => 'Fushi${_upperCamel(s.id)}Methods';

String _dartPlatformSet(Iterable<ChannelPlatform> ps) {
  final String items = ps
      .map((ChannelPlatform p) => 'FushiChannelPlatform.${_platformName(p)}')
      .join(', ');
  return '<FushiChannelPlatform>{$items}';
}

/// Android 引擎集合；不含 android 的平台集合不写（构造参数默认空集）。
String? _dartEngineSet(ChannelSpec s, Iterable<ChannelPlatform> ps) {
  if (!ps.contains(ChannelPlatform.android)) return null;
  final String items = s.androidEngines
      .map((AndroidEngine e) => 'FushiAndroidEngine.${e.name}')
      .join(', ');
  return '<FushiAndroidEngine>{$items}';
}

String renderDart(List<ChannelSpec> specs) {
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: $_source')
    ..writeln('// Regenerate: $_regen')
    ..writeln()
    ..writeln(
      "import 'package:fushi_platform/src/channels/fushi_channel.dart';",
    )
    ..writeln()
    ..writeln(
      "export 'package:fushi_platform/src/channels/fushi_channel.dart';",
    )
    ..writeln()
    ..writeln('/// App 自有的平台通道（唯一源：`$_source`）。')
    ..writeln('///')
    ..writeln('/// 登记了方法的通道是 [FushiContractChannel]：只收清单里的方法常量，没有')
    ..writeln('/// 裸字符串的 `invokeMethod`。')
    ..writeln('abstract final class FushiChannels {');
  for (final ChannelSpec s in specs) {
    if (s.kind == ChannelKind.platformView) continue;
    for (final String line in _docLines(s.doc)) {
      b.writeln('  /// $line');
    }
    if (s.testOnly) b.writeln('  ///\n  /// 只给集成测试用。');
    final String platforms = _dartPlatformSet(s.platforms);
    final String? engines = _dartEngineSet(s, s.platforms);
    if (hasMethodContract(s)) {
      final String type = 'FushiContractChannel<${_dartMethodType(s)}>';
      b
        ..writeln('  static const $type ${s.id} = $type(')
        ..writeln("    '${s.name}',")
        ..writeln('    platforms: $platforms,')
        ..write(engines == null ? '' : '    androidEngines: $engines,\n')
        ..writeln('    methods: ${_dartMethodsClass(s)}.values,')
        ..writeln('  );')
        ..writeln();
      continue;
    }
    final String type = s.kind == ChannelKind.event
        ? 'FushiEventChannel'
        : 'FushiMethodChannel';
    b
      ..writeln('  static const $type ${s.id} = $type(')
      ..writeln("    '${s.name}',")
      ..writeln('    platforms: $platforms,')
      ..write(engines == null ? '' : '    androidEngines: $engines,\n')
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
  for (final ChannelSpec s in specs.where(hasMethodContract)) {
    final String type = _dartMethodType(s);
    final bool anyAndroid = s.methods.any(
      (ChannelMethod m) =>
          methodPlatforms(s, m).contains(ChannelPlatform.android),
    );
    final String superParams = <String>[
      'required super.platforms',
      if (anyAndroid) 'super.androidEngines',
      // 只有含原生回调的通道才收 fromNative，否则生成物里是从不传值的形参。
      if (s.methods.any((ChannelMethod m) => m.fromNative)) 'super.fromNative',
    ].join(', ');
    b
      ..writeln()
      ..writeln('/// `${s.name}` 的一个方法：只能取 [${_dartMethodsClass(s)}] 里的常量。')
      ..writeln('final class $type extends FushiChannelMethod {')
      ..writeln('  const $type._(super.name, {$superParams});')
      ..writeln('}')
      ..writeln()
      ..writeln('/// `${s.name}` 的方法（唯一源：`$_source`）。')
      ..writeln('abstract final class ${_dartMethodsClass(s)} {');
    for (final ChannelMethod m in s.methods) {
      if (m.fromNative) b.writeln('  /// 原生发给 Dart 的回调。');
      b
        ..writeln('  static const $type ${m.name} = $type._(')
        ..writeln("    '${m.name}',")
        ..writeln('    platforms: ${_dartPlatformSet(methodPlatforms(s, m))},');
      final String? methodEngines = _dartEngineSet(s, methodPlatforms(s, m));
      if (methodEngines != null) {
        b.writeln('    androidEngines: $methodEngines,');
      }
      if (m.fromNative) b.writeln('    fromNative: true,');
      b.writeln('  );');
    }
    b
      ..writeln()
      ..writeln('  static const List<$type> values = <$type>[')
      ..writeln(s.methods.map((ChannelMethod m) => '    ${m.name},').join('\n'))
      ..writeln('  ];')
      ..writeln('}');
  }
  return b.toString();
}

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

/// Binder 上取 handler 的方法名：`<id>Handler`。
String androidHandlerGetter(ChannelSpec s) => '${s.id}Handler';

String _javaMethodHandler(ChannelSpec s) => '${_upperCamel(s.id)}MethodHandler';

String _javaDispatch(ChannelSpec s) => 'dispatch${_upperCamel(s.id)}';

bool _androidContract(ChannelSpec s) =>
    handledMethodsOn(s, ChannelPlatform.android).isNotEmpty;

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
    ..writeln('import io.flutter.FlutterInjector;')
    ..writeln('import io.flutter.embedding.engine.FlutterEngine;')
    ..writeln('import io.flutter.embedding.engine.dart.DartExecutor;')
    ..writeln('import io.flutter.plugin.common.BinaryMessenger;')
    ..writeln('import io.flutter.plugin.common.EventChannel;')
    ..writeln('import io.flutter.plugin.common.MethodCall;')
    ..writeln('import io.flutter.plugin.common.MethodChannel;')
    ..writeln()
    ..writeln('/**')
    ..writeln(' * 每种 Flutter 引擎该注册哪些 app 通道（唯一源：通道清单）。')
    ..writeln(' *')
    ..writeln(
      ' * <p>通道由这里的 {@code start<Engine>Engine}（主引擎由 FlutterActivity 执行 Dart',
    )
    ..writeln(' * 入口，是 {@code bindMainEngine}）按清单名创建，引擎入口只提供')
    ..writeln(' * handler：每条通道一个 {@code <Channel>Binder} 接口，')
    ..writeln(
      ' * {@code <id>Handler(engine, channel)} 交回非 null 的 handler（channel 可留着往 Dart',
    )
    ..writeln(' * 发回调）；每种引擎一个把它该有的 Binder 全部继承下来的接口。清单给某引擎加了')
    ..writeln(' * 通道而实现没跟上就编译不过；通道名由生成代码绑死，实现方写不出「注册成别的')
    ..writeln(' * 名字」或「什么都没注册」（BUG-865、BUG-3663）。')
    ..writeln(' *')
    ..writeln(' * <p>登记了方法的通道，handler 是生成的 {@code <Channel>MethodHandler}（清单')
    ..writeln(' * 里的每个方法一个接口方法），分发由 {@code dispatch<Channel>} 生成：清单外的')
    ..writeln(' * 方法一律 notImplemented，实现方没法绕过清单加方法。')
    ..writeln(' */')
    ..writeln('public final class FushiEngineChannels {')
    ..writeln('    private FushiEngineChannels() {}');
  for (final ChannelSpec s in android.where(_androidContract)) {
    final List<ChannelMethod> methods = handledMethodsOn(
      s,
      ChannelPlatform.android,
    );
    final String names = 'ChannelNames.${_upperCamel(s.id)}Methods';
    b
      ..writeln()
      ..writeln('    /** {@code ${s.name}} 在 Android 上的方法实现（清单登记的每个方法一个）。 */')
      ..writeln('    public interface ${_javaMethodHandler(s)} {');
    for (final ChannelMethod m in methods) {
      b.writeln(
        '        void ${handlerMethodName(s, m)}(@NonNull MethodCall call, '
        '@NonNull MethodChannel.Result result);',
      );
    }
    b
      ..writeln('    }')
      ..writeln()
      ..writeln('    /** 按清单分发 {@code ${s.name}}；清单外的方法一律 notImplemented。 */')
      ..writeln('    @NonNull')
      ..writeln(
        '    public static MethodChannel.MethodCallHandler ${_javaDispatch(s)}(',
      )
      ..writeln('            @NonNull ${_javaMethodHandler(s)} handler) {')
      ..writeln('        return (call, result) -> {')
      ..writeln('            switch (call.method) {');
    for (final ChannelMethod m in methods) {
      b
        ..writeln('                case $names.${_upperSnake(m.name)}:')
        ..writeln(
          '                    handler.${handlerMethodName(s, m)}(call, result);',
        )
        ..writeln('                    return;');
    }
    b
      ..writeln('                default:')
      ..writeln('                    result.notImplemented();')
      ..writeln('            }')
      ..writeln('        };')
      ..writeln('    }');
  }
  for (final ChannelSpec s in android) {
    final String handlerType = s.kind == ChannelKind.event
        ? 'EventChannel.StreamHandler'
        : _androidContract(s)
        ? _javaMethodHandler(s)
        : 'MethodChannel.MethodCallHandler';
    final String channelType = s.kind == ChannelKind.event
        ? 'EventChannel'
        : 'MethodChannel';
    b
      ..writeln()
      ..writeln('    /** 提供 {@code ${s.name}} 的 handler。 */')
      ..writeln('    public interface ${_binder(s)} {')
      ..writeln('        @NonNull')
      ..writeln(
        '        $handlerType ${androidHandlerGetter(s)}'
        '(@NonNull FlutterEngine engine, @NonNull $channelType channel);',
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
        '    /** 按清单在 engine 上创建 {@code ${e.name}} 引擎的全部 app 通道并挂上 handler。 */',
      )
      ..writeln(
        '    ${e.hostRunsEntrypoint ? 'public' : 'private'} static void '
        'bind${_engineInterface(e)}(@NonNull FlutterEngine engine,',
      )
      ..writeln('            @NonNull ${_engineInterface(e)} binder) {')
      ..writeln(
        '        final BinaryMessenger messenger = '
        'engine.getDartExecutor().getBinaryMessenger();',
      );
    for (final ChannelSpec s in on) {
      final String v = '${s.id}Channel';
      final String name = 'ChannelNames.${_upperSnake(s.id)}';
      final String get = 'binder.${androidHandlerGetter(s)}(engine, $v)';
      if (s.kind == ChannelKind.event) {
        b
          ..writeln(
            '        final EventChannel $v = new EventChannel(messenger, $name);',
          )
          ..writeln('        $v.setStreamHandler(require($get, $name));');
      } else {
        final String handler = _androidContract(s)
            ? '${_javaDispatch(s)}(require($get, $name))'
            : 'require($get, $name)';
        b
          ..writeln(
            '        final MethodChannel $v = new MethodChannel(messenger, $name);',
          )
          ..writeln('        $v.setMethodCallHandler($handler);');
      }
    }
    b.writeln('    }');
    if (e.hostRunsEntrypoint) continue;
    b
      ..writeln()
      ..writeln(
        '    /** {@code ${e.name}} 引擎的 Dart 入口（清单 AndroidEngine.dartEntrypoint）。 */',
      )
      ..writeln(
        '    public static final String ${_upperSnake(e.name)}_DART_ENTRYPOINT = '
        '"${e.dartEntrypoint}";',
      )
      ..writeln()
      ..writeln('    /**')
      ..writeln(
        '     * 装好 {@code ${e.name}} 引擎的全部 app 通道，再执行它的 Dart 入口 '
        '{@code ${e.dartEntrypoint}}：',
      )
      ..writeln('     * 通道种类与入口函数出自清单同一条目，配不错。')
      ..writeln('     */')
      ..writeln(
        '    public static void start${_engineInterface(e)}('
        '@NonNull FlutterEngine engine,',
      )
      ..writeln('            @NonNull ${_engineInterface(e)} binder) {')
      ..writeln('        bind${_engineInterface(e)}(engine, binder);')
      ..writeln('        engine.getDartExecutor().executeDartEntrypoint(')
      ..writeln('                new DartExecutor.DartEntrypoint(')
      ..writeln(
        '                        FlutterInjector.instance().flutterLoader().findAppBundlePath(),',
      )
      ..writeln(
        '                        ${_upperSnake(e.name)}_DART_ENTRYPOINT));',
      )
      ..writeln('    }');
  }
  b
    ..writeln()
    ..writeln('    /** Kotlin 平台类型 / 反射等仍可能交回 null：当场失败，不留没挂 handler 的通道。 */')
    ..writeln('    @NonNull')
    ..writeln(
      '    private static <T> T require(T handler, @NonNull String channel) {',
    )
    ..writeln('        if (handler == null) {')
    ..writeln(
      '            throw new IllegalStateException(channel + ": binder 交回了 null handler");',
    )
    ..writeln('        }')
    ..writeln('        return handler;')
    ..writeln('    }')
    ..writeln('}');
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

/// 方法在哪个 Apple 系统上：两边都有为 null，都没有为空串。
String? _swiftMethodCondition(List<ChannelPlatform> on) {
  final bool ios = on.contains(ChannelPlatform.ios);
  final bool mac = on.contains(ChannelPlatform.macos);
  if (ios && mac) return null;
  if (!ios && !mac) return '';
  return ios ? 'os(iOS)' : 'os(macOS)';
}

String _swiftHandlerProtocol(ChannelSpec s) =>
    'Fushi${_upperCamel(s.id)}MethodHandler';

bool _appleContract(ChannelSpec s) =>
    handledMethodsOn(s, ChannelPlatform.ios).isNotEmpty ||
    handledMethodsOn(s, ChannelPlatform.macos).isNotEmpty;

String renderSwift(List<ChannelSpec> specs) {
  final List<ChannelSpec> apple = specs.where(_onApple).toList();
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: fushi/$_source')
    ..writeln('// Regenerate: (in fushi/) $_regen')
    ..writeln()
    ..writeln('#if os(iOS)')
    ..writeln('import Flutter')
    ..writeln('#else')
    ..writeln('import FlutterMacOS')
    ..writeln('#endif')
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
        final String? cond = _swiftMethodCondition(methodPlatforms(s, m));
        if (cond == '') continue;
        if (cond != null) body.writeln('    #if $cond');
        body.writeln('    static let ${m.name} = "${m.name}"');
        if (cond != null) body.writeln('    #endif');
      }
      body.write('  }');
      _swiftMember(b, s, body.toString());
    }
    b.writeln('}');
  }
  for (final ChannelSpec s in apple.where(_appleContract)) {
    final String? channelCond = _swiftCondition(s);
    final String proto = _swiftHandlerProtocol(s);
    final String ns = 'FushiChannelMethod.${_upperCamel(s.id)}';
    final List<ChannelMethod> handled = s.methods
        .where(
          (ChannelMethod m) =>
              !m.fromNative &&
              _swiftMethodCondition(methodPlatforms(s, m)) != '',
        )
        .toList();
    b.writeln();
    if (channelCond != null) b.writeln('#if $channelCond');
    b
      ..writeln('/// `${s.name}` 在本系统上的方法实现（清单登记的每个方法一个）。')
      ..writeln('protocol $proto: AnyObject {');
    for (final ChannelMethod m in handled) {
      final String? cond = _swiftMethodCondition(methodPlatforms(s, m));
      if (cond != null) b.writeln('  #if $cond');
      b.writeln(
        '  func ${handlerMethodName(s, m)}('
        '_ call: FlutterMethodCall, result: @escaping FlutterResult)',
      );
      if (cond != null) b.writeln('  #endif');
    }
    b
      ..writeln('}')
      ..writeln()
      ..writeln('extension $ns {')
      ..writeln('  /// 按清单分发 `${s.name}`；清单外的方法一律 FlutterMethodNotImplemented。')
      ..writeln(
        '  static func dispatch(to handler: $proto) -> FlutterMethodCallHandler {',
      )
      ..writeln('    return { call, result in')
      ..writeln('      switch call.method {');
    for (final ChannelMethod m in handled) {
      final String? cond = _swiftMethodCondition(methodPlatforms(s, m));
      if (cond != null) b.writeln('      #if $cond');
      b
        ..writeln('      case $ns.${m.name}:')
        ..writeln(
          '        handler.${handlerMethodName(s, m)}(call, result: result)',
        );
      if (cond != null) b.writeln('      #endif');
    }
    b
      ..writeln('      default:')
      ..writeln('        result(FlutterMethodNotImplemented)')
      ..writeln('      }')
      ..writeln('    }')
      ..writeln('  }')
      ..writeln('}');
    if (channelCond != null) b.writeln('#endif');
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
  final List<ChannelSpec> contracts = on
      .where((ChannelSpec s) => handledMethodsOn(s, platform).isNotEmpty)
      .toList();
  final bool linux = platform == ChannelPlatform.linux;
  final StringBuffer b = StringBuffer()
    ..writeln('// GENERATED FILE - DO NOT EDIT.')
    ..writeln('// Source: fushi/$_source')
    ..writeln('// Regenerate: (in fushi/) $_regen')
    ..writeln()
    ..writeln('#ifndef $guard')
    ..writeln('#define $guard')
    ..writeln();
  if (contracts.isNotEmpty) {
    if (linux) {
      b
        ..writeln('#include <flutter_linux/flutter_linux.h>')
        ..writeln()
        ..writeln('#include <cstring>');
    } else {
      b
        ..writeln('#include <flutter/encodable_value.h>')
        ..writeln('#include <flutter/method_call.h>')
        ..writeln('#include <flutter/method_result.h>')
        ..writeln()
        ..writeln('#include <memory>')
        ..writeln('#include <string>')
        ..writeln('#include <utility>');
    }
    b.writeln();
  }
  b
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
  for (final ChannelSpec s in contracts) {
    final String cls = '${_upperCamel(s.id)}MethodHandler';
    final String ns = '${_snake(s.id)}_methods';
    final List<ChannelMethod> handled = handledMethodsOn(s, platform);
    b
      ..writeln()
      ..writeln('// ${s.name} 在 ${platform.name} 上的方法实现：清单登记的每个方法一个纯虚函数。')
      ..writeln('class $cls {')
      ..writeln(' public:');
    if (!linux) {
      b
        ..writeln(
          '  using Call = flutter::MethodCall<flutter::EncodableValue>;',
        )
        ..writeln(
          '  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;',
        )
        ..writeln();
    }
    b.writeln('  virtual ~$cls() = default;');
    for (final ChannelMethod m in handled) {
      final String fn = _upperCamel(handlerMethodName(s, m));
      b.writeln(
        linux
            ? '  virtual void $fn(FlMethodCall* call) = 0;'
            : '  virtual void $fn(const Call& call, Result result) = 0;',
      );
    }
    b
      ..writeln('};')
      ..writeln()
      ..writeln('// 按清单分发 ${s.name}；清单外的方法一律 NotImplemented。');
    if (linux) {
      b
        ..writeln(
          'inline void Dispatch${_upperCamel(s.id)}($cls& handler, FlMethodCall* call) {',
        )
        ..writeln('  const gchar* method = fl_method_call_get_name(call);');
      for (final ChannelMethod m in handled) {
        b
          ..writeln(
            '  if (std::strcmp(method, $ns::${_cppConst(m.name)}) == 0) {',
          )
          ..writeln(
            '    handler.${_upperCamel(handlerMethodName(s, m))}(call);',
          )
          ..writeln('    return;')
          ..writeln('  }');
      }
      b
        ..writeln('  fl_method_call_respond_not_implemented(call, nullptr);')
        ..writeln('}');
    } else {
      b
        ..writeln('inline void Dispatch${_upperCamel(s.id)}($cls& handler,')
        ..writeln('                     const $cls::Call& call,')
        ..writeln('                     $cls::Result result) {')
        ..writeln('  const std::string& method = call.method_name();');
      for (final ChannelMethod m in handled) {
        b
          ..writeln('  if (method == $ns::${_cppConst(m.name)}) {')
          ..writeln(
            '    handler.${_upperCamel(handlerMethodName(s, m))}(call, std::move(result));',
          )
          ..writeln('    return;')
          ..writeln('  }');
      }
      b
        ..writeln('  result->NotImplemented();')
        ..writeln('}');
    }
  }
  b
    ..writeln()
    ..writeln('}  // namespace fushi_channels')
    ..writeln()
    ..writeln('#endif  // $guard');
  return b.toString();
}
