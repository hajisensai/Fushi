// 第一方原生库的唯一加载层：候选顺序、测试宿主判定、显式路径只试一个、ABI / 符号核对、
// 可选库与硬依赖的入口分流、按 isolate 缓存失败。
@TestOn('vm')
library;

import 'dart:io';

import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:fushi_ffi_view/native_library.dart';
import 'package:test/test.dart';

const NativeLibrarySpec _demo = NativeLibrarySpec.rust(
  name: 'fushi_demo_nonexistent',
  envVar: 'FUSHI_DEMO_NONEXISTENT_LIB',
  abiSymbol: 'fdemo_abi_version',
  abiVersion: 1,
);

const NativeLibrarySpec _optional = NativeLibrarySpec(
  name: 'fushi_demo_optional',
  envVar: 'FUSHI_DEMO_OPTIONAL_LIB',
  windows: 'fushi_demo_optional.dll',
  macos: 'libfushi_demo_optional.dylib',
  linux: 'libfushi_demo_optional.so',
  android: 'libfushi_demo_optional.so',
  required: false,
);

void main() {
  final String sep = Platform.pathSeparator;

  test('rust spec derives the cargo cdylib file names', () {
    expect(_demo.fileNameFor('windows'), 'fushi_demo_nonexistent.dll');
    expect(_demo.fileNameFor('macos'), 'libfushi_demo_nonexistent.dylib');
    expect(_demo.fileNameFor('linux'), 'libfushi_demo_nonexistent.so');
    expect(_demo.fileNameFor('android'), 'libfushi_demo_nonexistent.so');
  });

  test('candidate order: env, exe dir, bundles, bare name; never the cwd', () {
    final String exe = '${sep}app${sep}bin${sep}fushi_server';
    final List<String> c = NativeLibraryLoader.candidates(
      _demo,
      environment: <String, String>{'FUSHI_DEMO_NONEXISTENT_LIB': 'from-env'},
      executablePath: exe,
      currentDirectory: '${sep}somewhere',
    );
    final String name = _demo.fileName!;
    expect(c.first, 'from-env');
    expect(c[1], '${sep}app${sep}bin$sep$name');
    expect(
      c.where((String x) => x.endsWith('$sep..${sep}lib$sep$name')),
      hasLength(1),
    );
    expect(c.last, name);
    expect(c.where((String x) => x.startsWith('${sep}somewhere')), isEmpty);
  });

  test('only test hosts search the repository prebuilt directory', () {
    expect(NativeLibraryLoader.isTestHost('/sdk/bin/dart'), isTrue);
    expect(NativeLibraryLoader.isTestHost(r'C:\sdk\bin\dart.exe'), isTrue);
    // SDK 的 VM 本体（测试跑 kernel 快照的子进程，BUG-6218）。
    expect(NativeLibraryLoader.isTestHost('/sdk/bin/dartvm'), isTrue);
    expect(NativeLibraryLoader.isTestHost(r'C:\sdk\bin\dartvm.exe'), isTrue);
    expect(NativeLibraryLoader.isTestHost('/cache/flutter_tester'), isTrue);
    expect(NativeLibraryLoader.isTestHost(r'C:\app\fushi.exe'), isFalse);
    expect(
      NativeLibraryLoader.isTestHost('/opt/fushi/bin/fushi_server'),
      isFalse,
    );
  });

  test('test host finds the prebuilt but stops at the repository root', () {
    final String? platformDir = NativeLibraryLoader.prebuiltPlatformDir();
    if (platformDir == null) return;
    final Directory tmp = Directory.systemTemp.createTempSync('native_lib_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    // outer/native/<crate>/prebuilt/<p>/<name> 存在，但 outer/repo/.git 把向上查找截在 repo。
    final String name = _demo.fileName!;
    final File outerLib = File(
      '${tmp.path}${sep}native${sep}fushi_demo_nonexistent${sep}prebuilt'
      '$sep$platformDir$sep$name',
    )..createSync(recursive: true);
    final Directory repo = Directory('${tmp.path}${sep}repo')..createSync();
    File('${repo.path}$sep.git').writeAsStringSync('gitdir: elsewhere');
    final List<String> fromRepo = NativeLibraryLoader.candidates(
      _demo,
      environment: const <String, String>{},
      executablePath: '/sdk/bin/dart',
      currentDirectory: repo.path,
    );
    expect(fromRepo, isNot(contains(outerLib.path)));
    final List<String> fromOuter = NativeLibraryLoader.candidates(
      _demo,
      environment: const <String, String>{},
      executablePath: '/sdk/bin/dart',
      currentDirectory: tmp.path,
    );
    expect(fromOuter, contains(outerLib.path));
    final List<String> notTestHost = NativeLibraryLoader.candidates(
      _demo,
      environment: const <String, String>{},
      executablePath: '/opt/app/fushi',
      currentDirectory: tmp.path,
    );
    expect(notTestHost, isNot(contains(outerLib.path)));
  });

  test(
    'debug variant comes first only in debug builds and can be opted out',
    () {
      const NativeLibrarySpec audited = NativeLibrarySpec.rust(
        name: 'fushi_demo_audit',
        envVar: 'FUSHI_DEMO_AUDIT_LIB',
        abiSymbol: 'fdemo_abi_version',
        abiVersion: 1,
        debugVariant: NativeDebugVariant(
          dir: 'id_audit',
          optOutEnv: 'FUSHI_DEMO_AUDIT',
        ),
      );
      final String? platformDir = NativeLibraryLoader.prebuiltPlatformDir();
      if (platformDir == null) return;
      final Directory tmp = Directory.systemTemp.createTempSync('native_lib_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final File variant = File(
        '${tmp.path}${sep}native${sep}fushi_demo_audit${sep}prebuilt'
        '$sep$platformDir${sep}id_audit$sep${audited.fileName}',
      )..createSync(recursive: true);
      List<String> run({required bool debug, Map<String, String>? env}) =>
          NativeLibraryLoader.candidates(
            audited,
            environment: env ?? const <String, String>{},
            executablePath: '/sdk/bin/dart',
            currentDirectory: tmp.path,
            debugBuild: debug,
          );
      expect(run(debug: true).first, variant.path);
      expect(run(debug: false), isNot(contains(variant.path)));
      expect(
        run(debug: true, env: <String, String>{'FUSHI_DEMO_AUDIT': '0'}),
        isNot(contains(variant.path)),
      );
      expect(
        NativeLibraryLoader.isVariantPath(variant.path, audited.debugVariant!),
        isTrue,
      );
    },
  );

  test('an explicit path is the only candidate tried', () {
    expect(
      () => NativeLibraryLoader.load(
        _demo,
        libraryPath: '/definitely/not/here/fushi_demo',
      ),
      throwsA(
        isA<NativeLibraryUnavailableError>()
            .having(
              (NativeLibraryUnavailableError e) => e.library,
              'library',
              'fushi_demo_nonexistent',
            )
            .having(
              (NativeLibraryUnavailableError e) => e.attempts,
              'attempts',
              <String>['/definitely/not/here/fushi_demo: not found'],
            ),
      ),
    );
  });

  test('instance caches the failure per isolate', () {
    final Object first = _thrown(() => NativeLibraryLoader.instance(_demo));
    final Object second = _thrown(() => NativeLibraryLoader.instance(_demo));
    expect(first, isA<NativeLibraryUnavailableError>());
    expect(identical(first, second), isTrue);
  });

  test('tryLoad is only for optional libraries', () {
    expect(
      () => NativeLibraryLoader.tryLoad(_demo),
      throwsA(isA<ContractError>()),
    );
    expect(
      NativeLibraryLoader.tryLoad(_optional, libraryPath: '/nope/x.so'),
      isNull,
    );
  });
}

Object _thrown(void Function() body) {
  try {
    body();
  } on Object catch (e) {
    return e;
  }
  fail('expected a throw');
}
