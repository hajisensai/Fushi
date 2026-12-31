/// 端到端跑「外部 AI 触发用到 AI 的操作」的环境：真实的操作总装配、偏好、库与
/// `AiChatClient`，只在最外层把网络接到本机的假服务器上数请求。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/app_op_context.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_platform_services.dart';

/// 假服务器：`/ai/` 下的是发给 AI 提供商的请求，其余是资料源。所有主机名都接到这里，
/// 测试不出本机。
class AiRouteFakeNet {
  AiRouteFakeNet._(this._server) {
    _server.listen(_serve);
  }

  static Future<AiRouteFakeNet> start() async =>
      AiRouteFakeNet._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;

  /// 发给 AI 提供商的请求数。
  int aiRequests = 0;

  /// 收到过的请求路径（失败时好查停在哪一步）。
  final List<String> paths = <String>[];

  /// 资料源的应答：路径 → JSON；没有的回 404。
  final Map<String, Object?> web = <String, Object?>{};

  int get port => _server.port;

  AiProviderConfig get provider => AiProviderConfig(
    id: 'p1',
    presetId: 'openai',
    name: 'Fake',
    baseUrl: Uri.parse('http://127.0.0.1:$port/ai/v1'),
    apiKey: 'k',
    model: 'm',
    acceptsImages: true,
  );

  Future<void> _serve(HttpRequest request) async {
    final String path = request.uri.path;
    paths.add(path);
    final Object? body;
    if (path.startsWith('/ai/')) {
      aiRequests++;
      body = <String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'role': 'assistant', 'content': '{}'},
            'finish_reason': 'stop',
          },
        ],
      };
    } else {
      body = web[path];
    }
    await request.drain<void>();
    request.response
      ..statusCode = body == null ? 404 : 200
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

/// 所有连接（含 https）都接到当前这台假服务器。app 有跨用例共用的 `HttpClient`，端口在
/// 每次连接时现取，不能记在建它的那一刻。
class _LoopbackOverrides extends HttpOverrides {
  static late int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (Uri _, String? _, int? _) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port);

  // 跑测试的机器设了代理时，https 会先对代理发 CONNECT，请求就到不了假服务器。app 的
  // 客户端自己设 findProxy，最后也问这里。
  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) =>
      'DIRECT';
}

class _E2eModel extends AppModel {
  _E2eModel(this._db, this._dir, PreferencesRepository prefs)
    : super(testPlatformServices()) {
    wirePreferencesForTesting(prefs);
    populateLocales();
  }

  final FushiDatabase _db;
  final Directory _dir;
  VideoSubtitleBackfillService? subtitleBackfill;

  @override
  bool get isInitialised => true;

  @override
  FushiDatabase get database => _db;

  @override
  Directory get databaseDirectory => _dir;

  @override
  Directory get thumbnailsDirectory => _dir;

  @override
  DownloadCenterHost createDownloadCenter() => _E2eDownloads(this);
}

class _E2eDownloads extends DownloadCenterHost {
  _E2eDownloads(this._model) : super(_model);

  final _E2eModel _model;

  @override
  VideoSubtitleBackfillService? get videoSubtitleBackfillService =>
      _model.subtitleBackfill;

  @override
  String? seriesSubtitleLanguage(String seriesKey) => null;
}

/// 操作上下文要的 `WidgetRef`：直接读 [container]。
class _ContainerRef implements WidgetRef {
  _ContainerRef(this.container);

  final ProviderContainer container;

  @override
  T read<T>(ProviderListenable<T> provider) => container.read(provider);

  @override
  void invalidate(ProviderOrFamily provider) => container.invalidate(provider);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}

class AiRouteE2eEnv {
  AiRouteE2eEnv._({
    required this.dir,
    required this.db,
    required this.prefs,
    required this.net,
    required _E2eModel model,
    required this.container,
    required HttpOverrides? previousOverrides,
  }) : _model = model,
       _previousOverrides = previousOverrides;

  static const MethodChannel _pathProvider = MethodChannel(
    'plugins.flutter.io/path_provider',
  );

  static Future<AiRouteE2eEnv> create({MangaOcrService? ocr}) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final Directory dir = await Directory.systemTemp.createTemp('ai_route_e2e');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, (MethodCall _) async {
          return dir.path;
        });
    enginePaths = FixedEnginePaths(documents: dir, support: dir, temp: dir);
    final AiRouteFakeNet net = await AiRouteFakeNet.start();
    final HttpOverrides? previous = HttpOverrides.current;
    _LoopbackOverrides.port = net.port;
    HttpOverrides.global = _LoopbackOverrides();
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await prefs.setAiProviders(<AiProviderConfig>[net.provider]);
    AiFeatureAssignments assignments = const AiFeatureAssignments();
    for (final AiFeature feature in AiFeature.values) {
      assignments = assignments.withAssignment(feature, net.provider.id);
    }
    await prefs.setAiFeatureAssignments(assignments);
    final _E2eModel model = _E2eModel(db, dir, prefs);
    final AiRouteE2eEnv env = AiRouteE2eEnv._(
      dir: dir,
      db: db,
      prefs: prefs,
      net: net,
      model: model,
      container: ProviderContainer(
        overrides: <Override>[
          appProvider.overrideWith((Ref _) => model),
          if (ocr != null) mangaOcrServiceProvider.overrideWithValue(ocr),
        ],
      ),
      previousOverrides: previous,
    );
    // 库管家与 AI 助手经这个登记口拿进程内调用器（生产在 app 根组件登记）。
    registerAppOpContext(
      env.context,
      buildInProcessInvoker: buildInProcessOpInvoker,
    );
    return env;
  }

  final Directory dir;
  final FushiDatabase db;
  final PreferencesRepository prefs;
  final AiRouteFakeNet net;
  final _E2eModel _model;
  final ProviderContainer container;
  final HttpOverrides? _previousOverrides;
  final List<FutureOr<void> Function()> _cleanups =
      <FutureOr<void> Function()>[];

  AppModel get model => _model;

  set subtitleBackfill(VideoSubtitleBackfillService service) =>
      _model.subtitleBackfill = service;

  late final OpContext context = OpContext(ref: _ContainerRef(container));

  /// 与生产同一条装配：路由、目录、AI 选择的核对都接好。建之前可以先换 [context] 的依赖。
  late final ({List<CtlRoute> routes, Map<String, FushiOp> ops}) assembled =
      () {
        final List<CtlRoute> routes = buildDomainOpRoutes(context);
        return (
          routes: routes,
          ops: <String, FushiOp>{
            for (final FushiOp op in buildAppOpCatalog(context, routes).ops)
              op.id: op,
          },
        );
      }();

  void onDispose(FutureOr<void> Function() cleanup) => _cleanups.add(cleanup);

  /// 以外部 AI 的身份调 [opId]；路径参数从 [args] 里取。
  Future<Map<String, Object?>> call(
    String opId,
    Map<String, Object?> args,
  ) async {
    final CtlRoute route =
        assembled.ops[opId]?.route ??
        assembled.routes.singleWhere(
          (CtlRoute r) => r.aiGate?.op == opId,
          orElse: () => throw StateError('没有操作 $opId'),
        );
    final Map<String, String> params = <String, String>{
      for (final String segment in route.pattern.split('/'))
        if (segment.startsWith(':'))
          segment.substring(1): '${args[segment.substring(1)]}',
    };
    final Object? result = await route.invoke(
      CtlCall(
        method: route.method,
        path: route.pattern,
        params: params,
        body: <String, Object?>{
          for (final MapEntry<String, Object?> e in args.entries)
            if (!params.containsKey(e.key)) e.key: e.value,
        },
        origin: CtlCallOrigin.cli,
      ),
    );
    return jsonDecode(jsonEncode(result)) as Map<String, Object?>;
  }

  /// 等到 [done]；后台任务的真实 IO 没有可等的 Future 时用。
  Future<void> until(bool Function() done, {required String what}) async {
    final Stopwatch watch = Stopwatch()..start();
    while (!done()) {
      if (watch.elapsed > const Duration(seconds: 30)) {
        throw StateError(
          <Object>[
            '等不到：$what；收到过的请求 ${net.paths}',
            for (final ErrorLogEntry e in ErrorLogService.instance.entries)
              '${e.source}: ${e.error}',
          ].join('\n'),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> dispose() async {
    for (final FutureOr<void> Function() cleanup in _cleanups.reversed) {
      await cleanup();
    }
    container.dispose();
    await db.close();
    await net.close();
    HttpOverrides.global = _previousOverrides;
    enginePaths = const UninstalledEnginePaths();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, null);
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放滞后。
    }
  }
}
