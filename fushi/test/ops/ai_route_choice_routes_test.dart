// 外部 AI 触发用到 AI 的操作：没选过、选外部 AI 都是零请求，选 API 照常；「会发送什么」的
// 同意与选 API 是两件事（docs/specs/2026-12-30-ai-agent-route-choice-design.md）。
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_collection_routes.dart';
import 'package:fushi/src/ops/ctl_library_organize_routes.dart';
import 'package:fushi/src/ops/ctl_library_shelf.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/ai_route_test_kit.dart';
import '../helpers/memory_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  declareMemoryMediaSourceDb();
  final List<FushiOp> declared = buildAppOpDeclarations().ops;

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late MemoryAiRoutes memory;
  late List<CtlRoute> routes;
  late int requests;
  late String reply;

  AiChatClient client(AiFeature feature) => AiChatClient(
    feature: feature,
    client: MockClient((http.Request _) async {
      requests++;
      return http.Response(
        jsonEncode(<String, Object?>{
          'choices': <Object?>[
            <String, Object?>{
              'message': <String, Object?>{'content': reply},
            },
          ],
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }),
  );

  setUp(() async {
    requests = 0;
    reply = '{}';
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    memory = MemoryAiRoutes(ops: declared);
    routes = <CtlRoute>[
      ...buildLibraryOrganizeCtlRoutesFor(
        gates: OpGates.fake(),
        database: () => db,
        prefs: () => prefs,
        nameLanguage: () => 'ja',
        serviceOverride: () => LibraryOrganizeService(
          db: db,
          settings: prefs,
          nameLanguage: 'ja',
          videoTagPrefix: 'Series: ',
          clientFactory: () => client(AiFeature.libraryOrganize),
        ),
      ),
      ...buildCollectionCtlRoutesFor(
        database: () => db,
        shelf: () => LibraryCtlShelf(
          db: db,
          galgameRepo: GalgameRepository(db),
          finishTracking: LibraryFinishTracking.none,
        ),
        aiSettings: () => prefs,
        aiClientFactory: () => client(AiFeature.collectionOrder),
        gates: OpGates.fake(),
      ),
    ];
    attachAiUses(routes, declared, memory.host);
    for (final String title in <String>['a', 'b']) {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: title,
          title: title,
          epubPath: '/m/$title',
          extractDir: rootRegistry.toStored('/m/$title'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('epub'),
        ),
      );
    }
  });
  tearDown(() => db.close());

  Future<void> assign(AiFeature feature) async {
    await prefs.setAiProviders(<AiProviderConfig>[
      AiProviderConfig(
        id: 'p1',
        presetId: 'openai',
        name: 'Fake',
        baseUrl: Uri.parse('https://example.invalid/v1'),
        apiKey: 'k',
        model: 'm',
      ),
    ]);
    await prefs.setAiFeatureAssignments(
      const AiFeatureAssignments().withAssignment(feature, 'p1'),
    );
  }

  Future<Map<String, Object?>> post(
    String path,
    Map<String, Object?> body, {
    CtlCallOrigin origin = CtlCallOrigin.cli,
  }) async {
    for (final CtlRoute route in routes) {
      final Map<String, String>? params = route.match(path);
      if (route.method != 'POST' || params == null) continue;
      return (await route.invoke(
            CtlCall(
              method: 'POST',
              path: path,
              params: params,
              body: body,
              origin: origin,
            ),
          ))!
          as Map<String, Object?>;
    }
    throw StateError('没有路由 $path');
  }

  Matcher fails(String code) =>
      throwsA(isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', code));

  group('library.organize.run（顺带用 AI）', () {
    const Map<String, Object?> books = <String, Object?>{'domain': 'books'};

    test('没选过：零请求，什么都没做', () async {
      await assign(AiFeature.libraryOrganize);
      await expectLater(
        post(kLibraryOrganizeCtlRoot, <String, Object?>{...books, 'yes': true}),
        fails(kAiRouteRequiredCode),
      );
      expect(requests, 0);
      expect(prefs.libraryOrganizeConsented, isFalse);
    });

    test('选外部 AI：零请求、不要同意、没配提供商也能跑，待判断项交出来', () async {
      final Map<String, Object?> result = await post(
        kLibraryOrganizeCtlRoot,
        <String, Object?>{...books, 'aiRoute': 'agent'},
      );
      expect(requests, 0);
      expect(prefs.libraryOrganizeConsented, isFalse);
      final List<Object?> pending = result['aiPending']! as List<Object?>;
      expect(pending, isNotEmpty);
      final Map<String, Object?> item = pending.first! as Map<String, Object?>;
      expect(item['feature'], 'libraryOrganize');
      expect(jsonEncode(item['input']), contains('title'));
      expect(jsonEncode(item['writeBack']), contains('library.changes.apply'));
    });

    test('选 API 不等于同意发送：照旧要单独确认，确认了才发', () async {
      await assign(AiFeature.libraryOrganize);
      const Map<String, Object?> api = <String, Object?>{
        ...books,
        'aiRoute': 'api',
        'aiRouteScope': 'feature',
      };
      await expectLater(post(kLibraryOrganizeCtlRoot, api), fails('rejected'));
      expect(requests, 0);
      // 选择已经记住，这次不用再带。
      await post(kLibraryOrganizeCtlRoot, <String, Object?>{
        ...books,
        'yes': true,
      });
      expect(requests, greaterThan(0));
    });

    test('app 里点按钮不受影响：不问，照旧走同意', () async {
      await assign(AiFeature.libraryOrganize);
      await post(kLibraryOrganizeCtlRoot, <String, Object?>{
        ...books,
        'yes': true,
      }, origin: CtlCallOrigin.app);
      expect(requests, greaterThan(0));
      expect(memory.choices, isEmpty);
    });
  });

  group('library.collection.sort（主要工作就是 AI）', () {
    late String path;
    setUp(() async {
      await assign(AiFeature.collectionOrder);
      final int id = await db.createMediaCollection(
        'Show',
        collectionType: 'playlist',
      );
      for (final String key in <String>['a', 'b']) {
        await db.addToCollection(
          id,
          MediaKind.epub,
          (await db.resolveEpubBookUid(key))!,
        );
      }
      path = '$kCollectionCtlRoot/$id/sort';
    });
    const Map<String, Object?> ai = <String, Object?>{
      'by': 'ai',
      'dryRun': true,
    };

    test('没选过、选外部 AI：零请求；按标题排不问', () async {
      await expectLater(post(path, ai), fails(kAiRouteRequiredCode));
      await expectLater(
        post(path, <String, Object?>{...ai, 'aiRoute': 'agent'}),
        fails(kAiRouteAgentCode),
      );
      await post(path, <String, Object?>{'by': 'title', 'dryRun': true});
      expect(requests, 0);
    });

    test('选 API：照常发请求', () async {
      try {
        await post(path, <String, Object?>{...ai, 'aiRoute': 'api'});
      } on CtlFailure catch (e) {
        // 假回复不是合法次序也行，这里只看请求真的发出去了。
        expect(e.code, isNot(startsWith('ai_route')));
      }
      expect(requests, greaterThan(0));
    });
  });
}
