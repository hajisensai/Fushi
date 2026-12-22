// tests-for-changes: fushi/lib/src/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/updates/update_feed_kind.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_corpus.dart';
import '../../helpers/source_mask.dart';

/// 在线源宿主（Mihon / LNReader / 以后的宿主）的扩展管理只有一套：仓库 / 目录 /
/// 安装 / 更新 / 已装源列表的机制在 `lib/src/media/online/host/`，宿主只实现
/// `OnlineSourceHost` 契约并提供自己的卡片。审计 online-host-twin-stacks 记录的
/// 问题是两套各写一份、一边修了另一边漏——这里把「再长出第二份」判红。
void main() {
  List<SourceFile> libSources() => dartSourcesUnder('lib/src');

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
      for (final SourceFile file in libSources())
        if (!allowed.contains(file.path))
          for (final String token in mechanisms)
            if (file.text.contains(token)) '${file.path}: $token',
    ];
    expect(offenders, isEmpty);
  });

  test('每个扩展更新域都登记了宿主（更新提醒 / 自动更新从登记表派生）', () {
    final String registry =
        DartSource.library(
          'lib/src/models/online_sources_host.dart',
        ).declarationCode(
          '_extensionHostsForUpdateCheck',
          owner: 'OnlineSourcesHost',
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
    for (final SourceFile file in libSources()) {
      final String text = file.text;
      if (!RegExp(
        r'implements\s+(DirectInstall|VerifiedInstall)SourceHost<',
      ).hasMatch(text)) {
        continue;
      }
      final int getter = text.indexOf('UpdateFeedKind get updateFeedKind');
      expect(getter, isNot(-1), reason: '${file.path} 没有 updateFeedKind');
      final String tail = text.substring(getter, getter + 400);
      for (final Match match in feedKind.allMatches(tail)) {
        expect(
          registry.contains('UpdateFeedKind.${match.group(1)}:'),
          isTrue,
          reason: '${file.path} 的 ${match.group(1)} 没登记进宿主登记表',
        );
      }
    }
  });

  // ── 「在用」登记：宿主的三种取法都由 OnlineHostSlot 提供 ─────────────────
  //
  // 复审 high：「在用」以前只有 Mihon 的 getter 写，只读在线小说时自动更新照样卸掉
  // 正在用的插件。之后两轮各留了一个「AppModel 里能不标在用地拿到宿主」的成员
  // （写死 getter 名的守卫、按 `OnlineHostAccess.updateCheck` 出现位置判的守卫），
  // 复审都实测加一个调它的用户侧入口、守卫照绿。现在 AppModel 里没有这种成员：
  // 用户侧只有 `OnlineHostSlot.obtain()`（取即标在用），后台检查的取法由槽位产出
  // 的登记行私有持有；剩下的不标在用的 API 只许出现在白名单成员里，按成员判。

  /// 注释（`//`、`///`、`/* */`）换成等长空白，只看代码；字符串里的 `//` 不受影响。
  String stripComments(String source) => maskComments(source);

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

  /// 类体里的成员：两格缩进、不以空白 / `}` / `)` / `]` / `@` 开头的行是成员
  /// 声明的起点，到下一个起点为止是这个成员。返回 (名字, 起, 止)。
  List<(String, int, int)> members(String source) {
    final List<Match> decls = RegExp(
      r'^  (?![ }\)\]@])[^\n]*',
      multiLine: true,
    ).allMatches(source).toList();
    String nameOf(String line) {
      if (RegExp(
        r'^\s*(?:static\s+)?(?:late\s+)?(?:final|const|var)\b',
      ).hasMatch(line)) {
        return RegExp(r'(\w+)\s*(?:=|;)').firstMatch(line)?.group(1) ?? line;
      }
      return (RegExp(r'\bget\s+(\w+)').firstMatch(line) ??
                  RegExp(r'(\w+)\s*(?:<[^>()]*>)?\s*\(').firstMatch(line) ??
                  RegExp(r'(\w+)\s*(?:=>|=|;)').firstMatch(line))
              ?.group(1) ??
          line;
    }

    return <(String, int, int)>[
      for (int i = 0; i < decls.length; i++)
        (
          nameOf(decls[i].group(0)!),
          decls[i].start,
          i + 1 < decls.length ? decls[i + 1].start : source.length,
        ),
    ];
  }

  /// 不标在用的取法 → 只许出现在哪些 OnlineSourcesHost 成员里。
  const Map<String, Set<String>> unmarkedAccess = <String, Set<String>>{
    // 只读已建的宿主：后台探针（视频新集 / 漫画新章）与把偏好同步到已建实例。
    '.peekUnmarked': <String>{'updateProbes', 'setMangaCoverCacheMaxAgeDays'},
    // 后台更新检查的登记行只在登记表里产出。
    '.updateCheckRegistration(': <String>{'_extensionHostsForUpdateCheck'},
    // 登记行的取宿主只在后台探针里调。
    '.obtainForUpdateCheck(': <String>{'_runExtensionProbe'},
  };

  /// 后台检查的根成员：扩展宿主登记表与装整张探针表的 updateProbes（追更、
  /// 新集、扩展三类探针都在里面）。从它们出发的引用闭包里不许有用户侧取宿主。
  const Set<String> backgroundRoots = <String>{
    '_extensionHostsForUpdateCheck',
    'updateProbes',
  };

  /// 闭包到此为止的成员：它们自己的工作就是真实地在运行时上跑会话，取宿主时
  /// 标在用是对的，不是「检查把自己判成在用」。
  /// - mangaDownloadService：探针为订阅作品发现新章时入队自动下载，下载队列跑
  ///   起来就是在用扩展取页，此时自动更新重启运行时会打断下载。
  const Set<String> realUseBoundaries = <String>{'mangaDownloadService'};

  /// 违规项。[source] 是去掉注释的 OnlineSourcesHost，[hosts] 是宿主类名。
  List<String> hostAccessOffenders(String source, Set<String> hosts) {
    final List<String> offenders = <String>[
      for (final String host in hosts)
        if (RegExp('\\bOwnedSlot<$host>').hasMatch(source))
          '$host 装在裸 OwnedSlot 里（必须用 OnlineHostSlot，取宿主才带在用登记）',
    ];
    final List<(String, int, int)> all = members(source);
    String? memberAt(int offset) {
      for (final (String name, int start, int end) in all) {
        if (offset >= start && offset < end) return name;
      }
      return null;
    }

    for (final MapEntry<String, Set<String>> rule in unmarkedAccess.entries) {
      int at = source.indexOf(rule.key);
      while (at != -1) {
        final String? owner = memberAt(at);
        if (owner == null || !rule.value.contains(owner)) {
          offenders.add('${owner ?? '?'} 用了不标在用的 ${rule.key}');
        }
        at = source.indexOf(rule.key, at + 1);
      }
    }

    // 槽位只许是字段：`late final OnlineHostSlot<X> name = OnlineHostSlot<X>(...)`。
    // 槽位工厂（返回槽位的函数 / getter）谁都能调来现建一个槽位再 obtain，等于
    // 绕过槽位多建一份宿主，后台闭包也只认得字段名（第 6 轮复审：
    // `_mihonManagerSlotFor(...).obtain()` 让本守卫全绿）。所以构造与返回槽位都
    // 只许出现在槽位字段的声明里。
    final Set<String> slots = <String>{
      for (final Match m in RegExp(
        r'OnlineHostSlot<\w+>\s+(\w+)\s*=',
      ).allMatches(source))
        m.group(1)!,
    };
    final RegExp slotConstruction = RegExp(
      r'\bOnlineHostSlot\s*(?:<[\w\s,<>?]*>)?\s*\(',
    );
    final RegExp slotReturning = RegExp(
      r'^\s*(?:static\s+)?OnlineHostSlot\s*<[\w\s,<>?]*>\??\s+(?:get\s+)?\w+\s*[({=]',
    );
    for (final (String name, int start, int end) in all) {
      if (slots.contains(name)) continue;
      final String body = source.substring(start, end);
      if (slotConstruction.hasMatch(body) || slotReturning.hasMatch(body)) {
        offenders.add('$name 在槽位字段之外构造 / 返回 OnlineHostSlot（槽位工厂）');
      }
    }

    // 建宿主的成员（函数体里构造宿主类）只许交给槽位字段：在槽位字段的初始化
    // 之外引用它，就是绕过槽位另建一份、不标在用的宿主。
    final Set<String> creators = <String>{
      for (final (String name, int start, int end) in all)
        if (hosts.any(
              (String host) =>
                  RegExp('\\b$host\\(').hasMatch(source.substring(start, end)),
            ) ||
            source.substring(start, end).contains('.createHost('))
          name,
    };
    for (final (String name, int start, int end) in all) {
      final String body = source.substring(start, end);
      if (creators.contains(name) || slots.contains(name)) continue;
      for (final String creator in creators) {
        if (RegExp('\\b$creator\\b').hasMatch(body)) {
          offenders.add('$name 绕过槽位直接用 $creator 建宿主');
        }
      }
    }

    // 后台检查（登记表与整张探针表）不得直接或间接经用户侧入口取宿主：那会把
    // 后台检查自己判成「在用」，扩展自动更新被它自己推迟。按 AppModel 成员算
    // 引用的传递闭包（第 4 轮复审：只看一层时，套一层私有辅助函数就绕过去了；
    // 探针表里的闭包经用户侧入口取宿主也没人查）。
    // 字符串字面量只留插值表达式：槽位的 `label: 'mihonManager'` 不是引用。
    String codeOnly(String body) => body.replaceAllMapped(
      RegExp(r"""'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*["]"""),
      (Match literal) => <String>[
        for (final Match m in RegExp(
          r'\$\{([^}]*)\}|\$(\w+)',
        ).allMatches(literal.group(0)!))
          m.group(1) ?? m.group(2)!,
      ].join(' '),
    );
    final Map<String, List<String>> bodies = <String, List<String>>{};
    for (final (String name, int start, int end) in all) {
      (bodies[name] ??= <String>[]).add(codeOnly(source.substring(start, end)));
    }
    for (final String root in backgroundRoots) {
      if (!bodies.containsKey(root)) offenders.add('后台检查的根成员 $root 不见了');
    }
    // 成员体里引用到的 AppModel 成员。`x.foo` 的 foo 属于别的对象，不算；
    // `this.foo` 算。
    final RegExp identifier = RegExp(r'(?<![\w$])(this\.)?([A-Za-z_$][\w$]*)');
    Set<String> referencedBy(String name) => <String>{
      for (final String body in bodies[name]!)
        for (final Match m in identifier.allMatches(body))
          if (m.group(2) != name &&
              bodies.containsKey(m.group(2)) &&
              (m.group(1) != null || m.start == 0 || body[m.start - 1] != '.'))
            m.group(2)!,
    };
    // 广度优先，记下从哪个成员走到的，判红时给出整条路径。
    final Map<String, String?> via = <String, String?>{
      for (final String root in backgroundRoots)
        if (bodies.containsKey(root)) root: null,
    };
    final List<String> queue = via.keys.toList();
    while (queue.isNotEmpty) {
      final String name = queue.removeAt(0);
      if (realUseBoundaries.contains(name)) continue;
      for (final String next in referencedBy(name)) {
        if (via.containsKey(next)) continue;
        via[next] = name;
        queue.add(next);
      }
    }
    String pathTo(String name) {
      final List<String> path = <String>[name];
      for (String? at = via[name]; at != null; at = via[at]) {
        path.insert(0, at);
      }
      return path.join(' → ');
    }

    // 闭包里对槽位的引用按白名单反着判：只许读不标在用的那几个成员。调用
    // obtain()、撕取 `_slot.obtain`（如 `mihon: _mihonManagerSlot.obtain`）、
    // 换行断开的链式调用、把整个槽位传出去，都会经用户侧入口取宿主（第 5 轮复审：
    // 只认带括号的 `$slot.obtain()` 时撕取绕得过去）。
    final RegExp backgroundSlotMember = RegExp(
      r'^\s*\??\.\s*(?:peekUnmarked|isBuilt|updateCheckRegistration|runtime)\b',
    );
    for (final String name in via.keys) {
      // 槽位自己的声明（`_slot = OnlineHostSlot(...)`）不是取宿主。
      if (realUseBoundaries.contains(name) || slots.contains(name)) continue;
      for (final String body in bodies[name]!) {
        for (final String slot in slots) {
          for (final Match m in RegExp(
            '(?<![\\w\$])${RegExp.escape(slot)}(?![\\w\$])',
          ).allMatches(body)) {
            final String rest = body.substring(m.end);
            if (backgroundSlotMember.hasMatch(rest)) continue;
            final String use = rest
                .substring(0, rest.length < 24 ? rest.length : 24)
                .replaceAll(RegExp(r'\s+'), ' ');
            offenders.add('后台检查经用户侧入口取宿主：${pathTo(name)} 引用 $slot$use');
          }
        }
      }
    }
    return offenders;
  }

  test('守卫自测：不标在用地拿到宿主的写法都判红', () {
    const String good = '''
  late final OnlineHostSlot<LnReaderManager> _lnSlot =
      OnlineHostSlot<LnReaderManager>(label: 'lnReaderManager', create: _create);
  LnReaderManager get lnReaderManager => _lnSlot.obtain();
  LnReaderManager _create() => LnReaderManager(
    rootDirectory: root,
    store: LnReaderStateStore(database),
    ensureImported: _importLegacyState,
    runtime: runtime,
    httpClientFactory: createClient,
  );
  Map<UpdateFeedKind, OnlineHostRegistration>
  get _extensionHostsForUpdateCheck => <UpdateFeedKind, OnlineHostRegistration>{
    UpdateFeedKind.novelExtension: _lnSlot.updateCheckRegistration(
      shouldCreate: _shouldCreate,
      prepareCreated: (LnReaderManager m) async => true,
    ),
  };
  Future<bool> _shouldCreate() async => autoUpdate;
  Future<void> _runExtensionProbe(OnlineHostRegistration r) async {
    final OnlineSourceHost<Object?, Object?>? host =
        await r.obtainForUpdateCheck();
  }
  Service service(Kind kind) => _serviceOn(kind, host: () => lnReaderManager);
  Service _serviceOn(Kind kind, {required LnReaderManager Function() host}) =>
      Service(host(), autoDownload: _enqueue);
  Future<void> _enqueue(Entry entry) => mangaDownloadService.enqueue(entry);
  DownloadService get mangaDownloadService =>
      DownloadService(serviceFor: service);
  void updateProbes() {
    final LnReaderManager? built = _lnSlot.peekUnmarked;
    schedule(<Kind, Probe>{
      Kind.chapter: () async {
        if (built == null) return;
        await runChapterProbe(
          serviceFor: (Kind k) => _serviceOn(k, host: () => built),
        );
      },
      for (final MapEntry<UpdateFeedKind, OnlineHostRegistration> e
          in _extensionHostsForUpdateCheck.entries)
        e.key: () => _runExtensionProbe(e.value),
    });
  }
''';
    const Set<String> hosts = <String>{'LnReaderManager'};
    expect(hostAccessOffenders(good, hosts), isEmpty);
    for (final String mutant in <String>[
      // 第 3 轮复审的变异：新入口拿已建的宿主、不标在用。
      '  LnReaderManager? get novelSourcesHost => _lnSlot.peekUnmarked;\n',
      // 用户侧入口借登记行的后台取法。
      '  Future<OnlineSourceHost<Object?, Object?>?> get mutantHost =>\n'
          '      _extensionHostsForUpdateCheck[UpdateFeedKind.novelExtension]!\n'
          '          .obtainForUpdateCheck();\n',
      // 登记表之外再产出一条登记行（拿它取宿主同样不标在用）。
      '  OnlineHostRegistration get _extra => _lnSlot.updateCheckRegistration(\n'
          '        shouldCreate: _shouldCreate, prepareCreated: _prepare);\n',
      // 绕过槽位直接建一份宿主（不标在用，也不归槽位管）。
      '  LnReaderManager get rawHost => _create();\n',
      // 绕过槽位，经受限能力的登记槽直接建一份宿主。
      '  MihonExtensionHost _createMihon() =>\n'
          '      mihonFeature.required.createHost(kind: kind);\n'
          '  MihonExtensionHost get rawMihon => _createMihon();\n',
      // 宿主装回裸 OwnedSlot（绕开 OnlineHostSlot）。
      '  late final OwnedSlot<LnReaderManager> _raw = OwnedSlot();\n',
      // 第 6 轮复审的变异：可调用的槽位工厂（谁都能现建一个槽位再 obtain）。
      '  OnlineHostSlot<LnReaderManager> _lnSlotFor(String label) =>\n'
          '      OnlineHostSlot<LnReaderManager>(label: label, create: _create);\n',
      '  OnlineHostSlot<LnReaderManager> get _anotherSlot => _lnSlot;\n',
      // 用户侧现建槽位再 obtain（多建一份宿主）。
      '  LnReaderManager get viaNewSlot =>\n'
          "      OnlineHostSlot<LnReaderManager>(label: 'x', create: _create)\n"
          '          .obtain();\n',
    ]) {
      expect(
        hostAccessOffenders('$good$mutant', hosts),
        isNotEmpty,
        reason: mutant,
      );
    }
    // 后台检查直接或间接经用户侧入口取宿主（会把后台检查判成在用）。
    for (final (String from, String to, String extra) in <(String, String, String)>[
      // 登记表的条件直接取。
      (
        'async => autoUpdate;',
        'async => lnReaderManager.installed.isNotEmpty;',
        '',
      ),
      ('async => autoUpdate;', 'async => _lnSlot.obtain().isBuilt;', ''),
      // 藏在字符串插值里（字符串字面量只剥掉字面部分）。
      (
        'async => autoUpdate;',
        r"async => '${lnReaderManager.isBuilt}'.isEmpty;",
        '',
      ),
      // 第 4 轮复审的变异：经一层私有辅助函数取。
      (
        'async => autoUpdate;',
        'async => autoUpdate && _hasInstalled();',
        '  bool _hasInstalled() => lnReaderManager.installed.isNotEmpty;\n',
      ),
      // 经两层辅助函数、直接调槽位的 obtain()。
      (
        'async => autoUpdate;',
        'async => _outer();',
        '  bool _outer() => _inner();\n'
            '  bool _inner() => _lnSlot.obtain().installed.isNotEmpty;\n',
      ),
      // 第 5 轮复审的变异：撕取槽位的 obtain（不带括号，同样经用户侧取宿主）。
      ('host: () => built', 'host: _lnSlot.obtain', ''),
      // 槽位与 .obtain() 换行断开。
      (
        'async => autoUpdate;',
        'async => _lnSlot\n          .obtain()\n          .installed\n          .isNotEmpty;',
        '',
      ),
      // 把整个槽位传出去。
      ('host: () => built', 'host: () => _pick(_lnSlot)', ''),
      // 第 6 轮复审的变异：后台闭包经槽位工厂现建槽位再 obtain。
      (
        'final LnReaderManager? built = _lnSlot.peekUnmarked;',
        "final LnReaderManager? built = _lnSlotFor('probe').obtain();",
        '  OnlineHostSlot<LnReaderManager> _lnSlotFor(String label) =>\n'
            '      OnlineHostSlot<LnReaderManager>(label: label, create: _create);\n',
      ),
      // 第 4 轮复审的变异：追更探针改回用户侧的服务入口。
      ('_serviceOn(k, host: () => built)', 'service(k)', ''),
      ('host: () => built', 'host: () => lnReaderManager', ''),
      // 探针直接拿用户侧 getter（视频新集探针换回 animeMihonManager 那类）。
      (
        'final LnReaderManager? built = _lnSlot.peekUnmarked;',
        'final LnReaderManager? built = lnReaderManager;',
        '',
      ),
    ]) {
      final String mutant = good.replaceFirst(from, to) + extra;
      expect(mutant, isNot(good), reason: '变异没替换上：$from');
      expect(hostAccessOffenders(mutant, hosts), isNotEmpty, reason: to);
    }
  });

  test('宿主只经 OnlineHostSlot 取，不标在用的取法只在白名单成员里', () {
    final Set<String> hosts = <String>{
      for (final SourceFile file in libSources()) ...hostClassNames(file.text),
      // MihonManager 在公共代码里的中性类型（受限实现不进 iOS 包，见 mihon_feature.dart）。
      'MihonExtensionHost',
    };
    expect(hosts, contains('MihonManager'), reason: '没找到实现宿主契约的类');
    final String appModel = stripComments(
      File('lib/src/models/online_sources_host.dart').readAsStringSync(),
    );
    expect(hostAccessOffenders(appModel, hosts), isEmpty);
    // 白名单里的成员都还在（删掉 / 改名时一起收白名单，不留空条目）。
    final Set<String> names = <String>{
      for (final (String name, int _, int _) in members(appModel)) name,
    };
    for (final Set<String> allowed in unmarkedAccess.values) {
      expect(names.containsAll(allowed), isTrue, reason: '$allowed 有成员不在了');
    }
    // 在线源域服务（OnlineSourcesHost，F7 从 AppModel 拆出）与定义处之外：宿主不另开槽位，
    // 也不用不标在用的取法。
    for (final SourceFile file in libSources()) {
      final String path = file.path;
      if (path.endsWith('src/models/online_sources_host.dart') ||
          path.endsWith('src/media/online/host/online_host_usage.dart')) {
        continue;
      }
      final String source = file.masked;
      for (final String host in hosts) {
        expect(
          RegExp('\\bOwnedSlot<$host>').hasMatch(source),
          isFalse,
          reason: '$path 把 $host 装在裸 OwnedSlot 里',
        );
      }
      for (final String token in <String>[
        'OnlineHostSlot<',
        '.createHost(',
        ...unmarkedAccess.keys,
      ]) {
        expect(
          source.contains(token),
          isFalse,
          reason: '$path 用了 $token；宿主槽位与后台取法只在 OnlineSourcesHost',
        );
      }
    }
  });

  // ── ops：扩展层只经契约（整个 _OnlineCtl 类按成员白名单判） ──────────────
  //
  // 第 2 轮复审：listExtensions / installExtension 按 `kind == novel` 分两支。第 3 轮
  // 复审：守卫只扫路由处理函数自己的函数体，把分支挪进辅助函数（`_isNovelMut`）
  // 就绿了。现在反过来：整个类里禁用按 kind 分支 / 直取或认具体宿主的写法，只给
  // 基础设施与 BUG-5694 登记的源层成员开白名单，多少层辅助函数都扫得到。

  /// 按 kind 分支、直取具体宿主、认具体宿主类型的写法。
  const List<String> hostBranchTokens = <String>[
    'OnlineSourceKind.novel',
    'OnlineSourceKind.manga',
    'OnlineSourceKind.anime',
    '_lnReader(',
    '_mihon(',
    'MihonManager',
    'LnReaderManager',
    'mihonManager',
    'lnReaderManager',
  ];

  /// 允许 [hostBranchTokens] 的 _OnlineCtl 基础设施成员。按 kind 的可用性门已迁成
  /// 路由声明（类外的 `_onlineKindAvailability`），类里不再有 `_requireKind`。
  const Set<String> kindInfrastructure = <String>{
    '_kind',
    '_mihon',
    '_lnReader',
    '_host',
  };

  /// 源层（`/api/admin/sources` 一组）的双分支，BUG-5694 遗留；修掉时一起删。
  const Set<String> bug5694SourceLayer = <String>{
    'listSources',
    '_mihonSourceRow',
    '_mihonSourceRowAny',
    '_mihonContext',
    '_lnReaderPlugin',
    'searchSource',
    '_mihonSession',
    '_lnReaderSession',
    '_fetchManga',
    '_fetchAnime',
    'getWork',
    '_lnReaderLibrary',
    '_lnReaderDownload',
    'addWork',
    'downloadWork',
    '_downloadNovel',
    'setSourceSettings',
    '_requireMihonPreferences',
    'listPreferences',
    'setPreference',
    'clearSourceData',
    'listFilters',
    'browseSource',
  };

  /// [routes]（去注释）里 `class _OnlineCtl` 中不在白名单却用了分支写法的成员。
  List<String> opsBranchOffenders(String routes) {
    final int start = routes.indexOf('class _OnlineCtl {');
    if (start == -1) return const <String>['class _OnlineCtl 不见了'];
    final String body = routes.substring(
      start,
      closeBrace(routes, routes.indexOf('{', start)),
    );
    return <String>[
      for (final (String name, int from, int to) in members(body))
        if (!kindInfrastructure.contains(name) &&
            !bug5694SourceLayer.contains(name))
          for (final String token in hostBranchTokens)
            if (body.substring(from, to).contains(token)) '$name: $token',
    ];
  }

  test('守卫自测：扩展层成员（含辅助函数）按 kind / 具体宿主分支都判红', () {
    const String good = '''
class _OnlineCtl {
  OnlineSourceKind _kind(CtlCall call) => OnlineSourceKind.values.byName('x');
  Future<OnlineSourceHost<Object?, Object?>> _host(OnlineSourceKind kind) async =>
      switch (kind) {
        OnlineSourceKind.novel => await _lnReader(),
        OnlineSourceKind.manga || OnlineSourceKind.anime => await _mihon(kind),
      };
  Future<Object?> setExtensionEnabled(CtlCall call) async {
    final OnlineSourceHost<Object?, Object?> host = await _host(_kind(call));
    return null;
  }
}
''';
    expect(opsBranchOffenders(good), isEmpty);
    for (final String mutant in <String>[
      // 第 3 轮复审的变异：分支挪进辅助函数。
      '  bool _isNovelMut(OnlineSourceKind k) => k == OnlineSourceKind.novel;\n',
      '  Future<Object?> listRepos(CtlCall call) async {\n'
          '    if (_kind(call) == OnlineSourceKind.anime) return null;\n'
          '    return null;\n'
          '  }\n',
      // 认具体宿主类型（不看 kind 也是两支）。
      '  String? _error(Object host) =>\n'
          '      host is MihonManager ? host.error : null;\n',
      '  Object _direct() => appModel.onlineSourcesHost.lnReaderManager;\n',
    ]) {
      expect(
        opsBranchOffenders(
          good.replaceFirst(
            'class _OnlineCtl {\n',
            'class _OnlineCtl {\n$mutant',
          ),
        ),
        isNotEmpty,
        reason: mutant,
      );
    }
  });

  test('ops _OnlineCtl 里只有基础设施与 BUG-5694 源层成员按 kind / 具体宿主分支', () {
    final String routes = stripComments(
      File('lib/src/ops/ctl_online_routes.dart').readAsStringSync(),
    );
    expect(
      opsBranchOffenders(routes),
      isEmpty,
      reason: '扩展层 ops 只调 OnlineSourceHost 契约',
    );
    // 白名单里的成员都还在：BUG-5694 修掉、成员删了时这里红，提醒一起收白名单。
    final Set<String> names = <String>{
      for (final (String name, int _, int _) in members(
        routes.substring(routes.indexOf('class _OnlineCtl {')),
      ))
        name,
    };
    expect(
      <String>{...kindInfrastructure, ...bug5694SourceLayer}.difference(names),
      isEmpty,
    );
    // 扩展路由（/api/admin/extensions 下）的处理函数一个都不在源层白名单里。
    // 处理函数后面可以跟命名参数（门声明）；每条扩展路由都必须认出处理函数——
    // 路由写法变了认不出时按数量对不上判红，不静默少查。
    final List<String> extensionHandlers = <String>[
      for (final Match m in RegExp(
        r"CtlRoute\.\w+\(\s*'/api/admin/extensions[^']*',\s*ctl\.(\w+)\b",
      ).allMatches(routes))
        m.group(1)!,
    ];
    expect(extensionHandlers, isNotEmpty, reason: '扩展路由不见了');
    expect(
      extensionHandlers,
      hasLength(RegExp("'/api/admin/extensions").allMatches(routes).length),
      reason: '有扩展路由的处理函数没认出来（路由写法变了？）',
    );
    expect(extensionHandlers.where(bug5694SourceLayer.contains), isEmpty);
  });
}
