// Kavita 系列网格：下一页失败时页尾要给「重试」，已有的条目保留。
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_browse_page.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/shortcut_scope.dart';

void main() {
  testWidgets('下一页失败：给重试、不反复请求，重试后接上', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    bool down = true;
    int secondPage = 0;
    final KavitaServerConfig server = KavitaServerConfig(
      id: 'srv',
      name: 'n',
      serverUrl: Uri.parse('https://kavita.example.com'),
      apiKey: 'K',
      enabled: true,
    );
    final KavitaApi api = KavitaApi(
      serverUrl: 'https://kavita.example.com',
      apiKey: 'K',
      client: MockClient((http.Request r) async {
        if (r.url.path == '/api/Plugin/authenticate') {
          return http.Response('{"token":"jwt"}', 200);
        }
        if (r.url.path != '/api/Series/all-v2') {
          return http.Response('not found', 404);
        }
        final int page = int.parse(r.url.queryParameters['PageNumber']!);
        if (page == 2) {
          secondPage++;
          if (down) return http.Response('down', 503);
        }
        return http.Response(
          jsonEncode(<Object?>[
            for (int i = 0; i < 20; i++)
              <String, Object?>{
                'id': page * 100 + i,
                'name': 'S$page-$i',
                'libraryId': 1,
                'format': KavitaFormat.archive,
                'pages': 10,
                'pagesRead': 0,
              },
          ]),
          200,
          headers: <String, String>{
            'content-type': 'application/json',
            'pagination': jsonEncode(<String, Object?>{
              'currentPage': page,
              'itemsPerPage': 20,
              'totalItems': 40,
              'totalPages': 2,
            }),
          },
        );
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              home: KavitaSeriesGridPage(
                server: server,
                library: const KavitaLibrary(id: 1, name: 'L', type: 0),
                apiFor: (_) => api,
              ),
            ),
          ),
        ),
      ),
    );
    final Finder retry = find.text(t.retry);
    const Duration step = Duration(milliseconds: 100);
    bool shown(String prefix) => find
        .byWidgetPredicate((Widget w) {
          final Key? key = w.key;
          return key is ValueKey<String> && key.value.startsWith(prefix);
        })
        .evaluate()
        .isNotEmpty;

    await pumpRealUntil(
      tester,
      () => shown('kavita_series_1'),
      what: '第一页',
      pumpStep: step,
    );
    final Finder list = find.byType(CustomScrollView);
    await pumpRealUntil(
      tester,
      () {
        final ScrollPosition position = tester
            .state<ScrollableState>(
              find
                  .descendant(of: list, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        position.jumpTo(position.maxScrollExtent);
        return retry.evaluate().isNotEmpty;
      },
      what: '第二页失败、页尾给重试',
      pumpStep: step,
    );
    expect(shown('kavita_series_119'), isTrue, reason: '已有条目保留');
    await tester.drag(list, const Offset(0, 300));
    await tester.pump(step);
    await tester.drag(list, const Offset(0, -900));
    await pumpRealUntil(
      tester,
      () => retry.hitTestable().evaluate().isNotEmpty,
      what: '回到页尾',
      pumpStep: step,
      minRounds: 10,
    );
    expect(secondPage, 1, reason: '失败后滚动不自动重试');

    down = false;
    await tester.tap(retry);
    await pumpRealUntil(
      tester,
      () => retry.evaluate().isEmpty && shown('kavita_series_2'),
      what: '重试后第二页接上',
      pumpStep: step,
    );
    expect(secondPage, 2);
  });
}
