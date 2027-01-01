// 本机位置 ↔ 服务器位置的换算：页与毫秒精确往返，比例只保证落在同一章附近；
// 「没有位置」「到末尾」「停在开头」三种边界不混。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_position.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';

BookPosition _at(int section, {int norm = 0, int updatedAt = 1}) =>
    BookPosition(
      bookUid: 'u',
      sectionIndex: section,
      normCharOffset: norm,
      charOffset: -1,
      updatedAt: updatedAt,
    );

MediaServerBookLink _link(
  MediaServerPositionUnit unit, {
  List<RemoteAudioTrack> tracks = const <RemoteAudioTrack>[],
}) => MediaServerBookLink(
  host: unit == MediaServerPositionUnit.audio
      ? MediaServerLinkHost.audiobook
      : MediaServerLinkHost.book,
  hostUid: 'u',
  provider: MediaServerBookLink.providerJellyfin,
  accountId: 'acc',
  itemId: 'i',
  unit: unit,
  createdAt: 1,
  tracks: tracks,
);

MediaServerBookState _state(
  int ticks, {
  String id = 'i',
  bool played = false,
  int at = 0,
}) => MediaServerBookState(
  itemId: id,
  ticks: ticks,
  played: played,
  playedAtMs: at,
);

const List<RemoteAudioTrack> _tracks = <RemoteAudioTrack>[
  RemoteAudioTrack(ino: 'a', startOffsetMs: 0, durationMs: 60000),
  RemoteAudioTrack(ino: 'b', startOffsetMs: 60000, durationMs: 90000),
];

void main() {
  test('文件格式决定单位', () {
    expect(
      <MediaServerPositionUnit>[
        for (final String f in <String>['a.PDF', 'a.cbz', 'a.epub', 'a.txt'])
          mediaServerPositionUnitOfFile(f),
      ],
      <MediaServerPositionUnit>[
        MediaServerPositionUnit.page,
        MediaServerPositionUnit.page,
        MediaServerPositionUnit.fraction,
        MediaServerPositionUnit.fraction,
      ],
    );
  });

  test('页式书：两种单位都逐页往返不漂', () {
    for (final int pages in <int>[1, 2, 7, 183, 997]) {
      final MediaServerBookShape shape = MediaServerBookShape(
        paged: true,
        sectionCount: pages,
        sectionChars: const <int>[],
      );
      for (final MediaServerPositionUnit unit in <MediaServerPositionUnit>[
        MediaServerPositionUnit.page,
        MediaServerPositionUnit.fraction,
      ]) {
        for (int page = 0; page < pages; page++) {
          final MediaServerPosition out = bookPositionToServer(
            _at(page),
            shape,
            unit,
          )!;
          expect(
            serverPositionToBook(
              (value: out.value, atEnd: false),
              shape,
              unit,
            )!.sectionIndex,
            page,
            reason: '$unit $page/$pages',
          );
        }
      }
    }
  });

  test('文字书：比例往返落在同一章、章内误差不到 1%', () {
    const MediaServerBookShape shape = MediaServerBookShape(
      paged: false,
      sectionCount: 3,
      sectionChars: <int>[12000, 30000, 8000],
    );
    for (final (int section, int norm) in <(int, int)>[
      (0, 0),
      (1, 2500),
      (2, 9000),
    ]) {
      final MediaServerPosition out = bookPositionToServer(
        _at(section, norm: norm),
        shape,
        MediaServerPositionUnit.fraction,
      )!;
      final ({int sectionIndex, int normCharOffset}) back =
          serverPositionToBook(out, shape, MediaServerPositionUnit.fraction)!;
      expect(back.sectionIndex, section);
      expect(back.normCharOffset, closeTo(norm, 100));
    }
    expect(
      serverPositionToBook(
        (value: kMediaServerFractionScale, atEnd: true),
        shape,
        MediaServerPositionUnit.fraction,
      ),
      (sectionIndex: 2, normCharOffset: 10000),
    );
  });

  test('没有位置 ≠ 开头；已读且没有位置 = 只是读完过；停在开头写 1 tick', () {
    final MediaServerBookLink link = _link(MediaServerPositionUnit.fraction);
    MediaServerRemoteRecord? of(MediaServerBookState s) =>
        serverRecordOf(link, <String, MediaServerBookState>{'i': s}, nowMs: 9);
    expect(of(_state(0)), isNull);
    final MediaServerRemoteRecord read = of(_state(0, played: true))!;
    expect((read.position, read.state.played), (null, true));
    expect(of(_state(5000000, played: true))!.position, (
      value: 5000000,
      atEnd: false,
    ));
    expect(
      serverWritesFor(
        link,
        (value: 0, atEnd: false),
        const <String, MediaServerBookState>{},
        playedAtMs: 7,
      ).single,
      (itemId: 'i', ticks: 1, markPlayed: false, playedAtMs: 7),
    );
  });

  test('分文件有声书：取最近在听的那条，写到所在的那条并收掉前面的半截', () {
    final MediaServerBookLink link = _link(
      MediaServerPositionUnit.audio,
      tracks: _tracks,
    );
    final Map<String, MediaServerBookState> states =
        <String, MediaServerBookState>{
          'a': _state(300000000, id: 'a', at: 100),
          'b': _state(50000000, id: 'b', at: 200),
        };
    expect(serverRecordOf(link, states, nowMs: 1000)!.position!.value, 65000);
    final List<MediaServerBookWrite> writes = serverWritesFor(
      link,
      (value: 70000, atEnd: false),
      states,
      playedAtMs: 300,
    );
    expect(writes, <MediaServerBookWrite>[
      (itemId: 'b', ticks: 100000000, markPlayed: false, playedAtMs: 300),
      (itemId: 'a', ticks: 0, markPlayed: true, playedAtMs: null),
    ]);
  });

  group('分文件有声书里「已读、没有位置」的条目', () {
    final MediaServerBookLink link = _link(
      MediaServerPositionUnit.audio,
      tracks: _tracks,
    );
    int? at(MediaServerBookState a, MediaServerBookState b) => serverRecordOf(
      link,
      <String, MediaServerBookState>{'a': a, 'b': b},
      nowMs: 1000,
    )?.position?.value;

    test('顺着听完一条 = 停在它的末尾', () {
      expect(
        at(_state(0, id: 'a', at: 100, played: true), _state(0, id: 'b')),
        _tracks.first.endOffsetMs,
      );
    });

    test('整个文件夹标成已读（各条时刻可能不齐）= 没有位置', () {
      for (final (int, int) stamps in <(int, int)>[(100, 101), (101, 100)]) {
        expect(
          at(
            _state(0, id: 'a', at: stamps.$1, played: true),
            _state(0, id: 'b', at: stamps.$2, played: true),
          ),
          isNull,
        );
      }
    });

    test('前面听到一半，单独把后面那条标成已读 = 仍是听到一半的位置', () {
      expect(
        at(
          _state(300000000, id: 'a', at: 100),
          _state(0, id: 'b', at: 200, played: true),
        ),
        30000,
      );
    });
  });
}
