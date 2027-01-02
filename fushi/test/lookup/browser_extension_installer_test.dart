// tests-for-changes: tools/browser-extension/**

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/browser_extension_installer.dart';

void main() {
  test('under an isolated test root the extension never lands in the real '
      'app-support directory', () async {
    final Directory root = Directory.systemTemp.createTempSync('ext_root_');
    addTearDown(() => root.deleteSync(recursive: true));
    final Directory dir = await browserExtensionSupportRoot(
      environment: <String, String>{'FUSHI_TEST_ROOT': root.path},
    );
    expect(dir.path, startsWith(root.absolute.path));
  });

  group('browserExtensionsPageUrl', () {
    test('management page url of every supported Chromium browser', () {
      expect(
        browserExtensionsPageUrl(BrowserKind.chrome),
        'chrome://extensions',
      );
      expect(browserExtensionsPageUrl(BrowserKind.edge), 'edge://extensions');
      expect(browserExtensionsPageUrl(BrowserKind.brave), 'brave://extensions');
      expect(
        browserExtensionsPageUrl(BrowserKind.vivaldi),
        'vivaldi://extensions',
      );
      expect(browserExtensionsPageUrl(BrowserKind.opera), 'opera://extensions');
    });

    // 形状守卫：新增 BrowserKind 时，switch 穷尽性已保证「必须给出一个 URL」，
    // 这里再钉住「URL 长什么样」——不能返回空串、别的浏览器已占用的 scheme，
    // 或忘了 `://extensions` 后缀（引导页把这串原样给用户粘贴到地址栏）。
    test('every kind maps to a distinct <scheme>://extensions url', () {
      final Set<String> seen = <String>{};
      for (final BrowserKind kind in BrowserKind.values) {
        final String url = browserExtensionsPageUrl(kind);
        expect(url, endsWith('://extensions'), reason: '$kind 的扩展页 URL 形状不对');
        expect(url.split('://').first, isNotEmpty, reason: '$kind 缺 scheme');
        expect(seen.add(url), isTrue, reason: '$kind 的扩展页 URL 与其它浏览器重复');
      }
    });
  });

  // 漂移守卫（TODO-1000）：随 app 打包的 assets/browser_extension/ 必须与真源
  // tools/browser-extension/ 逐字节一致（排除 *.test.js 测试文件、scripts/ 构建工具与
  // README.md 文档）。改了扩展源却忘同步 bundle → 助手装出的是旧扩展；此守卫强制同步。
  // 重新同步：跑 `node tools/browser-extension/scripts/sync-mirrors.mjs`（同样的排除规则，
  // `--check` 只校验）。
  // scripts/（TODO-1267 的 generate-content-css.mjs + content-css-overlay.css + 同步脚本）是
  // **构建期工具**：manifest 不加载，与 *.test.js 同类不进发布 bundle。README.md 是开发文档，
  // 不进 bundle——否则内容指纹会随文档改动翻新，触发无意义的扩展自更新 reload。
  group('bundled extension matches source', () {
    final Directory srcDir = Directory('../tools/browser-extension');
    final Directory bundleDir = Directory('assets/browser_extension');

    test('source dir exists', () {
      expect(srcDir.existsSync(), isTrue, reason: 'missing ${srcDir.path}');
    });

    test('every loadable source file is bundled byte-identical', () {
      final List<FileSystemEntity> entities = srcDir
          .listSync(recursive: true)
          .whereType<File>()
          .toList();
      for (final FileSystemEntity e in entities) {
        final String rel = e.path
            .substring(srcDir.path.length)
            .replaceAll('\\', '/')
            .replaceFirst(RegExp(r'^/'), '');
        if (rel.endsWith('.test.js')) continue; // 测试文件不进 bundle
        if (rel.startsWith('scripts/')) continue; // 构建期生成器/overlay 不进 bundle
        if (rel == 'README.md') continue; // 开发文档不进 bundle（防指纹随文档翻新）
        final File bundled = File('${bundleDir.path}/$rel');
        expect(
          bundled.existsSync(),
          isTrue,
          reason: 'not bundled: $rel (run the re-sync copy)',
        );
        expect(
          bundled.readAsBytesSync(),
          (e as File).readAsBytesSync(),
          reason: 'bundle out of sync with source: $rel',
        );
      }
    });
  });

  // TODO-1087：自动配置注入函数。buildBrowserExtensionDefaultsJs 把 server 真值写成
  // 扩展的 fushi-defaults.js（self.FUSHI_DEFAULTS）。测注入结果字面正确 + 转义安全。
  group('buildBrowserExtensionDefaultsJs', () {
    test('emits host/port/token into self.FUSHI_DEFAULTS', () {
      final String js = buildBrowserExtensionDefaultsJs(
        const BrowserExtensionServerConfig(
          host: '127.0.0.1',
          port: 19633,
          token: 'abc123',
        ),
      );
      expect(js, contains('self.FUSHI_DEFAULTS'));
      expect(js, contains('host: "127.0.0.1"'));
      expect(js, contains('port: 19633'));
      expect(js, contains('token: "abc123"'));
    });

    test('json-encodes host/token so quotes cannot break out', () {
      final String js = buildBrowserExtensionDefaultsJs(
        const BrowserExtensionServerConfig(
          host: 'ho"st',
          port: 1,
          token: r'a"b\c',
        ),
      );
      // 双引号/反斜杠必须被 JSON 转义，不能裸出破坏 JS 语法。
      // 用 jsonEncode 计算期望，避免手工转义歧义：编码后不含裸引号越界。
      expect(js, contains('host: ${jsonEncode('ho"st')},'));
      expect(js, contains('token: ${jsonEncode(r'a"b\c')},'));
    });
  });

  // BUG-726：扩展内容指纹 + build 注入/解析。指纹是「app 升级 → 磁盘副本刷新 → 扩展自
  // reload」链路的身份真值：解压时写进 fushi-defaults.js（build），查词响应下发同一指纹
  //（extensionBuild），两侧一致 = 最新，不一致 = 扩展 reload 拉新。
  group('browser extension fingerprint (BUG-726)', () {
    test('deterministic over content, order-independent', () async {
      final Map<String, List<int>> a = <String, List<int>>{
        'background.js': <int>[1, 2, 3],
        'vendor/popup.js': <int>[4, 5],
      };
      final Map<String, List<int>> b = <String, List<int>>{
        'vendor/popup.js': <int>[4, 5],
        'background.js': <int>[1, 2, 3],
      };
      final String fpA = await computeBrowserExtensionFingerprint(a);
      expect(fpA, await computeBrowserExtensionFingerprint(b));
      expect(fpA, hasLength(16));
    });

    test('changes when any file content changes', () async {
      final Map<String, List<int>> a = <String, List<int>>{
        'background.js': <int>[1, 2, 3],
      };
      final Map<String, List<int>> b = <String, List<int>>{
        'background.js': <int>[1, 2, 4],
      };
      expect(
        await computeBrowserExtensionFingerprint(a),
        isNot(await computeBrowserExtensionFingerprint(b)),
      );
    });

    test('ignores fushi-defaults.js (rewritten on every extract)', () async {
      final Map<String, List<int>> a = <String, List<int>>{
        'background.js': <int>[1],
        'fushi-defaults.js': <int>[9, 9],
      };
      final Map<String, List<int>> b = <String, List<int>>{
        'background.js': <int>[1],
        'fushi-defaults.js': <int>[7],
      };
      expect(
        await computeBrowserExtensionFingerprint(a),
        await computeBrowserExtensionFingerprint(b),
      );
    });

    test('defaults js build key round-trips through parse', () {
      const BrowserExtensionServerConfig cfg = BrowserExtensionServerConfig(
        host: '127.0.0.1',
        port: 19633,
        token: 't',
      );
      final String withBuild = buildBrowserExtensionDefaultsJs(
        cfg,
        build: 'deadbeef01234567',
      );
      expect(parseBrowserExtensionBuild(withBuild), 'deadbeef01234567');
      // 不传 build（旧调用/占位）→ 不写键、解析回 null（与旧副本一致 → 触发刷新）。
      final String withoutBuild = buildBrowserExtensionDefaultsJs(cfg);
      expect(withoutBuild, isNot(contains('build:')));
      expect(parseBrowserExtensionBuild(withoutBuild), isNull);
    });

    // 改了密钥 / 端口后只重写 defaults（保留 build）：此前只在内容指纹变化时重写，
    // 改密钥后扩展永远拿着旧 token，状态卡一直报「API 密钥不匹配」。
    test(
      'rewriteBrowserExtensionDefaultsFile keeps build, swaps token/port',
      () async {
        final Directory dir = Directory.systemTemp.createTempSync(
          'fushi_ext_defaults_',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final File defaults = File('${dir.path}/fushi-defaults.js');
        await defaults.writeAsString(
          buildBrowserExtensionDefaultsJs(
            const BrowserExtensionServerConfig(
              host: '127.0.0.1',
              port: 19633,
              token: 'old',
            ),
            build: 'deadbeef01234567',
          ),
        );

        const BrowserExtensionServerConfig next = BrowserExtensionServerConfig(
          host: '127.0.0.1',
          port: 19700,
          token: 'new',
        );
        expect(
          await rewriteBrowserExtensionDefaultsFile(defaults, next),
          isTrue,
        );
        final String written = await defaults.readAsString();
        expect(
          written,
          buildBrowserExtensionDefaultsJs(next, build: 'deadbeef01234567'),
        );
        // 已一致：不再写（不碰 mtime，不扰动扩展）。
        expect(
          await rewriteBrowserExtensionDefaultsFile(defaults, next),
          isFalse,
        );
      },
    );

    test('prepareBundledBrowserExtension writes fingerprint into defaults', () {
      // 生产接线守卫（源码扫描）：解压时必须把指纹写进 fushi-defaults.js 的 build，
      // 否则启动刷新（refreshBundledBrowserExtensionIfStale）恒判陈旧、每次启动全量重写。
      final String src = File(
        'lib/src/lookup/browser_extension_installer.dart',
      ).readAsStringSync();
      expect(src, contains('build: await computeBrowserExtensionFingerprint('));
    });

    test(
      'Issue #6307：computeBrowserExtensionFingerprint 在后台 isolate 计算，结果与同步基线一致',
      () async {
        final Map<String, List<int>> assets = <String, List<int>>{
          'background.js': utf8.encode('console.log("fushi");' * 512),
          'vendor/popup.js': List<int>.generate(4096, (int i) => i & 0xff),
          'fushi-defaults.js': utf8.encode('ignored'),
        };

        debugBrowserExtensionFingerprintSyncCallsInCurrentIsolate = 0;
        final String expected = computeBrowserExtensionFingerprintSync(assets);
        expect(expected, hasLength(16));
        expect(
          debugBrowserExtensionFingerprintSyncCallsInCurrentIsolate,
          1,
          reason: '前提：在主 isolate 同步调用必递增主 isolate 计数',
        );

        debugBrowserExtensionFingerprintSyncCallsInCurrentIsolate = 0;
        final String actual = await computeBrowserExtensionFingerprint(assets);
        expect(actual, expected, reason: '后台 isolate 哈希结果必须与同步基线一致');
        expect(
          debugBrowserExtensionFingerprintSyncCallsInCurrentIsolate,
          0,
          reason:
              'computeBrowserExtensionFingerprint 不得在主线程 Isolate.current 做 SHA-256',
        );
      },
    );
  });

  // TODO-1087：扩展默认端口/主机守卫。打包扩展的 fushi-defaults.js 与 background.js
  // 的默认必须指向本机环回 + kFushiApiDefaultPort(19633)，否则「加载已解压」后默认连不上。
  group('bundled extension default connection', () {
    test('fushi-defaults.js defaults to 127.0.0.1:19633', () {
      final File defaults = File('assets/browser_extension/fushi-defaults.js');
      expect(
        defaults.existsSync(),
        isTrue,
        reason: 'missing bundled fushi-defaults.js',
      );
      final String src = defaults.readAsStringSync();
      expect(src, contains('self.FUSHI_DEFAULTS'));
      expect(src, contains("host: '127.0.0.1'"));
      expect(src, contains('port: 19633'));
    });

    test('background.js falls back to FUSHI_DEFAULTS (not port 0)', () {
      final File bg = File('assets/browser_extension/background.js');
      final String src = bg.readAsStringSync();
      // 必须 importScripts 默认文件 + cfg() 引用 FUSHI_DEFAULTS 作回落。
      // 不匹配闭合括号：TODO-1087 诊断特性后 importScripts 追加了
      // 'connection-diagnostics.js'（同一 importScripts 调用多参），
      // fushi-defaults.js 仍被导入，守卫只认「该文件被 importScripts」这个契约。
      expect(src, contains("importScripts('fushi-defaults.js'"));
      expect(src, contains('FUSHI_DEFAULTS'));
      // 不再无条件默认 port=0（那会导致默认连不上）。
      expect(src, isNot(contains('port = 0')));
    });
  });
}
