// 远程复习里的「已删除的笔记」（拍板 design-srs-remote-purge 选 c）：主机没单独允许过这台设备时没有永久删除、说明去哪儿
// 开；允许过才出按钮，先确认再请主机清；确认之后主机收回了就不清。
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deleted_notes_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_remote_store_client.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_remote_generation.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/srs_remote_store_routes.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shelf/shelf.dart' as shelf;

import '../helpers/pump_real_until.dart';
import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';

const FushiClientUrl _peer = FushiClientUrl(
  url: 'http://host:8765',
  token: 'tok',
  hostId: 'host-1',
  deviceName: 'Host',
);

Finder _key(String id) => find.byKey(ValueKey<String>('srs-trash-$id'));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    resetInterconnectRaceCache();
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl candidate, String? hostId) async => true;
  });
  tearDown(() {
    debugInterconnectAddressProbeOverride = null;
    resetInterconnectRaceCache();
  });

  testWidgets('主机允许过才能永久删除；收回之后不清', (WidgetTester tester) async {
    Future<T> io<T>(Future<T> Function() body) async =>
        (await tester.runAsync(body)) as T;
    Future<void> until(bool Function() done, String what) async {
      // 等真实的读写时不推进假时钟：请求的超时按假时钟计，推快了会先到期。
      await pumpRealUntil(tester, done, what: what);
      await tester.pump(const Duration(seconds: 1));
    }

    bool allowed = false;
    // 专用端点收到的请求与回包。
    final List<String> purgeCalls = <String>[];
    final (FushiDatabase db, SrsDbStore host, List<String> notes) = await io(
      () async {
        final (FushiDatabase db, SrsDbStore s) = await openSrsTestStore();
        final List<String> notes = <String>[
          for (final String w in <String>['猫', '犬'])
            await s.createNote(
              noteTypeId: s.lapisNoteTypeId,
              fieldsById: <String, String>{
                srsLapisFieldId(kSrsTestProfile, 'Expression'): w,
              },
            ),
        ];
        for (final String id in notes) {
          await s.deleteNote(id);
        }
        return (db, s, notes);
      },
    );
    final SrsRemoteStoreService service = SrsRemoteStoreService(
      readStore: () async => host,
      readMedia: (String _) async => null as Uint8List?,
      mayPurge: (String token) async => allowed && token == 'tok',
    );
    // 通道按库里的配对行找主机：先登记配对。
    final SyncRepository repository = SyncRepository(db);
    await io(() async {
      await repository.setFushiClientUrls(const <FushiClientUrl>[_peer]);
      await repository.setInterconnectEnabled(true);
      return true;
    });
    SrsRemoteHostClient connect() => SrsRemoteHostClient(
      repository: repository,
      peer: _peer,
      httpClient: MockClient((http.Request r) async {
        final shelf.Request request = shelf.Request(
          r.method,
          Uri.parse('http://host${r.url.path}'),
          body: r.method == 'GET' ? null : r.body,
        );
        final shelf.Response res = r.url.path == kSrsRemotePurgePath
            ? await handleSrsRemotePurgeRequest(
                service,
                request,
                peerToken: 'tok',
              )
            : await handleSrsRemoteStoreRequest(
                service,
                request,
                r.method,
                r.url.path,
              );
        final String reply = await res.readAsString();
        if (r.url.path == kSrsRemotePurgePath) {
          purgeCalls.add('${r.method} ${res.statusCode} $reply');
        }
        return http.Response.bytes(
          utf8.encode(reply),
          res.statusCode,
          headers: res.headers,
        );
      }),
    );
    final SrsRemoteStore remote = await io(
      () => SrsRemoteStore.connect(connect(), engine: FfiFsrsEngine.create()),
    );

    int mounted = 0;
    Future<void> open() async {
      // 先拆掉上一次的页面：TranslationProvider 带 GlobalKey，直接换会把旧页面的状态搬过来。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey<int>(mounted++),
          overrides: <Override>[
            appProvider.overrideWith(
              (Ref ref) => AppModel(testPlatformServices()),
            ),
            ...srsCollectionScopeOverrides(remote),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              theme: buildFushiThemeData(
                scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                textTheme: Typography.material2021().black,
                glass: FushiGlassMaterial.off,
              ),
              builder: (BuildContext context, Widget? child) =>
                  FushiGlassScope(child: child!),
              home: const SrsDeletedNotesPage(),
            ),
          ),
        ),
      );
      await until(() => _key(notes[1]).evaluate().isNotEmpty, 'list');
    }

    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await open();
    expect(purgeCalls, <String>['GET 200 {"allowed":false}']);
    expect(_key('purge-all'), findsNothing);
    expect(find.textContaining(t.srs_trash_purge_needs_grant), findsOneWidget);

    allowed = true;
    await open();
    expect(purgeCalls.last, 'GET 200 {"allowed":true}');
    expect(find.textContaining(t.srs_trash_purge_needs_grant), findsNothing);
    final Finder title = find.text(t.srs_trash_purge_title(n: 1));
    Future<void> purge(int i) async {
      await tester.tap(_key('select-${notes[i]}'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(_key('purge-selected'));
      await until(() => title.evaluate().isNotEmpty, 'confirm');
      expect(find.textContaining(t.srs_trash_purge_remote), findsOneWidget);
    }

    await purge(0);
    await tester.tap(find.text(t.srs_trash_purge).last);
    await until(() => _key(notes[0]).evaluate().isEmpty, 'purged');
    expect((await io(() => host.trash())).entries.single.noteId, notes[1]);

    await purge(1);
    allowed = false;
    await tester.tap(find.text(t.srs_trash_purge).last);
    await until(
      () => purgeCalls.any((String c) => c.startsWith('POST 403')),
      'refused',
    );
    expect(title, findsNothing);
    expect((await io(() => host.trash())).entries.single.noteId, notes[1]);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(db.close);
  });
}
