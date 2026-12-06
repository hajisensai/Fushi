import 'package:fushi_engine/media/torrent/torrent_backend.dart';

/// Routes a provider-resolved torrent payload to the active download backend.
class TorrentAddCoordinator {
  const TorrentAddCoordinator(this.backend);

  final TorrentBackend backend;

  Future<bool> add(
    TorrentAddPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) {
    return switch (payload) {
      TorrentMagnetPayload magnet => backend.addTorrent(
        magnet.magnetUri,
        category: category,
        savePath: savePath,
        sequential: sequential,
        firstLastPiecePrio: firstLastPiecePrio,
      ),
      TorrentMetainfoPayload metainfo => _addMetainfo(
        metainfo,
        category: category,
        savePath: savePath,
        sequential: sequential,
        firstLastPiecePrio: firstLastPiecePrio,
      ),
    };
  }

  Future<bool> _addMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    required String? savePath,
    required bool sequential,
    required bool firstLastPiecePrio,
  }) {
    if (!backend.capabilities.has(TorrentEngineFeature.metainfo)) {
      return Future<bool>.value(false);
    }
    return backend.addTorrentMetainfo(
      payload,
      category: category,
      savePath: savePath,
      sequential: sequential,
      firstLastPiecePrio: firstLastPiecePrio,
    );
  }
}
