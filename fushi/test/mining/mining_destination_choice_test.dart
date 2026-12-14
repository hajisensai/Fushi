// 拍板台 pr5045a：没有本机 Anki 的新配对客户端首次制卡时让用户选去向并记住。
//
// 钉住四件事：
// 1. 「选过没有」是显式三态，老设备存过的值读出来等价于「选过」、永远不问；
// 2. 去向解析（[resolveMiningDestination] 经 [localMiningInputs]）只在「互联 client + 没选过」
//    时给出待选；
// 3. 制卡链最外层的去向选择层：本机有 Anki 不问，没有才问，选了按新链落卡，没选成不落卡；
// 4. 问不了的入口（操作目录 / 没有前台 UI）返回可读错误并记「下次打开时问」。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_chain.dart';
import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart';
import 'package:fushi/src/mining/local_mining_inputs.dart';
import 'package:fushi/src/mining/mining_destination_chooser.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlCall, CtlRoute;
import 'package:fushi_core/fushi_core.dart' show PrefTrait;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';

import '../helpers/fake_anki_repository.dart';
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

    MiningDestinationChoiceAnkiRepository layer() =>
        MiningDestinationChoiceAnkiRepository(
          license: MiningChainLicense.forTesting,
          inner: inner,
          localBackend: backend,
          deps: MiningDestinationChoiceLayerDeps(
            choose: () async {
              asked++;
              return answers.removeAt(0);
            },
            current: () => chosenChain,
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
      test('本机没有 Anki、$notChosen：不落卡、不替用户选，回可读错误', () async {
        backend.present = false;
        answers.add(notChosen);
        final MineOutcome outcome = await layer().mineEntry(
          rawPayloadJson: '{}',
          context: _context,
        );
        expect(outcome.result, MineResult.error);
        expect(outcome.errorCode, AnkiErrorCode.miningDestinationUnchosen);
        expect(inner.mined + chosenChain.mined, 0);
      });
    }

    test('探测抛异常：留痕并按「不在」问用户', () async {
      backend.probeError = Exception('channel down');
      answers.add(MiningDestinationChoiceOutcome.cannotAsk);
      await layer().mineEntry(rawPayloadJson: '{}', context: _context);
      expect(asked, 1);
      expect(probeErrors, hasLength(1));
    });

    test('链形状：只有本机制卡链在最外层套去向选择层', () {
      const ChoicePendingDestination pending = ChoicePendingDestination(
        fallback: ReviewDestination(),
      );
      expect(miningChainLayers(pending, MiningChainRole.local), <
        MiningChainLayer
      >[
        ...miningChainLayers(const ReviewDestination(), MiningChainRole.local),
        MiningChainLayer.destinationChoice,
      ]);
      for (final MiningChainRole role in <MiningChainRole>[
        MiningChainRole.host,
        MiningChainRole.remoteControl,
        MiningChainRole.sourceReview,
      ]) {
        expect(
          miningChainLayers(pending, role),
          miningChainLayers(const ReviewDestination(), role),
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

    test('选「本机 Anki」：挖词目标 = Anki，不碰转发开关', () async {
      chooser.asker = () async =>
          const MiningDestinationPicked(MiningDestinationOption.localAnki);
      await chooser.chooseForMining(app, host.prefs);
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

    test('选「Fushi 复习」：打开复习模块、挖词目标 = 复习', () async {
      chooser.asker = () async =>
          const MiningDestinationPicked(MiningDestinationOption.review);
      await chooser.chooseForMining(app, host.prefs);
      expect(host.prefs.moduleEnabled(ModuleId.srs), isTrue);
      expect(host.prefs.srsMiningTarget, SrsMiningTarget.srs);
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
}
