import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/srs/donation/srs_donation_banner.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_exclusions.dart';
import 'package:fushi/src/srs/donation/srs_donation_flow.dart';
import 'package:fushi/src/srs/donation/srs_donation_page.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsDeckTree, SrsDeckView, SrsTimeSource;
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart' show PackageInfo;

import '../../helpers/pump_real_until.dart';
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
            home: FushiPageHost(
              child: SrsDonationBanner(
                kind: kind,
                totalReviews: stats.totalReviews,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('srs-donation-banner')),
          findsOneWidget,
        );
        final Finder body = find.text(switch (kind) {
          SrsDonationPromptKind.donate => t.srs_donation_banner_body(n: 3200),
          SrsDonationPromptKind.update => t.srs_donation_banner_update_body(
            n: 2000,
          ),
          SrsDonationPromptKind.reformat => t.srs_donation_reformat_body,
          SrsDonationPromptKind.content => t.srs_donation_content_prompt_body,
        });
        expect(body, findsOneWidget);
        expect(
          tester.renderObject<RenderBox>(body).constraints.maxWidth,
          greaterThan(300),
          reason: '按钮文字再长也不把正文挤成窄柱',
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

    testWidgets('[$ds] 横幅宽屏：Fushi 压成一行、中性卡底；Apple 竖排、主色卡底', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          apple: apple,
          overrides: <Override>[
            srsDonationPrefsProvider.overrideWithValue(
              const SrsDonationPrefsState(),
            ),
            srsDonationStatusProvider.overrideWith(
              () => _FixedStatus(const SrsDonationStatus.none()),
            ),
          ],
          home: const FushiPageHost(
            child: SrsDonationBanner(
              kind: SrsDonationPromptKind.donate,
              totalReviews: 3200,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Rect body = tester.getRect(
        find.text(t.srs_donation_banner_body(n: 3200)),
      );
      final Rect open = tester.getRect(
        find.byKey(const ValueKey<String>('srs-donation-banner-open')),
      );
      if (apple) {
        expect(open.top, greaterThanOrEqualTo(body.bottom));
      } else {
        expect(open.left, greaterThanOrEqualTo(body.right));
        expect(open.top, lessThan(body.bottom));
      }
      expect(
        tester
            .widget<FushiCard>(
              find.byKey(const ValueKey<String>('srs-donation-banner')),
            )
            .tone,
        apple ? FushiCardTone.primary : FushiCardTone.neutral,
      );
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
      List<Override> extra = const <Override>[],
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
            if (extra.isEmpty)
              srsDonationPrefsProvider.overrideWithValue(prefs),
            srsDonationStatusProvider.overrideWith(() => _FixedStatus(status)),
            srsDonationContentRecipientProvider.overrideWithValue(recipient),
            ...extra,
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

    testWidgets('[$ds] 捐赠页：已关掉而服务端还留着内容文件 → 出「立即删除」一行', (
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
      expect(find.text(t.srs_donation_content_server_left), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-delete')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-decision')),
        findsNothing,
      );
    });

    /// 关掉开关的端到端：真偏好库（内存 DB）、假服务端。[respond] 回 DELETE …/content 的响应。
    Future<({PreferencesRepository prefs, List<http.Request> seen})> pumpToggle(
      WidgetTester tester, {
      required Future<http.Response> Function(http.Request r) respond,
    }) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final PreferencesRepository prefs = PreferencesRepository(db);
      await tester.runAsync(prefs.loadFromDb);
      await tester.runAsync(
        () => SrsDonationPrefs(
          prefs,
        ).setContentChoice(SrsDonationContentChoice.include),
      );
      final List<http.Request> seen = <http.Request>[];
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
        extra: <Override>[
          preferencesRepositoryProvider.overrideWithValue(prefs),
          srsDonationPrefsProvider.overrideWith((Ref ref) {
            ref.watch(srsDonationPrefsRevisionProvider);
            return SrsDonationPrefs(prefs).read();
          }),
          srsDonationIdentityProvider.overrideWith(
            (Ref ref) async => (donorId: 'a' * 32, donorKey: 'b' * 64),
          ),
          srsDonationClientProvider.overrideWithValue(
            SrsDonationClient(
              clientFactory: () => MockClient((http.Request r) {
                seen.add(r);
                return respond(r);
              }),
            ),
          ),
          srsDonationPendingRootProvider.overrideWithValue(
            () async => Directory(
              '${Directory.systemTemp.path}/fushi_no_such_pending_dir',
            ),
          ),
        ],
      );
      expect(switchOn(tester), isTrue);
      return (prefs: prefs, seen: seen);
    }

    /// 点开关后等删除请求真的走完：页面落到 [settled] 描述的终态为止（只看状态，
    /// 不按轮数封顶）。
    Future<void> tapSwitch(
      WidgetTester tester, {
      required String what,
      required bool Function() settled,
    }) async {
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-donation-content-switch')),
      );
      await pumpRealUntil(tester, settled, what: what);
    }

    testWidgets('[$ds] 捐赠页：关掉词与查词数据立即删服务端上的内容文件，删成了才记成不包含', (
      WidgetTester tester,
    ) async {
      final (
        :PreferencesRepository prefs,
        :List<http.Request> seen,
      ) = await pumpToggle(
        tester,
        respond: (http.Request r) async => http.Response(
          '{"donated":true,"reviews":1200,"cards":100,"updatedAt":1000,'
          '"format":"revlog"}',
          200,
        ),
      );
      await tapSwitch(
        tester,
        what: '删除请求成功后开关关上',
        settled: () =>
            seen.isNotEmpty &&
            !switchOn(tester) &&
            SrsDonationPrefs(prefs).read().contentChoice ==
                SrsDonationContentChoice.exclude,
      );
      expect(seen, hasLength(1));
      expect(seen.single.method, 'DELETE');
      expect(seen.single.url.path, '/v1/srs-donations/${'a' * 32}/content');
      expect(seen.single.headers['Authorization'], 'Bearer ${'b' * 64}');
      expect(
        SrsDonationPrefs(prefs).read().contentChoice,
        SrsDonationContentChoice.exclude,
      );
      expect(switchOn(tester), isFalse);
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-delete-row')),
        findsNothing,
      );
    });

    testWidgets('[$ds] 捐赠页：删服务端内容失败 → 开关保持开、偏好不变、出失败说明与重试', (
      WidgetTester tester,
    ) async {
      int calls = 0;
      final (
        :PreferencesRepository prefs,
        :List<http.Request> seen,
      ) = await pumpToggle(
        tester,
        respond: (http.Request r) async => ++calls == 1
            ? http.Response('down', 503)
            : http.Response(
                '{"donated":true,"reviews":1200,"cards":100,'
                '"updatedAt":1000,"format":"revlog"}',
                200,
              ),
      );
      final Finder failed = find.text(
        t.srs_donation_content_delete_failed(error: 'HTTP 503'),
      );
      await tapSwitch(
        tester,
        what: '删除请求失败后出失败说明',
        settled: () => failed.evaluate().isNotEmpty,
      );
      expect(seen, hasLength(1));
      expect(
        SrsDonationPrefs(prefs).read().contentChoice,
        SrsDonationContentChoice.include,
      );
      expect(switchOn(tester), isTrue);
      expect(
        find.text(t.srs_donation_content_delete_failed(error: 'HTTP 503')),
        findsOneWidget,
      );
      // 重试成功：记成不包含，失败一行消失。
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-donation-content-delete')),
      );
      await pumpRealUntil(
        tester,
        () =>
            seen.length == 2 &&
            !switchOn(tester) &&
            SrsDonationPrefs(prefs).read().contentChoice ==
                SrsDonationContentChoice.exclude,
        what: '重试删除成功后开关关上',
      );
      expect(seen, hasLength(2));
      expect(
        SrsDonationPrefs(prefs).read().contentChoice,
        SrsDonationContentChoice.exclude,
      );
      expect(switchOn(tester), isFalse);
      expect(
        find.byKey(const ValueKey<String>('srs-donation-content-delete-row')),
        findsNothing,
      );
    });

    testWidgets('[$ds] BUG-6489 捐赠页：名单改了而旧内容还没删掉 → 出说明与重试，删成后说明更新时重传', (
      WidgetTester tester,
    ) async {
      final Directory pending = Directory.systemTemp.createTempSync(
        'fushi_donation_purge_',
      );
      addTearDown(() => pending.deleteSync(recursive: true));
      final ({String donorId, String donorKey}) id = srsDonationIdentity('p1');
      bool online = false;
      final List<http.Request> seen = <http.Request>[];
      final SrsDonationClient client = SrsDonationClient(
        clientFactory: () => MockClient((http.Request r) async {
          seen.add(r);
          return online
              ? http.Response(
                  '{"donated":true,"reviews":1200,"cards":100,'
                  '"updatedAt":1000,"format":"revlog"}',
                  200,
                )
              : http.Response('down', 503);
        }),
      );
      await tester.runAsync(() async {
        final SrsDonationExclusions offline = SrsDonationExclusions(
          client: () => client,
          pendingRoot: () =>
              () async => pending,
        );
        await offline.changeDecks('p1', () async {});
        expect(await offline.flush(), isFalse);
      });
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
        extra: <Override>[
          srsDonationPrefsProvider.overrideWithValue(
            const SrsDonationPrefsState(
              contentChoice: SrsDonationContentChoice.include,
              contentPrompted: true,
            ),
          ),
          srsDonationIdentityProvider.overrideWith((Ref ref) async => id),
          srsDonationClientProvider.overrideWithValue(client),
          srsDonationPendingRootProvider.overrideWithValue(() async => pending),
        ],
      );
      final Finder row = find.byKey(
        const ValueKey<String>('srs-donation-purge-row'),
      );
      expect(row, findsOneWidget);
      expect(find.text(t.srs_donation_content_purge_pending), findsOneWidget);
      online = true;
      seen.clear();
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-donation-purge-retry')),
      );
      await pumpRealUntil(
        tester,
        () =>
            row.evaluate().isEmpty &&
            find.text(t.srs_donation_content_reupload).evaluate().isNotEmpty,
        what: '补删成功后提示行消失、开关说明改成更新时重传',
      );
      expect(seen.single.method, 'DELETE');
      expect(switchOn(tester), isTrue, reason: '仍同意提供，只是要按新名单重传');
      // 结果 toast 的定时器走完。
      await tester.pump(const Duration(seconds: 10));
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

  group('BUG-6315 / BUG-5599：异步操作中途退出捐赠页仍完成状态与偏好落盘', () {
    const String donorId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const String donorKey =
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

    /// true = 用户切到了另一个 profile（捐赠身份随之换掉）。
    final StateProvider<bool> switched = StateProvider<bool>(
      (Ref ref) => false,
    );

    Future<
      ({
        PreferencesRepository prefs,
        ProviderContainer container,
        GlobalKey<NavigatorState> navKey,
      })
    >
    pumpPushedDonationPage(
      WidgetTester tester, {
      required SrsDonationStatus initialStatus,
      required Future<http.Response> Function(http.Request r) respond,
      required List<http.Request> seen,
      SrsDonationContentChoice initialChoice = SrsDonationContentChoice.include,
      DateTime? initialSnoozeNow,
      Directory? pendingDir,
      SrsDbStore? store,
      SrsDonationPreview? cachedPreview,
      SrsDonationRunner? runner,
    }) async {
      tester.view.physicalSize = const Size(1400, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final PreferencesRepository prefs = PreferencesRepository(db);
      await tester.runAsync(prefs.loadFromDb);
      await tester.runAsync(
        () => SrsDonationPrefs(prefs).setContentChoice(initialChoice),
      );
      if (initialSnoozeNow != null) {
        await tester.runAsync(
          () => SrsDonationPrefs(prefs).snooze(initialSnoozeNow),
        );
      }

      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      final Directory effectivePending =
          pendingDir ??
          Directory('${Directory.systemTemp.path}/fushi_no_such_pending_dir');
      final Completer<SrsDbStore?> neverStore = Completer<SrsDbStore?>();
      final DateTime now = DateTime(2026, 6, 1);

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => _TestDonationAppModel()),
            preferencesRepositoryProvider.overrideWithValue(prefs),
            srsStoreProvider.overrideWith(
              (Ref ref) => store != null
                  ? Future<SrsDbStore?>.value(store)
                  : neverStore.future,
            ),
            srsDonationPrefsProvider.overrideWith((Ref ref) {
              ref.watch(srsDonationPrefsRevisionProvider);
              return SrsDonationPrefs(prefs).read();
            }),
            srsDonationIdentityProvider.overrideWith((Ref ref) async {
              if (ref.watch(switched)) {
                return (donorId: 'c' * 32, donorKey: 'd' * 64);
              }
              return store != null
                  ? srsDonationIdentity(store.profileUid)
                  : (donorId: donorId, donorKey: donorKey);
            }),
            srsDonationStatusProvider.overrideWith(
              () => _FixedStatus(initialStatus),
            ),
            srsDonationContentRecipientProvider.overrideWithValue('age1test'),
            srsDonationClockProvider.overrideWithValue(() => now),
            srsDonationClientProvider.overrideWithValue(
              SrsDonationClient(
                clientFactory: () => MockClient((http.Request r) {
                  seen.add(r);
                  return respond(r);
                }),
              ),
            ),
            srsDonationPendingRootProvider.overrideWithValue(
              () async => effectivePending,
            ),
            if (store != null && cachedPreview != null)
              srsDonationPreviewCacheProvider.overrideWith(
                (Ref ref) => (
                  profileUid: store.profileUid,
                  fingerprint: store.contentFingerprint,
                  preview: cachedPreview,
                ),
              ),
            if (runner != null)
              srsDonationRunnerProvider.overrideWithValue(runner),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navKey,
              theme: buildFushiThemeData(
                scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                textTheme: Typography.material2021().black,
                glass: FushiGlassMaterial.off,
                glassDesign: false,
              ),
              builder: (BuildContext context, Widget? child) =>
                  FushiGlassScope(child: child!),
              home: const Scaffold(body: SizedBox.shrink()),
            ),
          ),
        ),
      );
      await tester.pump();
      unawaited(
        navKey.currentState!.push<void>(
          MaterialPageRoute<void>(builder: (_) => const SrsDonationPage()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final ProviderContainer container = ProviderScope.containerOf(
        navKey.currentContext!,
        listen: false,
      );
      return (prefs: prefs, container: container, navKey: navKey);
    }

    testWidgets('关掉词与查词数据期间退出页面：DELETE 完成后状态与 exclude 偏好照常落盘且零报错', (
      WidgetTester tester,
    ) async {
      final int errorsBefore = ErrorLogService.instance.entries.length;
      final List<http.Request> seen = <http.Request>[];
      final Completer<http.Response> deleteCompleter =
          Completer<http.Response>();

      final (
        :PreferencesRepository prefs,
        :ProviderContainer container,
        :GlobalKey<NavigatorState> navKey,
      ) = await pumpPushedDonationPage(
        tester,
        initialStatus: SrsDonationStatus.donated(
          (
            reviews: 1200,
            cards: 100,
            updatedAt: DateTime(2026),
            legacyFormat: false,
          ),
          revlogFormat: true,
          hasContent: true,
        ),
        seen: seen,
        respond: (http.Request r) => deleteCompleter.future,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('srs-donation-content-switch')),
      );
      await pumpRealUntil(
        tester,
        () => seen.length == 1,
        what: 'DELETE .../content 已发出',
      );
      expect(seen.single.method, 'DELETE');
      expect(seen.single.url.path, '/v1/srs-donations/$donorId/content');

      // 请求在途时离开捐赠页（dispose ConsumerState）。
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SrsDonationPage), findsNothing);

      // 完成服务端删除：不得因 WidgetRef 已销毁抛 StateError，偏好与状态必须落盘。
      deleteCompleter.complete(
        http.Response(
          '{"donated":true,"reviews":1200,"cards":100,"updatedAt":1000,'
          '"format":"revlog"}',
          200,
        ),
      );
      await pumpRealUntil(
        tester,
        () =>
            SrsDonationPrefs(prefs).read().contentChoice ==
                SrsDonationContentChoice.exclude &&
            container.read(srsDonationStatusProvider).valueOrNull?.hasContent ==
                false,
        what: '离页后状态与 exclude 偏好落盘',
      );
      expect(tester.takeException(), isNull);
      expect(ErrorLogService.instance.entries.length, errorsBefore);
    });

    testWidgets('离开页面后又切了 profile：上一个 profile 的结果不写进新 profile 的状态与偏好', (
      WidgetTester tester,
    ) async {
      final List<http.Request> seen = <http.Request>[];
      final Completer<http.Response> deleteCompleter =
          Completer<http.Response>();
      final (
        :PreferencesRepository prefs,
        :ProviderContainer container,
        :GlobalKey<NavigatorState> navKey,
      ) = await pumpPushedDonationPage(
        tester,
        initialStatus: SrsDonationStatus.donated(
          (
            reviews: 1200,
            cards: 100,
            updatedAt: DateTime(2026),
            legacyFormat: false,
          ),
          revlogFormat: true,
          hasContent: true,
        ),
        seen: seen,
        respond: (http.Request r) => deleteCompleter.future,
      );
      // 直接驱动 notifier：要等的是整段写流程返回，不是某个落盘的副作用。
      bool finished = false;
      unawaited(
        container
            .read(srsDonationStatusProvider.notifier)
            .turnContentOff()
            .whenComplete(() => finished = true),
      );
      await pumpRealUntil(
        tester,
        () => seen.length == 1,
        what: 'DELETE .../content 已发出',
      );
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      container.read(switched.notifier).state = true;
      deleteCompleter.complete(
        http.Response(
          '{"donated":true,"reviews":1200,"cards":100,"updatedAt":1000,'
          '"format":"revlog"}',
          200,
        ),
      );
      // 屏障：写流程结束时偏好与状态都已落定。
      await pumpRealUntil(tester, () => finished, what: '写流程结束');
      expect(
        SrsDonationPrefs(prefs).read().contentChoice,
        SrsDonationContentChoice.include,
      );
      expect(
        container.read(srsDonationStatusProvider).valueOrNull?.hasContent,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('上传捐赠期间退出页面（BUG-5599）：完成后状态更新、snooze 清除且零报错', (
      WidgetTester tester,
    ) async {
      final int errorsBefore = ErrorLogService.instance.entries.length;
      final List<http.Request> seen = <http.Request>[];
      final Completer<SrsDonationStatus> uploadCompleter =
          Completer<SrsDonationStatus>();
      bool runnerStarted = false;
      final _FakeDonationStore store = _FakeDonationStore();

      final (
        :PreferencesRepository prefs,
        :ProviderContainer container,
        :GlobalKey<NavigatorState> navKey,
      ) = await pumpPushedDonationPage(
        tester,
        initialStatus: const SrsDonationStatus.none(),
        initialChoice: SrsDonationContentChoice.exclude,
        initialSnoozeNow: DateTime(2026, 6, 1),
        store: store,
        cachedPreview: SrsDonationPreview(
          reviewCount: 1500,
          cardCount: 120,
          firstReviewAt: DateTime(2026, 1, 1),
        ),
        seen: seen,
        respond: (http.Request r) async => http.Response('{}', 200),
        runner:
            ({
              required SrsDbStore store,
              required SrsDonationClient client,
              required String appVersion,
              required void Function(SrsDonationPhase phase) onPhase,
              SrsDonationContentPlan? content,
              SrsDonationProgress? onProgress,
              Future<Directory> Function()? tempRoot,
              Future<Directory> Function()? pendingRoot,
            }) {
              runnerStarted = true;
              onPhase(SrsDonationPhase.uploading);
              return uploadCompleter.future;
            },
      );

      expect(SrsDonationPrefs(prefs).read().snoozeUntil, isNotNull);
      await tester.tap(
        find.byKey(const ValueKey<String>('srs-donation-submit')),
      );
      await pumpRealUntil(tester, () => runnerStarted, what: '捐赠上传已开始');

      // 上传在途时退出捐赠页。
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SrsDonationPage), findsNothing);

      // 完成上传：状态必须更新为 donated，snooze 必须清除，且零异常/错误日志。
      uploadCompleter.complete(
        SrsDonationStatus.donated((
          reviews: 1500,
          cards: 120,
          updatedAt: DateTime(2026, 6, 1),
          legacyFormat: false,
        ), revlogFormat: true),
      );
      await pumpRealUntil(
        tester,
        () =>
            container.read(srsDonationStatusProvider).valueOrNull?.donated ==
                true &&
            SrsDonationPrefs(prefs).read().snoozeUntil == null,
        what: '离页后捐赠状态落盘且 snooze 清空',
      );
      expect(tester.takeException(), isNull);
      expect(ErrorLogService.instance.entries.length, errorsBefore);
    });

    testWidgets('撤回捐赠期间退出页面：DELETE 完成后状态置 none、待补传清理且零报错', (
      WidgetTester tester,
    ) async {
      final int errorsBefore = ErrorLogService.instance.entries.length;
      final List<http.Request> seen = <http.Request>[];
      final Completer<http.Response> withdrawCompleter =
          Completer<http.Response>();
      final Directory pendingDir = Directory.systemTemp.createTempSync(
        'srs_donation_withdraw_pop_',
      );
      addTearDown(() {
        if (pendingDir.existsSync()) pendingDir.deleteSync(recursive: true);
      });
      final File pendingFile = File(
        '${pendingDir.path}/$donorId-1000-0.extras.json.gz',
      )..writeAsBytesSync(<int>[1, 2, 3]);

      final (
        :PreferencesRepository prefs,
        :ProviderContainer container,
        :GlobalKey<NavigatorState> navKey,
      ) = await pumpPushedDonationPage(
        tester,
        initialStatus: SrsDonationStatus.donated((
          reviews: 1200,
          cards: 100,
          updatedAt: DateTime(2026),
          legacyFormat: false,
        ), revlogFormat: true),
        pendingDir: pendingDir,
        seen: seen,
        respond: (http.Request r) => withdrawCompleter.future,
      );
      expect(prefs, isNotNull);

      await tester.tap(
        find.byKey(const ValueKey<String>('srs-donation-withdraw')),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text(t.srs_donation_withdraw).last);
      await pumpRealUntil(
        tester,
        () => seen.length == 1,
        what: 'DELETE 撤回请求已发出',
      );
      expect(seen.single.method, 'DELETE');
      expect(seen.single.url.path, '/v1/srs-donations/$donorId');

      // 撤回在途时退出捐赠页。
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SrsDonationPage), findsNothing);

      // 完成撤回：状态置 none，待补传文件被清理，且零异常/错误日志。
      withdrawCompleter.complete(http.Response('{}', 200));
      await pumpRealUntil(
        tester,
        () =>
            container.read(srsDonationStatusProvider).valueOrNull?.donated ==
                false &&
            !pendingFile.existsSync(),
        what: '离页后撤回状态与待补传清理完成',
      );
      expect(tester.takeException(), isNull);
      expect(ErrorLogService.instance.entries.length, errorsBefore);
    });
  });
}

class _TestDonationAppModel extends AppModel {
  _TestDonationAppModel() : super(testPlatformServices());

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'app.fushi',
    version: '2.0.0',
    buildNumber: '1',
  );
}

class _FakeDonationStore implements SrsDbStore {
  @override
  String get profileUid => 'test-profile-uid';

  @override
  String get contentFingerprint => 'test-fingerprint';

  @override
  Stream<SrsStoreChange> get changes => const Stream<SrsStoreChange>.empty();

  @override
  (int, SrsTimeSource) now() => (0, SrsTimeSource.wall);

  @override
  Future<SrsDeckTree> deckTree() async => SrsDeckTree(const <SrsDeckView>[]);

  @override
  Future<Map<String, String>> donationExcludedCardNotes() async =>
      const <String, String>{};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
