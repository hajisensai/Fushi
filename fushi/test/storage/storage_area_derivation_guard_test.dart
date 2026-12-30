// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/storage_derivation_scan.dart';

/// D1 守卫：受管目录只从登记表派生（接替被删掉的 `documents_whitelist_guard_test`）。
///
/// 旧守卫的做法是「扫出 documents 根的字面量派生点，再对一遍手写白名单」。白名单现在
/// 由登记表派生（`AppPaths.fushiOwnedDocumentsEntries`），所以对齐不再需要守；要守的
/// 变成「有没有人绕开登记表手拼目录」——绕开了，那个目录就不在迁移白名单 / 存储类目 /
/// 证据豁免里，数据根迁移会把它留在旧位置（TODO-1226 同型）。
///
/// 五层：
///  1. documents 根的三种手拼写法：**零容忍**（迁完了，一处都不该再有）；
///  2. 已登记区域的目录名不许在登记表之外的路径构造里手写：从登记表**派生**出要查的
///     名字，新登记一个区域自动纳入；存量只减不增；
///  3. 「根的路径 + 分隔 + 任意段」的派生点（判据见 `storage_derivation_scan.dart` 的
///     [rootDerivationsIn]，与 fushi_server 的守卫是**同一条**）：段写成字面量、常量、
///     局部变量、函数调用都算。存量按原因分在文件末尾几张只减不增的清单里
///     （[_knownRootDerivations]），清单外一处都不许有；
///  4. 平台 Application Support 目录只经 `AppPaths.platformSupportRootDirectory` 取
///     （测试 / 隔离运行模式下它落在测试根里）；
///  5. 生产迁移入口确实把登记表派生的白名单接给了迁移引擎。
///
/// 第 3 层是词法守卫：变量按词法作用域解析（别处的同名变量绑成什么与这里无关），形参
/// 认同一个文件里调用点传进来的实参；根以名字不像根的形参从**别的文件**传进来、或经
/// 别的文件转一手再拼的写法它认不出，那要靠取根函数的返回类型封堵（另一条流）；这类
/// 已知落点逐个登记在登记表里。
void main() {
  // app 加仓内全部包（新包自动纳入）；服务端有自己的一份（`packages/fushi_server/test`
  // 同名守卫，判据相同、登记表不同）。
  final List<String> scanRoots = productSourceRoots()
      .where((String root) => root != '../packages/fushi_server/lib')
      .toList();

  late final List<SourceFile> sources = <SourceFile>[
    for (final String corpusRoot in scanRoots) ...dartSourcesUnder(corpusRoot),
  ];

  // 全仓扫一遍要十几秒（4500 个文件各建一次作用域）：放宽这两条全仓扫描的超时，
  // 不是放宽判据。
  const Timeout wholeRepoScan = Timeout(Duration(minutes: 5));

  test('扫描规模哨兵（cwd = fushi/）', () {
    expectScanScale(
      sources.length,
      what: 'fushi/lib + packages/*/lib（除 fushi_server）下的 .dart',
      atLeast: 3600,
      measured: 4500,
    );
  });

  test('documents 根没有任何手拼字面量的派生点（零容忍）', () {
    final Map<String, List<String>> hits = <String, List<String>>{};
    for (final SourceFile f in sources) {
      final String code = f.masked;
      for (final RegExp re in kDocumentsLiteralDerivations) {
        for (final RegExpMatch m in re.allMatches(code)) {
          (hits[f.path] ??= <String>[]).add(m.group(0)!);
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          'documents 根下的目录必须先登记成区域（app_storage_areas.dart 的 '
          'AppStorageArea / fushi_engine 的 EngineStorageArea），再用 '
          'AppPaths.areaDirectory / area.pathUnder 取路径。手拼字面量的目录不在数据根'
          '迁移白名单里，老扁平布局的用户迁移后它会留在旧根（数据分家）：$hits',
    );
  });

  test('已登记区域的目录名不在登记表之外的路径构造里手写（只减不增）', () {
    final Set<String> areaNames = <String>{
      for (final StorageArea a in kAppStorageAreas.areas) ...a.topLevelNames,
    };
    expect(areaNames.length, greaterThan(30));
    final DerivationCounts actual = registeredNameLiterals(
      sources,
      areaNames: areaNames,
      registryFiles: const <String>{
        'fushi_engine/lib/foundation/storage_area.dart',
        'lib/src/storage/app_storage_areas.dart',
        'lib/src/storage/export_directory.dart',
        'fushi_engine/lib/sync/fushi_sync_server.dart',
      },
    );
    final ({DerivationCounts added, DerivationCounts stale}) diff = ratchetDiff(
      actual: actual,
      baseline: _registeredNameBaseline,
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '这些文件在拼路径时手写了已登记区域的目录名。改成从区域取'
          '（EngineStorageArea.x.pathUnder(...) / AppPaths.areaDirectory(...) / '
          'area.topLevelName），不要往基线里加：${diff.added}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '这些字面量已经迁走了，把它们从 _registeredNameBaseline 里删掉：${diff.stale}',
    );
  });

  group('判据本身（app 与 fushi_server 共用的那一条）', () {
    Set<String> hits(String code) => rootDerivationsIn(code);

    test('根变量 / 取根调用后面拼字面量', () {
      expect(hits("p.join(support.path, 'x_dir')"), <String>{'x_dir'});
      expect(hits(r"'${docs.path}/y_dir'"), <String>{'y_dir'});
      expect(
        hits("p.join((await AppPaths.supportRootDirectory()).path, 'z')"),
        <String>{'z'},
      );
      expect(hits("File(p.join(_supportRoot.path, 'state.json'))"), <String>{
        'state.json',
      });
      expect(hits("p.join(paths.temp.path, 'work')"), <String>{'work'});
      expect(hits("p.join(dataDir.path, 'sync-x')"), <String>{'sync-x'});
      expect(hits("p.joinAll(<String>[support.path, 'a', 'b'])"), <String>{
        'a',
      });
      expect(hits("p.join(Directory.systemTemp.path, 'fushi_fixed')"), <String>{
        'fushi_fixed',
      });
      // 带前缀的根名字（迁移代码里的新旧两个根）。
      expect(hits('p.join(req.oldSupportRoot.path, dbFileName)'), <String>{
        'dbFileName',
      });
    });

    test('用平台分隔符、字符串相加拼出来的同样算', () {
      expect(
        hits(
          r"'${appModel.appDirectory.path}${Platform.pathSeparator}adblock'",
        ),
        <String>{'adblock'},
      );
      expect(hits("support.path + '/joined'"), <String>{'joined'});
      expect(
        hits("support.path + Platform.pathSeparator + 'joined2'"),
        <String>{'joined2'},
      );
      expect(hits(r"'${support.path}\\win_dir'"), <String>{'win_dir'});
      // 前缀比较不是派生点；紧跟相邻字面量才是。
      expect(hits(r"path.startsWith('${support.path}/')"), isEmpty);
      expect(hits(r"'${support.path}/' 'tail'"), <String>{'tail'});
    });

    test('字面量与插值拼在一起的段保留字面量部分（固定的名字前缀看得见）', () {
      // gal_hook_session_controller：系统临时目录下的固定名，断成相邻的两截。
      expect(
        hits(
          r"Directory('${Directory.systemTemp.path}${Platform.pathSeparator}'"
          "\n    'fushi_gal_track_preview')",
        ),
        <String>{'fushi_gal_track_preview'},
      );
      expect(
        hits(
          r"'${temp.path}/anki_backup_import_'"
          '\n'
          r"    '${DateTime.now().microsecondsSinceEpoch}'",
        ),
        <String>{
          r'anki_backup_import_${DateTime.now().microsecondsSinceEpoch}',
        },
      );
      expect(
        hits(
          r"File('${Directory.systemTemp.path}'"
          '\n'
          r"    '${Platform.pathSeparator}fushi_word_audio_'"
          '\n'
          r"    '${stamp}.${data.extension}')",
        ),
        <String>{r'fushi_word_audio_${stamp}.${data.extension}'},
      );
      expect(hits(r"'${support.path}/fixed_' + name"), <String>{
        "'fixed_' + name",
      });
    });

    test('别的拼法：p.absolute、带风格的 join、自起别名的 path、uri.resolve', () {
      expect(hits("p.absolute(support.path, 'abs_dir')"), <String>{'abs_dir'});
      expect(hits("p.posix.join(support.path, 'posix_dir')"), <String>{
        'posix_dir',
      });
      expect(
        hits(
          "import 'package:path/path.dart' as pathlib;\n"
          "pathlib.join(support.path, 'aliased')",
        ),
        <String>{'aliased'},
      );
      expect(hits("support.uri.resolve('resolved.json')"), <String>{
        'resolved.json',
      });
      expect(hits("p.join(support.absolute.path, 'abs2')"), <String>{'abs2'});
    });

    test('段写成什么都算：常量、局部变量、形参、函数调用、插值', () {
      expect(hits('p.join(support.path, _kExtensionDirName)'), <String>{
        '_kExtensionDirName',
      });
      expect(hits(r"File('${appDir.path}/$_kStateFileName')"), <String>{
        r'$_kStateFileName',
      });
      expect(
        hits(r"Directory('${appDir.path}/${AppPaths.metricKitDirectoryName}')"),
        <String>{r'${AppPaths.metricKitDirectoryName}'},
      );
      // 复审点名的写法：根绑到局部变量，段是另一个局部变量。
      expect(
        hits(
          'final Directory dir = await AppPaths.platformSupportRootDirectory();\n'
          'final String name = shortcutIcoFileName(sourceBytes);\n'
          r"final File dest = File('${dir.path}${Platform.pathSeparator}$name');",
        ),
        <String>{r'$name'},
      );
      expect(hits('path.join(_databaseDirectory.path, internalName)'), <String>{
        'internalName',
      });
      expect(hits('p.join(support.path, nameFor(id))'), <String>{
        'nameFor(id)',
      });
      expect(hits(r"p.join(support.path, 'local_$stamp.db')"), <String>{
        r"'local_$stamp.db'",
      });
      // 缓存根下也一样：名字固定与否都算（要么登记，要么用 fushi_scratch 区域）。
      expect(hits(r"p.join(tempDir.path, 'clip_$stamp.aac')"), <String>{
        r"'clip_$stamp.aac'",
      });
      expect(
        hits(
          'Future<File> f(String fileName) async {\n'
          r"  return File('${tmpDir.path}/$fileName');"
          '\n}',
        ),
        <String>{r'$fileName'},
      );
    });

    test('根赋给变量之后照样认：Directory、String、函数 / getter 的返回值', () {
      expect(
        hits(
          'final Directory root = await AppPaths.supportRootDirectory();\n'
          r"return Directory('${root.path}${Platform.pathSeparator}backdrop');",
        ),
        <String>{'backdrop'},
      );
      expect(
        hits(
          'final Directory dir = await getTemporaryDirectory();\n'
          "final String out = p.join(dir.path, 'fixed.aac');",
        ),
        <String>{'fixed.aac'},
      );
      expect(
        hits(
          'final String base = (await AppPaths.supportRootDirectory()).path;\n'
          "final File f = File(p.join(base, 'state.json'));",
        ),
        <String>{'state.json'},
      );
      expect(
        hits(
          'final String dir = appModel.databaseDirectory.path;\n'
          r"final File f = File('$dir/x.json');",
        ),
        <String>{'x.json'},
      );
      expect(
        hits(
          'String _dataDir() => databaseDirectory.path;\n'
          r"Directory('${_dataDir()}${Platform.pathSeparator}screen_ocr');",
        ),
        <String>{'screen_ocr'},
      );
      expect(
        hits(
          'Future<Directory> _base() => AppPaths.supportRootDirectory();\n'
          "p.join((await _base()).path, 'x');",
        ),
        <String>{'x'},
      );
      expect(
        hits(
          'final Directory dir = override ?? await getTemporaryDirectory();\n'
          "p.join(dir.path, 'y');",
        ),
        <String>{'y'},
      );
      expect(
        hits(
          'final Directory d = Directory((await supportRootDirectory()).path);\n'
          "p.join(d.path, 'w');",
        ),
        <String>{'w'},
      );
    });

    test('有证据不是根的变量：绑定自 createTemp / 区域接口 / 就地拼出来的子目录', () {
      expect(
        hits(
          "final Directory tmp = createScratchTempSync('scan_');\n"
          "final Directory root = Directory(p.join(tmp.path, 'volume'));",
        ),
        isEmpty,
      );
      expect(
        hits(
          "final Directory tempDir = await Directory.systemTemp.createTemp('x');\n"
          "final File f = File(p.join(tempDir.path, 'cover.jpg'));",
        ),
        isEmpty,
      );
      expect(
        hits(
          'final Directory cacheDir = await AppPaths.areaDirectory(area);\n'
          "final File f = File(p.join(cacheDir.path, 'index.json'));",
        ),
        isEmpty,
      );
      // 子系统自己的取目录函数（函数体走区域接口）不是取根调用。
      expect(
        hits(
          'static Future<Directory> defaultTempRoot() =>\n'
          '    AppPaths.areaDirectory(AppStorageArea.syncObfuscationTemp);\n'
          'final Directory slots = await defaultTempRoot();\n'
          "p.join(slots.path, 'registry.lock');",
        ),
        isEmpty,
      );
      expect(hits("p.join(onlineMangaPageCacheRoot().path, 'x')"), isEmpty);
      // 就地从根拼出来的子目录：拼它的那一处是派生点，它下面再拼的不是。
      expect(
        hits(
          "final Directory cacheDir = Directory(p.join(support.path, 'x'));\n"
          "final File f = File(p.join(cacheDir.path, 'index.json'));",
        ),
        <String>{'x'},
      );
    });

    test('根 / 非根按作用域判：别处的同名变量洗不白这里的根', () {
      // 复审实测的绕过：函数 a 里 dir 是区域目录，函数 b 里 dir 是根。
      expect(
        hits(
          'Future<void> a() async {\n'
          '  final Directory dir = await AppPaths.areaDirectory(area);\n'
          "  File(p.join(dir.path, 'index.json'));\n"
          '}\n'
          'Future<void> b() async {\n'
          '  final Directory dir =\n'
          '      await AppPaths.platformSupportRootDirectory();\n'
          "  File(p.join(dir.path, 'new_state.json'));\n"
          '}\n',
        ),
        <String>{'new_state.json'},
      );
      // 另一个函数里绑成一次性目录的同名变量。
      expect(
        hits(
          'Future<void> a() async {\n'
          "  final Directory dir = await Directory.systemTemp.createTemp('x');\n"
          "  File(p.join(dir.path, 'scratch.bin'));\n"
          '}\n'
          'Future<void> b() async {\n'
          '  final Directory dir = await getTemporaryDirectory();\n'
          "  File(p.join(dir.path, 'fixed.bin'));\n"
          '}\n',
        ),
        <String>{'fixed.bin'},
      );
      // 类字段是区域目录，方法里同名的局部变量是根。
      expect(
        hits(
          'class Store {\n'
          '  Directory? dir;\n'
          '  Future<void> open() async {\n'
          '    dir = await AppPaths.areaDirectory(area);\n'
          '  }\n'
          '  Future<File> state() async {\n'
          '    final Directory dir = await AppPaths.supportRootDirectory();\n'
          "    return File(p.join(dir.path, 'store_state.json'));\n"
          '  }\n'
          '}\n',
        ),
        <String>{'store_state.json'},
      );
      // 内层块里重新声明的同名变量遮住外层的。
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory dir = await AppPaths.areaDirectory(area);\n'
          '  if (flag) {\n'
          '    final Directory dir = await AppPaths.supportRootDirectory();\n'
          "    File(p.join(dir.path, 'inner.json'));\n"
          '  }\n'
          "  File(p.join(dir.path, 'outer.json'));\n"
          '}\n',
        ),
        <String>{'inner.json'},
      );
      // 闭包自己的形参与外层同名变量各算各的。
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory dir = await AppPaths.areaDirectory(area);\n'
          '  await AppPaths.supportRootDirectory().then((Directory dir) {\n'
          "    File(p.join(dir.path, 'from_then.json'));\n"
          '  });\n'
          "  File(p.join(dir.path, 'area_file.json'));\n"
          '}\n',
        ),
        <String>{'from_then.json'},
      );
    });

    test('同一个作用域里既可能是根又可能不是：按根算', () {
      expect(
        hits(
          'Future<void> f() async {\n'
          '  Directory dir = await AppPaths.areaDirectory(area);\n'
          '  if (fallback) dir = await AppPaths.supportRootDirectory();\n'
          "  File(p.join(dir.path, 'either.json'));\n"
          '}\n',
        ),
        <String>{'either.json'},
      );
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory dir = useArea\n'
          '      ? await AppPaths.areaDirectory(area)\n'
          '      : await AppPaths.supportRootDirectory();\n'
          "  File(p.join(dir.path, 'ternary.json'));\n"
          '}\n',
        ),
        <String>{'ternary.json'},
      );
      // 先声明后在两个分支里赋值。
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory dir;\n'
          '  if (a) {\n'
          "    dir = Directory(p.join(other, 'x'));\n"
          '  } else {\n'
          '    dir = await getTemporaryDirectory();\n'
          '  }\n'
          "  File(p.join(dir.path, 'branch.json'));\n"
          '}\n',
        ),
        <String>{'branch.json'},
      );
    });

    test('同一处绑定里可能是根的写法：switch 表达式的分支、级联、括号包着的 await', () {
      // 复审实测的漏判：右侧含 areaDirectory( 就整个判成非根，把根分支压掉了。
      expect(
        hits(
          'Future<void> f(int k) async {\n'
          '  final Directory dir = switch (k) {\n'
          '    1 => await AppPaths.platformSupportRootDirectory(),\n'
          '    _ => await AppPaths.areaDirectory(area),\n'
          '  };\n'
          "  File(p.join(dir.path, 'new_state.json'));\n"
          '}\n',
        ),
        <String>{'new_state.json'},
      );
      // 分支顺序反过来、带 when 守卫、分支里再套三目。
      expect(
        hits(
          'Future<void> f(Object k) async {\n'
          '  final Directory dir = switch (k) {\n'
          '    int n when n > 0 => await AppPaths.areaDirectory(area),\n'
          '    String _ => flag\n'
          '        ? await AppPaths.areaDirectory(other)\n'
          '        : await getTemporaryDirectory(),\n'
          "    _ => Directory(p.join(base, 'x')),\n"
          '  };\n'
          "  File(p.join(dir.path, 'nested.json'));\n"
          '}\n',
        ),
        <String>{'nested.json'},
      );
      // 级联调用的值还是接收者。
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory dir =\n'
          '      (await AppPaths.platformSupportRootDirectory())\n'
          '        ..createSync(recursive: true);\n'
          "  File(p.join(dir.path, 'cascade.json'));\n"
          '}\n',
        ),
        <String>{'cascade.json'},
      );
      expect(
        hits(
          'void f() {\n'
          '  final Directory dir = support..createSync()..statSync();\n'
          "  File(p.join(dir.path, 'cascade2.json'));\n"
          '}\n',
        ),
        <String>{'cascade2.json'},
      );
      // 不绑定变量、就地写在拼接处的同样算。
      expect(
        hits(
          'p.join(((await AppPaths.supportRootDirectory())..createSync()).path, '
          "'inline_cascade.json');",
        ),
        <String>{'inline_cascade.json'},
      );
      expect(
        hits(
          "p.join((useArea ? areaDir : supportDir).path, 'inline_ternary.json');",
        ),
        <String>{'inline_ternary.json'},
      );
      // 括号包着的 await，包几层都一样。
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory dir = ((await getTemporaryDirectory()));\n'
          "  File(p.join(dir.path, 'paren.json'));\n"
          '}\n',
        ),
        <String>{'paren.json'},
      );
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final String base = (await (AppPaths.supportRootDirectory())).path;\n'
          "  File(p.join(base, 'paren_path.json'));\n"
          '}\n',
        ),
        <String>{'paren_path.json'},
      );
      // 类型转换、不换目录的路径包装都还是那个根。
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory dir =\n'
          '      (await getTemporaryDirectory()) as Directory;\n'
          "  File(p.join(dir.path, 'cast.json'));\n"
          '}\n',
        ),
        <String>{'cast.json'},
      );
      expect(
        hits("p.join(p.normalize(support.path), 'normalized.json')"),
        <String>{'normalized.json'},
      );
      expect(
        hits(
          'final String base = p.canonicalize(p.absolute(docs.path));\n'
          "File(p.join(base, 'canonical.json'));",
        ),
        <String>{'canonical.json'},
      );
      // 包的是区域目录的路径：不是派生点。
      expect(
        hits(
          'final Directory cacheDir = await AppPaths.areaDirectory(a);\n'
          "File(p.join(p.normalize(cacheDir.path), 'index.json'));",
        ),
        isEmpty,
      );
      // 分支里有一个看不透（别的函数的返回值）：不算「不是根」的证据，退回看名字。
      expect(
        hits(
          'Future<void> f(int k) async {\n'
          '  final Directory supportDir = switch (k) {\n'
          '    1 => await AppPaths.areaDirectory(area),\n'
          '    _ => await someHelper(),\n'
          '  };\n'
          "  File(p.join(supportDir.path, 'opaque_arm.json'));\n"
          '}\n',
        ),
        <String>{'opaque_arm.json'},
      );
      // 每个分支都有证据不是根：不是派生点（判据没有因此变成「switch 一律算根」）。
      expect(
        hits(
          'Future<void> f(int k) async {\n'
          '  final Directory cacheDir = switch (k) {\n'
          '    1 => await AppPaths.areaDirectory(a),\n'
          '    _ => await AppPaths.areaDirectory(b),\n'
          '  };\n'
          "  File(p.join(cacheDir.path, 'index.json'));\n"
          '}\n',
        ),
        isEmpty,
      );
      expect(
        hits(
          'Future<void> f() async {\n'
          '  final Directory cacheDir =\n'
          '      (await AppPaths.areaDirectory(a))..createSync();\n'
          "  File(p.join(cacheDir.path, 'index.json'));\n"
          '}\n',
        ),
        isEmpty,
      );
    });

    test('带限定前缀的成员：别的类的同名成员洗不白它', () {
      // 复审实测的绕过：不相干的类里同名成员绑了区域目录，`widget.supportDir` 就不红了。
      const String state =
          'class _State {\n'
          "  File f() => File(p.join(widget.supportDir.path, 'state.json'));\n"
          '}\n';
      const String other =
          'class Other {\n'
          '  Directory? supportDir;\n'
          '  Future<void> init() async {\n'
          '    supportDir = await AppPaths.areaDirectory(area);\n'
          '  }\n'
          '}\n';
      expect(hits(state), <String>{'state.json'});
      expect(hits('$state$other'), <String>{'state.json'});
      expect(hits('$other$state'), <String>{'state.json'});
      // 别的类用 `x.名字 = 区域目录` 赋值、用 getter 返回区域目录，同样洗不白。
      expect(
        hits(
          '$state'
          'void wire(Other o, Directory d) {\n'
          '  o.supportDir = Directory(p.join(d.path, "sub"));\n'
          '}\n',
        ),
        <String>{'state.json'},
      );
      expect(
        hits(
          '$state'
          'class Other {\n'
          '  Directory get supportDir => AppPaths.areaDirectorySync(area);\n'
          '}\n',
        ),
        <String>{'state.json'},
      );
      // 反方向：`x.dir = 区域目录` 压不过所在类里不带前缀、像根的同名成员。
      expect(
        hits(
          'class Holder {\n'
          '  Holder(this.supportDir);\n'
          '  final Directory supportDir;\n'
          "  File f() => File(p.join(supportDir.path, 'holder.json'));\n"
          '}\n'
          'void wire(Other o) {\n'
          '  o.supportDir = AppPaths.areaDirectorySync(area);\n'
          '}\n',
        ),
        <String>{'holder.json'},
      );
      // 名字不像根的成员：别的类给同名成员绑了根，按根算（分不清就取「是根」的证据）。
      expect(
        hits(
          'class _State {\n'
          "  File f() => File(p.join(widget.dir.path, 'maybe.json'));\n"
          '}\n'
          'class Other {\n'
          '  Directory? dir;\n'
          '  Future<void> init() async {\n'
          '    dir = await getApplicationSupportDirectory();\n'
          '  }\n'
          '}\n',
        ),
        <String>{'maybe.json'},
      );
      // `this.名字` 是所在类的成员：本类里绑成区域目录就不是根，别的类里的不相干。
      expect(
        hits(
          'class A {\n'
          '  Directory? cacheDir;\n'
          '  Future<void> init() async {\n'
          '    this.cacheDir = await AppPaths.areaDirectory(area);\n'
          '  }\n'
          "  File f() => File(p.join(this.cacheDir!.path, 'index.json'));\n"
          '}\n',
        ),
        isEmpty,
      );
      expect(
        hits(
          'class A {\n'
          '  A(this.cacheDir);\n'
          '  final Directory cacheDir;\n'
          "  File f() => File(p.join(this.cacheDir.path, 'own.json'));\n"
          '}\n'
          'class B {\n'
          '  Directory? cacheDir;\n'
          '  Future<void> init() async {\n'
          '    this.cacheDir = await AppPaths.areaDirectory(area);\n'
          '  }\n'
          '}\n',
        ),
        <String>{'own.json'},
      );
      // 这个文件里找不到声明的成员（part 文件 / 继承来的字段）：只认同一个类体里的绑定。
      expect(
        hits(
          'extension A on Host {\n'
          "  File f() => File(p.join(supportDir.path, 'part.json'));\n"
          '}\n'
          'extension B on Unrelated {\n'
          '  Future<void> init() async {\n'
          '    supportDir = await AppPaths.areaDirectory(area);\n'
          '  }\n'
          '}\n',
        ),
        <String>{'part.json'},
      );
    });

    test('路径字符串的成员 / 形参：名字像根的照样认（dbDirectory 这一类）', () {
      expect(
        hits('String f(String dbDirectory) => p.join(dbDirectory, name);'),
        <String>{'name'},
      );
      expect(
        hits(
          'class S {\n'
          '  S(this._dbDirectory);\n'
          '  final String _dbDirectory;\n'
          '  String get path => p.join(_dbDirectory, _dbName);\n'
          '}\n',
        ),
        <String>{'_dbName'},
      );
      expect(hits(r"File('$dbDir/x.json')"), <String>{'x.json'});
      expect(hits("p.join(widget.supportPath, 'w.json')"), <String>{'w.json'});
      expect(hits("p.join(this._dbDirectory, 'x.bak')"), <String>{'x.bak'});
      expect(hits(r"'${config.dbDirectory}/y.bak'"), <String>{'y.bak'});
      // 经区域取的不是派生点。
      expect(
        hits('AppStorageArea.mainDatabase.pathUnder(dbDirectory)'),
        isEmpty,
      );
    });

    test('追得太深而放弃的结果不进缓存：换个近一点的入口照样认得出根', () {
      // dir ← 形参 ← 调用点的局部变量 ← … 这条链先被别的变量从远处问到一次（跳数用完
      // 而放弃），之后从它自己的使用点问，仍然要判成根。
      expect(
        hits(
          'void take2(Directory dir2) {\n'
          "  File(p.join(dir2.path, 'far.json'));\n"
          '}\n'
          'void take(Directory dir) {\n'
          '  take2(dir);\n'
          '}\n'
          'class X {\n'
          '  Future<void> run() async {\n'
          '    final Directory? d0 = ErrorLogService.instance.appDirectory;\n'
          '    final Directory? d1 = d0;\n'
          '    await collect(evidenceDir: d1);\n'
          '  }\n'
          '  Future<void> collect({required Directory evidenceDir}) async {\n'
          '    take(evidenceDir);\n'
          "    File(p.join(evidenceDir.path, 'near.json'));\n"
          '  }\n'
          '}\n',
        ),
        contains('near.json'),
      );
    });

    test('形参认同一个文件里调用点传进来的根；非根实参不压过像根的名字', () {
      // 名字不像根的形参，调用点传的是根。
      expect(
        hits(
          'File _stateIn(Directory directory) =>\n'
          "    File(p.join(directory.path, 'param_state.json'));\n"
          'Future<File> open() async =>\n'
          '    _stateIn(await AppPaths.supportRootDirectory());\n',
        ),
        <String>{'param_state.json'},
      );
      // 命名形参。
      expect(
        hits(
          'File _stateIn({required String base}) {\n'
          "  return File(p.join(base, 'named_state.json'));\n"
          '}\n'
          'Future<File> open() async => _stateIn(\n'
          '  base: (await AppPaths.supportRootDirectory()).path,\n'
          ');\n',
        ),
        <String>{'named_state.json'},
      );
      // 经两层形参传下去。
      expect(
        hits(
          'File _leaf(Directory where) =>\n'
          "    File(p.join(where.path, 'two_hops.json'));\n"
          'File _middle(Directory folder) => _leaf(folder);\n'
          'Future<File> open() async =>\n'
          '    _middle(await AppPaths.supportRootDirectory());\n',
        ),
        <String>{'two_hops.json'},
      );
      // `.then` 的闭包形参绑的是接收者。
      expect(
        hits(
          'final Future<String> out = getTemporaryDirectory().then(\n'
          "  (Directory dir) => p.join(dir.path, 'then_fixed.mkv'),\n"
          ');',
        ),
        <String>{'then_fixed.mkv'},
      );
      // 调用点传的不是根：名字不像根的形参不算。
      expect(
        hits(
          'File _indexIn(Directory directory) =>\n'
          "    File(p.join(directory.path, 'index.json'));\n"
          'Future<File> open() async =>\n'
          '    _indexIn(await AppPaths.areaDirectory(area));\n',
        ),
        isEmpty,
      );
      // 调用点传的不是根，但形参名字像根：别的文件的调用点看不到，照名字算。
      expect(
        hits(
          'File _indexIn(Directory supportDir) =>\n'
          "    File(p.join(supportDir.path, 'by_name.json'));\n"
          'Future<File> open() async =>\n'
          '    _indexIn(await AppPaths.areaDirectory(area));\n',
        ),
        <String>{'by_name.json'},
      );
      // 「限定词 + 根」的形参名（AppPaths 里解析根的那几个函数）。
      expect(
        hits(
          'Directory _container(Directory platformDocuments) =>\n'
          '    Directory(p.join(platformDocuments.path, container));\n',
        ),
        <String>{'container'},
      );
    });

    test('看不透的右侧不算「不是根」的证据', () {
      // `tempDirectory()` 不是 `Directory(…)` 构造：右侧看不透，照名字算。
      expect(
        hits(
          'final Directory temp = await tempDirectory();\n'
          "final Directory dir = Directory(p.join(temp.path, 'opaque_rhs'));",
        ),
        <String>{'opaque_rhs'},
      );
      // 整个字面量只是一个插值：还是那个根。
      expect(
        hits(
          r"final String base = '${support.path}';"
          "\nfinal File f = File(p.join(base, 'sole_interp.json'));",
        ),
        <String>{'sole_interp.json'},
      );
    });

    test('map 的键、区域接口、命名实参都不是派生点', () {
      expect(hits("'documents': docs.path, 'support': support.path,"), isEmpty);
      expect(hits('AREA.pathUnder(support.path)'), isEmpty);
      expect(hits('copy(from: support.path, fileName: name)'), isEmpty);
      expect(hits("separator.join(<String>[support.path, 'x'])"), isEmpty);
    });
  });

  group('清单按（文件，键，处数）比，只许减', () {
    const DerivationCounts baseline = <String, Map<String, int>>{
      'a.dart': <String, int>{'name': 1, r'$name': 2},
    };

    test('同一个文件里再写一处键相同的派生点：算新增', () {
      final ({DerivationCounts added, DerivationCounts stale}) diff =
          ratchetDiff(
            actual: <String, Map<String, int>>{
              'a.dart': <String, int>{'name': 2, r'$name': 2},
            },
            baseline: baseline,
          );
      expect(diff.added, <String, Map<String, int>>{
        'a.dart': <String, int>{'name': 1},
      });
      expect(diff.stale, isEmpty);
    });

    test('迁走一处：清单要跟着减', () {
      final ({DerivationCounts added, DerivationCounts stale}) diff =
          ratchetDiff(
            actual: <String, Map<String, int>>{
              'a.dart': <String, int>{'name': 1, r'$name': 1},
            },
            baseline: baseline,
          );
      expect(diff.added, isEmpty);
      expect(diff.stale, <String, Map<String, int>>{
        'a.dart': <String, int>{r'$name': 1},
      });
    });

    test('扫描结果一处一条：两处相同的段各记一条', () {
      expect(
        rootDerivationSitesIn(
          'p.join(platformSupport.path, name);\n'
          'p.join(platformSupport.path, name);\n',
        ).map((RootDerivationSite s) => s.segment),
        <String>['name', 'name'],
      );
    });

    test('键按所在声明 + 段形态（+ 固定的落点名）认：改写法不过期，挪地方 / 换落点才变', () {
      List<String> keys(String code) => <String>[
        for (final RootDerivationSite s in rootDerivationSitesIn(code))
          derivationSiteKey(s),
      ];
      const String original = r'''
class Store {
  Future<File> open(Directory support) async {
    final String name = 'cache_$stamp.db';
    return File(p.join(support.path, name));
  }
  String get marker => p.join(support.path, 'marker.json');
}
String topLevel(Directory docs) => '${docs.path}/fixed_dir';
''';
      expect(keys(original), <String>[
        'Store.open（表达式）',
        'Store.marker（固定名 marker.json）',
        'topLevel（固定名 fixed_dir）',
      ]);
      // 换写法：局部变量改名、join 换成插值、包一层局部函数——键不变。
      const String rewritten = r'''
class Store {
  Future<File> open(Directory support) async {
    String pathOf(String file) => p.join(support.path, file);
    final String dbName = 'cache_$stamp.db';
    return File(pathOf(dbName));
  }
  String get marker => '${support.path}/marker.json';
}
String topLevel(Directory docs) => p.join(docs.path, 'fixed_dir');
''';
      expect(keys(rewritten), <String>[
        'Store.open（表达式）',
        'Store.marker（固定名 marker.json）',
        'topLevel（固定名 fixed_dir）',
      ]);
      // 同一个成员里再多一处：键相同、处数 +1（按处数比，照样算新增）。
      expect(
        keys('''
class Store {
  void open(Directory support) {
    p.join(support.path, name);
    p.join(support.path, other);
  }
}
'''),
        <String>['Store.open（表达式）', 'Store.open（表达式）'],
      );
      // 运行时名字改成定死的名字：形态变了（新落点要登记）。
      expect(
        keys('''
class Store {
  void open(Directory support) {
    p.join(support.path, 'new_fixed_dir');
  }
}
'''),
        <String>['Store.open（固定名 new_fixed_dir）'],
      );
      // 固定名换成另一个固定名：凭空多出一个没登记的落点，键要变（不是写法差异）。
      expect(
        keys(original.replaceFirst("'marker.json'", "'other.json'")),
        <String>[
          'Store.open（表达式）',
          'Store.marker（固定名 other.json）',
          'topLevel（固定名 fixed_dir）',
        ],
      );
      // 相邻字面量接起来、带子路径的只取根下第一级：同一个落点同一个键。
      expect(
        keys(r'''
String a(Directory support) => p.join(support.path, 'mark' 'er.json');
String b(Directory support) => p.join(support.path, 'cache/sub');
String c(Directory support) => '${support.path}/cache/sub';
'''),
        <String>['a（固定名 marker.json）', 'b（固定名 cache）', 'c（固定名 cache）'],
      );
      // 拼名带插值前的固定前缀：前缀换了是另一族落点，插值的变量改名不变。
      expect(
        keys(r'''
String a(Directory support, String s) => p.join(support.path, 'cache_$s.db');
String b(Directory support, String t) => '${support.path}/cache_${t}.db';
String c(Directory support, String s) => p.join(support.path, 'other_$s.db');
String e(Directory support, String s) => p.join(support.path, '$s.db');
'''),
        <String>['a（拼名 cache_…）', 'b（拼名 cache_…）', 'c（拼名 other_…）', 'e（拼名）'],
      );
      // 泛型方法：声明名是方法自己，不是返回类型。
      expect(
        keys('''
class Store {
  Future<R> run<R>(Directory support) async {
    p.join(support.path, name);
  }
}
'''),
        <String>['Store.run（表达式）'],
      );
    });

    test('几张清单合计时同一个文件的同一段处数相加', () {
      expect(
        mergeDerivationCounts(<DerivationCounts>[
          baseline,
          <String, Map<String, int>>{
            'a.dart': <String, int>{'name': 2},
            'b.dart': <String, int>{'x': 1},
          },
        ]),
        <String, Map<String, int>>{
          'a.dart': <String, int>{'name': 3, r'$name': 2},
          'b.dart': <String, int>{'x': 1},
        },
      );
    });
  });

  test('没有不经登记表从数据根手拼的目录 / 状态文件', timeout: wholeRepoScan, () {
    final ({DerivationCounts added, DerivationCounts stale}) diff = ratchetDiff(
      actual: rootDerivations(sources),
      baseline: _knownRootDerivations(),
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '从根的路径后面又手拼了一段。数据根下的目录或状态文件必须先登记成区域'
          '（app_storage_areas.dart 的 AppStorageArea / fushi_engine 的 '
          'EngineStorageArea，写明类目、性质与可删性），再用 '
          'AppPaths.areaDirectory / area.pathUnder(根路径) 取路径；一次性临时文件放 '
          'createScratchTemp（专属临时根）。手拼的条目不在登记表里：'
          '存储页会把它归进「数据库 · 只读」，迁移 / 清理也不认识它。区域内部的目录别起'
          '根的名字（见判据说明）。下面几张清单按（文件，所在声明 + 段形态，处数）记，都只许减，'
          '不是可以往里加的基线：\n'
          '${describeRootDerivations(sources, diff.added)}',
    );
    expect(diff.stale, isEmpty, reason: '已经迁走，从清单里删掉：${diff.stale}');
  });

  test(
    '平台 Application Support 目录只经 AppPaths.platformSupportRootDirectory 取',
    () {
      expect(
        directPlatformSupportCalls(sources),
        <String>['lib/src/storage/app_paths.dart'],
        reason:
            '直接调 getApplicationSupportDirectory() 会绕过测试根：测试 / 隔离运行模式下'
            '读写到开发者 / 用户真实的 Application Support。改用 '
            'AppPaths.platformSupportRootDirectory() 或 '
            'AppPaths.areaDirectory(<平台 support 下的区域>)。',
      );
    },
  );

  test('历史 `/` 拼接形态的调用点只减不增（路径存储格式统一前的冻结形态）', () {
    final Map<String, int> actual = <String, int>{};
    for (final SourceFile f in sources) {
      final int n = 'slashJoinedPathUnder('.allMatches(f.masked).length;
      if (n > 0) actual[f.path] = n;
    }
    expect(actual, <String, int>{
      '../packages/fushi_engine/lib/foundation/storage_area.dart': 1,
      'lib/src/anki/card_source_router.dart': 1,
      'lib/src/pages/implementations/home_page.dart': 1,
      'lib/src/sync/manual_sync_ui.dart': 2,
      'lib/src/sync/sync_host_assembly.dart': 2,
    }, reason: '新代码用 pathUnder；这里只留登记表落地前就用 `/` 手拼、且字符串会进持久化的调用点');
  });

  test('生产迁移入口把登记表派生的白名单接给了迁移引擎', () {
    // 白名单本身就是登记表的派生量（不是另一份清单）。
    expect(
      AppPaths.fushiOwnedDocumentsEntries,
      kAppStorageAreas.dataRootDocumentsEntries,
    );
    final File wiring = File(
      'lib/src/sync/sync_settings_schema/data_root.part.dart',
    );
    expect(wiring.existsSync(), isTrue);
    final String src = wiring.readAsStringSync();
    expect(
      RegExp(
        r'documentsTopLevelIncludeNames:\s*sharedDocumentsRoot\s*'
        r'\?\s*AppPaths\.fushiOwnedDocumentsEntries\s*:\s*null',
      ).hasMatch(src),
      isTrue,
      reason:
          '数据根迁移 UI 必须在默认根（共享 Documents）时把 '
          'AppPaths.fushiOwnedDocumentsEntries 传给 DataRootMigrationRequest.'
          'documentsTopLevelIncludeNames，否则会整树搬移用户 Documents（TODO-1226）。',
    );
  });
}

/// 路径构造里手写的已登记区域名（存量；只减不增）。
///
/// - `audiobook_storage.dart`：fushi_audio 在登记表（fushi_engine）之下，引用不到区域；
///   它的 persist 目录派生是有声书所有者的单一实现，存储页直接调它，不另抄一份。
const DerivationCounts _registeredNameBaseline = <String, Map<String, int>>{
  '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart':
      <String, int>{'audiobooks': 1},
};

/// 第 3 层的全部已知派生点：下面几张清单的合计，按（文件，键，处数）记；键是
/// [derivationSiteKey]——派生点所在的**声明**（`类名.成员名`）加段的**形态**（固定名 /
/// 拼名 / 表达式），不是段的原文：成员里改变量名、换插值写法、`p.join` 换成字符串
/// 插值都不让条目过期，挪到别的成员里、或把运行时名字改成定死的名字才算变化。每张都
/// **只许减**——清单外多出一处就红（去登记，或用 createScratchTemp；同一个文件里再写
/// 一处键相同的也算多出一处），清单里的迁走了也红（把那一条删掉 / 把处数减下来）。
DerivationCounts _knownRootDerivations() =>
    mergeDerivationCounts(<DerivationCounts>[
      _rootLayout,
      _pendingLayoutMigration,
      _hostBaseDirectoryNames,
      _existingEntries,
      _registryOutOfReach,
      _areaInternals,
      _platformPublicDirectories,
      _systemTempFixedNames,
      _temporaryWorkFiles,
      _databaseFamilyLayout,
      _packageScratch,
    ]);

/// fushi_core 里主库一家的布局：主库 / 复习库文件名、开库锁与还原待决标记、还原点目录
/// （都在 support 根下，登记在 `AppStorageArea` 的主库、还原点等区域；核心包在最底层，
/// 反过来引用不到登记表，名字常量由登记表引用它）。
const DerivationCounts _databaseFamilyLayout = <String, Map<String, int>>{
  '../packages/fushi_core/lib/src/database/database.dart': <String, int>{
    'fushiDatabasePathIn（表达式）': 1,
    '_rejectPreRenameDatabase（表达式）': 1,
    'FushiDatabase._bindsDefinedRootsOnOpen（表达式）': 1,
  },
  '../packages/fushi_core/lib/src/database/database_swap.dart': <String, int>{
    'databaseOpenLockPath（表达式）': 1,
    'DatabaseOpenLock.acquireShared（表达式）': 1,
  },
  '../packages/fushi_core/lib/src/database/restore_points.dart': <String, int>{
    'RestorePointStore.root（表达式）': 1,
    'RestorePointStore._missingProbedDatabases（表达式）': 1,
    'RestorePointStore.companionSrsPoint（表达式）': 1,
    'RestorePointStore.settleBeforeOpen（表达式）': 1,
    'RestorePointStore._cleanResidue（表达式）': 1,
    'RestorePointStore.createPreOperationPoint（表达式）': 1,
    'RestorePointStore.rollback（表达式）': 1,
    'RestorePointStore._rollbackLocked（表达式）': 1,
    'RestorePointStore._livePathOf（表达式）': 1,
  },
};

/// 其余包里落在专属临时根的：临时根自身的布局、交给 Anki 的媒体暂存（目录已登记）、词典
/// 下载的临时文件。`SrsIds._cardName` 是误命中：拼的是 UUID 的名字，不是路径。
const DerivationCounts _packageScratch = <String, Map<String, int>>{
  '../packages/fushi_core/lib/src/utils/scratch_root.dart': <String, int>{
    'linuxScratchRootPath（固定名 fushi_scratch）': 1,
    'scratchRootPath（表达式）': 1,
    'scratchSessionsRootPath（表达式）': 1,
  },
  '../packages/fushi_anki/lib/src/anki_local_media.dart': <String, int>{
    'writeAnkiMediaStagingFile（拼名）': 1,
    '_landStagingFile（拼名 .…）': 1,
  },
  '../packages/fushi_anki/lib/src/anki_models.dart': <String, int>{
    'ankiDictionaryMediaCacheDirPath（拼名）': 1,
  },
  '../packages/fushi_anki/lib/src/ankidroid/anki_repository.dart':
      <String, int>{'AnkiRepository._addDictionaryMedia（拼名）': 1},
  '../packages/fushi_dictionary/lib/src/formats/dictionary_downloader.dart':
      <String, int>{'DictionaryDownloader.download（表达式）': 1},
  '../packages/fushi_srs/lib/src/ids.dart': <String, int>{
    'SrsIds._cardName（拼名）': 1,
  },
};

/// 根自己的布局，不是根下面的区域：`AppPaths` 从平台目录 / 数据根解析出 documents 根与
/// support 根（容器目录 `Fushi` / 旧名 `Hibiki`、数据根下的 `documents` / `support` 两半、
/// 老安装扁平布局的存量搬迁）。这些段决定「根在哪」，登记表登记的是根下面有什么。
/// `platformFixedLeftovers` 拿磁盘上列出来、登记表认得的名字去另一个根里找同名项。
const DerivationCounts _rootLayout = <String, Map<String, int>>{
  'lib/src/storage/platform_fixed_restore.dart': <String, int>{
    'platformFixedLeftovers（表达式）': 1,
  },
  'lib/src/storage/app_paths.dart': <String, int>{
    'AppPaths.androidInternalLibraryCandidates（表达式）': 1,
    'AppPaths.androidInternalDocumentsRoot（表达式）': 1,
    'AppPaths.defaultLocationDocumentsRoot（表达式）': 1,
    'AppPaths._resolveDocumentsRoot（表达式）': 1,
    'AppPaths.vacateLegacyIosDocuments（表达式）': 2,
    'AppPaths._ensureDocumentsContainerDecided（表达式）': 2,
    'AppPaths._resolveSupportRoot（表达式）': 1,
  },
};

/// 持久数据根下**运行时拼名字**的条目：没有固定名字，登记不了；要登记得先把它们收进
/// 一个登记过的目录，那是改磁盘布局（并入发版前那一次迁移）。在那之前它们留在存储页的
/// 「数据库 · 只读」里。
///
/// - `local_audio_library_store.dart`：`local_audio_<时间戳>.db`（本地音频库，文件名带导入
///   时间戳；落 `<support>/local_audio`，库里存成 `fushi-root://`，不再按文件名找回；app 的
///   `LocalAudioManager` 同样落库目录，v182 的顶层副本由 `d2/layout_app` 收进来）。
/// - `database_check_action.dart`：`<support>/<主库名>.check-bak-<毫秒戳>.db`（数据库检查
///   修复前的备份快照，存储页的「数据库备份快照」所有者按名字形状认领）。
/// - `backup_service/srs_restore.part.dart`：覆盖还原把本机复习库改名成回退副本
///   `<support>/srs4.db.pre-restore-<时间>[-序号]`（存储页的「数据库备份快照」所有者按
///   名字形状认领）。
const DerivationCounts _pendingLayoutMigration = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/sync/local_audio_library_store.dart':
      <String, int>{
        'LocalAudioLibraryStore.importPackage（拼名 local_audio_…）': 2,
      },
  'lib/src/settings/database_check_action.dart': <String, int>{
    'runAppDatabaseCheck（表达式）': 1,
  },
  'lib/src/sync/backup_service/srs_restore.part.dart': <String, int>{
    '_swapInStagedSrsLibrary（表达式）': 1,
    '_swapInStagedSrsLibrary（拼名）': 1,
  },
};

/// 互联 host 基目录下按**登记过的常量名**拼的子目录：基目录由宿主给（两个宿主都是
/// support 根），名字常量与引擎登记的区域（`EngineStorageArea.interconnectTlsIdentity` 等）
/// 是同一个，所以路径与登记逐字节一致。
/// `sync-data`、`video_fingerprints.json` 在 `fushi_sync_server.dart` 里是同样的写法
/// （那里的形参名字不像根，词法上看不到）。
const DerivationCounts _hostBaseDirectoryNames = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/sync/tls/fushi_tls_identity.dart':
      <String, int>{'FushiTlsIdentityStore._tlsDir（表达式）': 1},
};

/// 不是派生新落点：把库里一条过期的绝对路径按它相对 documents 的那一截重新接到当前
/// documents 根上（BUG-1115 的沙盒重定位），段是存量路径本身。
const DerivationCounts _existingEntries = <String, Map<String, int>>{
  'lib/src/storage/app_paths.dart': <String, int>{
    'AppPaths.migrateLegacyMetricKitDirectory（表达式）': 1,
  },
};

/// 登记表够不着的包：fushi_audio 在 fushi_engine 之下，引用不到区域；它的 persist 目录
/// 派生是有声书所有者的单一实现，存储页直接调它，名字与 `EngineStorageArea.audiobooks`
/// 一致（第 2 层的 [_registeredNameBaseline] 记的是同一处）。
const DerivationCounts _registryOutOfReach = <String, Map<String, int>>{
  '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart':
      <String, int>{'AudiobookStorage._persistRootUnder（固定名 audiobooks）': 1},
};

/// 名字像根、实际是区域内部的目录：`ErrorLogService.appDirectory` 是诊断目录
/// （[AppStorageArea.diagnosticsLogs]），崩溃取证的状态文件与 MetricKit 目录都在它里面。
const DerivationCounts _areaInternals = <String, Map<String, int>>{
  'lib/src/diagnostics/previous_exit_log.dart': <String, int>{
    'PreviousExitLog.collect（固定名 session_marker.json）': 1,
    'PreviousExitLog.collect（拼名）': 2,
  },
};

/// 平台的公共目录（不是 Fushi 的任何一个根）下的固定落点：Android 共享 `Documents` 里
/// 老包（`Hibiki`）与新包交接数据的中转目录 `Hibiki/migration`——两个包各自的沙盒互相
/// 看不见，只能约定一个公共位置；它不在数据根里，不参与数据根迁移 / 存储页统计。导出侧
/// 与导入侧各一处，是同一个约定。
const DerivationCounts _platformPublicDirectories = <String, Map<String, int>>{
  'lib/src/pages/implementations/migration_import_page.dart': <String, int>{
    'migrationTransferDir（固定名 Hibiki）': 1,
  },
  'lib/src/pages/implementations/migration_page.dart': <String, int>{
    '_MigrationPageState._transferDir（固定名 Hibiki）': 1,
  },
};

/// 落点由**别人**约定的文件，Dart 这边只能照着同一个名字去操作系统的临时目录里找
/// （`systemTempRootDirectory()`）：hook DLL / 全局查词宿主（原生侧）按 `GetTempPath`
/// 自己拼路径；原子替换的跨进程锁要和已发布的旧版本、另一个宿主锁同一个文件才互斥
/// （跨版本契约）。专属临时根（D5）落地后 Fushi 自己决定落点的固定名目录全部登记成了
/// `StorageRootId.scratch` 下的区域，这张清单只剩这三条。
const DerivationCounts _systemTempFixedNames = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/utils/misc/atomic_text_file.dart':
      <String, int>{'_windowsReplaceLockFile（表达式）': 1},
  'lib/src/lookup/global_lookup_log.dart': <String, int>{
    '_logPath（固定名 hibiki_glookup.log）': 1,
  },
  'lib/src/mining/galgame_audio_source.dart': <String, int>{
    'EngineHookGalAudioSource._defaultGalVoiceDumpDirectory（固定名 fushi_gal_voice）':
        1,
  },
};

/// 临时根 / 缓存根 / 系统临时目录下**一次性**的工作文件与目录（名字运行时拼：时间戳、
/// 序号、哈希、对端给的文件名），以及名字带 temp / tmp / cache 的形参——调用方传进来的
/// 是按任务建的工作目录或某个子系统自己的缓存目录，函数在里面放自己的条目。缓存根整根
/// 都是缓存（`StorageRootId.wholeRootIsCache`），这些条目不登记也按纯缓存算；新代码的
/// 一次性文件放 `createScratchTemp`（专属临时根），缓存目录从区域取并
/// 起它自己的名字。
const DerivationCounts _temporaryWorkFiles = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/epub/epub_image_index_cache.dart':
      <String, int>{'epubImageIndexCacheFile（拼名）': 1},
  // 交给外部 AI 看的页图：登记区域 mangaAnnotationPageCache 里按内容摘要命名。
  'lib/src/ai/ai_manga_audio_assistant.dart': <String, int>{
    'materializeMangaAnnotatePageImage（拼名）': 1,
  },
  '../packages/fushi_engine/lib/media/audiobook/audiobookshelf/audiobookshelf_subtitle_book.dart':
      <String, int>{'downloadAudiobookshelfSubtitle（拼名 abs_…）': 1},
  '../packages/fushi_engine/lib/media/audiobook/standalone_subtitle_book.dart':
      <String, int>{'importGeneratedSubtitleBody（拼名 cues_to_epub_…）': 1},
  '../packages/fushi_engine/lib/media/metadata/image_download.dart':
      <String, int>{'downloadImageToTempFile（拼名 fushi_scrape_…）': 1},
  '../packages/fushi_engine/lib/media/music/host/music_stream_materializer.dart':
      <String, int>{'MusicStreamMaterializer.materialize（拼名）': 1},
  '../packages/fushi_engine/lib/media/video/subtitle/asr_proofread/subtitle_proofreader.dart':
      <String, int>{'SubtitleProofreader._batch（拼名）': 1},
  '../packages/fushi_engine/lib/media/video/video_subtitle_source.dart':
      <String, int>{
        '_loadEmbeddedCuesNow（拼名 sub_…）': 1,
        'extractEmbeddedSubtitleTrackFile（拼名 sub_…）': 1,
        'extractEmbeddedSubtitleTrackFiles（拼名 sub_…）': 1,
        '_extractAllEmbeddedSubtitles（拼名 sub_…）': 1,
      },
  // 形参是 _scratch 在会话临时目录下按任务建的目录，用完整个删掉。
  '../packages/fushi_engine/lib/srs/srs_library_rebuild.dart': <String, int>{
    'SrsLibraryRebuild._file（拼名）': 1,
  },
  '../packages/fushi_engine/lib/srs/sync2/srs_location_store.dart':
      <String, int>{'SrsAssetLocationStore._tmp（拼名 fushi_srs2_…）': 1},
  'lib/src/anki/ankimobile_repository.dart': <String, int>{
    '_AnkiMobileMediaServer.addFile（拼名）': 1,
  },
  'lib/src/media/manga/reader/online_manga_reader_session.dart': <String, int>{
    'OnlineMangaReaderSession.open（表达式）': 1,
  },
  'lib/src/media/music/analysis/music_audio_analysis_service.dart':
      <String, int>{'MusicAudioAnalysisService._pump（拼名 mana_…）': 1},
  'lib/src/media/video/video_graphic_subtitle_regions.dart': <String, int>{
    'FfmpegGraphicSubtitleRegionLoader._loadUncached（拼名）': 1,
  },
  'lib/src/media/video/video_thumbnail_preview_controller.dart': <String, int>{
    'OffscreenVideoFrameGrabber._grabViaFfmpeg（拼名 fushi_thumb_…）': 1,
  },
  'lib/src/mining/galgame_audio_encode.dart': <String, int>{
    'pcmSliceToAacBytes（拼名 gal_pcm_…）': 1,
    'transcodeVoiceResourceToMiningAudio（拼名 gal_voice_…）': 1,
  },
  'lib/src/mining/immersion_capture.dart': <String, int>{
    'transcodeClipToCapture（拼名 nf_clip_…）': 1,
  },
  'lib/src/mining/immersion_mining_engine.dart': <String, int>{
    'ImmersionMiningEngine._mineNow（固定名 immersion_clip）': 1,
    'ImmersionMiningEngine._mineNow（拼名 immersion_frame.…）': 1,
    'ImmersionMiningEngine._resolveAudioPath（固定名 immersion_audio_host.aac）': 1,
    'ImmersionMiningEngine._resolveAudioPath（固定名 immersion_audio_src）': 1,
    'ImmersionMiningEngine._resolveAudioPath（拼名 immersion_audio.…）': 1,
    'ImmersionMiningEngine._resolveFrontCenterAudio（拼名 immersion_audio.…）': 1,
    'ImmersionMiningEngine._finalizeLocalClip（拼名 immersion_audio_final.…）': 1,
    'ImmersionMiningEngine._writeBytes（拼名）': 1,
  },
  'lib/src/media/video/cover_ui/video_frame_cover_picker.dart': <String, int>{
    'grabVideoFramePreviewBytes（拼名 preview_…）': 1,
  },
  'lib/src/media/video/subtitle_embedded_fonts.dart': <String, int>{
    'SubtitleEmbeddedFontLoader._dumpAttachments（拼名 font_…）': 1,
  },
  'lib/src/sync/external_reader_import/external_reader_import_service.dart':
      <String, int>{'ExternalReaderImportService._importEpub（拼名）': 1},
  '../packages/fushi_engine/lib/asr/cloud_whisper_transcription_service.dart':
      <String, int>{
        'CloudWhisperRunningTranscription._quietPointIn（固定名 window.s16le）': 1,
        'CloudWhisperRunningTranscription._transcribeChunk（表达式）': 1,
        'CloudWhisperRunningTranscription._transcribeChunk（固定名 chunk.webm）': 1,
      },
  'lib/src/media/video/backend/video_subtitle_source_provider.dart':
      <String, int>{
        'buildRemoteGraphicSubtitleTimingInput（拼名 fushi_remote_graphic_…）': 1,
      },
  'lib/src/sync/font_sync.dart': <String, int>{
    'FontSyncService._downloadFont（拼名 font-sync-…）': 1,
  },
  'lib/src/sync/fushi_remote_lookup_client.dart': <String, int>{
    '_materializePinnedAudio（拼名）': 1,
  },
  'lib/src/sync/sync_compare_dialog.dart': <String, int>{
    '_downloadLiveAudiobookFor（拼名 fushi-compare-audio-…）': 1,
    'downloadSyncCompareRemoteOnly（拼名 fushi-compare-…）': 1,
  },
  'lib/src/sync/sync_orchestrator.dart': <String, int>{
    'SyncOrchestrator._tmpFile（拼名 fushi_sync_…）': 1,
    'SyncOrchestrator.resumableTmpFile（拼名 fushi_sync_pull_…）': 1,
    'importRemoteBookFolder（拼名 fushi_remote_…）': 1,
    '_pullRemoteFolderAudiobook（拼名 fushi_remote_audio_…）': 1,
  },
  'lib/src/sync/sync_settings_schema/backup.part.dart': <String, int>{
    'runBackupExportFlow（表达式）': 1,
  },
  'lib/src/utils/misc/local_audio_db.dart': <String, int>{
    'LocalAudioDb.extractBlob（拼名 local_audio_…）': 2,
  },
  'lib/src/utils/misc/word_audio_cache.dart': <String, int>{
    'cacheWordAudioBytes（拼名）': 1,
  },
};
