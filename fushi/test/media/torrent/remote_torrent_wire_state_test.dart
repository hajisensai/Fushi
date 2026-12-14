// 远程引擎 wire 上的类型化状态与单层能力（stringly-torrent-state /
// backend-capability-double-layer）：新增 `phase` 只加不改，旧对端只认的
// `state` / `pauseControlAvailable` / `detailAvailable` 继续发、继续读。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/torrent/remote_torrent_wire.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';

TorrentSnapshot _snap({
  required TorrentPhase phase,
  String rawState = '',
  double progress = 0.5,
  int amountLeft = 10,
}) => TorrentSnapshot(
  hash: 'abcd',
  name: 'x',
  progress: progress,
  phase: phase,
  rawState: rawState,
  savePath: '/d',
  contentPath: '/d/x',
  amountLeft: amountLeft,
);

void main() {
  group('旧 state 词合成', () {
    test('没有后端原词时每个阶段都合成一个非空词，且经词表读回同一阶段', () {
      for (final TorrentPhase phase in TorrentPhase.values) {
        for (final bool done in <bool>[false, true]) {
          final TorrentSnapshot s = TorrentSnapshot(
            hash: 'abcd',
            name: 'x',
            progress: done ? 1 : 0.5,
            phase: phase,
            downloadDone: done,
            savePath: '/d',
            contentPath: '/d/x',
            amountLeft: done ? 0 : 10,
          );
          final String word = torrentLegacyStateWord(s);
          expect(word, isNotEmpty, reason: '$phase done=$done');
          final TorrentStateWord back = torrentStateFromWord(word);
          expect(back.phase, phase, reason: '$phase → $word');
          if (phase != TorrentPhase.error && phase != TorrentPhase.unknown) {
            expect(
              back.downloadDone ||
                  TorrentSnapshot(
                    hash: 'abcd',
                    name: 'x',
                    progress: s.progress,
                    phase: back.phase,
                    downloadDone: back.downloadDone,
                    savePath: '/d',
                    contentPath: '/d/x',
                    amountLeft: s.amountLeft,
                  ).isComplete,
              s.isComplete,
              reason: '$phase done=$done → $word',
            );
          }
        }
      }
    });

    test('后端给了原词就原样发', () {
      expect(
        torrentLegacyStateWord(
          _snap(phase: TorrentPhase.seeding, rawState: 'stalledUP'),
        ),
        'stalledUP',
      );
    });
  });

  group('快照 wire', () {
    test('新对端按 phase 往返；原词随 state 走', () {
      final Map<String, Object?> wire = torrentSnapshotToWire(
        _snap(phase: TorrentPhase.stalled, rawState: 'stalledDL'),
      );
      expect(wire['phase'], 'stalled');
      expect(wire['state'], 'stalledDL');
      final TorrentSnapshot back = torrentSnapshotFromWire(wire)!;
      expect(back.phase, TorrentPhase.stalled);
      expect(back.rawState, 'stalledDL');
    });

    test('暂停态给旧对端发 qB 的 paused* 词（它按词表判暂停 / 完成）', () {
      expect(
        torrentSnapshotToWire(
          _snap(phase: TorrentPhase.paused, rawState: 'downloading'),
        )['state'],
        'pausedDL',
      );
      expect(
        torrentSnapshotToWire(
          _snap(
            phase: TorrentPhase.paused,
            rawState: 'finished',
            progress: 1,
            amountLeft: 0,
          ),
        )['state'],
        'pausedUP',
      );
    });

    test('旧对端没有 phase：按同一张词表从 state 推出', () {
      final Map<String, Object?> legacy = torrentSnapshotToWire(
        _snap(phase: TorrentPhase.seeding, rawState: 'uploading'),
      )..remove('phase');
      expect(torrentSnapshotFromWire(legacy)!.phase, TorrentPhase.seeding);
      legacy['state'] = 'something-new';
      expect(torrentSnapshotFromWire(legacy)!.phase, TorrentPhase.unknown);
    });

    test('暂停的已完成种子：发 pausedUP，对端解回仍是完成', () {
      final TorrentSnapshot paused = TorrentSnapshot(
        hash: 'abcd',
        name: 'x',
        progress: 0.99,
        phase: TorrentPhase.paused,
        downloadDone: true,
        rawState: 'finished',
        savePath: '',
        contentPath: '',
        amountLeft: 5,
      );
      expect(paused.isComplete, isTrue);
      final Map<String, Object?> wire = torrentSnapshotToWire(paused);
      expect(wire['state'], 'pausedUP');
      final TorrentSnapshot back = torrentSnapshotFromWire(wire)!;
      expect(back.phase, TorrentPhase.paused);
      expect(back.downloadDone, isTrue);
      expect(back.isComplete, isTrue);
    });

    test('isComplete / isFailure 由 phase 穷举决定', () {
      expect(_snap(phase: TorrentPhase.seeding).isComplete, isTrue);
      expect(_snap(phase: TorrentPhase.finished).isComplete, isTrue);
      expect(
        _snap(phase: TorrentPhase.error, progress: 1, amountLeft: 0).isComplete,
        isFalse,
      );
      expect(_snap(phase: TorrentPhase.error).isFailure, isTrue);
      expect(
        _snap(
          phase: TorrentPhase.paused,
          progress: 1,
          amountLeft: 0,
        ).isComplete,
        isTrue,
        reason: '暂停的已完成种子仍是完成的',
      );
      expect(_snap(phase: TorrentPhase.paused).isComplete, isFalse);
    });
  });

  group('能力 wire', () {
    test('能力往返；两个旧键与 features 一致', () {
      final TorrentEngineCapability cap = TorrentEngineCapability(
        supported: true,
        backend: 'embedded',
        capabilities: TorrentBackendCapabilities.probed(
          pauseControl: false,
          detail: true,
        ),
      );
      final Map<String, Object?> json = cap.toJson();
      expect(json['pauseControlAvailable'], isFalse);
      expect(json['detailAvailable'], isTrue);
      expect(
        json['features'],
        isNot(contains(TorrentEngineFeature.pausedMetainfo.name)),
      );
      expect(
        TorrentEngineCapability.fromJson(json)!.capabilities,
        cap.capabilities,
      );
    });

    test('旧 host：features 按类型恒为全套，运行期缺席只在两个旧键上', () {
      final TorrentEngineCapability cap = TorrentEngineCapability.fromJson(
        <String, Object?>{
          'supported': true,
          'backend': 'embedded',
          'features': <String>[
            for (final TorrentEngineFeature f in TorrentEngineFeature.values)
              f.name,
          ],
          'pauseControlAvailable': false,
          'detailAvailable': true,
        },
      )!;
      final TorrentBackendCapabilities caps = cap.effectiveCapabilities;
      expect(caps.has(TorrentEngineFeature.pause), isFalse);
      expect(
        caps.has(TorrentEngineFeature.pausedMetainfo),
        isFalse,
        reason: '暂停态添加依赖暂停原语，与 probed 同一口径',
      );
      expect(caps.has(TorrentEngineFeature.detail), isTrue);
      expect(caps.has(TorrentEngineFeature.removal), isTrue);
    });

    test('两个旧键都缺 = 未知，client 乐观按全套；未知字面量忽略', () {
      final TorrentEngineCapability cap = TorrentEngineCapability.fromJson(
        <String, Object?>{
          'supported': true,
          'backend': 'qbittorrent',
          'features': <String>['removal', 'from-the-future'],
        },
      )!;
      expect(cap.capabilities, isNull);
      expect(cap.effectiveCapabilities, TorrentBackendCapabilities.all);
    });

    test('本机会话事实不上 wire，对端说了也不认', () {
      final TorrentEngineCapability local = TorrentEngineCapability(
        supported: true,
        backend: 'embedded',
        capabilities: TorrentBackendCapabilities.probed(
          pauseControl: true,
          detail: true,
        ).including(TorrentEngineFeature.localSessionDiagnostics),
      );
      final Map<String, Object?> json = local.toJson();
      expect(
        json['features'],
        isNot(contains(TorrentEngineFeature.localSessionDiagnostics.name)),
      );
      final TorrentEngineCapability forged = TorrentEngineCapability.fromJson(
        <String, Object?>{
          ...json,
          'features': <String>[
            ...(json['features']! as List<String>),
            TorrentEngineFeature.localSessionDiagnostics.name,
          ],
        },
      )!;
      expect(
        forged.effectiveCapabilities.has(
          TorrentEngineFeature.localSessionDiagnostics,
        ),
        isFalse,
        reason: '借来的远端引擎不可能是本机会话',
      );
    });

    test('「全部可选能力」= 全部能上 wire 的能力（新加的 wire 能力要同步进 all）', () {
      expect(TorrentBackendCapabilities.all.features, <TorrentEngineFeature>{
        for (final TorrentEngineFeature f in TorrentEngineFeature.values)
          if (f.onWire) f,
      });
    });

    test('没有可用引擎的 host 不宣告能力', () {
      expect(
        const TorrentEngineCapability(
          supported: false,
          backend: 'none',
        ).toJson()['features'],
        isEmpty,
      );
    });
  });
}
