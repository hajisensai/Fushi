import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/srs/donation/srs_donation_banner.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_page.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_platform_services.dart';

/// 服务端状态固定成给定值（不走网络）。
class _FixedStatus extends SrsDonationStatusNotifier {
  _FixedStatus(this.status);

  final SrsDonationStatus? status;

  @override
  Future<SrsDonationStatus?> build() async => status;
}

Widget _app({
  required bool apple,
  required Widget home,
  List<Override> overrides = const <Override>[],
}) => ProviderScope(
  overrides: <Override>[
    appProvider.overrideWith((Ref ref) => AppModel(testPlatformServices())),
    ...overrides,
  ],
  child: TranslationProvider(
    child: MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        textTheme: Typography.material2021().black,
        glass: FushiGlassMaterial.off,
        glassDesign: apple,
      ),
      builder: (BuildContext context, Widget? child) =>
          FushiGlassScope(child: child!),
      home: home,
    ),
  ),
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool apple in <bool>[false, true]) {
    final String ds = apple ? 'Apple' : 'M3E';

    testWidgets('[$ds] 横幅：首次 / 更新 / 旧格式三种文案与按钮', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final SrsHomeStats stats = SrsHomeStats(
        doneToday: 0,
        averageMsPerCard: 0,
        streak: 0,
        today: 40,
        countsByDay: const <int, int>{10: 1500, 39: 1700},
      );
      for (final SrsDonationPromptKind kind in SrsDonationPromptKind.values) {
        // 每种形态一个新 ProviderScope：重建时 Riverpod 不换 overrideWith 的 notifier。
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          _app(
            apple: apple,
            overrides: <Override>[
              srsHomeStatsProvider.overrideWith((Ref ref) async => stats),
              srsDonationPrefsProvider.overrideWithValue(
                const SrsDonationPrefsState(),
              ),
              srsDonationStatusProvider.overrideWith(
                () => _FixedStatus(
                  kind == SrsDonationPromptKind.donate
                      ? const SrsDonationStatus.none()
                      : SrsDonationStatus.donated((
                          reviews: 1200,
                          cards: 100,
                          updatedAt: DateTime(2026),
                          legacyFormat: kind == SrsDonationPromptKind.reformat,
                        )),
                ),
              ),
            ],
            home: FushiPageHost(child: SrsDonationBanner(kind: kind)),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('srs-donation-banner')),
          findsOneWidget,
        );
        expect(
          find.text(switch (kind) {
            SrsDonationPromptKind.donate => t.srs_donation_banner_body(n: 3200),
            SrsDonationPromptKind.update => t.srs_donation_banner_update_body(
              n: 2000,
            ),
            SrsDonationPromptKind.reformat => t.srs_donation_reformat_body,
            SrsDonationPromptKind.content => t.srs_donation_content_prompt_body,
          }),
          findsOneWidget,
        );
        expect(
          find.text(switch (kind) {
            SrsDonationPromptKind.reformat => t.srs_donation_reformat_title,
            SrsDonationPromptKind.content =>
              t.srs_donation_content_prompt_title,
            _ => t.srs_donation_banner_title,
          }),
          findsOneWidget,
        );
        expect(
          find.text(switch (kind) {
            SrsDonationPromptKind.donate => t.srs_donation_learn_more,
            SrsDonationPromptKind.content => t.srs_donation_content_prompt_open,
            _ => t.srs_donation_update,
          }),
          findsOneWidget,
        );
        expect(
          find.text(
            kind == SrsDonationPromptKind.content
                ? t.srs_donation_content_prompt_skip
                : t.srs_donation_later,
          ),
          findsOneWidget,
        );
        // 旧格式 / 新增内容提示只提示一次：没有「不再提示」。
        expect(
          find.text(t.srs_donation_never),
          kind == SrsDonationPromptKind.reformat ||
                  kind == SrsDonationPromptKind.content
              ? findsNothing
              : findsOneWidget,
        );
      }
    });

    // BUG-5566：预览要读全库（大库上二十多秒），页面不许等它——说明卡、同意文案与捐赠卡进页即显示，
    // 统计行显示「正在统计」，捐赠按钮在预览到之前禁用。
    testWidgets('[$ds] 捐赠页：库 / 预览没到时照常显示内容，不整页转圈', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final Completer<SrsDbStore?> never = Completer<SrsDbStore?>();
      await tester.pumpWidget(
        _app(
          apple: apple,
          overrides: <Override>[
            srsStoreProvider.overrideWith((Ref ref) => never.future),
            srsDonationPrefsProvider.overrideWithValue(
              const SrsDonationPrefsState(),
            ),
          ],
          home: const SrsDonationPage(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      for (final String key in <String>[
        'srs-donation-about',
        'srs-donation-consent',
        'srs-donation-card',
        'srs-donation-review-only',
        'srs-donation-includes-extras',
        'srs-donation-submit',
      ]) {
        expect(find.byKey(ValueKey<String>(key)), findsOneWidget, reason: key);
      }
      expect(find.text(t.srs_donation_stats_counting), findsOneWidget);
      expect(find.text(t.srs_donation_review_only), findsOneWidget);
      expect(
        tester
            .widget<FushiFilledButton>(
              find.byKey(const ValueKey<String>('srs-donation-submit')),
            )
            .onPressed,
        isNull,
      );
      // 预览没到不知道够不够门槛：不提前说「不够」。
      expect(
        find.byKey(const ValueKey<String>('srs-donation-below-threshold')),
        findsNothing,
      );
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      required String? recipient,
      required SrsDonationStatus status,
      SrsDonationPrefsState prefs = const SrsDonationPrefsState(),
    }) async {
      tester.view.physicalSize = const Size(1400, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final Completer<SrsDbStore?> never = Completer<SrsDbStore?>();
      await tester.pumpWidget(
        _app(
          apple: apple,
          overrides: <Override>[
            srsStoreProvider.overrideWith((Ref ref) => never.future),
            srsDonationPrefsProvider.overrideWithValue(prefs),
            srsDonationStatusProvider.overrideWith(() => _FixedStatus(status)),
            srsDonationContentRecipientProvider.overrideWithValue(recipient),
          ],
          home: const SrsDonationPage(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    bool switchOn(WidgetTester tester) => tester
        .widget<FushiSwitch>(
          find.byKey(const ValueKey<String>('srs-donation-content-switch')),
        )
        .value;

    final SrsDonationStatus donatedStatus = SrsDonationStatus.donated((
      reviews: 1200,
      cards: 100,
      updatedAt: DateTime(2026),
      legacyFormat: false,
    ), revlogFormat: true);

    testWidgets('[$ds] 捐赠页：收件人公钥没提交时「词与查词数据」显示暂不可用、关着、点不动', (
      WidgetTester tester,
    ) async {
      await pumpPage(
        tester,
        recipient: null,
        status: const SrsDonationStatus.none(),
      );
      expect(switchOn(tester), isFalse);
      expect(
        tester
            .widget<FushiSwitch>(
              find.byKey(const ValueKey<String>('srs-donation-content-switch')),
            )
            .onChanged,
        isNull,
      );
      expect(find.text(t.srs_donation_content_unavailable), findsOneWidget);
      expect(find.text(t.srs_donation_review_only), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-consent')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-decision')),
        findsNothing,
      );
    });

    testWidgets('[$ds] 捐赠页：新捐赠者默认开，带同意文案与排除牌组一行', (WidgetTester tester) async {
      await pumpPage(
        tester,
        recipient: 'age1test',
        status: const SrsDonationStatus.none(),
      );
      expect(switchOn(tester), isTrue);
      expect(find.text(t.srs_donation_content_toggle_on), findsOneWidget);
      expect(find.text(t.srs_donation_content_consent), findsOneWidget);
      expect(
        find.text(t.srs_donation_review_only_with_content),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-decks')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-decision')),
        findsNothing,
      );
    });

    testWidgets('[$ds] 捐赠页：按旧文案捐过、还没选 → 选择卡，开关关着（确认前不传）', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester, recipient: 'age1test', status: donatedStatus);
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-decision')),
        findsOneWidget,
      );
      expect(find.text(t.srs_donation_content_prompt_include), findsOneWidget);
      expect(find.text(t.srs_donation_content_prompt_skip), findsOneWidget);
      expect(switchOn(tester), isFalse);
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-decks')),
        findsNothing,
      );
    });

    testWidgets('[$ds] 捐赠页：选了不包含而服务端还有内容文件 → 说明下次更新时删掉', (
      WidgetTester tester,
    ) async {
      await pumpPage(
        tester,
        recipient: 'age1test',
        status: SrsDonationStatus.donated(
          (
            reviews: 1200,
            cards: 100,
            updatedAt: DateTime(2026),
            legacyFormat: false,
          ),
          revlogFormat: true,
          hasContent: true,
        ),
        prefs: const SrsDonationPrefsState(
          contentChoice: SrsDonationContentChoice.exclude,
          contentPrompted: true,
        ),
      );
      expect(switchOn(tester), isFalse);
      expect(find.text(t.srs_donation_content_server_delete), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-decision')),
        findsNothing,
      );
    });

    testWidgets('[$ds] 捐赠页：服务端上是旧格式时状态行说明可更新替换', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final Completer<SrsDbStore?> never = Completer<SrsDbStore?>();
      await tester.pumpWidget(
        _app(
          apple: apple,
          overrides: <Override>[
            srsStoreProvider.overrideWith((Ref ref) => never.future),
            srsDonationPrefsProvider.overrideWithValue(
              const SrsDonationPrefsState(),
            ),
            srsDonationStatusProvider.overrideWith(
              () => _FixedStatus(
                SrsDonationStatus.donated((
                  reviews: 1200,
                  cards: 100,
                  updatedAt: DateTime(2026),
                  legacyFormat: true,
                )),
              ),
            ),
          ],
          home: const SrsDonationPage(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.byKey(const ValueKey<String>('srs-donation-status-legacy')),
        findsOneWidget,
      );
      expect(find.text(t.srs_donation_status_legacy), findsOneWidget);
    });
  }
}

/// 横幅放进一个带 Material 祖先的页面里。
class FushiPageHost extends StatelessWidget {
  const FushiPageHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: child,
    ),
  );
}
