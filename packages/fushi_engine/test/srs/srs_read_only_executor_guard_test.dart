// srs.db 的写入只有一条路：内核命令。源码守卫，钉住这几件事：
//
// 1. 测试专用的原始通道（`SrsCore.debugExecRaw` / `debugSelectRaw` / `debugExecBatchRaw`：在写连接上执行任意语句）
//    只许出现在测试里。生产代码（各包的 lib / bin / tool）一处都不许调：发布构建的原生库不带它（cargo feature
//    `raw_sql`），调用报 `kSrsRawSqlAbsent`；而测试用的库带着，生产代码里的调用在测试里是绿的、到发布包里才失败。
// 1b. 原始通道只编进测试用的库：内核三处入口都在 `cfg(any(test, feature = "raw_sql"))` 之下、feature 不在 default 里；
//    workflow 与 action 里不出现 `raw_sql`（测试用的库由 host-test-libs 按登记表的 test_features 带上，并在产物上
//    核对确实带着：`host-test-checks` → verify_raw_sql.sh present）；verify_abi.sh 核对发布产物里没有它；
//    报错文案 Dart 与内核同文。
// 2. `ffsrs_store_exec` 只剩这条测试通道（mode 4 / 5）：srs.db 上的 Drift 执行器（mode 0–3、只读报错
//    `READ_ONLY`）已删，读只有内核读命令 `read` / `read_lib`（store/reads.rs）。
// 3. Dart 的改投影命令集合与内核新代分发器（`store/gen4/dispatch.rs`）的 `PROJECTING_OPS` 同一组（Dart 据此断言这些命令
//    在独占区里发、吸收回包里的投影变化）。内核那边另有测试核对它们都接了线、且覆盖每条走 `local_write` 的命令。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show kSrsRawSqlAbsent;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 仓库根（本测试在 packages/fushi_engine 下跑）。
const String _kRepoRoot = '../..';

/// 原始通道的三个入口。
final RegExp _kRawExec = RegExp(
  r'\b(debugExecRaw|debugSelectRaw|debugExecBatchRaw)\b',
);

/// 声明它们的文件（相对仓库根，正斜杠）。
const String _kDeclaredIn = 'packages/fushi_srs/lib/src/store/srs_core.dart';

/// 生产代码目录：各包与 app 的 lib / bin / tool。
List<Directory> _productionDirs() {
  final List<Directory> out = <Directory>[];
  final List<Directory> packages = <Directory>[
    Directory(p.join(_kRepoRoot, 'fushi')),
    ...Directory(
      p.join(_kRepoRoot, 'packages'),
    ).listSync().whereType<Directory>(),
  ];
  for (final Directory pkg in packages) {
    for (final String sub in const <String>['lib', 'bin', 'tool']) {
      final Directory d = Directory(p.join(pkg.path, sub));
      if (d.existsSync()) out.add(d);
    }
  }
  return out;
}

String _relative(String path) =>
    p.relative(path, from: _kRepoRoot).replaceAll(r'\', '/');

void main() {
  test('原始通道（debugExecRaw 等）只在测试里用：生产代码不调', () {
    final List<Directory> dirs = _productionDirs();
    // 扫描范围没有悄悄变空：至少覆盖 app、引擎、内核绑定、服务端的 lib。
    expect(
      <String>{for (final Directory d in dirs) _relative(d.path)},
      containsAll(<String>[
        'fushi/lib',
        'packages/fushi_engine/lib',
        'packages/fushi_srs/lib',
        'packages/fushi_server/lib',
      ]),
    );
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final Directory dir in dirs) {
      for (final File f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        scanned++;
        final String rel = _relative(f.path);
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          if (!_kRawExec.hasMatch(line)) continue;
          // 声明处与文档注释里的引用不算调用。
          if (line.trimLeft().startsWith('//')) continue;
          if (rel == _kDeclaredIn) continue;
          offenders.add('$rel:${i + 1}: ${line.trim()}');
        }
      }
    }
    expect(scanned, greaterThan(100));
    expect(offenders, isEmpty, reason: offenders.join('\n'));
    // 声明文件里确实有这三个入口（改名后这条守卫不会悄悄失效）。
    final String declared = File(
      p.join(_kRepoRoot, _kDeclaredIn),
    ).readAsStringSync();
    expect(
      <String>{
        for (final RegExpMatch m in _kRawExec.allMatches(declared)) m.group(1)!,
      },
      <String>{'debugExecRaw', 'debugSelectRaw', 'debugExecBatchRaw'},
    );
  });

  group('原始通道只编进测试用的库（cargo feature raw_sql）', () {
    String read(String rel) => File(
      p.join(_kRepoRoot, rel),
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('feature 不在 default 里；内核三处入口都在 cfg 门之下', () {
      final String cargo = read('native/fushi_fsrs/Cargo.toml');
      expect(cargo, contains('\nraw_sql = []\n'));
      final RegExpMatch? dflt = RegExp(
        r'^default\s*=\s*\[([^\]]*)\]',
        multiLine: true,
      ).firstMatch(cargo);
      expect(dflt?.group(1) ?? '', isNot(contains('raw_sql')));

      const String gate = '#[cfg(any(test, feature = "raw_sql"))]';
      final String mod = read('native/fushi_fsrs/src/store/mod.rs');
      for (final String f in const <String>[
        'pub fn exec_raw(',
        'pub fn exec_batch_raw(',
      ]) {
        final int at = mod.indexOf(f);
        expect(at, greaterThan(0), reason: f);
        final List<String> before = mod
            .substring(0, at)
            .trimRight()
            .split('\n');
        expect(before.last.trim(), gate, reason: '$f 前一行要是 cfg 门');
      }
      final String ffi = read('native/fushi_fsrs/src/store/ffi.rs');
      expect(
        ffi,
        contains(
          '#[cfg(not(any(test, feature = "raw_sql")))]\n'
          '            4 | 5 => return Err(crate::store::RAW_SQL_ABSENT.to_string()),',
        ),
      );
      expect(
        ffi,
        contains('$gate\nfn exec_batch_raw_entry('),
        reason: 'ffsrs_store_exec_batch 的执行体只在带 feature 的构建里',
      );
    });

    test('报错文案 Dart 与内核同文', () {
      final String mod = read('native/fushi_fsrs/src/store/mod.rs');
      final RegExpMatch? m = RegExp(
        r'pub const RAW_SQL_ABSENT: &str =\s*"([^"]+)";',
      ).firstMatch(mod);
      expect(m, isNotNull);
      expect(kSrsRawSqlAbsent, m!.group(1));
    });

    test('发布 / 随包的流水线不带它，产物核对接在 verify_abi.sh 上', () {
      // 流水线里一处都不写这个 feature 名：测试用的库由 .github/actions/host-test-libs 编，带哪些测试 feature
      // 取登记表 native/crates.json 的 test_features（经 `tool/native_crates.py build-env`），本机的
      // tool/native_libs.ps1 / tool/bootstrap.sh 读的是同一个字段。
      const String testLibsAction = '.github/actions/host-test-libs/action.yml';
      final List<String> offenders = <String>[];
      int scanned = 0;
      for (final String dir in const <String>[
        '.github/workflows',
        '.github/actions',
      ]) {
        for (final File f in Directory(
          p.join(_kRepoRoot, dir),
        ).listSync(recursive: true).whereType<File>()) {
          if (!f.path.endsWith('.yml') && !f.path.endsWith('.yaml')) continue;
          scanned++;
          if (f.readAsStringSync().contains('raw_sql')) {
            offenders.add(_relative(f.path));
          }
        }
      }
      expect(scanned, greaterThan(10));
      expect(offenders, isEmpty, reason: offenders.join('\n'));
      expect(
        read(testLibsAction),
        contains(
          r'tool/native_crates.py build-env "$crate" --with-id-audit-variant',
        ),
      );
      final Map<String, Object?> registry =
          jsonDecode(read('native/crates.json')) as Map<String, Object?>;
      final Map<String, Object?> fsrs = (registry['crates']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .singleWhere((Map<String, Object?> c) => c['name'] == 'fushi_fsrs');
      expect(fsrs['host_test_lib'], isTrue);
      expect('${fsrs['test_features']}'.split(','), contains('raw_sql'));
      // 测试库都核对真的带上了（不带的话几十个测试文件成片红，先给出明确原因）。三层，缺一层这条就红：
      // 1) action 备完库（自己编的 / 从 artifact 下载的都算）按登记表逐 feature 跑产物核对——登记表的
      //    test_features 含 raw_sql，所以核对的就是 verify_raw_sql.sh <库> present，普通那份与审计那份各一次
      //    （输出逐行钉在 tool/native_crates_test.py 与 fushi 的 native_crate_registry_guard_test.dart）；
      // 2) 核对脚本就是 verify_raw_sql.sh，认 present；
      // 3) 三个主机平台的构建脚本各自对每份产物核对（本机 bootstrap、dist worker 不经 action）。
      final String action = read(testLibsAction);
      expect(
        action,
        contains(
          r'checks="$("$PY" tool/native_crates.py host-test-checks "$PLATFORM" $SERVER_FLAG)"',
        ),
      );
      expect(action, contains(r'bash "$verify" "$lib" "$want"'));
      final String tool = read('tool/native_crates.py');
      expect(tool, contains('return f"{crate.dir}/verify_{feature}.sh"'));
      expect(
        tool,
        contains(
          'out.append((feature_verify_script(c, feature), plain, "present"))',
        ),
      );
      expect(
        tool,
        contains(
          'out.append((feature_verify_script(c, feature), loaded, "present"))',
        ),
      );
      final String verifyRaw = read('native/fushi_fsrs/verify_raw_sql.sh');
      expect(verifyRaw, contains('absent | present'));
      expect(verifyRaw, contains('raw exec must not leave a transaction open'));
      for (final String script in const <String>[
        'native/fushi_fsrs/build_linux_so.sh',
        'native/fushi_fsrs/build_macos_dylib.sh',
      ]) {
        final String text = read(script);
        expect(
          text,
          contains(
            r'case ",${FUSHI_FSRS_FEATURES:-}," in *,raw_sql,*) want_raw=present ;; esac',
          ),
          reason: script,
        );
        expect(
          RegExp(
            r'bash "\$SCRIPT_DIR/verify_raw_sql\.sh" "\$(1|out)" "\$want_raw"',
          ).hasMatch(text),
          isTrue,
          reason: '$script 对每份产物核对原始通道',
        );
      }
      final String ps1 = read('native/fushi_fsrs/build_windows_dll.ps1');
      expect(ps1, contains("-contains 'raw_sql'"), reason: 'Windows 脚本自己查');
      expect(ps1, contains('原始 SQL 通道核对失败'));
      expect(
        read('native/fushi_fsrs/verify_abi.sh'),
        contains(r'verify_raw_sql.sh" "$BIN" absent'),
      );
      expect(
        read('tool/linux/build_bundle.sh'),
        contains('FUSHI_RELEASE_NATIVE=1 bash tool/bootstrap.sh'),
      );
    });
  });

  test('ffsrs_store_exec 只剩测试通道：Drift 执行器的模式与只读报错都不在了', () {
    final String mod = File(
      p.join(_kRepoRoot, 'native/fushi_fsrs/src/store/mod.rs'),
    ).readAsStringSync();
    expect(mod, isNot(contains('pub const READ_ONLY')));
    final String ffi = File(
      p.join(_kRepoRoot, 'native/fushi_fsrs/src/store/ffi.rs'),
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final int from = ffi.indexOf('pub extern "C" fn ffsrs_store_exec(');
    expect(from, greaterThanOrEqualTo(0));
    final String body = ffi.substring(from, ffi.indexOf('\n}\n', from));
    // 模式分发只认 4 / 5。
    expect(RegExp(r'\b[0-3]\s*=>').hasMatch(body), isFalse, reason: body);
    expect(body, contains('4 => c.exec_raw('));
    expect(body, contains('5 => c.exec_raw('));
  });

  test('Dart 的改投影命令集合与内核 PROJECTING_OPS 同一组', () {
    final String src = File(
      p.join(_kRepoRoot, 'native/fushi_fsrs/src/store/gen4/dispatch.rs'),
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final int from = src.indexOf('pub const PROJECTING_OPS: &[&str] = &[');
    expect(from, greaterThanOrEqualTo(0));
    final String body = src.substring(from, src.indexOf('];', from));
    final Set<String> rust = <String>{
      for (final RegExpMatch m in RegExp(r'"([a-z_0-9]+)"').allMatches(body))
        m.group(1)!,
    };
    expect(rust, isNotEmpty);
    expect(SrsDbStore.kSrsSync2ProjectingOps, rust);
  });
}
