import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:test/test.dart';

/// 制卡目标的唯一解析函数（架构重构 K2）：真值表全覆盖。
void main() {
  MiningDestination resolve({
    required bool module,
    required SrsMiningTarget target,
    required bool forward,
  }) => resolveMiningDestination(
    MiningInputs(
      srsModuleEnabled: module,
      target: target,
      forwardToPairedHost: forward,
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
}
