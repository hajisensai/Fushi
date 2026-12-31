// 拍板台 pr5045a：没有本机 Anki 的新配对客户端首次制卡时让用户选去向并记住。
//
// 钉住四件事：
// 1. 「选过没有」是显式三态，老设备存过的值读出来等价于「选过」、永远不问；
// 2. 去向解析（[resolveMiningDestination] 经 [localMiningInputs]）只在「本机 Anki + 互联 client + 没选过」
//    时给出待选；
// 3. 制卡链最外层的去向选择层：本机有 Anki 不问，没有才问，选了按新链落卡；没选成（问不了 /
//    关掉了）不替用户选、也不丢卡——冻结成待发队列的「待定去向」（拍板台 pr5205b）；
// 4. 问不了的入口（操作目录 / 没有前台 UI）记「下次打开时问」，选完队列放行冻结的卡；
// 6. 选择只写设备本地键（拍板台 pr5205a）：选的内容与「选过」标记同一个作用域，不落进作品
//    会话那层、不随 Profile / 设置同步出境。
// 5. 真实装配（`ProviderContainer`）：选完写偏好 → 按键监听让 `ankiRepositoryProvider` 失效 →
//    重新取到的链不再含选择层，这张卡落进所选去向的那条链（有没有作品会话都一样）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_view_model.dart'
    show ankiRepositoryChainLabel, ankiRepositoryProvider;
import 'package:fushi/src/anki/mining_chain.dart';
import 'package:fushi/src/anki/popup_mining_settings.dart';
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart';
import 'package:fushi/src/anki/pending_mining/pending_mine_store.dart';
import 'package:fushi/src/anki/pending_mining/pending_mining_anki_repository.dart';
import 'package:fushi/src/anki/remote_mining_anki_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/srs/srs_mining.dart' show SrsMiningAnkiRepository;
import 'package:fushi/src/srs/srs_providers.dart' show srsStoreProvider;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_host_assembly.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:fushi_srs/fushi_srs.dart' show SrsGenState, SrsStoreNotMigrated;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi/src/mining/local_mining_inputs.dart';
import 'package:fushi/src/mining/mining_destination_chooser.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlCall, CtlRoute;
import 'package:fushi_core/fushi_core.dart'
    show
        PendingMineRow,
        PendingMineStatus,
        PrefCodec,
        PrefTrait,
        kStatDayResetHourPrefKey;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/fake_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

const ModuleVisibility _withSync = ModuleVisibility(<ModuleId>{ModuleId.sync});

MiningDestination _resolve(PreferencesRepository prefs) =>
    resolveMiningDestination(
      localMiningInputs(
        srsModuleEnabled: false,
        target: prefs.srsMiningTarget,
        modules: _withSync,
        prefs: prefs,
      ),
    );

Future<void> _becomePairedClient(SyncRepository sync) async {
  await sync.setInterconnectEnabled(true);
  await sync.setFushiClientUrls(<FushiClientUrl>[
    FushiClientUrl(url: 'https://192.168.1.7:8443'),
  ]);
}

/// 本机后端：「Anki 在不在」可控，记录探测与制卡次数。
class _Backend extends FakeAnkiRepository {
  _Backend({required this.present});

  bool present;
  Exception? probeError;
  int probes = 0;
  int mined = 0;

  @override
  Future<bool> probeLocalAnkiPresent() async {
    probes++;
    final Exception? error = probeError;
    if (error != null) throw error;
    return present;
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    mined++;
    return const MineOutcome.success();
  }
}

const AnkiMiningContext _context = AnkiMiningContext(sentence: '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('选过没有：显式三态 + 老值等价于选过', () {
    late MemoryHost host;
    late PreferencesRepository prefs;
    late SyncRepository sync;

    setUp(() async {
      host = await openMemoryHost();
      prefs = host.prefs;
      sync = SyncRepository(host.db);
    });

    test('新设备什么都没存：没选过；互联 client 解析成待选', () async {
      expect(
        prefs.miningDestinationChoice,
        MiningDestinationChoiceState.unchosen,
      );
      await _becomePairedClient(sync);
      expect(
        _resolve(prefs),
        const ChoicePendingDestination(fallback: AnkiDestination()),
      );
    });

    test('老设备存过「制卡到已配对设备」（不论开关）：算选过、不问，去向不变', () async {
      await _becomePairedClient(sync);
      await prefs.setMineToServer(false);
      expect(
        prefs.miningDestinationChoice,
        MiningDestinationChoiceState.chosen,
      );
      expect(_resolve(prefs), const AnkiDestination());
      await prefs.setMineToServer(true);
      expect(
        prefs.miningDestinationChoice,
        MiningDestinationChoiceState.chosen,
      );
      expect(
        _resolve(prefs),
        const PairedHostDestination(reviewsInFushi: false),
      );
    });

    test('只有挖词目标（随 Profile / 同步从别处带来）不算这台设备选过', () async {
      await _becomePairedClient(sync);
      await prefs.setSrsMiningTarget(SrsMiningTarget.anki);
      expect(
        prefs.miningDestinationChoice,
        MiningDestinationChoiceState.unchosen,
      );
      expect(_resolve(prefs), isA<ChoicePendingDestination>());
    });

    test('不是互联 client（互联关着 / 没配对主机）：不问，与原来一致', () async {
      expect(_resolve(prefs), const AnkiDestination());
      await sync.setInterconnectEnabled(true);
      expect(_resolve(prefs), const AnkiDestination());
    });

    test('显式值：选过 / 下次打开时问 / 关掉了提醒', () async {
      await _becomePairedClient(sync);
      await prefs.setMiningDestinationChoice(
        MiningDestinationChoiceState.promptDue,
      );
      expect(
        _resolve(prefs),
        const ChoicePendingDestination(
          fallback: AnkiDestination(),
          promptDue: true,
        ),
      );
      await prefs.setMiningDestinationChoice(
        MiningDestinationChoiceState.chosen,
      );
      expect(_resolve(prefs), const AnkiDestination());
      // 显式「没选过」压过存量判据：问过一次又被关掉，照样还是没选过。
      await prefs.setMineToServer(false);
      await prefs.setMiningDestinationChoice(
        MiningDestinationChoiceState.unchosen,
      );
      expect(_resolve(prefs), isA<ChoicePendingDestination>());
    });

    test('偏好键登记成设备本地（不同步、不随 Profile），弹窗写入由主进程按行重读', () {
      const String key = PreferencesRepository.miningDestinationChoiceKey;
      expect(kFushiPrefRegistry.has(key, PrefTrait.unsyncable), isTrue);
      expect(kFushiPrefRegistry.has(key, PrefTrait.deviceLocal), isTrue);
      expect(kFushiPrefRegistry.has(key, PrefTrait.outsideProfile), isTrue);
      expect(PreferencesRepository.popupWrittenKeys, contains(key));
    });
  });

  group('去向选择层', () {
    late _Backend backend;
    late _Backend inner;
    late _Backend chosenChain;
    late List<MiningDestinationChoiceOutcome> answers;
    late int asked;
    late List<Object> probeErrors;
    late List<String> held;
    late List<String?> heldNotices;

    MiningDestinationChoiceAnkiRepository layer() =>
        MiningDestinationChoiceAnkiRepository(
          license: MiningChainLicense.forTesting,
          inner: inner,
          localBackend: backend,
          hold:
              ({
                required String rawPayloadJson,
                required AnkiMiningContext context,
                required MineOutcome unsaved,
                String? notice,
              }) async {
                held.add(rawPayloadJson);
                heldNotices.add(notice);
                expect(
                  unsaved.errorCode,
                  AnkiErrorCode.miningDestinationUnchosen,
                );
                return MineOutcome.queued(notice: notice);
              },
          deps: MiningDestinationChoiceLayerDeps(
            choose: () async {
              asked++;
              return answers.removeAt(0);
            },
            current: () => chosenChain,
            heldNotice: () => 'choose first',
            reportProbeError: (Object e, StackTrace _) => probeErrors.add(e),
          ),
        );

    setUp(() {
      backend = _Backend(present: true);
      inner = _Backend(present: true);
      chosenChain = _Backend(present: true);
      answers = <MiningDestinationChoiceOutcome>[];
      asked = 0;
      probeErrors = <Object>[];
      held = <String>[];
      heldNotices = <String?>[];
    });

    test('本机有 Anki（桌面 AnkiConnect 开着 / 装了 AnkiDroid）：不问，照原来的链落卡', () async {
      final MiningDestinationChoiceAnkiRepository repo = layer();
      await repo.mineEntry(rawPayloadJson: '{}', context: _context);
      await repo.mineEntry(rawPayloadJson: '{}', context: _context);
      expect(asked, 0);
      expect(inner.mined, 2);
      // 探到过就不再探（链随偏好整条重建）。
      expect(backend.probes, 1);
    });

    test('本机没有 Anki、用户选了：按选完重新取的链落这张卡', () async {
      backend.present = false;
      answers.add(MiningDestinationChoiceOutcome.chosen);
      final MineOutcome outcome = await layer().mineEntry(
        rawPayloadJson: '{}',
        context: _context,
      );
      expect(outcome.result, MineResult.success);
      expect(asked, 1);
      expect(chosenChain.mined, 1);
      expect(inner.mined, 0);
    });

    for (final MiningDestinationChoiceOutcome notChosen
        in <MiningDestinationChoiceOutcome>[
          MiningDestinationChoiceOutcome.dismissed,
          MiningDestinationChoiceOutcome.cannotAsk,
        ]) {
      test('本机没有 Anki、$notChosen：不替用户选、也不丢卡，冻结成「待定去向」', () async {
        backend.present = false;
        answers.add(notChosen);
        final MineOutcome outcome = await layer().mineEntry(
          rawPayloadJson: '{"expression":"猫"}',
          context: _context,
        );
        expect(outcome.result, MineResult.queued);
        expect(outcome.notice, 'choose first');
        expect(held, <String>['{"expression":"猫"}']);
        expect(inner.mined + chosenChain.mined, 0);
      });
    }

    test('弹窗预检等用户选好再接收，每次请求只问一次；取消后保留待定队列', () async {
      backend.present = false;
      final MiningDestinationChoiceAnkiRepository repo = layer();
      answers.addAll(<MiningDestinationChoiceOutcome>[
        MiningDestinationChoiceOutcome.dismissed,
        MiningDestinationChoiceOutcome.chosen,
      ]);
      Future<MineOutcome> mine(int attempt, {required bool mayAccept}) {
        bool suppressed = false;
        return withPopupMiningSettings(
          repo,
          () {
            expect(asked, attempt);
            expect(suppressed, !mayAccept);
            // 记录「下次询问」可能重建制卡链，同一请求不能再问一次。
            final BaseAnkiRepository current = mayAccept ? repo : layer();
            return current.mineEntry(rawPayloadJson: '{}', context: _context);
          },
          overwrite: false,
          suppressAcceptance: () => suppressed = true,
        );
      }

      expect((await mine(1, mayAccept: false)).result, MineResult.queued);
      expect(held, <String>['{}']);
      expect((await mine(2, mayAccept: true)).result, MineResult.success);
      expect(asked, 2);
      expect(chosenChain.mined, 1);
      expect(inner.mined, 0);
      await withPopupMiningSettings(
        repo,
        repo.loadSettings,
        overwrite: true,
        suppressAcceptance: () => fail('unexpected rejection'),
      );
      expect(asked, 2, reason: '覆写不重新选择去向');
    });

    test('探测抛异常：留痕并按「不在」问用户', () async {
      backend.probeError = Exception('channel down');
      answers.add(MiningDestinationChoiceOutcome.cannotAsk);
      await layer().mineEntry(rawPayloadJson: '{}', context: _context);
      expect(asked, 1);
      expect(probeErrors, hasLength(1));
    });

    test('链形状：只有本机制卡链在最外层套去向选择层', () {
      const ChoicePendingDestination pending = ChoicePendingDestination(
        fallback: AnkiDestination(),
      );
      expect(
        miningChainLayers(pending, MiningChainRole.local),
        <MiningChainLayer>[
          ...miningChainLayers(const AnkiDestination(), MiningChainRole.local),
          MiningChainLayer.destinationChoice,
        ],
      );
      for (final MiningChainRole role in <MiningChainRole>[
        MiningChainRole.host,
        MiningChainRole.forwarded,
        MiningChainRole.remoteControl,
        MiningChainRole.sourceReview,
      ]) {
        expect(
          miningChainLayers(pending, role),
          miningChainLayers(const AnkiDestination(), role),
          reason: '$role',
        );
      }
      expect(
        miningChainBase(
          pending,
          MiningChainRole.local,
          localBackendReadsSourceNotes: true,
        ),
        MiningChainBase.localBackend,
      );
    });
  });

  group('选择协调（MiningDestinationChooser）', () {
    late AppModel app;
    late MemoryHost host;
    final MiningDestinationChooser chooser = MiningDestinationChooser.instance;

    setUp(() async {
      host = await openMemoryHost();
      app = AppModel(testPlatformServices());
      wireMemoryHost(app, host);
    });

    tearDown(() => chooser.asker = null);

    test('选「交给已配对设备」：打开转发开关并记选过', () async {
      chooser.asker = () async =>
          const MiningDestinationPicked(MiningDestinationOption.pairedHost);
      expect(
        await chooser.chooseForMining(app, host.prefs),
        MiningDestinationChoiceOutcome.chosen,
      );
      expect(host.prefs.mineToServerSwitch, isTrue);
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.chosen,
      );
    });

    test('选「本机 Anki」：这台设备的本机落卡目标 = Anki，不碰转发开关', () async {
      chooser.asker = () async =>
          const MiningDestinationPicked(MiningDestinationOption.localAnki);
      await chooser.chooseForMining(app, host.prefs);
      expect(host.prefs.deviceMiningTarget, SrsMiningTarget.anki);
      expect(host.prefs.srsMiningTarget, SrsMiningTarget.anki);
      expect(
        host.prefs.containsKey(PreferencesRepository.mineToServerKey),
        isFalse,
      );
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.chosen,
      );
    });

    test('选「Fushi 复习」：打开复习模块、这台设备的本机落卡目标 = 复习', () async {
      chooser.asker = () async =>
          const MiningDestinationPicked(MiningDestinationOption.review);
      await chooser.chooseForMining(app, host.prefs);
      expect(host.prefs.moduleEnabled(ModuleId.srs), isTrue);
      expect(host.prefs.deviceMiningTarget, SrsMiningTarget.srs);
      expect(host.prefs.srsMiningTarget, SrsMiningTarget.srs);
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.chosen,
      );
    });

    // 拍板台 pr5205a（按类）：选择写的键必须与「选过」标记同一个作用域。
    for (final MiningDestinationOption option
        in MiningDestinationOption.values) {
      test('选择只写设备本地键：$option', () async {
        // 激活配置里的挖词目标与选项相反，才看得出选择有没有去改它。
        final SrsMiningTarget synced = option == MiningDestinationOption.review
            ? SrsMiningTarget.anki
            : SrsMiningTarget.srs;
        await host.prefs.setSrsMiningTarget(synced);
        final Map<String, String> before = Map<String, String>.of(
          host.prefs.prefsSnapshot,
        );
        await applyMiningDestinationOption(app, host.prefs, option);
        final Map<String, String> after = host.prefs.prefsSnapshot;
        final List<String> changed = <String>[
          for (final String key in <String>{...before.keys, ...after.keys})
            if (before[key] != after[key] &&
                key != PreferencesRepository.prefsVersionKey &&
                // 复习模块第一次打开时模块开关自己定日界（`AppModel.setModuleEnabled`，与在
                // 设置里打开同一行为），不是选择写的内容。
                key != kStatDayResetHourPrefKey)
              key,
        ];
        expect(changed, isNotEmpty);
        for (final String key in changed) {
          expect(
            kFushiPrefRegistry.has(key, PrefTrait.unsyncable) &&
                kFushiPrefRegistry.has(key, PrefTrait.outsideProfile) &&
                !WorkProfileScope.isWorkScopedPrefKey(key),
            isTrue,
            reason: '$option 写了 $key：不是设备本地键（会随同步 / 配置 / 作品走）',
          );
        }
        expect(
          after[PreferencesRepository.srsMiningTargetKey],
          before[PreferencesRepository.srsMiningTargetKey],
        );
      });
    }

    test('定过本机落卡目标的设备：别处同步来的 / 作品里的挖词目标不改去向，设置里改的是设备本地值', () async {
      await host.prefs.setSrsMiningTarget(SrsMiningTarget.anki);
      await applyMiningDestinationOption(
        app,
        host.prefs,
        MiningDestinationOption.review,
      );
      final String? syncedRaw =
          host.prefs.prefsSnapshot[PreferencesRepository.srsMiningTargetKey];
      expect(host.prefs.srsMiningTarget, SrsMiningTarget.srs);
      expect(app.miningDestination, const ReviewDestination());

      // 设置页 / 操作目录 / 迁移向导都经这个 setter：改的是设备本地值，不动随同步走的键。
      await host.prefs.setSrsMiningTarget(SrsMiningTarget.anki);
      expect(host.prefs.deviceMiningTarget, SrsMiningTarget.anki);
      expect(app.miningDestination, const AnkiDestination());
      expect(
        host.prefs.prefsSnapshot[PreferencesRepository.srsMiningTargetKey],
        syncedRaw,
      );
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.chosen,
      );
    });

    test('选「交给已配对设备」/ 老设备：没有设备本地落卡目标，挖词目标照旧读写随配置走的键', () async {
      await applyMiningDestinationOption(
        app,
        host.prefs,
        MiningDestinationOption.pairedHost,
      );
      expect(host.prefs.deviceMiningTarget, isNull);
      await host.prefs.setSrsMiningTarget(SrsMiningTarget.srs);
      expect(host.prefs.deviceMiningTarget, isNull);
      expect(
        host.prefs.prefsSnapshot[PreferencesRepository.srsMiningTargetKey],
        PrefCodec.encode(SrsMiningTarget.srs.wire),
      );
    });

    test('关掉对话框：什么都不写，下次制卡再问', () async {
      chooser.asker = () async => const MiningDestinationDismissed();
      expect(
        await chooser.chooseForMining(app, host.prefs),
        MiningDestinationChoiceOutcome.dismissed,
      );
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.unchosen,
      );
    });

    test('没有能弹窗的前台界面：不问，记「下次打开时问」', () async {
      expect(
        await chooser.chooseForMining(app, host.prefs),
        MiningDestinationChoiceOutcome.cannotAsk,
      );
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.promptDue,
      );
    });

    test('操作目录 / CLI / AI 调用里制卡：就算前台能弹也不弹', () async {
      int asked = 0;
      chooser.asker = () async {
        asked++;
        return const MiningDestinationPicked(MiningDestinationOption.review);
      };
      final CtlRoute route = CtlRoute.post(
        '/api/admin/test/mine',
        (CtlCall call) => chooser.chooseForMining(app, host.prefs),
      );
      final Object? outcome = await route.invoke(
        const CtlCall(method: 'POST', path: '/api/admin/test/mine'),
      );
      expect(outcome, MiningDestinationChoiceOutcome.cannotAsk);
      expect(asked, 0);
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.promptDue,
      );
    });

    test('并发的几张卡只问一次、共用答案', () async {
      final Completer<MiningDestinationAnswer> answer =
          Completer<MiningDestinationAnswer>();
      int asked = 0;
      chooser.asker = () {
        asked++;
        return answer.future;
      };
      final Future<List<MiningDestinationChoiceOutcome>> both =
          Future.wait(<Future<MiningDestinationChoiceOutcome>>[
            chooser.chooseForMining(app, host.prefs),
            chooser.chooseForMining(app, host.prefs),
          ]);
      answer.complete(
        const MiningDestinationPicked(MiningDestinationOption.localAnki),
      );
      expect(await both, <MiningDestinationChoiceOutcome>[
        MiningDestinationChoiceOutcome.chosen,
        MiningDestinationChoiceOutcome.chosen,
      ]);
      expect(asked, 1);
    });
  });
  group('真实装配：选完按新去向重建 ankiRepositoryProvider 并落这张卡', () {
    late MemoryHost host;
    late _Backend backend;
    late PlatformServices services;
    late AppModel app;
    late List<http.Request> forwarded;
    final MiningDestinationChooser chooser = MiningDestinationChooser.instance;

    setUp(() async {
      resetInterconnectRaceCache();
      debugInterconnectAddressProbeOverride =
          (FushiClientUrl candidate, String? hostId) async => true;
      host = await openMemoryHost();
      // 本机探不到 Anki（新配对的手机）。
      backend = _Backend(present: false);
      services = fakePlatformServices(createAnkiRepository: () => backend);
      forwarded = <http.Request>[];
      app = _ForwardRecordingAppModel(services, forwarded);
      wireMemoryHost(app, host);
      await app.setModuleEnabled(ModuleId.sync, true);
      final SyncRepository sync = SyncRepository(host.db);
      await sync.setInterconnectEnabled(true);
      await sync.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: 'http://host:8765', hostId: 'host-a'),
      ]);
      await sync.applyManualFushiClientToken('tok');
    });

    tearDown(() {
      chooser.asker = null;
      debugInterconnectAddressProbeOverride = null;
      resetInterconnectRaceCache();
      WorkProfileScope.instance.debugReset();
      AppPaths.debugDataRootReader = null;
    });

    /// 待发队列的载荷目录落在临时数据根里（单测里没有 path_provider）。
    Future<void> usePendingQueueSandbox() async {
      final Directory root = await Directory.systemTemp.createTemp(
        'mining-destination-choice-',
      );
      addTearDown(() async {
        try {
          await root.delete(recursive: true);
        } on FileSystemException {
          // Windows 上偶有句柄未放：留给系统清理。
        }
      });
      AppPaths.debugDataRootReader = () async => root.path;
    }

    ProviderContainer container() {
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(services),
          appProvider.overrideWith((Ref ref) => app),
          // 复习层落卡到这里就回带分类码的失败：足以证明卡进了复习层，不必建复习库。
          srsStoreProvider.overrideWith(
            (Ref ref) async => throw const SrsStoreNotMigrated(
              'not migrated',
              SrsGenState.needsMigration,
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    /// 打开一本绑了作品配置的书：作品层把挖词目标钉成 [target]（作品级键，会话期间读写
    /// 都走覆盖层）。
    void openBoundWork(SrsMiningTarget target) {
      final WorkProfileScope scope = WorkProfileScope.instance;
      final Object owner = Object();
      final Map<String, String> snapshot = <String, String>{
        PreferencesRepository.srsMiningTargetKey: PrefCodec.encode(target.wire),
      };
      scope.begin(owner);
      scope.install(
        owner,
        WorkProfileSession(
          owner: owner,
          view: ProfileSettingsView(
            profileId: 99,
            profileName: 'bound',
            prefsMap: snapshot,
            prefs: PreferencesRepository.readOnlySnapshot(host.db, snapshot),
            ankiSettings: const AnkiSettings(),
            dictionaries: const <Dictionary>[],
          ),
          writer: (int profileId, String key, String? raw) async {},
        ),
      );
    }

    /// 已选目标只经过一次音频预处理，再进入目标层。
    Type destinationLayer(BaseAnkiRepository repo) {
      expect(repo, isA<MiningSentenceTtsRepository>());
      final BaseAnkiRepository leveled =
          (repo as MiningSentenceTtsRepository).inner;
      expect(leveled, isA<MiningLoudnessRepository>());
      return (leveled as MiningLoudnessRepository).inner.runtimeType;
    }

    late ProviderContainer c;

    /// 用户在弹窗里选 [option] 时制一张卡：返回选完重新取到的链与这张卡的结果。
    Future<(BaseAnkiRepository, MineOutcome)> mineChoosing(
      ProviderContainer container,
      MiningDestinationOption option,
    ) async {
      c = container;
      final BaseAnkiRepository before = c.read(ankiRepositoryProvider);
      expect(before, isA<MiningDestinationChoiceAnkiRepository>());
      int asked = 0;
      chooser.asker = () async {
        asked++;
        return MiningDestinationPicked(option);
      };
      final MineOutcome outcome = await before.mineEntry(
        rawPayloadJson: jsonEncode(<String, Object?>{'expression': '猫'}),
        context: _context,
      );
      expect(asked, 1);
      final BaseAnkiRepository after = c.read(ankiRepositoryProvider);
      expect(
        ankiRepositoryChainLabel(after),
        isNot(contains('$MiningDestinationChoiceAnkiRepository')),
        reason: '选完偏好已写，重新取的链不该还问',
      );
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.chosen,
      );
      return (after, outcome);
    }

    for (final bool inWork in <bool>[false, true]) {
      final String scene = inWork ? '作品会话打开着' : '没有作品会话';

      test('$scene，复习目标直接落复习层，不探测 Anki 或写设备选择', () async {
        await app.setModuleEnabled(ModuleId.srs, true);
        if (inWork) {
          openBoundWork(SrsMiningTarget.srs);
        } else {
          await host.prefs.setSrsMiningTarget(SrsMiningTarget.srs);
        }
        chooser.asker = () async => fail('不应询问去向');
        expect(app.miningDestination, const ReviewDestination());
        final BaseAnkiRepository repo = container().read(
          ankiRepositoryProvider,
        );
        expect(destinationLayer(repo), SrsMiningAnkiRepository);
        final MineOutcome outcome = await repo.mineEntry(
          rawPayloadJson: jsonEncode(<String, Object?>{'expression': '猫'}),
          context: _context,
        );
        expect(outcome.errorCode, AnkiErrorCode.srsNeedsMigration);
        expect(backend.probes, 0);
        expect(backend.mined, 0);
        expect(forwarded, isEmpty);
        expect(
          host.prefs.miningDestinationChoice,
          MiningDestinationChoiceState.unchosen,
        );
        expect(host.prefs.deviceMiningTarget, isNull);
      });

      test('$scene，选「交给已配对设备」：这张卡转发给主机', () async {
        if (inWork) openBoundWork(SrsMiningTarget.anki);
        final (BaseAnkiRepository after, MineOutcome outcome) =
            await mineChoosing(container(), MiningDestinationOption.pairedHost);
        expect(destinationLayer(after), PendingMiningAnkiRepository);
        expect(
          ankiRepositoryChainLabel(after),
          contains('$RemoteMiningAnkiRepository'),
        );
        expect(outcome.result, MineResult.success);
        expect(forwarded.map((http.Request r) => r.url.path), <String>[
          '/api/mine/forward',
        ]);
        expect(backend.mined, 0);
      });

      test('$scene，选「本机 Anki」：这张卡进本机 Anki 链（待发队列在最外）', () async {
        if (inWork) openBoundWork(SrsMiningTarget.anki);
        final (BaseAnkiRepository after, MineOutcome outcome) =
            await mineChoosing(container(), MiningDestinationOption.localAnki);
        expect(destinationLayer(after), PendingMiningAnkiRepository);
        expect(
          ankiRepositoryChainLabel(after),
          allOf(
            isNot(contains('$RemoteMiningAnkiRepository')),
            isNot(contains('$SrsMiningAnkiRepository')),
          ),
        );
        expect(forwarded, isEmpty);
        expect(host.prefs.srsMiningTarget, SrsMiningTarget.anki);
        // 离开这本书去向不变（拍板台 pr5205a：此前写进作品会话那层，离开就变回去）。
        WorkProfileScope.instance.debugReset();
        expect(app.miningDestination, const AnkiDestination());
        // 本机 Anki 不在：待发队列把卡冻结下来或交给本机后端，总之没有丢、没有转发。
        expect(
          outcome.result == MineResult.success || backend.mined == 1,
          isTrue,
          reason: '$outcome',
        );
      });

      test('$scene，选「Fushi 复习」：这张卡进复习层', () async {
        if (inWork) openBoundWork(SrsMiningTarget.anki);
        final (BaseAnkiRepository after, MineOutcome outcome) =
            await mineChoosing(container(), MiningDestinationOption.review);
        expect(destinationLayer(after), SrsMiningAnkiRepository);
        expect(outcome.errorCode, AnkiErrorCode.srsNeedsMigration);
        expect(forwarded, isEmpty);
        expect(backend.mined, 0);
        // 离开这本书去向不变（拍板台 pr5205a）。
        WorkProfileScope.instance.debugReset();
        expect(app.miningDestination, const ReviewDestination());
        expect(
          destinationLayer(c.read(ankiRepositoryProvider)),
          SrsMiningAnkiRepository,
        );
      });
    }

    // 拍板台 pr5205b：问不了时卡不丢——冻结进待发队列的「待定去向」，选完按新去向放行。
    test('问不了（没有前台界面）：卡冻结成「待定去向」并记「下次打开时问」；选「交给已配对设备」后'
        '补发入口把它转发给主机', () async {
      await usePendingQueueSandbox();
      final ProviderContainer c = container();
      final BaseAnkiRepository before = c.read(ankiRepositoryProvider);
      final MineOutcome outcome = await before.mineEntry(
        rawPayloadJson: jsonEncode(<String, Object?>{'expression': '猫'}),
        context: _context,
      );
      expect(outcome.result, MineResult.queued);
      expect(outcome.notice, isNotEmpty);
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.promptDue,
      );
      final PendingMineStore store = pendingQueueLayerOf(before)!.store;
      expect(
        (await store.all()).single.status,
        PendingMineStatus.awaitingDestination,
      );
      // 去向没定：回前台的自动补发不动它。
      await pendingQueueLayerOf(before)!.flush(chain: before);
      expect(forwarded, isEmpty);
      expect(await store.count(), 1);

      chooser.asker = () async =>
          const MiningDestinationPicked(MiningDestinationOption.pairedHost);
      await chooser.promptIfDue(app, host.prefs);
      final BaseAnkiRepository after = c.read(ankiRepositoryProvider);
      await pendingQueueLayerOf(after)!.flush(chain: after);
      expect(forwarded.map((http.Request r) => r.url.path), <String>[
        '/api/mine/forward',
      ]);
      expect(await store.count(), 0);
    });

    test('后台卡待补问时复习目标生效，启动不再问，队列经复习层重放', () async {
      await usePendingQueueSandbox();
      final ProviderContainer c = container();
      final BaseAnkiRepository before = c.read(ankiRepositoryProvider);
      await before.mineEntry(
        rawPayloadJson: jsonEncode(<String, Object?>{'expression': '猫'}),
        context: _context,
      );
      final PendingMineStore store = pendingQueueLayerOf(before)!.store;
      expect(
        host.prefs.miningDestinationChoice,
        MiningDestinationChoiceState.promptDue,
      );
      final int probes = backend.probes;
      await app.setModuleEnabled(ModuleId.srs, true);
      await host.prefs.setSrsMiningTarget(SrsMiningTarget.srs);
      chooser.asker = () async => fail('复习已生效，不应补问');
      await chooser.promptIfDue(app, host.prefs);
      final BaseAnkiRepository after = c.read(ankiRepositoryProvider);
      expect(destinationLayer(after), SrsMiningAnkiRepository);
      await pendingQueueLayerOf(after)!.flush(chain: after);
      expect(backend.probes, probes);
      expect(backend.mined, 0);
      expect(forwarded, isEmpty);
      expect((await store.all()).single.lastError, isNotNull);
    });

    test('问不了后选「Fushi 复习」：冻结的卡经复习层重放，不发给本机 Anki；没落下的留着不丢', () async {
      await usePendingQueueSandbox();
      final ProviderContainer c = container();
      final BaseAnkiRepository before = c.read(ankiRepositoryProvider);
      await before.mineEntry(
        rawPayloadJson: jsonEncode(<String, Object?>{'expression': '猫'}),
        context: _context,
      );
      final PendingMineStore store = pendingQueueLayerOf(before)!.store;
      chooser.asker = () async =>
          const MiningDestinationPicked(MiningDestinationOption.review);
      await chooser.promptIfDue(app, host.prefs);
      final BaseAnkiRepository after = c.read(ankiRepositoryProvider);
      expect(destinationLayer(after), SrsMiningAnkiRepository);
      await pendingQueueLayerOf(after)!.flush(chain: after);
      expect(backend.mined, 0);
      expect(forwarded, isEmpty);
      // 这个装配里复习库回「要先升级」：卡进了复习层、没落下，仍在队列里等用户处理。
      final PendingMineRow row = (await store.all()).single;
      expect(row.status, PendingMineStatus.awaitingDestination);
      expect(row.lastError, isNotNull);
    });
  });
}

/// 「制卡到已配对设备」的发送器换成记录请求、回成功的假主机（真配对表、真传输层）。
class _ForwardRecordingAppModel extends AppModel {
  _ForwardRecordingAppModel(super.platformServices, this._forwarded);

  final List<http.Request> _forwarded;

  @override
  SyncHostAssembly createSyncHost() => _ForwardRecordingSyncHost(this);
}

class _ForwardRecordingSyncHost extends SyncHostAssembly {
  _ForwardRecordingSyncHost(this._app) : super(_app);

  final _ForwardRecordingAppModel _app;

  @override
  FushiRemoteMiningClient createRemoteMiningClient({
    void Function(RemoteMiningTarget? landed)? onTargetUnavailable,
  }) => FushiRemoteMiningClient(
    repo: SyncRepository(_app.database),
    httpClient: MockClient((http.Request r) async {
      _app._forwarded.add(r);
      return http.Response(
        jsonEncode(<String, Object?>{'result': 'success'}),
        200,
      );
    }),
    activeProfileUid: () async => '01928c3e-0000-7000-8000-00000000a0a0',
  );
}
