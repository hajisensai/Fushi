// 发布标题的集数身份（单集 / 区间 / 整季包 / 无集数）：对话框选种筛选、字幕匹配、控制通道
// 资源过滤共用的唯一判据（拍板台 q0otHl9KCO）。
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:fushi_engine/media/torrent/torrent_episode_scope.dart';
import 'package:test/test.dart';

NyaaTorrent _torrent(String title) => NyaaTorrent(
  title: title,
  torrentUrl: '',
  pageUrl: '',
  infoHash: '',
  seeders: 0,
  leechers: 0,
  downloads: 0,
  sizeText: '',
  sizeBytes: null,
  categoryId: '',
  trusted: false,
  remake: false,
  pubDate: null,
);

void main() {
  test('区间 / 单集 / 整季包 / 无集数', () {
    expect(
      torrentEpisodeScopeOfTitle('[G] Show 01-12 [1080p]').kind,
      TorrentEpisodeScopeKind.range,
    );
    expect(
      torrentEpisodeScopeOfTitle('[G] Show - 05 [1080p]').kind,
      TorrentEpisodeScopeKind.single,
    );
    expect(
      torrentEpisodeScopeOfTitle('[G] Show S1 [BDRip 1080p x265 OPUS]').kind,
      TorrentEpisodeScopeKind.season,
    );
    expect(
      torrentEpisodeScopeOfTitle('[Grp] ショー 全13話 [1080p]').seasonEpisodeCount,
      13,
    );
    expect(
      torrentEpisodeScopeOfTitle('[G] Great Movie Film').kind,
      TorrentEpisodeScopeKind.unknown,
    );
  });

  test('isPack：区间与整季包是合集，单集与无集数不是', () {
    expect(torrentEpisodeScopeOfTitle('[G] Show 01-12').isPack, isTrue);
    expect(
      torrentEpisodeScopeOfTitle('[G] Show Complete Batch').isPack,
      isTrue,
    );
    expect(
      torrentEpisodeScopeOfTitle('[G] Show S1 [BDRip 1080p x265 OPUS]').isPack,
      isTrue,
    );
    expect(torrentEpisodeScopeOfTitle('[G] Show - 05 [Batch]').isPack, isFalse);
    expect(torrentEpisodeScopeOfTitle('[G] Great Movie Film').isPack, isFalse);
  });

  test('covers：区间按区间、单集按相等，整季包与无集数保守算覆盖', () {
    final TorrentEpisodeScope range = torrentEpisodeScopeOfTitle(
      '[G] Show 01-12',
    );
    expect(range.covers(1), isTrue);
    expect(range.covers(12), isTrue);
    expect(range.covers(13), isFalse);
    final TorrentEpisodeScope single = torrentEpisodeScopeOfTitle(
      '[G] Show - 05',
    );
    expect(single.covers(5), isTrue);
    expect(single.covers(6), isFalse);
    expect(
      torrentEpisodeScopeOfTitle(
        '[G] Show S1 [BDRip 1080p x265 OPUS]',
      ).covers(99),
      isTrue,
    );
    expect(torrentEpisodeScopeOfTitle('[G] Movie Film').covers(3), isTrue);
  });

  test('NyaaTorrent.isBatch 是同一判据的投影（整季包不再被当单集）', () {
    for (final String title in <String>[
      '[G] Show 01-12',
      '[G] Show Complete Batch [1080p]',
      '[G] Show S1 [BDRip 1080p x265 OPUS]',
      '[G] Show - 05 [Batch]',
      '[G] Show - 05 [1080p]',
      '[G] Great Movie Film',
    ]) {
      final NyaaTorrent t = _torrent(title);
      expect(t.isBatch, t.episodeScope.isPack, reason: title);
      expect(t.isBatch, torrentEpisodeScopeOfTitle(title).isPack);
    }
    expect(_torrent('[G] Show S1 [BDRip 1080p x265 OPUS]').isBatch, isTrue);
  });

  test('toJson：按类别只带该类别的字段', () {
    expect(
      torrentEpisodeScopeOfTitle('[G] Show 01-12').toJson(),
      <String, Object?>{'kind': 'range', 'from': 1, 'to': 12},
    );
    expect(
      torrentEpisodeScopeOfTitle('[G] Show - 05').toJson(),
      <String, Object?>{'kind': 'single', 'episode': 5},
    );
    expect(
      torrentEpisodeScopeOfTitle('[Grp] ショー 全13話 [1080p]').toJson(),
      <String, Object?>{'kind': 'season', 'count': 13},
    );
    expect(
      torrentEpisodeScopeOfTitle('[G] Movie Film').toJson(),
      <String, Object?>{'kind': 'unknown'},
    );
  });
}
