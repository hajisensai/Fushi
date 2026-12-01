import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/updates/update_feed_kind.dart';

/// 在线源宿主（Mihon / LNReader / 以后的宿主）的扩展管理只有一套：仓库 / 目录 /
/// 安装 / 更新 / 已装源列表的机制在 `lib/src/media/online/host/`，宿主只实现
/// `OnlineSourceHost` 契约并提供自己的卡片。审计 online-host-twin-stacks 记录的
/// 问题是两套各写一份、一边修了另一边漏——这里把「再长出第二份」判红。
void main() {
  final Directory lib = Directory('lib/src');

  List<File> dartFiles(Directory dir) => dir.existsSync()
      ? dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'))
            .toList(growable: false)
      : const <File>[];

  String rel(File f) => f.path.replaceAll('\\', '/');

  /// 具体宿主 manager 的库（以 `lib/` 为根的相对路径）。
  const Set<String> concreteHostLibraries = <String>{
    'src/media/manga/mihon/mihon_manager.dart',
    'src/media/novel/online/lnreader_manager.dart',
  };

  /// [source]（位于仓库相对路径 [path]）里每条 import / export 指令的目标库
  /// （以 `lib/` 为根）。按指令的 URI 判，不看行尾：`show` / `hide` / `as` 与
  /// 相对路径都算（复审：旧正则要求 `.dart';` 紧跟路径，带 show 的 import 漏判）。
  Set<String> importedLibraries(String path, String source) {
    final String dir = p.posix.dirname(path);
    return <String>{
      for (final Match m in RegExp(
        r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
        multiLine: true,
      ).allMatches(source))
        if (m.group(1)!.startsWith('package:fushi/'))
          m.group(1)!.substring('package:fushi/'.length)
        else if (!m.group(1)!.contains(':'))
          p.posix.relative(
            p.posix.normalize(p.posix.join(dir, m.group(1)!)),
            from: 'lib',
          ),
    };
  }

  bool importsConcreteHost(String path, String source) =>
      importedLibraries(path, source).any(concreteHostLibraries.contains);

  test('守卫自测：带 show / as / hide 与相对路径的 import 都判红', () {
    const String at = 'lib/src/media/online/host/x_section.dart';
    for (final String source in <String>[
      "import 'package:fushi/src/media/manga/mihon/mihon_manager.dart' show MihonManager;",
      "import 'package:fushi/src/media/manga/mihon/mihon_manager.dart' as mihon;",
      'import "package:fushi/src/media/novel/online/lnreader_manager.dart";',
      "  import 'package:fushi/src/media/novel/online/lnreader_manager.dart'\n"
          '    hide LnReaderManager;',
      "import '../../manga/mihon/mihon_manager.dart' show MihonManager;",
    ]) {
      expect(importsConcreteHost(at, source), isTrue, reason: source);
    }
    expect(
      importsConcreteHost(
        at,
        "import 'package:fushi/src/media/online/host/online_source_host.dart';",
      ),
      isFalse,
    );
  });

  test('通用宿主 UI 与页面层不直接 import 具体宿主的 manager', () {
    // 宿主专属目录（manga/mihon、novel/online）里的页面本就是那个宿主的；
    // 通用层（online/、pages/）只能经 OnlineSourceHost 契约说话。
    final List<String> offenders = <String>[
      for (final Directory dir in <Directory>[
        Directory('lib/src/media/online'),
        Directory('lib/src/pages'),
      ])
        for (final File file in dartFiles(dir))
          if (RegExp(r'_(page|section)\.dart$').hasMatch(file.path) &&
              importsConcreteHost(rel(file), file.readAsStringSync()))
            rel(file),
    ];
    expect(
      offenders,
      isEmpty,
      reason: '通用 UI 只认 OnlineSourceHost 契约；要宿主专属能力就把它做成契约层。',
    );
  });

  test('仓库分组表头 / 目录 sliver / 乐观重排代际只在共用宿主 UI 里出现', () {
    // 这三样是两套各写一份时实际分叉过的机制（HBK-AUDIT-016 的重排代际只修了
    // 漫画那边）。定义处与共用层之外再出现，就是又长出了第二份。
    const List<String> mechanisms = <String>[
      'ExtensionStoreGroupHeader(',
      'ExtensionCatalogSliver(',
      '_reorderGeneration',
    ];
    const Set<String> allowed = <String>{
      'lib/src/media/manga/extension_management_tile.dart',
      'lib/src/media/online/host/online_extensions_section.dart',
      'lib/src/media/online/host/online_installed_sources_section.dart',
    };
    final List<String> offenders = <String>[
      for (final File file in dartFiles(lib))
        if (!allowed.contains(rel(file)))
          for (final String token in mechanisms)
            if (file.readAsStringSync().contains(token)) '${rel(file)}: $token',
    ];
    expect(offenders, isEmpty);
  });

  test('每个扩展更新域都登记了宿主（更新提醒 / 自动更新从登记表派生）', () {
    final String appModel = File(
      'lib/src/models/app_model.dart',
    ).readAsStringSync();
    final int start = appModel.indexOf('get _extensionHostsForUpdateCheck');
    expect(start, isNot(-1), reason: '宿主登记表不见了');
    final String registry = appModel.substring(
      start,
      appModel.indexOf('};', start),
    );
    final List<String> missing = <String>[
      for (final UpdateFeedKind kind in UpdateFeedKind.values)
        if (kind.name.endsWith('Extension') &&
            !registry.contains('UpdateFeedKind.${kind.name}:'))
          kind.name,
    ];
    expect(missing, isEmpty, reason: '扩展更新域没接宿主就不会有更新提醒');

    // 反向：实现了宿主契约的类都在登记表里有对应的域（按 updateFeedKind 取）。
    final RegExp feedKind = RegExp(r'UpdateFeedKind\.(\w+Extension)\b');
    for (final File file in dartFiles(lib)) {
      final String text = file.readAsStringSync();
      if (!RegExp(
        r'implements\s+(DirectInstall|VerifiedInstall)SourceHost<',
      ).hasMatch(text)) {
        continue;
      }
      final int getter = text.indexOf('UpdateFeedKind get updateFeedKind');
      expect(getter, isNot(-1), reason: '${rel(file)} 没有 updateFeedKind');
      final String tail = text.substring(getter, getter + 400);
      for (final Match match in feedKind.allMatches(tail)) {
        expect(
          registry.contains('UpdateFeedKind.${match.group(1)}:'),
          isTrue,
          reason: '${rel(file)} 的 ${match.group(1)} 没登记进宿主登记表',
        );
      }
    }
  });

  // ── 「在用」登记：取宿主与标在用是同一步（OnlineHostSlot） ──────────────────
  //
  // 复审 high：「在用」以前只有 Mihon 的 getter 写，只读在线小说时自动更新照样卸掉
  // 正在用的插件。第一轮改成每个公开 getter 自己调 markInUse、守卫写死三个 getter
  // 名——复审实测再加一个不标记的 getter，守卫照绿。现在宿主只能装在
  // `OnlineHostSlot` 里、取宿主必须显式带 `OnlineHostAccess`（编译期强制），守卫
  // 按位置判：`OnlineHostAccess.updateCheck` 只许出现在登记表引用的后台实现里。

  /// 去掉 `//` 注释（含 `///`），只看代码。
  String stripComments(String source) =>
      source.replaceAll(RegExp(r'//[^\n]*'), '');

  /// [source] 里实现了宿主契约的类名。
  Set<String> hostClassNames(String source) => <String>{
    for (final Match m in RegExp(
      r'class\s+(\w+)[^{]*\bimplements\s+(?:DirectInstall|VerifiedInstall)SourceHost<',
    ).allMatches(source))
      m.group(1)!,
  };

  /// 从 [from]（一个 `{` 的位置）起配平花括号，返回闭合 `}` 之后的位置。
  int closeBrace(String source, int from) {
    int depth = 0;
    for (int i = from; i < source.length; i++) {
      final String c = source[i];
      if (c == '{') depth++;
      if (c == '}' && --depth == 0) return i + 1;
    }
    return source.length;
  }

  /// 成员 [name] 的声明区间（块体到配平的 `}`，表达式体到 `;`）。
  (int, int)? memberRange(String source, String name) {
    final Match? decl = RegExp(
      '^  (?=[^ \\n])[^\\n]*\\b$name\\s*(?:\\([^)]*\\))?\\s*(?:async\\s*)?(\\{|=>)',
      multiLine: true,
    ).firstMatch(source);
    if (decl == null) return null;
    final int end = decl.group(1) == '{'
        ? closeBrace(source, decl.end - 1)
        : source.indexOf(';', decl.end) + 1;
    return (decl.start, end);
  }

  /// [source] 里宿主登记表的 `obtainForUpdateCheck` 引用的成员名。
  List<String> updateCheckImplementations(String source) {
    final int start = source.indexOf('get _extensionHostsForUpdateCheck');
    if (start == -1) return const <String>[];
    final String registry = source.substring(
      start,
      source.indexOf('};', start),
    );
    return <String>[
      for (final Match m in RegExp(
        r'obtainForUpdateCheck:\s*(?:\(\)\s*(?:async\s*)?=>\s*)?(_\w+)',
      ).allMatches(registry))
        m.group(1)!,
    ];
  }

  /// 违规项：宿主没装进 OnlineHostSlot、后台取法出现在登记表实现之外、
  /// 登记表实现经用户侧入口取宿主。[source] 是去掉注释的 AppModel，[hosts]
  /// 是宿主类名。
  List<String> hostAccessOffenders(String source, Set<String> hosts) {
    final List<String> offenders = <String>[
      for (final String host in hosts)
        if (RegExp('\\bOwnedSlot<$host>').hasMatch(source))
          '$host 装在裸 OwnedSlot 里（必须用 OnlineHostSlot，取宿主才带在用登记）',
    ];
    final List<String> implementations = updateCheckImplementations(source);
    if (implementations.isEmpty) offenders.add('宿主登记表不见了');
    final List<(int, int)> allowed = <(int, int)>[
      for (final String name in implementations)
        if (memberRange(source, name) case final (int, int) range) range,
    ];
    for (final Match m in RegExp(
      r'OnlineHostAccess\.updateCheck',
    ).allMatches(source)) {
      if (!allowed.any(((int, int) r) => m.start >= r.$1 && m.end <= r.$2)) {
        final int line = '\n'.allMatches(source.substring(0, m.start)).length;
        offenders.add('第 ${line + 1} 行：后台取法出现在登记表实现之外');
      }
    }
    // 用户侧入口（带 userFacing 取宿主的成员）不得被登记表实现调用。
    final Set<String> userFacing = <String>{
      for (final Match m in RegExp(
        r'OnlineHostAccess\.userFacing',
      ).allMatches(source))
        if (RegExp(
              // 只认两格缩进的成员声明行，不认续行。
              r'^  (?=[^ \n])[^\n]*?\b(?:get\s+)?(\w+)\s*(?:\(|=>|\{)',
              multiLine: true,
            ).allMatches(source.substring(0, m.start)).lastOrNull
            case final Match decl)
          decl.group(1)!,
    };
    for (final String name in implementations) {
      final (int, int)? range = memberRange(source, name);
      if (range == null) continue;
      final String body = source.substring(range.$1, range.$2);
      for (final String entry in userFacing) {
        if (entry != name && RegExp('\\b$entry\\b').hasMatch(body)) {
          offenders.add('登记表实现 $name 经用户侧入口 $entry 取宿主');
        }
      }
    }
    return offenders;
  }

  test('守卫自测：漏标在用的写法都判红', () {
    const String good = '''
  late final OnlineHostSlot<LnReaderManager> _slot = OnlineHostSlot<LnReaderManager>();
  LnReaderManager get lnReaderManager =>
      _obtain(access: OnlineHostAccess.userFacing);
  LnReaderManager _obtain({required OnlineHostAccess access}) =>
      _slot.obtain(scope, create, access: access);
  Map<UpdateFeedKind, OnlineHostRegistration>
  get _extensionHostsForUpdateCheck => <UpdateFeedKind, OnlineHostRegistration>{
    UpdateFeedKind.novelExtension: OnlineHostRegistration(
      obtainForUpdateCheck: _forUpdateCheck,
    ),
  };
  Future<LnReaderManager?> _forUpdateCheck() async {
    final LnReaderManager m = _obtain(access: OnlineHostAccess.updateCheck);
    return m;
  }
''';
    const Set<String> hosts = <String>{'LnReaderManager'};
    expect(hostAccessOffenders(good, hosts), isEmpty);
    // 复审的变异：新入口用后台取法（不标在用）。
    expect(
      hostAccessOffenders(
        '$good  LnReaderManager get novelSourcesHost =>\n'
        '      _obtain(access: OnlineHostAccess.updateCheck);\n',
        hosts,
      ),
      isNotEmpty,
    );
    // 宿主装回裸 OwnedSlot（绕开 OnlineHostSlot.obtain 的在用登记）。
    expect(
      hostAccessOffenders(
        '$good  late final OwnedSlot<LnReaderManager> _raw = OwnedSlot();\n',
        hosts,
      ),
      isNotEmpty,
    );
    // 登记表实现经用户侧入口取宿主（会把后台检查判成在用）。
    expect(
      hostAccessOffenders(
        good.replaceFirst(
          '_obtain(access: OnlineHostAccess.updateCheck)',
          'lnReaderManager',
        ),
        hosts,
      ),
      isNotEmpty,
    );
  });

  test('宿主只经 OnlineHostSlot 取，后台取法只在登记表实现里', () {
    final Set<String> hosts = <String>{
      for (final File file in dartFiles(lib))
        ...hostClassNames(file.readAsStringSync()),
    };
    expect(hosts, isNotEmpty, reason: '没找到实现宿主契约的类');
    for (final File file in dartFiles(lib)) {
      final String source = stripComments(file.readAsStringSync());
      if (rel(file).endsWith('src/models/app_model.dart')) {
        expect(hostAccessOffenders(source, hosts), isEmpty);
        continue;
      }
      // AppModel 之外：宿主不另开槽位，也不用后台取法。
      for (final String host in hosts) {
        expect(
          RegExp('\\bOwnedSlot<$host>').hasMatch(source),
          isFalse,
          reason: '${rel(file)} 把 $host 装在裸 OwnedSlot 里',
        );
      }
      expect(
        source.contains('OnlineHostAccess.updateCheck'),
        isFalse,
        reason: '${rel(file)} 用了后台取法；后台检查只经 AppModel 的宿主登记表',
      );
    }
  });

  test('ops 扩展层（/api/admin/extensions 下的路由）只经宿主契约，不按 kind 分支', () {
    // 复审：listExtensions / installExtension 曾按 `kind == novel` 分两支、各读
    // 具体 manager，契约的 extensionUpdates 改了 ops 不跟着变。扩展层处理函数从
    // 路由表派生（新长一条扩展路由自动纳入），函数体里不许出现按 kind 分支或
    // 直取具体宿主。源层（/sources）的分支见 BUG-5694。
    final String routes = File(
      'lib/src/ops/ctl_online_routes.dart',
    ).readAsStringSync();
    final List<String> handlers = <String>[
      for (final Match m in RegExp(
        r"CtlRoute\.\w+\(\s*'/api/admin/extensions[^']*',\s*ctl\.(\w+)\s*,?\s*\)",
      ).allMatches(routes))
        m.group(1)!,
    ];
    expect(handlers, isNotEmpty, reason: '扩展路由不见了');
    const List<String> forbidden = <String>[
      'OnlineCtlKind.novel',
      'OnlineCtlKind.manga',
      'OnlineCtlKind.anime',
      '_lnReader(',
      '_mihon(',
    ];
    final List<String> offenders = <String>[];
    for (final String handler in handlers) {
      final Match? decl = RegExp(
        'Future<Object\\?> $handler\\(CtlCall call\\) async \\{',
      ).firstMatch(routes);
      expect(decl, isNotNull, reason: '$handler 的声明不见了');
      final String body = stripComments(
        routes.substring(decl!.start, closeBrace(routes, decl.end - 1)),
      );
      for (final String token in forbidden) {
        if (body.contains(token)) offenders.add('$handler: $token');
      }
    }
    expect(offenders, isEmpty, reason: '扩展层 ops 只调 OnlineSourceHost 契约');
  });
}
