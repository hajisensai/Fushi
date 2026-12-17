import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:test/test.dart';

/// 制卡目标的唯一解析函数（架构重构 K2）：真值表全覆盖。
void main() {
  MiningDestination resolve({
    required bool module,
    required SrsMiningTarget target,
    required bool forward,
    MiningDestinationChoiceState choice = MiningDestinationChoiceState.chosen,
    bool pairedClient = false,
  }) => resolveMiningDestination(
    MiningInputs(
      srsModuleEnabled: module,
      target: target,
      forwardToPairedHost: forward,
      choice: choice,
      pairedClient: pairedClient,
    ),
  );

  test('不转发：模块开着且目标是复习才落本机复习，其余一律 Anki', () {
    expect(
      resolve(module: true, target: SrsMiningTarget.srs, forward: false),
      const ReviewDestination(),
    );
    expect(
      resolve(module: true, target: SrsMiningTarget.anki, forward: false),
      const AnkiDestination(),
    );
    // 模块关着时挖词目标不被读取：制卡链路与没有复习模块时一致。
    expect(
      resolve(module: false, target: SrsMiningTarget.srs, forward: false),
      const AnkiDestination(),
    );
    expect(
      resolve(module: false, target: SrsMiningTarget.anki, forward: false),
      const AnkiDestination(),
    );
  });

  test('「制卡到已配对设备」开着：一律转发，本机挖词目标只决定复习数从哪来', () {
    expect(
      resolve(module: true, target: SrsMiningTarget.srs, forward: true),
      const PairedHostDestination(reviewsInFushi: true),
    );
    expect(
      resolve(module: true, target: SrsMiningTarget.anki, forward: true),
      const PairedHostDestination(reviewsInFushi: false),
    );
    expect(
      resolve(module: false, target: SrsMiningTarget.srs, forward: true),
      const PairedHostDestination(reviewsInFushi: false),
    );
  });

  test('getter：落本机复习 / 复习在 Fushi 复习里', () {
    expect(const ReviewDestination().landsInLocalReview, isTrue);
    expect(const ReviewDestination().reviewsInFushi, isTrue);
    expect(const AnkiDestination().landsInLocalReview, isFalse);
    expect(const AnkiDestination().reviewsInFushi, isFalse);
    const PairedHostDestination paired = PairedHostDestination(
      reviewsInFushi: true,
    );
    expect(paired.landsInLocalReview, isFalse);
    expect(paired.reviewsInFushi, isTrue);
  });

  group('去向选择（拍板台 pr5045a）', () {
    test('配对设备优先转发或落本机复习，未选和待补问也不例外', () {
      for (final MiningDestinationChoiceState choice
          in MiningDestinationChoiceState.values) {
        for (final bool forward in <bool>[false, true]) {
          expect(
            resolve(
              module: true,
              target: SrsMiningTarget.srs,
              forward: forward,
              choice: choice,
              pairedClient: true,
            ),
            forward
                ? const PairedHostDestination(reviewsInFushi: true)
                : const ReviewDestination(),
            reason: 'choice=$choice forward=$forward',
          );
        }
      }
    });

    test('复习模块关闭时仍走本机 Anki 的待选路径', () {
      expect(
        resolve(
          module: false,
          target: SrsMiningTarget.srs,
          forward: false,
          choice: MiningDestinationChoiceState.promptDue,
          pairedClient: true,
        ),
        const ChoicePendingDestination(
          fallback: AnkiDestination(),
          promptDue: true,
        ),
      );
    });

    test('选过 / 不是 client / 开着转发：不待选，与没有这道选择时一致', () {
      for (final MiningDestinationChoiceState choice
          in MiningDestinationChoiceState.values) {
        expect(
          resolve(
            module: true,
            target: SrsMiningTarget.anki,
            forward: false,
            choice: choice,
          ),
          const AnkiDestination(),
          reason: 'not a paired client: $choice',
        );
        expect(
          resolve(
            module: true,
            target: SrsMiningTarget.anki,
            forward: true,
            choice: choice,
            pairedClient: true,
          ),
          const PairedHostDestination(reviewsInFushi: false),
          reason: 'forwarding: $choice',
        );
      }
      expect(
        resolve(
          module: true,
          target: SrsMiningTarget.srs,
          forward: false,
          pairedClient: true,
        ),
        const ReviewDestination(),
      );
    });

    test('落卡端输入（landingHere）恒不待选、不转发', () {
      expect(
        resolveMiningDestination(
          const MiningInputs.landingHere(
            srsModuleEnabled: true,
            target: SrsMiningTarget.srs,
          ),
        ),
        const ReviewDestination(),
      );
    });

    test('待选只可能落本机 Anki', () {
      const ChoicePendingDestination anki = ChoicePendingDestination(
        fallback: AnkiDestination(),
      );
      expect(anki.landsInLocalReview, isFalse);
      expect(anki.reviewsInFushi, isFalse);
    });
  });
}
