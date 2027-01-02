// tests-for-changes: fushi/lib/src/pages/implementations/youtube_subscriptions_page.dart fushi/lib/src/media/video/youtube_subscriptions.dart packages/fushi_engine/lib/media/video/youtube_subscription_feed.dart

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/youtube_subscriptions.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/youtube_subscriptions_page.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

const String _canonicalChannel =
    'https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv';

void main() {
  group('youtubeSubscriptionErrorMessage', () {
    setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

    test('5xx 与 429 服务暂不可用时提示具体 HTTP 状态码', () {
      for (final int status in <int>[500, 502, 503, 504, 429]) {
        final String msg = youtubeSubscriptionErrorMessage(
          YoutubeSubscriptionFeedException(
            YoutubeSubscriptionFeedErrorKind.serviceUnavailable,
            'YouTube HTTP $status',
            statusCode: status,
          ),
        );
        expect(msg, t.video_youtube_service_unavailable(code: status));
        expect(msg, contains('$status'));
      }
    });

    test('链接格式无效与找不到频道/播放列表各有明确提示', () {
      expect(
        youtubeSubscriptionErrorMessage(const FormatException('bad url')),
        t.video_youtube_invalid_subscription,
      );
      expect(
        youtubeSubscriptionErrorMessage(
          YoutubeSubscriptionFeedException(
            YoutubeSubscriptionFeedErrorKind.invalidLink,
            'YouTube HTTP 404',
            statusCode: 404,
          ),
        ),
        t.video_youtube_subscription_not_found,
      );
    });

    test('本地超时、HTTP 408 与底层连接超时均提示网络超时', () {
      expect(
        youtubeSubscriptionErrorMessage(TimeoutException('timed out')),
        t.video_youtube_timeout,
      );
      expect(
        youtubeSubscriptionErrorMessage(
          YoutubeSubscriptionFeedException(
            YoutubeSubscriptionFeedErrorKind.timeout,
            'YouTube HTTP 408',
            statusCode: 408,
          ),
        ),
        t.video_youtube_timeout,
      );
      expect(
        youtubeSubscriptionErrorMessage(
          const SocketException('Connection timed out'),
        ),
        t.video_youtube_timeout,
      );
      expect(
        youtubeSubscriptionErrorMessage(
          http.ClientException('Connection timed out'),
        ),
        t.video_youtube_timeout,
      );
    });

    test('其余网络与非预期响应回退到通用失败提示', () {
      expect(
        youtubeSubscriptionErrorMessage(
          const SocketException('Failed host lookup'),
        ),
        t.video_youtube_action_failed,
      );
      expect(
        youtubeSubscriptionErrorMessage(
          YoutubeSubscriptionFeedException(
            YoutubeSubscriptionFeedErrorKind.invalidResponse,
            'Invalid YouTube feed XML',
          ),
        ),
        t.video_youtube_action_failed,
      );
      expect(
        youtubeSubscriptionErrorMessage(StateError('unexpected')),
        t.video_youtube_action_failed,
      );
    });
  });

  group('YoutubeSubscriptionsPage 添加订阅提示分流与失败保留链接', () {
    late FushiDatabase db;
    late PreferencesRepository prefs;
    late Future<YoutubeSubscriptionFeed> Function(String) loadFeed;

    setUp(() async {
      LocaleSettings.setLocale(AppLocale.zhCn);
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      loadFeed = (String _) async => const YoutubeSubscriptionFeed(
        url: _canonicalChannel,
        title: 'Sample Channel',
        videos: <YoutubeSubscriptionVideo>[],
      );
    });

    tearDown(() async {
      prefs.dispose();
      await db.close();
    });

    Widget buildPage() => ProviderScope(
      overrides: <Override>[
        youtubeSubscriptionsProvider(prefs).overrideWith(
          (Ref ref) =>
              YoutubeSubscriptions(prefs, load: (String url) => loadFeed(url)),
        ),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: YoutubeSubscriptionsPage(
              repository: VideoBookRepository(db),
              prefs: prefs,
              openVideoBook:
                  ({
                    required BuildContext context,
                    required VideoBookRepository repo,
                    required String bookUid,
                  }) async {},
              navigation: const Text('Subscriptions'),
            ),
          ),
        ),
      ),
    );

    String currentDialogInput(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    testWidgets('503/超时/无效链接分流提示且保留输入链接，取消不丢草稿，添加成功后清空草稿', (
      WidgetTester tester,
    ) async {
      const String handleUrl = 'https://www.youtube.com/@sample';
      final List<String> requested = <String>[];
      loadFeed = (String input) async {
        requested.add(input);
        throw YoutubeSubscriptionFeedException(
          YoutubeSubscriptionFeedErrorKind.serviceUnavailable,
          'YouTube HTTP 503',
          statusCode: 503,
        );
      };

      await tester.pumpWidget(buildPage());
      await tester.pumpAndSettle();

      // 1) 首次打开输入框为空，输入链接后遇到 HTTP 503。
      await tester.tap(find.byTooltip(t.video_youtube_subscribe));
      await tester.pumpAndSettle();
      expect(currentDialogInput(tester), isEmpty);

      await tester.enterText(find.byType(EditableText), handleUrl);
      await tester.pump();
      await tester.tap(find.text(t.dialog_ok));
      await tester.pumpAndSettle();

      expect(requested, <String>[handleUrl]);
      expect(
        find.text(t.video_youtube_service_unavailable(code: 503)),
        findsOneWidget,
      );
      expect(find.text(t.video_youtube_action_failed), findsNothing);

      // 2) 再次通过空态主按钮打开输入框：原链接自动带回，直接点确定重试并触发超时。
      loadFeed = (String input) async {
        requested.add(input);
        throw TimeoutException('timed out');
      };
      await tester.tap(
        find.widgetWithText(FushiFilledButton, t.video_youtube_subscribe),
      );
      await tester.pumpAndSettle();
      expect(currentDialogInput(tester), handleUrl);

      await tester.tap(find.text(t.dialog_ok));
      await tester.pumpAndSettle();
      expect(requested, <String>[handleUrl, handleUrl]);
      expect(find.text(t.video_youtube_timeout), findsOneWidget);

      // 3) 再次打开点取消，草稿链接仍然保留；再打开改为找不到频道（404）仍提示准确并保留新链接。
      await tester.tap(find.byTooltip(t.video_youtube_subscribe));
      await tester.pumpAndSettle();
      expect(currentDialogInput(tester), handleUrl);
      await tester.tap(find.text(t.dialog_cancel));
      await tester.pumpAndSettle();

      const String missingUrl = 'https://www.youtube.com/@missing';
      loadFeed = (String input) async {
        requested.add(input);
        throw YoutubeSubscriptionFeedException(
          YoutubeSubscriptionFeedErrorKind.invalidLink,
          'YouTube HTTP 404',
          statusCode: 404,
        );
      };
      await tester.tap(find.byTooltip(t.video_youtube_subscribe));
      await tester.pumpAndSettle();
      expect(currentDialogInput(tester), handleUrl);

      await tester.enterText(find.byType(EditableText), missingUrl);
      await tester.pump();
      await tester.tap(find.text(t.dialog_ok));
      await tester.pumpAndSettle();
      expect(find.text(t.video_youtube_subscription_not_found), findsOneWidget);

      // 4) 本地格式无效（FormatException）提示链接格式错误并保留刚才输入。
      const String badUrl = 'https://example.com/not-youtube';
      loadFeed = (String input) async {
        requested.add(input);
        throw const FormatException('Expected a YouTube URL');
      };
      await tester.tap(find.byTooltip(t.video_youtube_subscribe));
      await tester.pumpAndSettle();
      expect(currentDialogInput(tester), missingUrl);

      await tester.enterText(find.byType(EditableText), badUrl);
      await tester.pump();
      await tester.tap(find.text(t.dialog_ok));
      await tester.pumpAndSettle();
      expect(find.text(t.video_youtube_invalid_subscription), findsOneWidget);

      // 5) 最终恢复成功：带回刚才链接，改为有效频道并添加成功，之后再打开输入框应清空。
      loadFeed = (String input) async {
        requested.add(input);
        return const YoutubeSubscriptionFeed(
          url: _canonicalChannel,
          title: 'Sample Channel',
          videos: <YoutubeSubscriptionVideo>[],
        );
      };
      await tester.tap(find.byTooltip(t.video_youtube_subscribe));
      await tester.pumpAndSettle();
      expect(currentDialogInput(tester), badUrl);

      await tester.enterText(find.byType(EditableText), handleUrl);
      await tester.pump();
      await tester.tap(find.text(t.dialog_ok));
      await tester.pumpAndSettle();

      expect(find.text('Sample Channel'), findsOneWidget);

      await tester.tap(find.byTooltip(t.video_youtube_subscribe));
      await tester.pumpAndSettle();
      expect(currentDialogInput(tester), isEmpty);

      await tester.tap(find.text(t.dialog_cancel));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
