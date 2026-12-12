import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

/// SourceLibraryKind(来源库 mediaKind 值域)冻结守卫:dbValue 是
/// `MediaSources.mediaKind` 的落库串,改一个字符存量来源库全部失配。
void main() {
  test('dbValue 逐字节冻结', () {
    expect(SourceLibraryKind.book.dbValue, 'book');
    expect(SourceLibraryKind.video.dbValue, 'video');
    expect(SourceLibraryKind.manga.dbValue, 'manga');
    expect(SourceLibraryKind.music.dbValue, 'music');
    expect(SourceLibraryKind.game.dbValue, 'game');
    // 与服务端一直写进 media_sources 的有声书根落库串逐字一致（拍板 E6，不迁数据）。
    expect(SourceLibraryKind.audiobook.dbValue, 'audiobook');
    expect(
      SourceLibraryKind.values,
      hasLength(6),
      reason: '新增来源库种类必须在种类登记里写全领域属性，并同步本守卫',
    );
  });

  test('tryParse:落库串双向、未知/跨域串拒斥', () {
    expect(SourceLibraryKind.tryParse('book'), SourceLibraryKind.book);
    expect(SourceLibraryKind.tryParse('video'), SourceLibraryKind.video);
    expect(SourceLibraryKind.tryParse('manga'), SourceLibraryKind.manga);
    expect(SourceLibraryKind.tryParse('music'), SourceLibraryKind.music);
    expect(SourceLibraryKind.tryParse('game'), SourceLibraryKind.game);
    expect(
      SourceLibraryKind.tryParse('audiobook'),
      SourceLibraryKind.audiobook,
    );
    expect(
      SourceLibraryKind.tryParse('epub'),
      isNull,
      reason: 'MediaKind 的值域串不属于来源库值域(book≠epub 是真实语义差)',
    );
    expect(
      SourceLibraryKind.tryParse('galgame'),
      isNull,
      reason: '落库串是 game，不是表名 galgames 的单数',
    );
    expect(SourceLibraryKind.tryParse(''), isNull);
    expect(SourceLibraryKind.tryParse(null), isNull);
  });
}
