// 制卡装饰链的形状（架构重构 K2 修正方案 (b)）：每种制卡目标 × 链角色该有哪几层、按什么顺序包，
// 只由 miningChainLayers / MiningChainLayer 的枚举顺序给出。这里逐个钉住，改层序必须同时改这里。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_auto_reposition.dart'
    show AnkiAutoRepositionScheduler;
import 'package:fushi/src/anki/mining_chain.dart';
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/anki/remote_mining_anki_repository.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart'
    show RemoteMineSender, RemoteSourceNoteSender;
import 'package:fushi_anki/fushi_anki.dart'
    show
        AnkiNoteHandle,
        AnkiSourceNote,
        AnkiSourceNoteLocation,
        BaseAnkiRepository,
        CardSourceKind,
        CardSourceLink;
import 'package:fushi_core/fushi_core.dart' show ContractError, InvariantError;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi_engine/srs/srs_miner.dart' show SrsMiner;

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
  bool get forwardsToPairedDevice => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scheduler implements AnkiAutoRepositionScheduler {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sender implements RemoteMineSender {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 读自 [_PeerSender] 那台设备的句柄位置。
class _PeerLocation extends AnkiSourceNoteLocation {
  const _PeerLocation();

  @override
  String get peerUrl => _PeerSender.peer;

  @override
  String get peerIdentity => _PeerSender.identity;
}

/// 已配对设备上有这条出处笔记（切换到复习之前制进 Anki 的卡）。
class _PeerSender implements RemoteMineSender, RemoteSourceNoteSender {
  static const String peer = 'https://desktop:8765';
  static final String identity = 'a' * 64;
  final Set<String> served = <String>{};

  /// 续已配对设备的草稿时会话先把出处绑到这台设备（`bindSourcePeer`）。
  final Set<String> bound = <String>{};

  @override
  Future<void> bindSourcePeer(
    String sourceId,
    String peerUrl, {
    required String pairingIdentity,
  }) async => bound.add(sourceId);

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) async {
    served.add(sourceId);
    return AnkiSourceNote(
      sourceId: sourceId,
      note: AnkiNoteHandle(collection: 'test', noteId: 7),
      fields: const <String, String>{'Sentence': 'anki'},
      location: const _PeerLocation(),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 复习库里没有任何带出处的笔记。
class _EmptyReview implements SrsMiner {
  @override
  Future<List<String>> sourceNoteCandidates(String sourceId) async =>
      const <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 复习库里恰有一条带这个出处的笔记。
class _HitReview implements SrsMiner {
  static const String noteId = 'review-note';

  @override
  Future<List<String>> sourceNoteCandidates(String sourceId) async =>
      const <String>[noteId];

  @override
  Future<Map<String, String>?> fieldsByName(String id) async =>
      <String, String>{
        'Sentence': 'review',
        'Source': CardSourceLink(
          kind: CardSourceKind.book,
          uid: 'book-uid',
          sourceId: _sourceId,
          chapterIndex: 0,
          charOffset: 0,
        ).toHtml(),
      };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const String _sourceId = '00112233-4455-4677-8899-aabbccddeeff';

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

  test('替对端与转发制卡链：裸后端，只按目标加复习层', () {
    for (final MiningChainRole role in <MiningChainRole>[
      MiningChainRole.host,
      MiningChainRole.forwarded,
    ]) {
      expect(
        miningChainLayers(const AnkiDestination(), role),
        isEmpty,
        reason: '$role',
      );
      expect(
        miningChainLayers(const ReviewDestination(), role),
        <MiningChainLayer>[MiningChainLayer.review],
        reason: '$role',
      );
    }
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
  test('底座：只有转发目标、或本机后端读不了出处笔记的来源回看才转发', () {
    for (final bool reads in <bool>[true, false]) {
      MiningChainBase base(MiningDestination d, MiningChainRole role) =>
          miningChainBase(d, role, localBackendReadsSourceNotes: reads);
      for (final MiningChainRole role in <MiningChainRole>[
        MiningChainRole.local,
        MiningChainRole.host,
        MiningChainRole.forwarded,
        MiningChainRole.remoteControl,
      ]) {
        for (final MiningDestination d in const <MiningDestination>[
          AnkiDestination(),
          ReviewDestination(),
        ]) {
          expect(
            base(d, role),
            MiningChainBase.localBackend,
            reason: '$role × $d：制新卡落本机',
          );
        }
      }
      // 来源回看：复习与 Anki 两种目标同一判据——复习层在复习里找不到时回退底座（切换前制进
      // Anki 的卡），底座读不了出处笔记（AnkiMobile）就由已配对设备代读写。
      for (final MiningDestination d in const <MiningDestination>[
        AnkiDestination(),
        ReviewDestination(),
      ]) {
        expect(
          base(d, MiningChainRole.sourceReview),
          reads ? MiningChainBase.localBackend : MiningChainBase.pairedHost,
          reason: '$d, reads=$reads',
        );
      }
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
        MiningChainRole.forwarded,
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

    test('例句声音与响度统一接在本机、遥控与未制备主机链上：已配对转发与来源回看不再重复处理', () {
      final MiningSentenceTtsDeps sentenceTts = MiningSentenceTtsDeps(
        synthesizer: () => null,
        reportFailure: (Object e, StackTrace st, {required bool notify}) {},
      );
      MiningAudioPolicy policy() => const MiningAudioPolicy(
        target: -16,
        format: SentenceAudioFormat.aac,
        tier: 1,
      );
      BaseAnkiRepository built(MiningChainRole role) => buildMiningChain(
        destination: const AnkiDestination(),
        role: role,
        localBackend: _Backend(readsSourceNotes: true),
        deps: MiningLayerDeps(
          audioPolicy: policy,
          sentenceTts: sentenceTts,
          autoRepositionScheduler: (BaseAnkiRepository inner) => _Scheduler(),
        ),
      );
      for (final MiningChainRole role in <MiningChainRole>[
        MiningChainRole.remoteControl,
        MiningChainRole.host,
      ]) {
        final BaseAnkiRepository repo = built(role);
        expect(repo, isA<MiningSentenceTtsRepository>(), reason: '$role');
        expect(
          (repo as MiningSentenceTtsRepository).inner,
          isA<MiningLoudnessRepository>(),
          reason: '$role',
        );
      }
      for (final MiningChainRole role in <MiningChainRole>[
        MiningChainRole.forwarded,
        MiningChainRole.sourceReview,
      ]) {
        final BaseAnkiRepository repo = built(role);
        expect(
          repo,
          isNot(isA<MiningSentenceTtsRepository>()),
          reason: '$role',
        );
        expect(repo, isNot(isA<MiningLoudnessRepository>()), reason: '$role');
      }
    });

    test('复习目标的来源回看：复习层在外，底座按后端能否读出处笔记选', () {
      final _Backend capable = _Backend(readsSourceNotes: true);
      final BaseAnkiRepository local = buildMiningChain(
        destination: const ReviewDestination(),
        role: MiningChainRole.sourceReview,
        localBackend: capable,
        deps: deps(),
      );
      expect(local, isA<SrsMiningAnkiRepository>());
      expect((local as SrsMiningAnkiRepository).inner, same(capable));
      expect(local.forwardsToPairedDevice, isFalse);

      // AnkiMobile：复习层包在转发底座外面。
      final BaseAnkiRepository forwarded = buildMiningChain(
        destination: const ReviewDestination(),
        role: MiningChainRole.sourceReview,
        localBackend: _Backend(readsSourceNotes: false),
        deps: deps(),
      );
      expect(forwarded, isA<SrsMiningAnkiRepository>());
      expect(
        (forwarded as SrsMiningAnkiRepository).inner,
        isA<RemoteMiningAnkiRepository>(),
      );
    });

    test('复习里没有的出处笔记（切换前制进 Anki 的卡）经已配对设备读，链报出对端', () async {
      final _PeerSender sender = _PeerSender();
      final BaseAnkiRepository repo = buildMiningChain(
        destination: const ReviewDestination(),
        role: MiningChainRole.sourceReview,
        localBackend: _Backend(readsSourceNotes: false),
        deps: MiningLayerDeps(
          review: ReviewLayerDeps(
            miner: () async => _EmptyReview(),
            openNote: (String _) async => false,
            writer: const LocalSrsNoteWriter(),
          ),
          pairedHost: PairedHostBaseDeps(client: () => sender),
        ),
      );
      final AnkiSourceNote? note = await repo.readSourceNote(_sourceId);
      expect(note?.note.noteId, 7);
      // 句柄带着读到它的设备穿过整条链（不看最外层类型），会话据此把草稿绑到这台设备。
      expect(note!.peerUrl, _PeerSender.peer);
      expect(note.peerIdentity, _PeerSender.identity);
      expect(repo.forwardsToPairedDevice, isTrue);
    });

    test('复习里命中的出处笔记：即使转发层已把这个出处绑到对端，链也报本机', () async {
      final _PeerSender sender = _PeerSender();
      final BaseAnkiRepository repo = buildMiningChain(
        destination: const ReviewDestination(),
        role: MiningChainRole.sourceReview,
        localBackend: _Backend(readsSourceNotes: false),
        deps: MiningLayerDeps(
          review: ReviewLayerDeps(
            miner: () async => _HitReview(),
            openNote: (String _) async => false,
            writer: const LocalSrsNoteWriter(),
          ),
          pairedHost: PairedHostBaseDeps(client: () => sender),
        ),
      );
      // 续已配对设备的草稿：会话先绑主机，转发层从此对这个出处报对端。
      await repo.bindSourcePeer(
        _sourceId,
        _PeerSender.peer,
        pairingIdentity: _PeerSender.identity,
      );
      expect(sender.bound, contains(_sourceId));
      final AnkiSourceNote? note = await repo.readSourceNote(_sourceId);
      expect(note?.fields['Sentence'], 'review');
      expect(sender.served, isEmpty);
      // 读到的是本机复习笔记：句柄报本机，会话据此拒绝把对端草稿写进复习。
      expect(note!.peerUrl, isNull);
      expect(note.peerIdentity, isNull);
    });

    test('Anki 目标：后端读不了出处笔记（AnkiMobile）时来源回看由已配对设备代读写', () {
      final BaseAnkiRepository forwarded = buildMiningChain(
        destination: const AnkiDestination(),
        role: MiningChainRole.sourceReview,
        localBackend: _Backend(readsSourceNotes: false),
        deps: deps(),
      );
      expect(forwarded, isA<RemoteMiningAnkiRepository>());
      expect(forwarded.forwardsToPairedDevice, isTrue);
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
        throwsA(isA<InvariantError>()),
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
      throwsA(isA<ContractError>()),
    );
  });
}
