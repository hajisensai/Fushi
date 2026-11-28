import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/ankiconnect_probe_message.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_platform_services.dart';
import '../helpers/source_guard.dart';

/// 移动端 Anki 后端选择：两个平台的原生后端都改不了已存在的 note type
/// （Android 的 AnkiDroid Content Provider / iOS 的 AnkiMobile URL scheme），
/// 因此两端同样提供「改用 AnkiConnect」。
///
/// BUG-1608：这个选择此前只对 Android 接线，iOS 连工厂都没传，`_isAndroid` 一票
/// 否决 → iOS 上 Lapis 样式区永远隐藏。
///
/// BUG-5617：移动端不再以「API key 非空」为开启前提，改为打开时向插件探测。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('Android keeps AnkiDroid as the default backend', () {
    final services = fakePlatformServices(
      isMobile: true,
      createAnkiRepository: AnkiRepository.new,
      createMobileAnkiConnectRepository: AnkiConnectRepository.new,
    );

    expect(services.createAnkiRepository(), isA<AnkiRepository>());
  });

  test(
    'AnkiConnect settings stay one sub-page entry inside the Anki group',
    () {
      final String source = File(
        'lib/src/pages/implementations/anki_settings_page.dart',
      ).readAsStringSync();

      final SettingsDestination destination = buildCardCreationDestination();
      // 制卡页重做（2026-10-16）：AnkiConnect 不再是独立分组，而是「Anki」分组里的
      // 一行子页入口——手机上（AnkiDroid / AnkiMobile 为主）它也只占一行，连接字段
      // 收在子页里，不会在正文里铺开。
      final SettingsSection connection = destination.sections.firstWhere(
        (SettingsSection section) => section.id == 'card_creation.anki',
      );
      expect(connection.title, isNotNull);
      final SettingsNavigationItem entry = connection.items
          .whereType<SettingsNavigationItem>()
          .firstWhere(
            (SettingsNavigationItem item) =>
                item.id == 'card_creation.connection.open',
          );
      expect(entry.id, 'card_creation.connection.open');
      final SettingsDestination child = entry.child!();
      expect(child.id, SettingsDestinationId.cardCreation);
      expect(child.body, isNotNull);
      expect(
        child.bodySearchEntries.map((SettingsBodySearchEntry item) => item.id),
        containsAll(<String>[
          'card_creation.anki.connect_host',
          'card_creation.anki.connect_port',
          'card_creation.anki.connect_api_key',
        ]),
      );
      // 连接子页：AnkiConnect 字段（_buildAnkiConnectSection）在最上面，默认折叠的
      // 高级「直连同步」一节排在它后面（2026-10-31：此前反过来，常用配置被压在下面）。
      final String connectionPanel = methodBody(
        source,
        'Widget _buildConnectionPanel(',
      );
      expect(connectionPanel, contains('_buildAnkiConnectSection('));
      expect(
        connectionPanel.indexOf('_buildAnkiConnectSection('),
        lessThan(connectionPanel.indexOf('AnkiSyncClientSection()')),
        reason: 'AnkiConnect 配置必须排在高级的同步客户端之前',
      );
      final String panel = methodBody(
        source,
        'Widget _buildAnkiConnectSection(',
      );
      expect(panel, contains('if (_isMobileAnkiPlatform)'));
      expect(panel, contains('label: t.anki_connect_host'));
      expect(panel, contains('label: t.anki_connect_port'));
      expect(panel, contains('label: t.anki_connect_api_key'));
      expect(
        panel,
        isNot(contains('collapsible:')),
        reason: '进入子页后直接显示连接字段，折叠仅由上层入口管理',
      );
      expect(source, contains('t.anki_connect_use_on_mobile'));
      expect(source, contains('obscureText: true'));
      // BUG-5617：打开开关前必须向插件探测，不能退回只查「key 非空」的客户端门槛。
      final String toggle = methodBody(
        source,
        'Future<void> _updateMobileAnkiBackend(',
      );
      expect(toggle, contains('.probe()'));
      expect(toggle, contains('mobileAnkiConnectProbeMessage('));
      expect(source, isNot(contains('ankiConnectApiKey.trim().isEmpty')));
    },
  );

  test('mobile can switch to authenticated AnkiConnect immediately', () {
    final services = fakePlatformServices(
      isMobile: true,
      createAnkiRepository: AnkiRepository.new,
      createMobileAnkiConnectRepository: AnkiConnectRepository.new,
    );

    services.setUseAnkiConnectOnMobile(true);

    expect(services.useAnkiConnectOnMobile, isTrue);
    expect(services.createAnkiRepository(), isA<AnkiConnectRepository>());
  });

  test('iOS gets the same AnkiConnect choice as Android (BUG-1608)', () {
    // iOS 的默认后端是 AnkiMobile；这里用 AnkiRepository 占位只为断言「默认 !=
    // AnkiConnect、切换后 == AnkiConnect」这条选择逻辑，与具体默认实现无关。
    final services = fakePlatformServices(
      isMobile: true,
      createAnkiRepository: AnkiRepository.new,
      createMobileAnkiConnectRepository: AnkiConnectRepository.new,
    );

    expect(services.offersMobileAnkiConnectChoice, isTrue);
    services.setUseAnkiConnectOnMobile(true);
    expect(services.createAnkiRepository(), isA<AnkiConnectRepository>());
  });

  test('desktop offers no mobile backend choice', () {
    final services = fakePlatformServices(
      createAnkiRepository: AnkiConnectRepository.new,
    );

    expect(services.offersMobileAnkiConnectChoice, isFalse);
    services.setUseAnkiConnectOnMobile(true);
    expect(
      services.useAnkiConnectOnMobile,
      isFalse,
      reason: '桌面本来就走 AnkiConnect，没有这条支路',
    );
  });

  test('mobile restores the persisted AnkiConnect choice on init', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'fushi_anki_settings': jsonEncode(
        const AnkiSettings(
          useAnkiConnectOnMobile: true,
          ankiConnectApiKey: 'secret',
        ).toJson(),
      ),
    });
    final services = fakePlatformServices(
      isMobile: true,
      createAnkiRepository: AnkiRepository.new,
      createMobileAnkiConnectRepository: AnkiConnectRepository.new,
    );

    await services.init();

    expect(services.useAnkiConnectOnMobile, isTrue);
    expect(services.createAnkiRepository(), isA<AnkiConnectRepository>());
  });

  test('持久化键名冻结：仍读写 useAnkiConnectOnAndroid（老装置升级不丢选择）', () async {
    // Dart 侧字段已改名 useAnkiConnectOnMobile，磁盘上必须原样还是老键——改键名
    // 会让所有老装置的选择在升级后静默变回默认后端。
    expect(
      const AnkiSettings(
        useAnkiConnectOnMobile: true,
      ).toJson()['useAnkiConnectOnAndroid'],
      isTrue,
    );
    expect(
      AnkiSettings.fromJson(<String, dynamic>{
        'useAnkiConnectOnAndroid': true,
      }).useAnkiConnectOnMobile,
      isTrue,
    );
  });

  test(
    'BUG-5617: persisted AnkiConnect choice survives an empty API key',
    () async {
      // 插件默认不设 apiKey，此时 key 本来就该留空；启动期不能再以「key 空」为由
      // 把用户的选择改回原生后端，也不能改写存储。
      SharedPreferences.setMockInitialValues(<String, Object>{
        'fushi_anki_settings': jsonEncode(
          const AnkiSettings(useAnkiConnectOnMobile: true).toJson(),
        ),
      });
      final services = fakePlatformServices(
        isMobile: true,
        createAnkiRepository: AnkiRepository.new,
        createMobileAnkiConnectRepository: AnkiConnectRepository.new,
      );

      await services.init();

      expect(services.useAnkiConnectOnMobile, isTrue);
      expect(services.createAnkiRepository(), isA<AnkiConnectRepository>());
      expect(
        (await AnkiRepository().loadSettings()).useAnkiConnectOnMobile,
        isTrue,
      );
    },
  );

  test('BUG-5617: switching back to the native backend needs no key', () {
    final services = fakePlatformServices(
      isMobile: true,
      createAnkiRepository: AnkiRepository.new,
      createMobileAnkiConnectRepository: AnkiConnectRepository.new,
    );
    services.setUseAnkiConnectOnMobile(true);
    expect(services.createAnkiRepository(), isA<AnkiConnectRepository>());

    services.setUseAnkiConnectOnMobile(false);
    expect(services.useAnkiConnectOnMobile, isFalse);
    expect(services.createAnkiRepository(), isA<AnkiRepository>());
  });

  group('BUG-5617 mobileAnkiConnectProbeMessage', () {
    test('插件接受 → 不拦（null）', () {
      expect(mobileAnkiConnectProbeMessage(const AnkiConnectProbeOk()), isNull);
    });

    test('插件拒绝 key → 指向插件配置里的 apiKey', () {
      expect(
        mobileAnkiConnectProbeMessage(const AnkiConnectProbeApiKeyRejected()),
        t.anki_connect_mobile_api_key_rejected,
      );
    });

    test('连不上 → 带上具体原因', () {
      final String? message = mobileAnkiConnectProbeMessage(
        const AnkiConnectProbeFailed('Cannot reach 192.0.2.1:8765'),
      );
      expect(message, isNotNull);
      expect(message, contains('Cannot reach 192.0.2.1:8765'));
    });
  });

  test('backend switch can clear configuration from the previous backend', () {
    const AnkiSettings configured = AnkiSettings(
      selectedDeckId: 42,
      selectedDeckName: 'Old deck',
      selectedNoteTypeId: 7,
      selectedNoteTypeName: 'Old model',
      availableDecks: <AnkiDeck>[AnkiDeck(id: 42, name: 'Old deck')],
      availableNoteTypes: <AnkiNoteType>[
        AnkiNoteType(id: 7, name: 'Old model', fields: <String>['Front']),
      ],
      fieldMappings: <String, String>{'Front': 'term'},
    );

    final AnkiSettings cleared = configured.copyWith(
      clearSelectedDeck: true,
      clearSelectedNoteType: true,
      availableDecks: const <AnkiDeck>[],
      availableNoteTypes: const <AnkiNoteType>[],
      fieldMappings: const <String, String>{},
    );

    expect(cleared.selectedDeckId, isNull);
    expect(cleared.selectedNoteTypeId, isNull);
    expect(cleared.availableDecks, isEmpty);
    expect(cleared.availableNoteTypes, isEmpty);
    expect(cleared.fieldMappings, isEmpty);
    expect(cleared.isConfigured, isFalse);
  });
}
