// 制卡装饰链的形状（架构重构 K2 修正方案 (b)）：每种制卡目标 × 链角色该有哪几层、按什么顺序包，
// 只由 miningChainLayers / MiningChainLayer 的枚举顺序给出。这里逐个钉住，改层序必须同时改这里。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_chain.dart';
import 'package:fushi/src/anki/remote_mining_anki_repository.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart'
    show RemoteMineSender;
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

class _Backend implements BaseAnkiRepository {
  _Backend({required this.readsSourceNotes});

  final bool readsSourceNotes;

  @override
  bool get supportsSourceNotes => readsSourceNotes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sender implements RemoteMineSender {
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

  test('遥控本机制卡链：落本机、带自动重排、不进待发队列，复习目标有复习层', () {
    expect(
      miningChainLayers(const AnkiDestination(), MiningChainRole.remoteControl),
      <MiningChainLayer>[
        MiningChainLayer.minedCache,
        MiningChainLayer.autoReposition,
      ],
    );
    expect(
      miningChainLayers(
        const ReviewDestination(),
        MiningChainRole.remoteControl,
      ),
      <MiningChainLayer>[
        MiningChainLayer.minedCache,
        MiningChainLayer.autoReposition,
        MiningChainLayer.review,
      ],
    );
    for (final MiningChainRole role in MiningChainRole.values) {
      expect(
        miningChainLayers(const ReviewDestination(), role),
        contains(MiningChainLayer.review),
        reason: '$role：挖词目标是复习时每条链都必须落复习',
      );
      expect(
        miningChainLayers(const AnkiDestination(), role),
        isNot(contains(MiningChainLayer.review)),
        reason: '$role',
      );
    }
  });

  // 「卡 / 出处笔记落在哪台设备」只由 miningChainBase 按目标给出（K2 复审：来源回看此前剥装饰器
  // 判「是否落本机 AnkiMobile」，复习目标的链会被剥穿、整条外包一层互联转发）。
  test('底座：只有转发目标、或 Anki 目标且本机后端读不了出处笔记的来源回看才转发', () {
    for (final bool reads in <bool>[true, false]) {
      MiningChainBase base(MiningDestination d, MiningChainRole role) =>
          miningChainBase(d, role, localBackendReadsSourceNotes: reads);
      for (final MiningChainRole role in MiningChainRole.values) {
        expect(
          base(const ReviewDestination(), role),
          MiningChainBase.localBackend,
          reason: '$role：复习目标的卡与出处笔记都在本机复习',
        );
      }
      expect(
        base(const AnkiDestination(), MiningChainRole.local),
        MiningChainBase.localBackend,
      );
      expect(
        base(const AnkiDestination(), MiningChainRole.sourceReview),
        reads ? MiningChainBase.localBackend : MiningChainBase.pairedHost,
      );
      for (final MiningChainRole role in <MiningChainRole>[
        MiningChainRole.local,
        MiningChainRole.sourceReview,
      ]) {
        expect(
          base(const PairedHostDestination(reviewsInFushi: false), role),
          MiningChainBase.pairedHost,
        );
      }
      for (final MiningChainRole role in <MiningChainRole>[
        MiningChainRole.host,
        MiningChainRole.remoteControl,
      ]) {
        expect(
          base(const PairedHostDestination(reviewsInFushi: false), role),
          MiningChainBase.localBackend,
          reason: '$role 的目标解析恒不转发',
        );
      }
    }
  });

  group('buildMiningChain（真实装饰层）', () {
    MiningLayerDeps deps() => MiningLayerDeps(
      review: ReviewLayerDeps(
        miner: () async => null,
        openNote: (String _) async => false,
        writer: const LocalSrsNoteWriter(),
      ),
      pairedHost: PairedHostBaseDeps(client: () => _Sender()),
    );

    test('复习目标的来源回看落本机复习层，不转发（本机后端读不了出处笔记也一样）', () {
      final _Backend backend = _Backend(readsSourceNotes: false);
      final BaseAnkiRepository repo = buildMiningChain(
        destination: const ReviewDestination(),
        role: MiningChainRole.sourceReview,
        localBackend: backend,
        deps: deps(),
      );
      expect(repo, isA<SrsMiningAnkiRepository>());
      expect((repo as SrsMiningAnkiRepository).inner, same(backend));
    });

    test('Anki 目标：后端读不了出处笔记（AnkiMobile）时来源回看由已配对设备代读写', () {
      final BaseAnkiRepository forwarded = buildMiningChain(
        destination: const AnkiDestination(),
        role: MiningChainRole.sourceReview,
        localBackend: _Backend(readsSourceNotes: false),
        deps: deps(),
      );
      // 最外层就是转发仓库：会话靠它绑定主机。
      expect(forwarded, isA<RemoteMiningAnkiRepository>());
      final _Backend capable = _Backend(readsSourceNotes: true);
      expect(
        buildMiningChain(
          destination: const AnkiDestination(),
          role: MiningChainRole.sourceReview,
          localBackend: capable,
          deps: deps(),
        ),
        same(capable),
      );
    });

    test('形状要的层缺依赖是装配错误', () {
      expect(
        () => buildMiningChain(
          destination: const ReviewDestination(),
          role: MiningChainRole.host,
          localBackend: _Backend(readsSourceNotes: true),
          deps: const MiningLayerDeps(),
        ),
        throwsStateError,
      );
    });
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
