import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/manga_download_tasks_section.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart'
    show kMokuroMoeDownloadRuntime;
import 'package:fushi/src/pages/implementations/download_notice.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';

// 10-09 所有者：每个下载结果 / 任务都要标出下载方式（BT / 直链 / 扩展源）与
// 「外部来源」，首次 BT 下载前给一次 P2P 说明、首次从第三方游戏资源站下载前给一次
// 风险说明（同一个说明框按 kind 换文案；可勾「不再提示」，默认不勾）。

Widget _host(Widget child) => TranslationProvider(
  child: MaterialApp(
    theme: ThemeData(useMaterial3: true),
    home: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('download method mapping', () {
    test('discovery payload kind maps to BT or direct', () {
      expect(
        discoveryTransferMethodOf(DiscoveryPayloadKind.torrent),
        DownloadTransferMethod.torrent,
      );
      expect(
        discoveryTransferMethodOf(DiscoveryPayloadKind.httpFile),
        DownloadTransferMethod.direct,
      );
    });

    test('manga download runtime maps to method and external flag', () {
      expect(mangaDownloadSourceOf('mihon'), (
        method: DownloadTransferMethod.extension,
        external: true,
      ));
      expect(mangaDownloadSourceOf('aidoku'), (
        method: DownloadTransferMethod.extension,
        external: true,
      ));
      expect(mangaDownloadSourceOf(kMokuroMoeDownloadRuntime), (
        method: DownloadTransferMethod.direct,
        external: true,
      ));
      // 互联对端是用户自己的设备：HTTP 拉取，不算外部来源。
      expect(mangaDownloadSourceOf('interconnect'), (
        method: DownloadTransferMethod.direct,
        external: false,
      ));
      // Kavita 是用户自配的服务器：HTTP 直链，不算外部来源。
      expect(mangaDownloadSourceOf('kavita'), (
        method: DownloadTransferMethod.direct,
        external: false,
      ));
    });

    test('the notice preference is a known, per-install key', () {
      for (final String key in <String>[
        'p2p_download_notice_dismissed',
        'game_resource_notice_dismissed',
      ]) {
        expect(isKnownPreferenceKey(key), isTrue);
        expect(ProfileKeys.isExcludedPref(key), isTrue);
      }
    });
  });

  group('DownloadTaskCard source tags', () {
    testWidgets('renders the method and external tags', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const DownloadTaskCard(
            taskId: 'a',
            title: 'Some torrent',
            status: 'Downloading',
            details: SizedBox.shrink(),
            method: DownloadTransferMethod.torrent,
            externalSource: true,
          ),
        ),
      );
      expect(find.text(t.download_method_torrent), findsOneWidget);
      expect(find.text(t.download_source_external), findsOneWidget);
    });

    testWidgets('own-device direct download has no external tag', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const DownloadTaskCard(
            taskId: 'b',
            title: 'From my PC',
            status: 'Downloading',
            details: SizedBox.shrink(),
            method: DownloadTransferMethod.direct,
          ),
        ),
      );
      expect(find.text(t.download_method_direct), findsOneWidget);
      expect(find.text(t.download_source_external), findsNothing);
    });

    testWidgets('a non-download task shows no tags', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const DownloadTaskCard(
            taskId: 'c',
            title: 'Transcribe',
            status: 'Running',
            details: SizedBox.shrink(),
          ),
        ),
      );
      for (final DownloadTransferMethod m in DownloadTransferMethod.values) {
        expect(find.text(m.label), findsNothing);
      }
    });
  });

  group('P2P download notice', () {
    Future<DownloadNoticeResult?> open(
      WidgetTester tester,
      Future<void> Function() interact, {
      DownloadNoticeKind kind = DownloadNoticeKind.p2p,
    }) async {
      DownloadNoticeResult? result;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                result = await showDialog<DownloadNoticeResult>(
                  context: context,
                  builder: (_) => DownloadNoticeDialog(kind: kind),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await interact();
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('P2P notice shows the legal-risk warning above the body', (
      WidgetTester tester,
    ) async {
      await open(tester, () async {
        final Finder warning = find.byKey(
          const ValueKey<String>('download-notice-legal-warning'),
        );
        expect(warning, findsOneWidget);
        expect(
          find.descendant(
            of: warning,
            matching: find.text(t.download_p2p_notice_legal_warning),
          ),
          findsOneWidget,
        );
        expect(
          tester.getTopLeft(warning).dy,
          lessThan(tester.getTopLeft(find.text(t.download_p2p_notice_body)).dy),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('download-notice-cancel')),
        );
      });
    });

    testWidgets('game-resource notice has no P2P legal warning', (
      WidgetTester tester,
    ) async {
      await open(tester, () async {
        expect(
          find.byKey(const ValueKey<String>('download-notice-legal-warning')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('download-notice-cancel')),
        );
      }, kind: DownloadNoticeKind.gameResource);
    });

    testWidgets('"don\'t show again" starts unchecked', (
      WidgetTester tester,
    ) async {
      final DownloadNoticeResult? result = await open(tester, () async {
        expect(find.text(t.download_p2p_notice_body), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('download-notice-continue')),
        );
      });
      expect(result?.proceed, isTrue);
      expect(result?.dontShowAgain, isFalse);
    });

    testWidgets('ticking the box is reported on continue', (
      WidgetTester tester,
    ) async {
      final DownloadNoticeResult? result = await open(tester, () async {
        final Finder box = find.byKey(
          const ValueKey<String>('download-notice-dont-show'),
        );
        await tester.ensureVisible(box);
        await tester.pumpAndSettle();
        await tester.tap(box);
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('download-notice-continue')),
        );
      });
      expect(result?.proceed, isTrue);
      expect(result?.dontShowAgain, isTrue);
    });

    testWidgets('cancel aborts the download', (WidgetTester tester) async {
      final DownloadNoticeResult? result = await open(tester, () async {
        await tester.tap(
          find.byKey(const ValueKey<String>('download-notice-cancel')),
        );
      });
      expect(result?.proceed, isFalse);
    });

    testWidgets(
      'without a ProviderScope the notice throws instead of passing',
      (WidgetTester tester) async {
        late BuildContext captured;
        await tester.pumpWidget(
          _host(
            Builder(
              builder: (BuildContext context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        // 下载入口都在初始化完成后的界面里，宿主必有 ProviderScope：缺了是装配错，
        // 不当成「用户已勾过不再提示」放行。
        await expectLater(confirmP2pDownloadNotice(captured), throwsStateError);
        await expectLater(
          confirmDownloadNotice(captured, DownloadNoticeKind.gameResource),
          throwsStateError,
        );
      },
    );

    testWidgets('game resource notice shows the risk text and external tag', (
      WidgetTester tester,
    ) async {
      final DownloadNoticeResult? result = await open(tester, () async {
        expect(find.text(t.download_game_notice_title), findsOneWidget);
        expect(find.text(t.download_game_notice_body), findsOneWidget);
        expect(find.text(t.download_source_external), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('download-notice-continue')),
        );
      }, kind: DownloadNoticeKind.gameResource);
      expect(result?.proceed, isTrue);
      expect(result?.dontShowAgain, isFalse);
    });
  });
}
