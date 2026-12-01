// 制卡装饰链的形状（架构重构 K2 修正方案 (b)）：每种制卡目标 × 链角色该有哪几层、按什么顺序包，
// 只由 miningChainLayers / MiningChainLayer 的枚举顺序给出。这里逐个钉住，改层序必须同时改这里。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_chain.dart';
import 'package:fushi_anki/fushi_anki.dart' show BaseAnkiRepository;
import 'package:fushi_engine/mining/mining_destination.dart';

class _Repo implements BaseAnkiRepository {
  _Repo(this.label, [this.inner]);

  final String label;
  final _Repo? inner;

  String get chain => inner == null ? label : '$label > ${inner!.chain}';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('本机制卡链：层序与各目标的形状', () {
    expect(
      miningChainLayers(const AnkiDestination(), MiningChainRole.local),
      <MiningChainLayer>[
        MiningChainLayer.minedCache,
        MiningChainLayer.autoReposition,
        MiningChainLayer.pendingQueue,
      ],
    );
    // 复习层在待发队列外面（本机写入不被冻进队列），外面不再套自动重排。
    expect(
      miningChainLayers(const ReviewDestination(), MiningChainRole.local),
      <MiningChainLayer>[
        MiningChainLayer.minedCache,
        MiningChainLayer.autoReposition,
        MiningChainLayer.pendingQueue,
        MiningChainLayer.review,
      ],
    );
    // 转发给已配对设备：底座是转发仓库，不套本机缓存与复习层。
    for (final bool reviewsInFushi in <bool>[true, false]) {
      expect(
        miningChainLayers(
          PairedHostDestination(reviewsInFushi: reviewsInFushi),
          MiningChainRole.local,
        ),
        <MiningChainLayer>[
          MiningChainLayer.autoReposition,
          MiningChainLayer.pendingQueue,
        ],
      );
    }
  });

  test('替对端制卡链：裸后端，只按目标加复习层', () {
    expect(
      miningChainLayers(const AnkiDestination(), MiningChainRole.host),
      isEmpty,
    );
    expect(
      miningChainLayers(const ReviewDestination(), MiningChainRole.host),
      <MiningChainLayer>[MiningChainLayer.review],
    );
  });

  test('assembleMiningChain 按声明从内到外包', () {
    final BaseAnkiRepository repo = assembleMiningChain(
      _Repo('anki'),
      miningChainLayers(const ReviewDestination(), MiningChainRole.local),
      (MiningChainLayer layer, BaseAnkiRepository inner) =>
          _Repo(layer.name, inner as _Repo),
    );
    expect(
      (repo as _Repo).chain,
      'review > pendingQueue > autoReposition > minedCache > anki',
    );
  });

  test('assembleMiningChain 拒绝违反层序的声明', () {
    expect(
      () => assembleMiningChain(
        _Repo('anki'),
        const <MiningChainLayer>[
          MiningChainLayer.review,
          MiningChainLayer.pendingQueue,
        ],
        (MiningChainLayer layer, BaseAnkiRepository inner) =>
            _Repo(layer.name, inner as _Repo),
      ),
      throwsArgumentError,
    );
  });
}
