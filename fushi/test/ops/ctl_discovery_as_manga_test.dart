import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/discovery/media_discovery_service.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/ops/ctl_online_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart'
    show discoveryMangaOptionFor;
import 'package:fushi_engine/media/external_provider.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

/// 控制通道 `discover get` 的 `asManga`：选了就按漫画入队、不选按原来的域入队；不是
/// EPUB / PDF 的结果明确拒绝、不入队。
late MemoryHost _testHost;

class _Source extends MediaDiscoverySource {
  @override
  String get id => 'srv';

  @override
  String get displayName => 'Server';

  @override
  int get priority => 0;

  @override
  DiscoveryCapabilities get capabilities =>
      DiscoveryCapabilities(kinds: DiscoveryMediaKind.values);

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  ) async =>
      ProviderBatchResult<DiscoveryResultPage>.success(<DiscoveryResultPage>[
        DiscoveryResultPage(
          entries: <DiscoveryEntry>[
            for (final String name in <String>['book.epub', 'book.txt'])
              DiscoveryResourceItem(
                sourceId: id,
                id: name,
                title: name,
                kind: DiscoveryMediaKind.novel,
                payloadKind: DiscoveryPayloadKind.httpFile,
                mangaOption: discoveryMangaOptionFor(name),
              ),
          ],
          page: 1,
          hasMore: false,
        ),
      ]);
}

class _AppModel extends AppModel {
  _AppModel() : super(testPlatformServices()) {
    wireMemoryHost(this, _testHost);
  }

  final MediaDiscoveryService service = MediaDiscoveryService(
    sources: <MediaDiscoverySource>[_Source()],
  );
  final DiscoveryDownloadQueue queue = DiscoveryDownloadQueue(
    resolvePayload: (DiscoveryResourceItem item) async =>
        throw StateError('no network in tests'),
    importer: (DiscoveryDownloadTask task, File file) async =>
        const DiscoveryImportOutcome(),
  );

  @override
  DiscoveryHost createDiscoveryHost() => _Discovery(this);
}

class _Discovery extends DiscoveryHost {
  _Discovery(this._owner) : super(_owner);

  final _AppModel _owner;

  @override
  MediaDiscoveryService get mediaDiscoveryService => _owner.service;

  @override
  DiscoveryDownloadQueue get discoveryDownloadQueue => _owner.queue;

  @override
  Future<String> discoveryDownloadDirFor(DiscoveryMediaKind kind) async =>
      kind.name;
}

void main() {
  setUp(() async => _testHost = await openMemoryHost());

  testWidgets('asManga：按漫画入队；不选照旧归书；TXT 拒绝', (WidgetTester tester) async {
    final _AppModel appModel = _AppModel();
    addTearDown(appModel.queue.dispose);
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((_) => appModel)],
        child: MaterialApp(
          navigatorKey: appModel.navigatorKey,
          home: Consumer(
            builder: (BuildContext context, WidgetRef r, _) {
              ref = r;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    final List<CtlRoute> routes = buildOnlineCtlRoutes(OpContext(ref: ref));
    Future<Map<Object?, Object?>> call(
      String method,
      String path, {
      Map<String, String> query = const <String, String>{},
      Map<String, Object?> body = const <String, Object?>{},
    }) async =>
        (await routes
                .singleWhere(
                  (CtlRoute r) => r.method == method && r.pattern == path,
                )
                .invoke(
                  CtlCall(method: method, path: path, query: query, body: body),
                ))!
            as Map<Object?, Object?>;

    final Map<Object?, Object?> found = await call(
      'GET',
      '/api/admin/discovery/search',
      query: <String, String>{'domain': 'book', 'q': 'book'},
    );
    final List<Map<Object?, Object?>> items = (found['items']! as List<Object?>)
        .cast<Map<Object?, Object?>>();
    final Map<Object?, Object?> epub = items.singleWhere(
      (Map<Object?, Object?> e) => e['title'] == 'book.epub',
    );
    final Map<Object?, Object?> txt = items.singleWhere(
      (Map<Object?, Object?> e) => e['title'] == 'book.txt',
    );
    expect(epub['canImportAsManga'], isTrue);
    expect(txt['canImportAsManga'], isFalse);

    Future<Map<Object?, Object?>> acquire(Object? id, {bool? asManga}) => call(
      'POST',
      '/api/admin/discovery/acquire',
      body: <String, Object?>{'id': id, 'asManga': ?asManga},
    );

    await expectLater(
      acquire(txt['id'], asManga: true),
      throwsA(
        isA<CtlFailure>().having(
          (CtlFailure e) => e.message,
          'message',
          contains('不能当漫画导入'),
        ),
      ),
    );
    expect(appModel.queue.tasks, isEmpty);

    expect((await acquire(epub['id'], asManga: true))['started'], isTrue);
    await tester.pump();
    expect(appModel.queue.tasks.single.item.kind, DiscoveryMediaKind.manga);
    expect(
      appModel.queue.tasks.single.item.mangaOption,
      DiscoveryMangaOption.chosen,
    );
    expect(appModel.queue.tasks.single.destinationDir, 'manga');

    expect((await acquire(epub['id']))['started'], isTrue);
    await tester.pump();
    expect(appModel.queue.tasks.last.item.kind, DiscoveryMediaKind.novel);
  });
}
