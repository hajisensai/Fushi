import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

import '../helpers/scan_scale.dart';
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
  const List<String> scanRoots = <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_audio/lib',
  ];

  late final List<File> sources = <File>[
    for (final String root in scanRoots) ...dartSourcesUnder(root),
  ];

  // 全仓扫一遍要十几秒（4500 个文件各建一次作用域）：放宽这两条全仓扫描的超时，
  // 不是放宽判据。
  const Timeout wholeRepoScan = Timeout(Duration(minutes: 5));

  test('扫描规模哨兵（cwd = fushi/）', () {
    expectScanScale(
      sources.length,
      what: 'fushi/lib + fushi_engine/lib + fushi_audio/lib 下的 .dart',
      atLeast: 3600,
      measured: 4500,
    );
  });

  test('documents 根没有任何手拼字面量的派生点（零容忍）', () {
    final Map<String, List<String>> hits = <String, List<String>>{};
    for (final File f in sources) {
      final String code = codeOf(f);
      for (final RegExp re in kDocumentsLiteralDerivations) {
        for (final RegExpMatch m in re.allMatches(code)) {
          (hits[posixPath(f)] ??= <String>[]).add(m.group(0)!);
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
          "final Directory tmp = createSourceScanTempDir('scan_');\n"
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

  group('清单按（文件，段文本，处数）比，只许减', () {
    const DerivationCounts baseline = <String, Map<String, int>>{
      'a.dart': <String, int>{'name': 1, r'$name': 2},
    };

    test('同一个文件里再写一处段文本相同的派生点：算新增', () {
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

    test('扫描结果一处一条：两处相同的段记成 2', () {
      expect(
        rootDerivationSitesIn(
          'p.join(platformSupport.path, name);\n'
          'p.join(platformSupport.path, name);\n',
        ).map((RootDerivationSite s) => s.segment),
        <String>['name', 'name'],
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
          'EngineStorageArea、HostSubsystemArea，写明类目、性质与可删性），再用 '
          'AppPaths.areaDirectory / area.pathUnder(根路径) 取路径；一次性临时文件放 '
          'AppPaths.scratchDirectory()（fushi_scratch 区域）。手拼的条目不在登记表里：'
          '存储页会把它归进「数据库 · 只读」，迁移 / 清理也不认识它。区域内部的目录别起'
          '根的名字（见判据说明）。下面几张清单按（文件，段文本，处数）记，都只许减，'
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
    for (final File f in sources) {
      final int n = 'slashJoinedPathUnder('.allMatches(codeOf(f)).length;
      if (n > 0) actual[posixPath(f)] = n;
    }
    expect(actual, <String, int>{
      '../packages/fushi_engine/lib/foundation/storage_area.dart': 1,
      'lib/src/anki/card_source_router.dart': 1,
      'lib/src/models/app_model.dart': 2,
      'lib/src/pages/implementations/home_page.dart': 1,
      'lib/src/sync/manual_sync_ui.dart': 2,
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

/// 第 3 层的全部已知派生点：下面几张清单的合计，按（文件，段文本，处数）记。每张都
/// **只许减**——清单外多出一处就红（去登记，或用 fushi_scratch 区域；同一个文件里再写
/// 一处段文本相同的也算多出一处），清单里的迁走了也红（把那一条删掉 / 把处数减下来）。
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
    ]);

/// 根自己的布局，不是根下面的区域：`AppPaths` 从平台目录 / 数据根解析出 documents 根与
/// support 根（容器目录 `Fushi` / 旧名 `Hibiki`、数据根下的 `documents` / `support` 两半、
/// 老安装扁平布局的存量搬迁）。这些段决定「根在哪」，登记表登记的是根下面有什么。
const DerivationCounts _rootLayout = <String, Map<String, int>>{
  'lib/src/storage/app_paths.dart': <String, int>{
    r'container': 1,
    r'...defaultDocumentsChildSegments': 2,
    r'dataRootDocumentsChild': 1,
    r'containerName': 1,
    r'name': 1,
    r'documentsContainerHibiki': 1,
    r'documentsContainerFushi': 1,
    r'dataRootSupportChild': 1,
  },
};

/// 持久数据根下**运行时拼名字**的条目：没有固定名字，登记不了；要登记得先把它们收进
/// 一个登记过的目录，那是改磁盘布局（并入发版前那一次迁移）。在那之前它们留在存储页的
/// 「数据库 · 只读」里。
///
/// - `local_audio_library_store.dart` / `local_audio_manager.dart`：
///   `<support>/local_audio_<时间戳>.db`（本地音频库，文件名带导入时间戳；两处是引擎与
///   app 各一个派生点，外加按库里存的文件名找回它的那一处）。
/// - `app_icon_preferences.dart`：`<平台 support>/window_icon_<预设>.png`（预设窗口图标的
///   导出副本，每个预设一个文件）。
/// - `shortcut_icon_sync.dart`：`<平台 support>/shortcut_icon_<内容哈希>.ico`（快捷方式
///   图标，按源图内容哈希命名，旧哈希的文件写新文件前清掉）。
/// - `audio_recorder_enhancement.dart`：`<平台 support>/<字段 key>/audioRecorder[Temp]`
///   （制卡录音的工作目录，第一段是字段的 key）。
/// - `database_check_action.dart`：`<support>/<主库名>.check-bak-<毫秒戳>.db`（数据库检查
///   修复前的备份快照，存储页的「数据库备份快照」所有者按名字形状认领）。
/// - `backup_service/restore.part.dart` 的 `name`：备份包里的本地音频库解回
///   `<support>/local_audio_<时间戳>.db`（同上面那个家族；名字来自归档条目，先过
///   `_localAudioFileName` 的形状校验）。
/// - `backup_service/srs_restore.part.dart`：覆盖还原把本机复习库改名成回退副本
///   `<support>/srs4.db.pre-restore-<时间>[-序号]`（存储页的「数据库备份快照」所有者按
///   名字形状认领）。
const DerivationCounts _pendingLayoutMigration = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/sync/local_audio_library_store.dart':
      <String, int>{
        r"'local_audio_$stamp.db'": 2,
        r'_basenameAnySep(storedPath)': 1,
      },
  'lib/src/creator/enhancements/audio_recorder_enhancement.dart': <String, int>{
    r'${field.uniqueKey}': 2,
  },
  'lib/src/models/local_audio_manager.dart': <String, int>{
    r'internalName': 1,
    r'_basenameAnySep(storedPath)': 1,
  },
  'lib/src/settings/database_check_action.dart': <String, int>{
    r'databaseCheckBackupFileName(DateTime.now().millisecondsSinceEpoch)': 1,
  },
  'lib/src/sync/backup_service/restore.part.dart': <String, int>{r'name': 1},
  'lib/src/sync/backup_service/srs_restore.part.dart': <String, int>{
    r'rollbackName': 1,
    r"'$rollbackName-$i'": 1,
  },
  'lib/src/utils/misc/app_icon_preferences.dart': <String, int>{
    r'window_icon_$presetKey.png': 1,
  },
  'lib/src/utils/misc/shortcut_icon_sync.dart': <String, int>{r'$name': 1},
};

/// 互联 host 基目录下按**登记过的常量名**拼的子目录：基目录由宿主给（app 是 support
/// 根，服务端是 `<data_dir>/interconnect`），名字常量与两个宿主的落点表
/// （`kAppHostAreas` / `kServerHostAreas`）是同一个，所以路径与登记逐字节一致。
/// `sync-data`、`video_fingerprints.json` 在 `fushi_sync_server.dart` 里是同样的写法
/// （那里的形参名字不像根，词法上看不到）。
const DerivationCounts _hostBaseDirectoryNames = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/sync/tls/fushi_tls_identity.dart':
      <String, int>{r'kInterconnectTlsDirName': 1},
};

/// 不是派生新落点：把库里一条过期的绝对路径按它相对 documents 的那一截重新接到当前
/// documents 根上（BUG-1115 的沙盒重定位），段是存量路径本身。
const DerivationCounts _existingEntries = <String, Map<String, int>>{
  'lib/src/media/video/video_resource_check.dart': <String, int>{
    r'relative': 1,
  },
  'lib/src/storage/app_paths.dart': <String, int>{r'metricKitDirectoryName': 1},
  'lib/src/sync/backup_service/restore.part.dart': <String, int>{
    r'normalizedRelative': 1,
  },
};

/// 登记表够不着的包：fushi_audio 在 fushi_engine 之下，引用不到区域；它的 persist 目录
/// 派生是有声书所有者的单一实现，存储页直接调它，名字与 `EngineStorageArea.audiobooks`
/// 一致（第 2 层的 [_registeredNameBaseline] 记的是同一处）。
const DerivationCounts _registryOutOfReach = <String, Map<String, int>>{
  '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart':
      <String, int>{r'audiobooks': 1},
};

/// 名字像根、实际是区域内部的目录：`ErrorLogService.appDirectory` 是诊断目录
/// （[AppStorageArea.diagnosticsLogs]），崩溃取证的状态文件与 MetricKit 目录都在它里面。
const DerivationCounts _areaInternals = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/ocr/manga_ocr_folder_job.dart': <String, int>{
    r'ocrPageCacheFileName(pageNames[pageIndex])': 1,
  },
  'lib/src/diagnostics/previous_exit_log.dart': <String, int>{
    r'session_marker.json': 1,
    r'$_kExitReportStateFileName': 1,
    r'${AppPaths.metricKitDirectoryName}': 1,
  },
};

/// 平台的公共目录（不是 Fushi 的任何一个根）下的固定落点：Android 共享 `Documents` 里
/// 老包（`Hibiki`）与新包交接数据的中转目录 `Hibiki/migration`——两个包各自的沙盒互相
/// 看不见，只能约定一个公共位置；它不在数据根里，不参与数据根迁移 / 存储页统计。导出侧
/// 与导入侧各一处，是同一个约定。
const DerivationCounts _platformPublicDirectories = <String, Map<String, int>>{
  'lib/src/pages/implementations/migration_import_page.dart': <String, int>{
    r'Hibiki': 1,
  },
  'lib/src/pages/implementations/migration_page.dart': <String, int>{
    r'Hibiki': 1,
  },
};

/// `Directory.systemTemp` 下名字固定的目录 / 文件。它们与已登记的临时根区域同型，但取的
/// 是系统临时目录而不是登记的临时根（`AppPaths.tempRootDirectory`：macOS 上两者不是
/// 同一个目录，测试 / 隔离运行模式下后者落测试根），所以现在登记不上；要登记得先把取根
/// 改经 `AppPaths` / `enginePaths`（多数是同步调用点，要连带改成异步）。存储页不受影响：
/// 它们不在任何受管根里。
const DerivationCounts _systemTempFixedNames = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/media/music/host/music_stream_materializer.dart':
      <String, int>{r'fushi_music_streams': 1},
  '../packages/fushi_engine/lib/media/video/video_subtitle_source.dart':
      <String, int>{r'fushi_vsub_cache': 1},
  '../packages/fushi_engine/lib/sync/online_manga_host_reader.dart':
      <String, int>{r'fushi_interconnect_manga': 1},
  '../packages/fushi_engine/lib/utils/misc/atomic_text_file.dart':
      <String, int>{r'kAtomicWriteReplaceLockFileName': 1},
  'lib/src/lookup/global_lookup_log.dart': <String, int>{
    r'hibiki_glookup.log': 1,
  },
  'lib/src/media/audiobook/audiobook_subtitle_export_flow.dart': <String, int>{
    r'kAudiobookSubtitleShareStagingDirName': 1,
  },
  'lib/src/media/audiobook/tts/studio/audiobook_m4b_export_flow.dart':
      <String, int>{r'kTtsAudiobookShareStagingDirName': 1},
  'lib/src/media/links/theme_song/theme_song_detector.dart': <String, int>{
    r'fushi_theme_song': 1,
  },
  'lib/src/media/manga/audio/manga_audio_package_page.dart': <String, int>{
    r'fushi_manga_audio_share': 1,
  },
  'lib/src/media/manga/online/mokuro_moe_volume_downloader.dart': <String, int>{
    r'fushi_mokuro_moe': 1,
  },
  'lib/src/media/music/analysis/music_audio_analysis_service.dart':
      <String, int>{r'fushi_music_analysis': 1},
  'lib/src/media/music/metadata/music_scrape_service.dart': <String, int>{
    r'fushi_music_acoustid': 1,
  },
  'lib/src/media/nsfw/nsfw_card_image.dart': <String, int>{
    r'fushi_nsfw_card_images': 1,
  },
  'lib/src/media/source_library/source_scan_temp.dart': <String, int>{
    r'kSourceScanTempRootName': 1,
  },
  'lib/src/media/video/subtitle/remote_video_subtitle_service.dart':
      <String, int>{r'fushi_remote_subtitle_jobs': 1},
  'lib/src/media/video/video_graphic_subtitle_regions.dart': <String, int>{
    r'fushi_graphic_sub_regions': 1,
  },
  'lib/src/media/video/video_player_controller.dart': <String, int>{
    r'fushi_lua_subtitle_mirror': 1,
  },
  'lib/src/mining/gal_hook_session_controller.dart': <String, int>{
    r'fushi_gal_track_preview': 2,
  },
  'lib/src/mining/galgame_audio_source.dart': <String, int>{
    r'fushi_gal_voice': 1,
  },
  'lib/src/ocr/local_screen_ocr.dart': <String, int>{r'fushi_screen_ocr': 1},
  'lib/src/ops/ctl_game_routes.dart': <String, int>{r'fushi_cli': 1},
  'lib/src/pages/implementations/music/music_mv_page.dart': <String, int>{
    r'fushi_karaoke': 1,
  },
  'lib/src/pages/implementations/music/music_playlist_actions.dart':
      <String, int>{r'fushi_playlist_export': 1},
  'lib/src/updates/local_update_notifier.dart': <String, int>{
    r'fushi_notification_attachments': 1,
  },
  'lib/src/utils/misc/word_audio_cache.dart': <String, int>{
    r'fushi_word_audio': 1,
  },
};

/// 临时根 / 缓存根 / 系统临时目录下**一次性**的工作文件与目录（名字运行时拼：时间戳、
/// 序号、哈希、对端给的文件名），以及名字带 temp / tmp / cache 的形参——调用方传进来的
/// 是按任务建的工作目录或某个子系统自己的缓存目录，函数在里面放自己的条目。缓存根整根
/// 都是缓存（`StorageRootId.wholeRootIsCache`），这些条目不登记也按纯缓存算；新代码的
/// 一次性文件放 `AppPaths.scratchDirectory()`（fushi_scratch 区域），缓存目录从区域取并
/// 起它自己的名字。
const DerivationCounts _temporaryWorkFiles = <String, Map<String, int>>{
  '../packages/fushi_engine/lib/epub/epub_image_index_cache.dart':
      <String, int>{r"'$key.json'": 1},
  '../packages/fushi_engine/lib/media/audiobook/audiobookshelf/audiobookshelf_subtitle_book.dart':
      <String, int>{r"'abs_${itemId}_$safeName'": 1},
  '../packages/fushi_engine/lib/media/audiobook/standalone_subtitle_book.dart':
      <String, int>{
        r"'cues_to_epub_$uid.epub'": 1,
        r"'cues_to_epub_${uid}_rebuild.epub'": 1,
      },
  '../packages/fushi_engine/lib/media/metadata/image_download.dart':
      <String, int>{r"'fushi_scrape_${url.hashCode.toRadixString(16)}.img'": 1},
  '../packages/fushi_engine/lib/media/music/host/music_stream_materializer.dart':
      <String, int>{r"'$key.$ext'": 1},
  '../packages/fushi_engine/lib/media/video/subtitle/asr_proofread/subtitle_proofreader.dart':
      <String, int>{r"'${range.$1.toString().padLeft(5, '0')}.json'": 1},
  '../packages/fushi_engine/lib/media/video/video_subtitle_source.dart':
      <String, int>{
        r"'sub_$index${_ext(format)}'": 1,
        r"'sub_$streamIndex${subtitleExtensionForFormat(format)}'": 1,
        r"'sub_${track.streamIndex}${subtitleExtensionForFormat(format)}'": 1,
        r"'sub_${track.streamIndex}${_ext(fmt)}'": 1,
      },
  '../packages/fushi_engine/lib/srs/srs_media_sync.dart': <String, int>{
    r"'fushi_srs_media_${tag}_${DateTime.now().microsecondsSinceEpoch}_' '${rand.nextInt(1 << 30)}'":
        1,
  },
  '../packages/fushi_engine/lib/srs/sync2/srs_location_store.dart': <String, int>{
    r"'fushi_srs2_${DateTime.now().microsecondsSinceEpoch}_${_rand.nextInt(1 << 30)}'":
        1,
  },
  'lib/src/anki/ankimobile_repository.dart': <String, int>{
    r'fushi_word_audio_${DateTime.now().microsecondsSinceEpoch}.${data.extension}':
        1,
    r'$id-$sourceName': 1,
  },
  'lib/src/creator/enhancements/local_audio_enhancement.dart': <String, int>{
    r'word_audio_remote.$ext': 1,
  },
  'lib/src/media/audiobook/book_import_dialog.dart': <String, int>{
    r"'audio_cover_${DateTime.now().millisecondsSinceEpoch}.jpg'": 1,
  },
  'lib/src/media/manga/mihon/online_manga_reader_session.dart': <String, int>{
    r'_digest(bookKey)': 1,
  },
  'lib/src/media/music/analysis/music_audio_analysis_service.dart':
      <String, int>{r"'mana_${_tempTag}_$token.s16le'": 1},
  'lib/src/media/source_library/source_scan_temp.dart': <String, int>{
    r'name': 1,
    r"'$name$_lockSuffix'": 2,
  },
  'lib/src/media/video/remote_video_subtitle_refetch.dart': <String, int>{
    r'option.localFileName(video.id)': 1,
  },
  'lib/src/media/video/video_graphic_subtitle_regions.dart': <String, int>{
    r"'fushi_graphic_sub_track_${pid}_' '${DateTime.now().microsecondsSinceEpoch}_${_seq++}'":
        1,
    r"'$key.json'": 1,
  },
  'lib/src/media/video/video_thumbnail_preview_controller.dart': <String, int>{
    r'fushi_thumb_${identityHashCode(this)}_${_ffmpegSeq++}.jpg': 1,
  },
  'lib/src/mining/galgame_audio_encode.dart': <String, int>{
    r'gal_pcm_${pcm.length}': 1,
    r'gal_voice_${resourcePath.hashCode}': 1,
  },
  'lib/src/mining/immersion_capture_channel.dart': <String, int>{
    r'nf_clip_${clipBytes.length}': 1,
  },
  'lib/src/mining/immersion_mining_engine.dart': <String, int>{
    r'immersion_clip': 1,
    r'immersion_frame.${attempt.fileExtension}': 1,
    r'immersion_audio_host.aac': 1,
    r'immersion_audio_src': 1,
    r'immersion_audio.${immersionMiningAudioExtension()}': 2,
    r'immersion_audio_gain.${immersionMiningAudioExtension()}': 1,
    r'$name': 1,
  },
  'lib/src/pages/implementations/anki_settings_page.dart': <String, int>{
    r'anki_backup_import_${DateTime.now().microsecondsSinceEpoch}': 1,
  },
  'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart':
      <String, int>{
        r"'mine_snapshot_${DateTime.now().microsecondsSinceEpoch}.mkv'": 1,
      },
  'lib/src/media/video/cover_ui/video_frame_cover_picker.dart': <String, int>{
    r"'preview_$seq.jpg'": 1,
  },
  'lib/src/media/video/subtitle_embedded_fonts.dart': <String, int>{
    r"'font_${font.attachmentOrdinal}$ext'": 1,
  },
  'lib/src/sync/external_reader_import/external_reader_import_service.dart':
      <String, int>{r"'$bookIndex.epub'": 1},
  '../packages/fushi_engine/lib/asr/cloud_whisper_transcription_service.dart':
      <String, int>{
        r'window.s16le': 1,
        r'chunk.cacheName': 1,
        r'chunk.webm': 1,
      },
  'lib/src/pages/implementations/media_sources_view.dart': <String, int>{
    r'fileName': 1,
  },
  'lib/src/pages/implementations/reader_fushi/audiobook.part.dart':
      <String, int>{r"'audiobook_clip_$stamp'": 1},
  'lib/src/pages/implementations/video_fushi/advanced_mining.part.dart':
      <String, int>{
        r"'advanced_mining_${DateTime.now().microsecondsSinceEpoch}.mkv'": 1,
        r"'advanced_mining_frame_${DateTime.now().microsecondsSinceEpoch}.jpg'":
            1,
      },
  'lib/src/pages/implementations/video_fushi/clip_export.part.dart':
      <String, int>{r'name': 1, r'uniqueName': 1},
  'lib/src/pages/implementations/video_fushi/subtitle.part.dart': <String, int>{
    r"_remoteSubtitleTempFileName( info.id, track.fileName ?? 'embedded_${track.streamIndex}.srt', )":
        1,
    r"_remoteSubtitleTempFileName( '${info.id}_sec${track.streamIndex}', track.fileName ?? 'embedded_${track.streamIndex}.srt', )":
        1,
    r"_remoteSubtitleTempFileName( '${info.id}_sec$streamIndex', 'embedded_$streamIndex.srt', )":
        1,
    r"'fushi_remote_graphic_${safeId}_e${episodeIndex}_s${track.streamIndex}' '_${DateTime.now().microsecondsSinceEpoch}'":
        1,
  },
  'lib/src/pages/implementations/video_fushi_page.dart': <String, int>{
    r"_remoteSubtitleTempFileName( '${info.id}_emb$streamIndex', track?.fileName ?? 'embedded_$streamIndex.srt', )":
        1,
    r"_remoteSubtitleTempFileName('${info.id}_ep$index', fileName)": 1,
    r"_remoteSubtitleTempFileName( '${info.id}_ep${index}_sc', sidecar.fileName, )":
        1,
  },
  'lib/src/second_screen/second_screen_pipe.dart': <String, int>{r'$client': 1},
  'lib/src/sync/font_sync.dart': <String, int>{
    r"'font-sync-${DateTime.now().microsecondsSinceEpoch}'": 1,
  },
  'lib/src/sync/ftp_sync_backend.dart': <String, int>{r'$name': 1},
  'lib/src/sync/fushi_remote_lookup_client.dart': <String, int>{
    r"'$digest.$extension'": 1,
  },
  'lib/src/sync/obfuscating_sync_backend.dart': <String, int>{
    r'_registryLockName': 1,
  },
  'lib/src/sync/sync_compare_dialog.dart': <String, int>{
    r"'fushi-compare-audio-' '${DateTime.now().microsecondsSinceEpoch}.fushiaudio'":
        1,
    r"'fushi-compare-${DateTime.now().microsecondsSinceEpoch}.epub'": 1,
  },
  'lib/src/sync/sync_orchestrator.dart': <String, int>{
    r"'fushi_sync_$_tmpCounter$suffix'": 1,
    r"'fushi_sync_pull_$id$suffix'": 1,
    r"'fushi_remote_${DateTime.now().microsecondsSinceEpoch}.epub'": 1,
    r"'fushi_remote_audio_${DateTime.now().microsecondsSinceEpoch}.fushiaudio'":
        1,
  },
  'lib/src/sync/sync_settings_schema/backup.part.dart': <String, int>{
    r'filename': 1,
  },
  'lib/src/utils/misc/fushi_share.dart': <String, int>{r'name': 1},
  'lib/src/utils/misc/local_audio_db.dart': <String, int>{
    r'local_audio_$key$ext': 1,
    r'local_audio_$legacyKey$ext': 1,
  },
  'lib/src/utils/misc/log_exporter.dart': <String, int>{r'$fileName': 1},
  'lib/src/utils/misc/word_audio_cache.dart': <String, int>{r'$name': 1},
  'lib/src/web_browser/tab_view/web_browser_downloader.dart': <String, int>{
    r'fileName': 1,
    r"'$base ($i)$ext'": 1,
  },
};
