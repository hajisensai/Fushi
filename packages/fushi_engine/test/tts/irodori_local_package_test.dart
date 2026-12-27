import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:fushi_engine/tts/local/irodori_local_engine.dart';
import 'package:fushi_engine/tts/local/irodori_local_package.dart';
import 'package:fushi_engine/tts/local/irodori_local_server.dart';
import 'package:fushi_engine/tts/local/local_service_process.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'tts_test_helpers.dart';

/// 立刻以 [code] 退出的假进程；[stdoutText] 进标准输出。
class _FakeProcess implements Process {
  _FakeProcess(int code, {String stdoutText = ''})
    : _out = Stream<List<int>>.value(utf8.encode(stdoutText)),
      _exit = Future<int>.value(code);

  final Stream<List<int>> _out;
  final Future<int> _exit;

  @override
  Stream<List<int>> get stdout => _out;
  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();
  @override
  IOSink get stdin => throw UnimplementedError();
  @override
  int get pid => 1;
  @override
  Future<int> get exitCode => _exit;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

List<int> _zip(Map<String, String> files) {
  final Archive archive = Archive();
  files.forEach((String name, String content) {
    final List<int> bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return ZipEncoder().encode(archive)!;
}

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

/// 一份全部指向假文件的小清单（结构与正式清单一致）。
class _Fixture {
  _Fixture() {
    uvZip = _zip(<String, String>{'uv.exe': 'uv', 'uvx.exe': 'uvx'});
    serverZip = _zip(<String, String>{
      'Irodori-TTS-Server-abc/pyproject.toml': '[project]',
      'Irodori-TTS-Server-abc/uv.lock': 'lock',
    });
    depZip = _zip(<String, String>{'dep-def/setup.py': 'setup()'});
    modelBytes = utf8.encode('model weights');
    tokenizerBytes = utf8.encode('{}');
    codecBytes = utf8.encode('codec');
    final IrodoriModelRepo model = IrodoriModelRepo(
      repo: 'Aratako/M',
      revision: 'r1',
      files: <IrodoriPinnedFile>[
        IrodoriPinnedFile(
          path: 'model.safetensors',
          size: modelBytes.length,
          sha256: _sha(modelBytes),
        ),
        IrodoriPinnedFile(
          path: 'tokenizer/tokenizer.json',
          size: tokenizerBytes.length,
          sha256: _sha(tokenizerBytes),
        ),
      ],
    );
    final IrodoriModelRepo codec = IrodoriModelRepo(
      repo: 'Aratako/C',
      revision: 'r2',
      files: <IrodoriPinnedFile>[
        IrodoriPinnedFile(
          path: 'weights.pth',
          size: codecBytes.length,
          sha256: _sha(codecBytes),
        ),
      ],
    );
    final IrodoriSourceArchive dep = IrodoriSourceArchive(
      repo: 'o/dep',
      commit: 'def',
      dirName: 'dep',
      size: depZip.length,
      sha256: _sha(depZip),
      lockedRequirement: 'dep @ git+https://github.com/o/dep@def',
    );
    manifest = IrodoriManifest(
      generation: IrodoriServerModelVersion.v4,
      environmentSubdir: '',
      pythonVersion: '3.10',
      pythonRelease: '3.10.21',
      server: IrodoriSourceArchive(
        repo: 'Aratako/Irodori-TTS-Server',
        commit: 'abc',
        dirName: 'server',
        size: serverZip.length,
        sha256: _sha(serverZip),
      ),
      dependencies: <IrodoriSourceArchive>[dep],
      models: <IrodoriModelChoice, IrodoriModelRepo>{
        IrodoriModelChoice.small: model,
        IrodoriModelChoice.smallMeanFlow: model,
        IrodoriModelChoice.large: model,
      },
      codec: codec,
    );
    v5 = IrodoriManifest(
      generation: IrodoriServerModelVersion.v5,
      environmentSubdir: 'v5',
      pythonVersion: '3.12',
      pythonRelease: '3.12.14',
      server: IrodoriSourceArchive(
        repo: 'Aratako/Irodori-TTS-Server',
        commit: 'abc5',
        dirName: 'server',
        size: serverZip.length,
        sha256: _sha(serverZip),
      ),
      dependencies: <IrodoriSourceArchive>[dep],
      models: <IrodoriModelChoice, IrodoriModelRepo>{
        IrodoriModelChoice.v5Small: IrodoriModelRepo(
          repo: 'Aratako/M5',
          revision: 'r5',
          files: model.files,
        ),
      },
      codec: codec,
    );
    catalog = IrodoriCatalog(
      uv: IrodoriUvRelease(
        version: '9.9.9',
        assets: <String, IrodoriUvAsset>{
          'windows_x64': IrodoriUvAsset(
            name: 'uv-win.zip',
            size: uvZip.length,
            sha256: _sha(uvZip),
          ),
        },
      ),
      generations: <IrodoriServerModelVersion, IrodoriManifest>{
        IrodoriServerModelVersion.v4: manifest,
        IrodoriServerModelVersion.v5: v5,
      },
    );
  }

  late final List<int> uvZip;
  late final List<int> serverZip;
  late final List<int> depZip;
  late final List<int> modelBytes;
  late final List<int> tokenizerBytes;
  late final List<int> codecBytes;
  late final IrodoriManifest manifest;
  late final IrodoriManifest v5;
  late final IrodoriCatalog catalog;
  final List<Uri> requested = <Uri>[];

  /// 改坏这个 URL 路径的返回（测试 sha256 不符）。
  String? corruptPath;

  List<int> bodyFor(Uri uri) {
    final String path = uri.path;
    if (path.endsWith('uv-win.zip')) return uvZip;
    if (path.contains('Irodori-TTS-Server')) return serverZip;
    if (path.contains('o/dep')) return depZip;
    if (path.endsWith('model.safetensors')) return modelBytes;
    if (path.endsWith('tokenizer.json')) return tokenizerBytes;
    if (path.endsWith('weights.pth')) return codecBytes;
    throw StateError('unexpected $uri');
  }

  Future<ResumableDownloadResponse> open(
    Uri uri,
    Map<String, String> headers,
  ) async {
    requested.add(uri);
    List<int> body = bodyFor(uri);
    if (corruptPath != null && uri.path.endsWith(corruptPath!)) {
      body = List<int>.filled(body.length, 0);
    }
    return ResumableDownloadResponse.bytes(statusCode: 200, body: body);
  }
}

/// 导出的锁定清单片段（与上游 `uv export --emit-index-url` 同形）。
const String _exported = '''
# This file was autogenerated by uv via the following command:
--index-url https://pypi.org/simple
--extra-index-url https://download.pytorch.org/whl/cpu
--extra-index-url https://download.pytorch.org/whl/cu128
--extra-index-url https://download.pytorch.org/whl/rocm7.1
dep @ git+https://github.com/o/dep@def
torch==2.10.0+cu128 ; sys_platform == 'linux' or sys_platform == 'win32' \\
    --hash=sha256:aaaa
''';

/// 假装 uv 建好了 [layout] 那一代的 `.venv`：解释器 + `pyvenv.cfg`，home 默认指向
/// 受管 Python 目录下一个真实目录（[home] 可换成别的，比如经链接的路径）。
void _fakeVenv(IrodoriInstallLayout layout, {String? home}) {
  final String base =
      home ?? p.join(layout.pythonDir, 'cpython-3.12.14-windows-x86_64-none');
  if (home == null) Directory(base).createSync(recursive: true);
  File(layout.venvPython)
    ..createSync(recursive: true)
    ..writeAsStringSync('');
  File(
    p.join(layout.venvDir, 'pyvenv.cfg'),
  ).writeAsStringSync('home = $base\nimplementation = CPython\n');
}

/// 在 [layout] 的受管 Python 目录里做出 uv 那种「次版本 → 补丁目录」的目录链接，
/// 返回链接路径（Windows 上 `Link` 建的是 junction / 目录符号链接，`isLinkSync` 都认）。
///
/// [reachable] 为假时补丁目录里没有解释器：经链接打不开它，等同于开了 RedirectionGuard
/// 的进程看到的样子（真开缓解的进程见 fushi/test 的 `irodori_redirection_guard_test`）。
String _minorLink(IrodoriInstallLayout layout, {bool reachable = false}) {
  final Directory target = Directory(
    p.join(layout.pythonDir, 'cpython-3.12.14-windows-x86_64-none'),
  )..createSync(recursive: true);
  final String link = p.join(
    layout.pythonDir,
    'cpython-3.12-windows-x86_64-none',
  );
  Link(link).createSync(target.path);
  if (reachable) File(p.join(target.path, 'python.exe')).writeAsStringSync('');
  return link;
}

void main() {
  group('锁定清单改写', () {
    const Map<String, String> sources = <String, String>{
      'dep @ git+https://github.com/o/dep@def': r'C:\x\src\dep',
    };

    test('git 依赖换成本地目录、只留所选后端的 PyTorch 源、末尾加服务本体', () {
      final String out = rewriteIrodoriRequirements(
        _exported,
        localSources: sources,
        backend: IrodoriTorchBackend.cu128,
        isMacOS: false,
        serverDir: r'C:\x\src\server',
        windowsPaths: true,
      );
      expect(out, contains('dep @ file:///C:/x/src/dep\n'));
      expect(out, isNot(contains('git+')));
      expect(
        out,
        contains('--extra-index-url https://download.pytorch.org/whl/cu128'),
      );
      expect(out, isNot(contains('whl/cpu')));
      expect(out, isNot(contains('rocm7.1')));
      expect(out, contains('--index-url https://pypi.org/simple'));
      // 哈希续行原样保留。
      expect(out, contains('    --hash=sha256:aaaa'));
      expect(
        out.trim().split('\n').last,
        'irodori-tts-server @ file:///C:/x/src/server',
      );
    });

    test('macOS：cpu extra 走 PyPI，一个 PyTorch 源都不留', () {
      final String out = rewriteIrodoriRequirements(
        _exported,
        localSources: const <String, String>{
          'dep @ git+https://github.com/o/dep@def': '/x/src/dep',
        },
        backend: IrodoriTorchBackend.cpu,
        isMacOS: true,
        serverDir: '/x/src/server',
        windowsPaths: false,
      );
      expect(out, isNot(contains('--extra-index-url')));
      expect(out, contains('dep @ file:///x/src/dep'));
    });

    test('锁文件里缺了钉死的 git 依赖、或多出别的 git 依赖：拒绝', () {
      expect(
        () => rewriteIrodoriRequirements(
          'torch==2.10.0\n',
          localSources: sources,
          backend: IrodoriTorchBackend.cpu,
          isMacOS: false,
          serverDir: '/s',
          windowsPaths: false,
        ),
        throwsFormatException,
      );
      expect(
        () => rewriteIrodoriRequirements(
          '$_exported\nother @ git+https://example.com/x@1\n',
          localSources: sources,
          backend: IrodoriTorchBackend.cpu,
          isMacOS: false,
          serverDir: '/s',
          windowsPaths: false,
        ),
        throwsFormatException,
      );
    });
  });

  group('清单与平台', () {
    test('正式清单：钉住 sha256、上游锁文件及 v4 批量推理源码版本', () {
      const IrodoriCatalog c = kIrodoriCatalog;
      final RegExp hex = RegExp(r'^[0-9a-f]{64}$');
      for (final IrodoriUvAsset a in c.uv.assets.values) {
        expect(a.sha256, matches(hex), reason: a.name);
      }
      for (final IrodoriManifest m in c.generations.values) {
        for (final IrodoriSourceArchive a in <IrodoriSourceArchive>[
          m.server,
          ...m.dependencies,
        ]) {
          expect(a.sha256, matches(hex), reason: a.repo);
          expect(a.commit, hasLength(40), reason: a.repo);
        }
        for (final IrodoriSourceArchive d in m.dependencies) {
          if (m == kIrodoriV4Manifest && d.dirName == 'irodori-tts') {
            expect(d.commit, 'd03a5670400efbc1c41f029a9952ef55a8767b2e');
            expect(
              d.lockedRequirement,
              endsWith('@89f9d8fbd4d51ea019867ee1197725ede1df13c5'),
            );
          } else {
            expect(d.lockedRequirement, endsWith('@${d.commit}'));
          }
        }
        for (final IrodoriModelRepo r in <IrodoriModelRepo>[
          ...m.models.values,
          m.codec,
        ]) {
          expect(r.revision, hasLength(40), reason: r.repo);
          for (final IrodoriPinnedFile f in r.files) {
            expect(f.sha256, matches(hex), reason: '${r.repo}/${f.path}');
          }
        }
      }
    });

    test('每个模型都恰好在它那一代的清单里', () {
      for (final IrodoriModelChoice choice in IrodoriModelChoice.values) {
        final IrodoriManifest? m = kIrodoriCatalog.manifestFor(choice);
        expect(m, isNotNull, reason: choice.name);
        expect(m!.generation, choice.generation, reason: choice.name);
        expect(m.models.keys, contains(choice));
      }
      for (final MapEntry<IrodoriServerModelVersion, IrodoriManifest> e
          in kIrodoriCatalog.generations.entries) {
        expect(e.value.generation, e.key);
        for (final IrodoriModelChoice choice in e.value.models.keys) {
          expect(choice.generation, e.key, reason: choice.name);
        }
      }
    });

    test('两代环境目录互不重叠；共用的模型目录里同名仓库必是同一 revision', () {
      final List<IrodoriManifest> gens = kIrodoriCatalog.generations.values
          .toList();
      expect(
        gens.map((IrodoriManifest m) => m.environmentSubdir).toSet(),
        hasLength(gens.length),
      );
      final Map<String, String> revisionByDir = <String, String>{};
      for (final IrodoriManifest m in gens) {
        for (final IrodoriModelRepo r in <IrodoriModelRepo>[
          ...m.models.values,
          m.codec,
        ]) {
          final String seen = revisionByDir.putIfAbsent(
            r.dirName,
            () => r.revision,
          );
          expect(seen, r.revision, reason: r.dirName);
        }
      }
      // 编解码器两代共用同一份文件。
      expect(
        kIrodoriV5Manifest.codec.revision,
        kIrodoriV4Manifest.codec.revision,
      );
    });

    test('v4 批量推理升级环境指纹，旧版安装目录与权重路径不变', () {
      expect(
        kIrodoriCatalog.environmentRevision(kIrodoriV4Manifest),
        '0.12.21|3.10|61012c760f22f7b4a6c21c5c5f8f9e148120b6f9|'
        'd03a5670400efbc1c41f029a9952ef55a8767b2e|'
        '414c20785fc3a28373073ea8ef7a1316eeeaca6e|'
        'd46d7d0893a583d8968ab3a6626e2289faec9152',
      );
      expect(kIrodoriV4Manifest.environmentSubdir, isEmpty);
      final IrodoriInstallLayout v4 = IrodoriInstallLayout(
        '/x/fushi-irodori-tts',
        environment: kIrodoriV4Manifest,
        windows: false,
      );
      expect(
        v4.stateFile,
        p.join('/x/fushi-irodori-tts', 'fushi_irodori_state.json'),
      );
      expect(v4.serverDir, p.join('/x/fushi-irodori-tts', 'src', 'server'));
      expect(
        v4.requirements,
        p.join('/x/fushi-irodori-tts', 'requirements.txt'),
      );
      expect(v4.downloadsDir, p.join('/x/fushi-irodori-tts', 'downloads'));
    });

    test('v5 环境：独立目录、Python 3.12、钉 v5 服务端与 irodori-tts', () {
      const IrodoriManifest m = kIrodoriV5Manifest;
      expect(m.pythonVersion, '3.12');
      expect(m.server.commit, startsWith('28e96954b9'));
      expect(
        m.dependencies
            .firstWhere((IrodoriSourceArchive d) => d.dirName == 'irodori-tts')
            .commit,
        startsWith('8761685dfc'),
      );
      expect(m.models.keys, <IrodoriModelChoice>[IrodoriModelChoice.v5Small]);
      expect(
        kIrodoriCatalog.environmentRevision(m),
        isNot(kIrodoriCatalog.environmentRevision(kIrodoriV4Manifest)),
      );
      final IrodoriInstallLayout v4 = IrodoriInstallLayout(
        '/x/fushi-irodori-tts',
        environment: kIrodoriV4Manifest,
        windows: false,
      );
      final IrodoriInstallLayout v5 = v4.withEnvironment(m);
      expect(v5.environmentDir, p.join('/x/fushi-irodori-tts', 'v5'));
      expect(v5.venvPython, isNot(v4.venvPython));
      expect(v5.stateFile, isNot(v4.stateFile));
      expect(v5.downloadsDir, isNot(v4.downloadsDir));
      // 共用的部分是同一处。
      expect(v5.uvExecutable, v4.uvExecutable);
      expect(v5.cacheDir, v4.cacheDir);
      expect(v5.pythonDir, v4.pythonDir);
      expect(v5.voicesDir, v4.voicesDir);
      expect(v5.modelsDir, v4.modelsDir);
      expect(
        v5.modelFile(m.codec, m.codec.files.single),
        v4.modelFile(
          kIrodoriV4Manifest.codec,
          kIrodoriV4Manifest.codec.files.single,
        ),
      );
    });

    test('CLI 名字：每个模型一个、互不相同、别名解析回自己', () {
      final List<String> names = IrodoriModelChoice.values
          .map((IrodoriModelChoice m) => m.cliName)
          .toList();
      expect(names.toSet(), hasLength(names.length));
      for (final IrodoriModelChoice m in IrodoriModelChoice.values) {
        expect(IrodoriModelChoice.parseCliName(m.cliName), m);
        expect(IrodoriModelChoice.parseCliName(m.cliName.toUpperCase()), m);
      }
      expect(
        IrodoriModelChoice.parseCliName('v4.1-small-mf'),
        IrodoriModelChoice.smallMeanFlow,
      );
      expect(IrodoriModelChoice.parseCliName('v5'), IrodoriModelChoice.v5Small);
      expect(IrodoriModelChoice.parseCliName('xl'), isNull);
    });

    test('模型地址按所选源拼、钉 revision', () {
      final IrodoriModelRepo r = kIrodoriCatalog.modelRepo(
        IrodoriModelChoice.small,
      )!;
      expect(
        r.url(IrodoriDownloadSource.hfMirror, r.files.first).toString(),
        'https://hf-mirror.com/Aratako/Irodori-TTS-v4.1-Small/resolve/'
        '${r.revision}/model.safetensors',
      );
      final IrodoriModelRepo v5 = kIrodoriCatalog.modelRepo(
        IrodoriModelChoice.v5Small,
      )!;
      expect(
        v5.url(IrodoriDownloadSource.huggingFace, v5.files.first).toString(),
        'https://huggingface.co/Aratako/Irodori-TTS-v5-Small/resolve/'
        '${v5.revision}/model.safetensors',
      );
    });

    test('后端默认：N 卡 → cu128，否则 cpu；macOS 恒 cpu、不给 cu128', () {
      expect(
        irodoriBackendFor(nvidiaGpu: 'RTX 4070', isMacOS: false),
        IrodoriTorchBackend.cu128,
      );
      expect(
        irodoriBackendFor(nvidiaGpu: null, isMacOS: false),
        IrodoriTorchBackend.cpu,
      );
      expect(
        irodoriBackendFor(nvidiaGpu: 'x', isMacOS: true),
        IrodoriTorchBackend.cpu,
      );
      expect(
        irodoriBackendsFor(isMacOS: true, isLinux: false),
        <IrodoriTorchBackend>[IrodoriTorchBackend.cpu],
      );
      expect(
        irodoriBackendsFor(isMacOS: false, isLinux: false),
        isNot(contains(IrodoriTorchBackend.rocm)),
      );
    });

    test('父进程里改 uv / Python 行为的变量不带给安装命令', () {
      expect(irodoriInheritedEnvBlocked('UV_INDEX_URL'), isTrue);
      expect(irodoriInheritedEnvBlocked('VIRTUAL_ENV'), isTrue);
      expect(irodoriInheritedEnvBlocked('PYTHONPATH'), isTrue);
      expect(irodoriInheritedEnvBlocked('PATH'), isFalse);
      expect(irodoriInheritedEnvBlocked('HTTPS_PROXY'), isFalse);
    });
  });

  group('安装器', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('irodori_install_'));
    tearDown(() => dir.deleteSync(recursive: true));

    IrodoriInstaller installerFor(
      _Fixture f,
      List<List<String>> commands, {
      int failExitOn = -1,
      Map<String, String>? lastEnv,
    }) => IrodoriInstaller(
      httpClientFactory: () => HttpClient(),
      catalog: f.catalog,
      open: f.open,
      platformKey: 'windows_x64',
      isMacOS: false,
      windowsPaths: true,
      childProxyEnvironment: () async => <String, String>{
        'HTTPS_PROXY': 'http://127.0.0.1:1',
      },
      spawn:
          (
            String exe,
            List<String> args, {
            required String workingDirectory,
            required Map<String, String> environment,
          }) async {
            commands.add(args);
            lastEnv
              ?..clear()
              ..addAll(environment);
            if (commands.length - 1 == failExitOn) {
              return _FakeProcess(2, stdoutText: 'error: boom');
            }
            if (args.first == 'export') {
              final int at = args.indexOf('--output-file');
              File(args[at + 1]).writeAsStringSync(_exported);
            } else if (args.first == 'venv') {
              // `uv venv <venvDir>`：建出那一代的解释器与 pyvenv.cfg（home 指补丁
              // 目录，与 `--python <补丁版本>` 时 uv 的产物同形）。
              final String base = p.join(p.dirname(args[1]), '_base_python');
              Directory(base).createSync(recursive: true);
              File(p.join(args[1], 'Scripts', 'python.exe'))
                ..createSync(recursive: true)
                ..writeAsStringSync('');
              File(
                p.join(args[1], 'pyvenv.cfg'),
              ).writeAsStringSync('home = $base\n');
            }
            return _FakeProcess(0, stdoutText: 'ok ${args.first}');
          },
    );

    test('uv → 源码 → Python → 锁定依赖 → 模型；重装只补缺的', () async {
      final _Fixture f = _Fixture();
      final List<List<String>> commands = <List<String>>[];
      final Map<String, String> env = <String, String>{};
      final IrodoriInstaller installer = installerFor(
        f,
        commands,
        lastEnv: env,
      );
      final String root = irodoriPackageDir(dir.path);
      final bool ok = await installer.install(
        root: root,
        backend: IrodoriTorchBackend.cu128,
        model: IrodoriModelChoice.small,
        source: IrodoriDownloadSource.huggingFace,
      );
      expect(installer.detail, isNull);
      expect(ok, isTrue);
      expect(installer.step, IrodoriInstallStep.done);

      final IrodoriInstallLayout layout = IrodoriInstallLayout(
        root,
        environment: f.manifest,
        windows: true,
      );
      expect(File(layout.uvExecutable).readAsStringSync(), 'uv');
      // GitHub zip 的顶层目录被去掉。
      expect(
        File(p.join(layout.serverDir, 'pyproject.toml')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(layout.srcDir, 'dep', 'setup.py')).existsSync(),
        isTrue,
      );
      expect(commands.map((List<String> c) => c.first).toList(), <String>[
        'python',
        'export',
        'venv',
        'pip',
      ]);
      expect(commands[0], containsAll(<String>['--no-bin', '--no-registry']));
      // 解释器按补丁版本要（BUG-6366：只写次版本时 `.venv` 经 uv 的次版本 junction
      // 找解释器）。
      expect(commands[0], contains(f.manifest.pythonRelease));
      expect(commands[0], isNot(contains(f.manifest.pythonVersion)));
      expect(
        commands[2].sublist(commands[2].indexOf('--python')),
        containsAllInOrder(<String>['--python', f.manifest.pythonRelease]),
      );
      expect(
        commands[1],
        containsAll(<String>['--frozen', '--extra', 'cu128']),
      );
      expect(commands[2], contains('--managed-python'));
      expect(commands[3], containsAll(<String>['unsafe-best-match', 'sync']));
      // 缓存 / Python 都钉在专属目录；代理经 app 中继。
      expect(env['UV_CACHE_DIR'], layout.cacheDir);
      expect(env['UV_PYTHON_INSTALL_DIR'], layout.pythonDir);
      expect(env['HTTPS_PROXY'], 'http://127.0.0.1:1');
      expect(env.keys.where((String k) => k.startsWith('UV_INDEX')), isEmpty);
      final String req = File(layout.requirements).readAsStringSync();
      expect(req, isNot(contains('git+')));
      expect(req, contains('irodori-tts-server @ file:///'));
      final IrodoriModelRepo model =
          f.manifest.models[IrodoriModelChoice.small]!;
      expect(layout.hasModel(model), isTrue);
      expect(layout.hasModel(f.manifest.codec), isTrue);
      expect(layout.readState()!.backend, IrodoriTorchBackend.cu128);
      expect(Directory(layout.downloadsDir).existsSync(), isFalse);

      // 再装一次：环境指纹与后端都对、模型齐 → 不下载也不跑命令。
      commands.clear();
      f.requested.clear();
      expect(
        await installer.install(
          root: root,
          backend: IrodoriTorchBackend.cu128,
          model: IrodoriModelChoice.small,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isTrue,
      );
      expect(commands, isEmpty);
      expect(f.requested, isEmpty);

      // 换后端：源码已在（commit 对），只重装环境。
      expect(
        await installer.install(
          root: root,
          backend: IrodoriTorchBackend.cpu,
          model: IrodoriModelChoice.small,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isTrue,
      );
      expect(f.requested, isEmpty);
      expect(commands[1], contains('cpu'));
    });

    test('已装环境经次版本链接找解释器（BUG-6366）：再装一次只重建环境，不重下', () async {
      final _Fixture f = _Fixture();
      final List<List<String>> commands = <List<String>>[];
      final IrodoriInstaller installer = installerFor(f, commands);
      final String root = irodoriPackageDir(dir.path);
      Future<bool> install() => installer.install(
        root: root,
        backend: IrodoriTorchBackend.cpu,
        model: IrodoriModelChoice.small,
        source: IrodoriDownloadSource.huggingFace,
      );
      expect(await install(), isTrue);
      final IrodoriInstallLayout layout = IrodoriInstallLayout(
        root,
        environment: f.manifest,
        windows: true,
      );
      expect(layout.environmentIssue(f.catalog), isNull);
      // 旧版装法：`.venv` 的 home 指 uv 的次版本 junction。
      _fakeVenv(layout, home: _minorLink(layout));
      expect(
        layout.environmentIssue(f.catalog),
        IrodoriEnvironmentIssue.linkedInterpreter,
      );
      commands.clear();
      f.requested.clear();
      expect(await install(), isTrue);
      expect(commands.map((List<String> c) => c.first).toList(), <String>[
        'python',
        'export',
        'venv',
        'pip',
      ]);
      expect(commands[2], contains('--clear'));
      expect(f.requested, isEmpty, reason: '源码、模型都在，只重建环境');
      expect(layout.environmentIssue(f.catalog), isNull);
    });

    test('选 v5：另装一套 v5 环境，uv / 编解码器复用，v4 环境不动', () async {
      final _Fixture f = _Fixture();
      final List<List<String>> commands = <List<String>>[];
      final IrodoriInstaller installer = installerFor(f, commands);
      final String root = irodoriPackageDir(dir.path);
      expect(
        await installer.install(
          root: root,
          backend: IrodoriTorchBackend.cpu,
          model: IrodoriModelChoice.small,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isTrue,
      );
      final IrodoriInstallLayout v4 = IrodoriInstallLayout(
        root,
        environment: f.manifest,
        windows: true,
      );
      final String v4State = File(v4.stateFile).readAsStringSync();
      final String v4Requirements = File(v4.requirements).readAsStringSync();

      commands.clear();
      f.requested.clear();
      expect(
        await installer.install(
          root: root,
          backend: IrodoriTorchBackend.cpu,
          model: IrodoriModelChoice.v5Small,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isTrue,
      );
      expect(installer.detail, isNull);
      final IrodoriInstallLayout v5 = v4.withEnvironment(f.v5);
      // uv 与编解码器已在：只下 v5 的源码与模型。
      final List<String> paths = f.requested.map((Uri u) => u.path).toList();
      expect(paths.where((String u) => u.endsWith('uv-win.zip')), isEmpty);
      expect(paths.where((String u) => u.endsWith('weights.pth')), isEmpty);
      expect(paths.any((String u) => u.contains('/abc5')), isTrue);
      expect(paths.any((String u) => u.contains('Aratako/M5/')), isTrue);
      // 本代钉死的 Python 补丁版本（不经 uv 的次版本 junction，BUG-6366）、本代的目录。
      expect(
        commands.first,
        containsAll(<String>['python', 'install', '3.12.14']),
      );
      expect(
        commands.firstWhere((List<String> c) => c.first == 'venv'),
        <Object>[
          'venv',
          v5.venvDir,
          '--python',
          '3.12.14',
          '--managed-python',
          '--no-python-downloads',
          '--clear',
          '--no-config',
        ],
      );
      expect(v5.venvDir, startsWith(p.join(root, 'v5')));
      expect(
        File(p.join(v5.serverDir, '.fushi_commit')).readAsStringSync(),
        'abc5',
      );
      expect(
        v5.readState()!.environmentRevision,
        f.catalog.environmentRevision(f.v5),
      );
      expect(v5.hasModel(f.v5.models[IrodoriModelChoice.v5Small]!), isTrue);
      // v4 的状态、清单、源码、.venv 原样。
      expect(File(v4.stateFile).readAsStringSync(), v4State);
      expect(File(v4.requirements).readAsStringSync(), v4Requirements);
      expect(
        File(p.join(v4.serverDir, '.fushi_commit')).readAsStringSync(),
        'abc',
      );
      expect(File(v4.venvPython).existsSync(), isTrue);

      // 切回 v4：什么都不用补。
      commands.clear();
      f.requested.clear();
      expect(
        await installer.install(
          root: root,
          backend: IrodoriTorchBackend.cpu,
          model: IrodoriModelChoice.smallMeanFlow,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isTrue,
      );
      expect(commands, isEmpty);
      expect(f.requested, isEmpty);
    });

    test('uv 命令失败 → environment，日志尾带输出，不写状态', () async {
      final _Fixture f = _Fixture();
      final List<List<String>> commands = <List<String>>[];
      final IrodoriInstaller installer = installerFor(
        f,
        commands,
        failExitOn: 3,
      );
      final String root = irodoriPackageDir(dir.path);
      expect(
        await installer.install(
          root: root,
          backend: IrodoriTorchBackend.cpu,
          model: IrodoriModelChoice.small,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isFalse,
      );
      expect(installer.step, IrodoriInstallStep.failed);
      expect(installer.failure, IrodoriInstallFailure.environment);
      expect(installer.logTail, contains('error: boom'));
      expect(
        IrodoriInstallLayout(root, environment: f.manifest).readState(),
        isNull,
      );
    });

    test('模型 sha256 不符 → corrupt，坏文件不落成正式文件', () async {
      final _Fixture f = _Fixture()..corruptPath = 'weights.pth';
      final IrodoriInstaller installer = installerFor(f, <List<String>>[]);
      final String root = irodoriPackageDir(dir.path);
      expect(
        await installer.install(
          root: root,
          backend: IrodoriTorchBackend.cpu,
          model: IrodoriModelChoice.small,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isFalse,
      );
      expect(installer.failure, IrodoriInstallFailure.corrupt);
      expect(
        IrodoriInstallLayout(
          root,
          environment: f.manifest,
          windows: true,
        ).hasModel(f.manifest.codec),
        isFalse,
      );
    });

    test('本平台没有 uv 发行包 → unsupported，一字节不下', () async {
      final _Fixture f = _Fixture();
      final IrodoriInstaller installer = IrodoriInstaller(
        httpClientFactory: () => HttpClient(),
        catalog: f.catalog,
        open: f.open,
        platformKey: 'linux_riscv64',
      );
      expect(
        await installer.install(
          root: irodoriPackageDir(dir.path),
          backend: IrodoriTorchBackend.cpu,
          model: IrodoriModelChoice.small,
          source: IrodoriDownloadSource.huggingFace,
        ),
        isFalse,
      );
      expect(installer.failure, IrodoriInstallFailure.unsupported);
      expect(f.requested, isEmpty);
    });
  });

  group('引擎门面', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('irodori_engine_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('设置 JSON 往返；保留端口与坏值回落默认', () {
      const IrodoriLocalSettings s = IrodoriLocalSettings(
        dir: '/x/fushi-irodori-tts',
        port: 18088,
        source: IrodoriDownloadSource.hfMirror,
        backend: IrodoriTorchBackend.cpu,
        model: IrodoriModelChoice.smallMeanFlow,
        owned: true,
      );
      final IrodoriLocalSettings back = IrodoriLocalSettings.fromJson(
        jsonDecode(jsonEncode(s.toJson())),
      );
      expect(back.toJson(), s.toJson());
      final IrodoriLocalSettings bad = IrodoriLocalSettings.fromJson(
        <String, Object?>{'port': 7870, 'model': '??', 'backend': 'xpu'},
      );
      expect(bad.port, kIrodoriDefaultPort);
      expect(bad.model, IrodoriModelChoice.small);
      expect(bad.backend, isNull);
      expect(irodoriPortAllowed(9880), isFalse);
      expect(irodoriPortAllowed(80), isFalse);
      expect(irodoriPortAllowed(8088), isTrue);
    });

    test('启动参数与环境：官方模块、回环、模型走本地路径、预加载', () async {
      final IrodoriInstallLayout layout = IrodoriInstallLayout(
        p.join(dir.path, kIrodoriInstallSubdir),
        environment: kIrodoriV4Manifest,
      );
      final IrodoriModelRepo model = kIrodoriCatalog.modelRepo(
        IrodoriModelChoice.small,
      )!;
      final Map<String, String> env = irodoriServerEnvironment(
        layout: layout,
        model: model,
        codec: kIrodoriV4Manifest.codec,
        port: 8088,
        source: IrodoriDownloadSource.hfMirror,
      );
      expect(env['IRODORI_CHECKPOINT'], endsWith('model.safetensors'));
      expect(env['IRODORI_CHECKPOINT'], startsWith(layout.modelsDir));
      expect(env['IRODORI_CODEC_REPO'], endsWith('weights.pth'));
      expect(env['IRODORI_HF_CHECKPOINT'], 'Aratako/Irodori-TTS-v4.1-Small');
      expect(env['IRODORI_VOICES_DIR'], layout.voicesDir);
      expect(env['IRODORI_PRELOAD'], 'true');
      expect(env['HF_ENDPOINT'], 'https://hf-mirror.com');
      expect(env['HF_HOME'], layout.hfHome);
      expect(env['PYTHONUTF8'], '1');

      final MemoryPrefStore prefs = MemoryPrefStore();
      final IrodoriLocalEngine engine = IrodoriLocalEngine(
        prefs: prefs,
        httpClientFactory: () => HttpClient(),
        supported: true,
      );
      await engine.setPort(18088);
      final LocalServiceLaunchSpec spec = engine.launchSpec(layout);
      expect(spec.executable, layout.venvPython);
      expect(spec.arguments, <String>[
        '-m',
        'irodori_openai_tts',
        '--host',
        '127.0.0.1',
        '--port',
        '18088',
      ]);
      expect(spec.workingDirectory, layout.serverDir);
      expect(await engine.setPort(7871), isFalse);
      expect(engine.settings.port, 18088);
      engine.dispose();
    });

    test('没装 → isInstalled 为假，按需拉起什么都不做；删除只删专属子目录', () async {
      final MemoryPrefStore prefs = MemoryPrefStore();
      int spawns = 0;
      final IrodoriLocalEngine engine = IrodoriLocalEngine(
        prefs: prefs,
        httpClientFactory: () => HttpClient(),
        supported: true,
        server: IrodoriLocalServer(
          probe: (int _) async => false,
          spawn:
              (
                String exe,
                List<String> args, {
                String? workingDirectory,
                Map<String, String>? environment,
              }) async {
                spawns++;
                return _FakeProcess(1);
              },
        ),
      );
      expect(engine.isInstalled, isFalse);
      await engine.ensureRunningFor('http://127.0.0.1:8088');
      expect(spawns, 0);

      // 记录指向专属子目录、且 app 所装：删除连同里面的东西一起删；用户目录不动。
      final File keep = File(p.join(dir.path, 'keep.txt'))
        ..writeAsStringSync('x');
      final Directory sub = Directory(irodoriPackageDir(dir.path))
        ..createSync(recursive: true);
      File(p.join(sub.path, 'voices', 'a.wav'))
        ..createSync(recursive: true)
        ..writeAsStringSync('a');
      await prefs.setPref(
        kIrodoriLocalPrefKey,
        jsonEncode(IrodoriLocalSettings(dir: sub.path, owned: true).toJson()),
      );
      expect(engine.canDeleteFiles, isTrue);
      await engine.remove(deleteFiles: true);
      expect(sub.existsSync(), isFalse);
      expect(keep.existsSync(), isTrue);
      expect(engine.settings.dir, isNull);

      // 记录被改坏、指向的不是专属子目录：即使 owned 也不删。
      await prefs.setPref(
        kIrodoriLocalPrefKey,
        jsonEncode(IrodoriLocalSettings(dir: dir.path, owned: true).toJson()),
      );
      expect(engine.canDeleteFiles, isFalse);
      await engine.remove(deleteFiles: true);
      expect(dir.existsSync(), isTrue);
      engine.dispose();
    });
  });
  group('两代并存（引擎门面）', () {
    late Directory dir;
    late _Fixture f;
    late MemoryPrefStore prefs;
    late IrodoriLocalEngine engine;
    late String root;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('irodori_gen_');
      f = _Fixture();
      prefs = MemoryPrefStore();
      root = irodoriPackageDir(dir.path);
      engine = IrodoriLocalEngine(
        prefs: prefs,
        httpClientFactory: () => HttpClient(),
        catalog: f.catalog,
        supported: true,
      );
      await prefs.setPref(
        kIrodoriLocalPrefKey,
        jsonEncode(IrodoriLocalSettings(dir: root, owned: true).toJson()),
      );
    });
    tearDown(() {
      engine.dispose();
      dir.deleteSync(recursive: true);
    });

    /// 假装 [m] 那一代装好了（状态文件 + 解释器 + 本代模型与编解码器）。
    void installed(IrodoriManifest m) {
      final IrodoriInstallLayout layout = IrodoriInstallLayout(
        root,
        environment: m,
      );
      _fakeVenv(layout);
      layout.writeState(
        IrodoriInstallState(
          environmentRevision: f.catalog.environmentRevision(m),
          backend: IrodoriTorchBackend.cpu,
        ),
      );
      for (final IrodoriModelRepo repo in <IrodoriModelRepo>[
        ...m.models.values,
        m.codec,
      ]) {
        for (final IrodoriPinnedFile file in repo.files) {
          File(layout.modelFile(repo, file))
            ..createSync(recursive: true)
            ..writeAsBytesSync(
              file.path == 'weights.pth'
                  ? f.codecBytes
                  : file.path.endsWith('tokenizer.json')
                  ? f.tokenizerBytes
                  : f.modelBytes,
            );
        }
      }
    }

    test('设置里的 v5 模型往返；所选模型决定看哪一代的环境', () async {
      const IrodoriLocalSettings s = IrodoriLocalSettings(
        model: IrodoriModelChoice.v5Small,
      );
      expect(
        IrodoriLocalSettings.fromJson(jsonDecode(jsonEncode(s.toJson()))).model,
        IrodoriModelChoice.v5Small,
      );

      installed(f.manifest);
      expect(engine.isInstalled, isTrue);
      await engine.setModel(IrodoriModelChoice.v5Small);
      // v4 装好了，v5 还没装：要「下载并安装」补一整套 v5 环境。
      expect(engine.environmentReady, isFalse);
      expect(engine.isInstalled, isFalse);
      // 已装的后端回落到 v4 那一代记的。
      expect(engine.installedBackend, IrodoriTorchBackend.cpu);

      installed(f.v5);
      expect(engine.isInstalled, isTrue);
      final IrodoriInstallLayout layout = engine.layout!;
      expect(layout.environment.generation, IrodoriServerModelVersion.v5);
      final LocalServiceLaunchSpec spec = engine.launchSpec(layout);
      expect(spec.executable, startsWith(p.join(root, 'v5')));
      expect(spec.workingDirectory, startsWith(p.join(root, 'v5')));
      expect(
        spec.environment['IRODORI_CHECKPOINT'],
        p.join(root, 'models', 'M5', 'model.safetensors'),
      );
      expect(spec.environment['IRODORI_HF_CHECKPOINT'], 'Aratako/M5');
      // 两代共用上传的声音与编解码器。
      expect(spec.environment['IRODORI_VOICES_DIR'], p.join(root, 'voices'));
      expect(
        spec.environment['IRODORI_CODEC_REPO'],
        p.join(root, 'models', 'C', 'weights.pth'),
      );

      // 切回 v4：用的是 v4 那一代（专属目录本身）的解释器。
      await engine.setModel(IrodoriModelChoice.small);
      expect(
        engine.launchSpec(engine.layout!).executable,
        IrodoriInstallLayout(root, environment: f.manifest).venvPython,
      );
    });

    test('声音包 / 批处理 worker 只看 v4 环境，与当前所选模型无关', () async {
      installed(f.manifest);
      installed(f.v5);
      await engine.setModel(IrodoriModelChoice.v5Small);
      expect(engine.isInstalled, isTrue);
      expect(engine.batchModelReady, isTrue);
      // v4 的 .venv 没了：v5 好好的，worker 照样不可用（它只跑在 v4 环境里）。
      File(
        IrodoriInstallLayout(root, environment: f.manifest).venvPython,
      ).deleteSync();
      expect(engine.isInstalled, isTrue);
      expect(engine.batchModelReady, isFalse);
    });

    group('按需拉起起不来：抛任务级失败，不让每一句都按网络错误写成静音（BUG-6366）', () {
      late IrodoriLocalEngine e;
      late int spawns;
      late bool serving;
      setUp(() async {
        spawns = 0;
        serving = false;
        e = IrodoriLocalEngine(
          prefs: prefs,
          httpClientFactory: () => HttpClient(),
          catalog: f.catalog,
          supported: true,
          server: IrodoriLocalServer(
            probe: (int _) async => serving,
            probeInterval: Duration.zero,
            spawn:
                (
                  String exe,
                  List<String> args, {
                  String? workingDirectory,
                  Map<String, String>? environment,
                }) async {
                  spawns++;
                  // 与现场同形：venv 启动器找不到基础解释器，立刻退出。
                  return _FakeProcess(
                    1,
                    stdoutText:
                        'error: uv trampoline failed to spawn Python child process',
                  );
                },
          ),
        );
      });
      tearDown(() => e.dispose());

      Matcher unavailable(String reason) => isA<TtsFailure>()
          .having(
            (TtsFailure x) => x.code,
            'code',
            TtsFailureCode.localServiceUnavailable,
          )
          .having((TtsFailure x) => x.detail, 'detail', reason)
          .having(
            (TtsFailure x) => x.code.scope,
            'scope',
            TtsFailureScope.task,
          );

      test('进程起来就退出 → exited；之后不再每句重拉，照样报', () async {
        installed(f.manifest);
        expect(e.isInstalled, isTrue);
        await expectLater(
          e.ensureRunningFor('http://127.0.0.1:8088'),
          throwsA(unavailable('exited')),
        );
        expect(spawns, 1);
        expect(e.autoStartBlocked, isTrue);
        expect(e.server.logTail.join('\n'), contains('uv trampoline'));
        await expectLater(
          e.ensureRunningFor('http://127.0.0.1:8088'),
          throwsA(unavailable('exited')),
        );
        expect(spawns, 1);
        // 用户自己在这个端口上起了服务：照常用它。
        serving = true;
        await e.ensureRunningFor('http://127.0.0.1:8088');
        // 不是托管端口的地址：与本机托管无关，什么都不做。
        serving = false;
        await e.ensureRunningFor('http://127.0.0.1:9999');
      });

      test('旧版装的环境经目录链接、但走得通：算装好，按需拉起照常起进程', () async {
        installed(f.manifest);
        final IrodoriInstallLayout layout = IrodoriInstallLayout(
          root,
          environment: f.manifest,
        );
        _fakeVenv(layout, home: _minorLink(layout, reachable: true));
        expect(e.environmentIssue, isNull);
        expect(e.isInstalled, isTrue);
        await expectLater(
          e.ensureRunningFor('http://127.0.0.1:8088'),
          throwsA(unavailable('exited')),
        );
        expect(spawns, 1);
      });

      test('环境经目录链接且走不通：不算装好、不起进程，按需拉起报 linkedInterpreter', () async {
        installed(f.manifest);
        final IrodoriInstallLayout layout = IrodoriInstallLayout(
          root,
          environment: f.manifest,
          windows: true,
        );
        _fakeVenv(
          IrodoriInstallLayout(root, environment: f.manifest),
          home: _minorLink(layout),
        );
        if (!Platform.isWindows) {
          // 非 Windows 上符号链接照常可走，不判（见上一组）。
          expect(e.isInstalled, isTrue);
          return;
        }
        expect(e.environmentIssue, IrodoriEnvironmentIssue.linkedInterpreter);
        expect(e.environmentReady, isFalse);
        expect(e.isInstalled, isFalse);
        await expectLater(
          e.ensureRunningFor('http://127.0.0.1:8088'),
          throwsA(unavailable('linkedInterpreter')),
        );
        expect(spawns, 0);
      });

      test('没有安装记录：端口上是用户自己的服务，照常发请求', () async {
        await e.remove(deleteFiles: false);
        await e.ensureRunningFor('http://127.0.0.1:8088');
        expect(spawns, 0);
      });
    });

    test('本机托管地址：代际以引擎所选模型为准，换模型后请求与缓存键跟着变', () async {
      final AutoStartIrodoriServerTtsDescriptor d =
          AutoStartIrodoriServerTtsDescriptor(engine);
      TtsVoicePreset preset(String endpoint, String version) => TtsVoicePreset(
        id: 'p',
        providerId: IrodoriServerTtsDescriptor.providerId,
        name: 'n',
        params: <String, String>{
          IrodoriServerTtsDescriptor.endpointKey: endpoint,
          IrodoriServerTtsDescriptor.modelVersionKey: version,
          IrodoriServerTtsDescriptor.voiceKey: 'alice',
          IrodoriServerTtsDescriptor.styleCaptionKey: '落ち着いて',
        },
      );
      final TtsVoicePreset local = preset('http://127.0.0.1:8088', 'v4');
      final TtsVoicePreset remote = preset('http://192.168.1.2:8088', 'v4');

      String? managed(TtsVoicePreset p) =>
          d.managedParamValue(p, IrodoriServerTtsDescriptor.modelVersionKey);

      // 设置页据此锁住「模型版本」：只锁本机托管的地址，也只锁这一项。
      expect(managed(local), 'v4');
      expect(managed(remote), isNull);
      expect(
        d.managedParamValue(local, IrodoriServerTtsDescriptor.voiceKey),
        isNull,
      );

      // 默认 v4.1 Small：与预设一致，身份与原描述符逐字节相同（已合成的缓存照样命中）。
      expect(d.effectivePreset(local), same(local));
      expect(
        d.audioIdentity(local),
        const IrodoriServerTtsDescriptor().audioIdentity(local),
      );

      // 本机换成 v5：预设还记着 v4，生效的是 v5。
      await engine.setModel(IrodoriModelChoice.v5Small);
      expect(managed(local), 'v5');
      expect(
        IrodoriServerTtsDescriptor.versionOf(d.effectivePreset(local)),
        IrodoriServerModelVersion.v5,
      );
      expect(
        d.paramApplies(local, IrodoriServerTtsDescriptor.styleCaptionKey),
        isTrue,
      );
      final Map<String, Object?> v5Identity = d.audioIdentity(local);
      expect(
        v5Identity[IrodoriServerTtsDescriptor.modelVersionKey],
        IrodoriServerModelVersion.v5.name,
      );
      expect(v5Identity[IrodoriServerTtsDescriptor.styleCaptionKey], '落ち着いて');
      expect(
        v5Identity[AutoStartIrodoriServerTtsDescriptor.localModelIdentityKey],
        'v5-small',
      );
      // 用户自己的远端服务：照预设，不看本机模型。
      expect(d.effectivePreset(remote), same(remote));
      expect(
        d.paramApplies(remote, IrodoriServerTtsDescriptor.styleCaptionKey),
        isFalse,
      );
      expect(
        d.audioIdentity(remote),
        const IrodoriServerTtsDescriptor().audioIdentity(remote),
      );

      // 记着 v5 的本机声音、本机换回 v4：按 v4 契约，说法不用。
      final TtsVoicePreset localV5 = preset('http://127.0.0.1:8088', 'v5');
      await engine.setModel(IrodoriModelChoice.smallMeanFlow);
      expect(
        IrodoriServerTtsDescriptor.versionOf(d.effectivePreset(localV5)),
        IrodoriServerModelVersion.v4,
      );
      expect(
        d.paramApplies(localV5, IrodoriServerTtsDescriptor.styleCaptionKey),
        isFalse,
      );
      // 同一代里换模型（Small → MF）声音不同：缓存键也要变。
      final Map<String, Object?> mfIdentity = d.audioIdentity(localV5);
      expect(
        mfIdentity[AutoStartIrodoriServerTtsDescriptor.localModelIdentityKey],
        'mf',
      );
      expect(
        mfIdentity,
        isNot(
          const IrodoriServerTtsDescriptor().audioIdentity(
            preset('http://127.0.0.1:8088', 'v4'),
          ),
        ),
      );

      // 没有 app 装的安装：端口上是谁说不准，照预设。
      await engine.remove(deleteFiles: false);
      expect(d.effectivePreset(local), same(local));
      expect(managed(local), isNull);
    });
  });

  group('Python 环境判据（BUG-6366）', () {
    late Directory dir;
    late _Fixture f;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('irodori_env_');
      f = _Fixture();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    IrodoriInstallLayout layoutFor({bool windows = true}) =>
        IrodoriInstallLayout(
          irodoriPackageDir(dir.path),
          environment: f.v5,
          windows: windows,
        );

    void writeState(IrodoriInstallLayout layout, {String? revision}) {
      Directory(layout.environmentDir).createSync(recursive: true);
      layout.writeState(
        IrodoriInstallState(
          environmentRevision: revision ?? f.catalog.environmentRevision(f.v5),
          backend: IrodoriTorchBackend.cu128,
        ),
      );
    }

    test('补丁版本与次版本一致（指纹按次版本算，钉死的 uv 只会解析成这个补丁版本）', () {
      for (final IrodoriManifest m in kIrodoriCatalog.generations.values) {
        expect(
          m.pythonRelease,
          matches(RegExp('^${RegExp.escape(m.pythonVersion)}\\.\\d+\$')),
          reason: '${m.generation.name}：pythonRelease 必须是 pythonVersion 的补丁版本',
        );
      }
    });

    test('缺状态 / 解释器 / pyvenv.cfg / 基础解释器 → missing；指纹或后端不对 → outdated', () {
      final IrodoriInstallLayout layout = layoutFor();
      expect(
        layout.environmentIssue(f.catalog),
        IrodoriEnvironmentIssue.missing,
      );
      writeState(layout);
      expect(
        layout.environmentIssue(f.catalog),
        IrodoriEnvironmentIssue.missing,
      );
      _fakeVenv(layout);
      expect(layout.environmentIssue(f.catalog), isNull);
      expect(
        layout.environmentIssue(f.catalog, backend: IrodoriTorchBackend.cpu),
        IrodoriEnvironmentIssue.outdated,
      );
      writeState(layout, revision: 'old');
      expect(
        layout.environmentIssue(f.catalog),
        IrodoriEnvironmentIssue.outdated,
      );
      writeState(layout);
      File(p.join(layout.venvDir, 'pyvenv.cfg')).deleteSync();
      expect(
        layout.environmentIssue(f.catalog),
        IrodoriEnvironmentIssue.missing,
      );
      _fakeVenv(layout, home: p.join(layout.pythonDir, 'gone'));
      expect(
        layout.environmentIssue(f.catalog),
        IrodoriEnvironmentIssue.missing,
      );
    });

    test('Windows：.venv 经次版本链接且走不通 → linkedInterpreter；走得通 / 补丁目录 → 能用', () {
      final IrodoriInstallLayout layout = layoutFor();
      writeState(layout);
      final String link = _minorLink(layout);
      _fakeVenv(layout, home: link);
      expect(
        layout.environmentIssue(f.catalog),
        IrodoriEnvironmentIssue.linkedInterpreter,
      );
      // 同一份旧环境，本进程能经链接打开解释器：照常可用，不要求重建。
      final File interpreter = File(p.join(link, 'python.exe'))
        ..writeAsStringSync('');
      expect(layout.environmentIssue(f.catalog), isNull);
      interpreter.deleteSync();
      expect(irodoriPathCrossesLink(layout.root, link), isTrue);
      expect(irodoriPathCrossesLink(layout.root, p.join(link, 'Lib')), isTrue);
      _fakeVenv(layout);
      expect(layout.environmentIssue(f.catalog), isNull);
      // 安装根以上的目录结构不归安装管：根本身是链接也不算。
      expect(irodoriPathCrossesLink(link, p.join(link, 'Lib')), isFalse);
      // macOS / Linux 的符号链接照常可走（没有 RedirectionGuard），不判。
      final IrodoriInstallLayout posix = layoutFor(windows: false);
      writeState(posix);
      _fakeVenv(posix, home: link);
      expect(posix.environmentIssue(f.catalog), isNull);
    });

    test('tar.gz 解包可按 basename 提取嵌套目录中的 uv 二进制并拒绝截断流', () {
      final Archive tarArc = Archive()
        ..addFile(
          ArchiveFile('uv-aarch64-apple-darwin/uvx', 3, utf8.encode('uvx')),
        )
        ..addFile(
          ArchiveFile(
            'uv-aarch64-apple-darwin/uv',
            9,
            utf8.encode('uv-binary'),
          ),
        );
      final List<int> tarGz = GZipEncoder().encode(
        TarEncoder().encode(tarArc),
      )!;
      final List<int> rawTar = gzip.decode(tarGz);
      final List<int>? extracted = extractIrodoriTarEntryByBasename(
        Uint8List.fromList(rawTar),
        'uv',
      );
      expect(extracted, utf8.encode('uv-binary'));
      expect(
        extractIrodoriTarEntryByBasename(Uint8List.fromList(rawTar), 'missing'),
        isNull,
      );
      expect(
        () => extractIrodoriTarEntryByBasename(
          Uint8List.fromList(rawTar.sublist(0, 513)),
          'uv',
        ),
        throwsFormatException,
      );
    });
  });
}
