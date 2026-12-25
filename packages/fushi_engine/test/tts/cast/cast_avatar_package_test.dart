import 'package:fushi_engine/tts/cast/cast_avatar_package.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

const CastAvatarOrigin _vol2 = CastAvatarOrigin(title: '第2巻', content: 'c2');

CastAvatar _at(String file, String book, [int section = 0]) =>
    CastAvatar(file: file, book: book, section: section);

CastAvatars _one(List<CastAvatar> list) => <String, List<CastAvatar>>{
  '太郎': list,
};

void main() {
  test('包内图片名只认重编过的写法', () {
    expect(castAvatarPackageName(12, '.PNG'), 'a12.png');
    expect(isCastAvatarPackageName('a12.png'), isTrue);
    for (final String bad in <String>[
      '',
      '1.png',
      'a0.png',
      'A1.png',
      'a1.PNG',
      'a1.exe',
      'a1.png/..',
      '../a1.png',
      r'..\a1.png',
      'CON.png',
      'a1.png\n',
      'a1234567.png',
    ]) {
      expect(isCastAvatarPackageName(bad), isFalse, reason: bad);
    }
  });

  test('配额：单张、合计与张数', () {
    final CastAvatarPackageQuota quota = CastAvatarPackageQuota();
    expect(quota.take(0), isFalse);
    expect(quota.take(kCastAvatarPackageMaxImageBytes + 1), isFalse);
    int taken = 0;
    while (quota.take(kCastAvatarPackageMaxImageBytes)) {
      taken++;
    }
    expect(
      taken,
      kCastAvatarPackageMaxTotalBytes ~/ kCastAvatarPackageMaxImageBytes,
    );
    final CastAvatarPackageQuota small = CastAvatarPackageQuota();
    for (int i = 0; i < kCastAvatarPackageMaxImages; i++) {
      expect(small.take(1), isTrue);
    }
    expect(small.take(1), isFalse);
  });

  test('导出换成包内卷标与图片名；别的卷记书名与标识，图片不在的不带', () {
    final CastAvatars packed = packCastAvatars(
      _one(<CastAvatar>[
        _at('111.png', 'k1', 3),
        _at('222.png', 'k2'),
        _at('333.png', 'deleted'),
        _at('gone.png', 'k1'),
        const CastAvatar.pending(
          file: '444.png',
          origin: CastAvatarOrigin(title: '第9巻'),
          section: 1,
        ),
      ]),
      names: <String, String>{
        '111.png': 'a1.png',
        '222.png': 'a2.png',
        '333.png': 'a3.png',
        '444.png': 'a4.png',
      },
      volumeIds: <String, String>{'k1': 'v1'},
      origins: <String, CastAvatarOrigin>{'k2': _vol2},
    );
    expect(castAvatarsFromJson(castAvatarsToJson(packed))['太郎'], <CastAvatar>[
      _at('a1.png', 'v1', 3),
      const CastAvatar.pending(file: 'a2.png', origin: _vol2, section: 0),
      const CastAvatar.pending(
        file: 'a3.png',
        origin: CastAvatarOrigin(title: ''),
        section: 0,
      ),
      const CastAvatar.pending(
        file: 'a4.png',
        origin: CastAvatarOrigin(title: '第9巻'),
        section: 1,
      ),
    ]);
  });

  test('导入换回本机的书；没导入成的卷等着；没图片 / 不认识的卷丢掉', () {
    final CastAvatars local = unpackCastAvatars(
      _one(<CastAvatar>[
        _at('a1.png', 'v1', 3),
        _at('a2.png', 'v2'),
        _at('a1.png', 'v7'),
        _at('a9.png', 'v1'),
      ]),
      names: <String, String>{'a1.png': 'n1.png', 'a2.png': 'n2.png'},
      volumes: <String, CastAvatarPackageVolume>{
        'v1': (bookKey: 'k', origin: const CastAvatarOrigin(title: '第1巻')),
        'v2': (bookKey: null, origin: _vol2),
      },
    );
    expect(local['太郎'], <CastAvatar>[
      _at('n1.png', 'k', 3),
      const CastAvatar.pending(file: 'n2.png', origin: _vol2, section: 0),
    ]);
    expect(
      unpackCastAvatars(
        _one(<CastAvatar>[_at('111.png', 'source-key')]),
        names: const <String, String>{},
        volumes: const <String, CastAvatarPackageVolume>{},
      ),
      isEmpty,
    );
  });

  test('等着的只作兜底，对上之后按卷章选；同一起点本机已有的留本机的', () {
    const CastAvatar waiting = CastAvatar.pending(
      file: 'w.png',
      origin: _vol2,
      section: 2,
    );
    String? pick(List<CastAvatar> list, String book) => castAvatarAt(
      list,
      book: book,
      section: 5,
      volumes: <String>['k1', 'k2'],
    )?.file;
    expect(pick(<CastAvatar>[waiting], 'k1'), 'w.png', reason: '一张能排的都没有');
    expect(pick(<CastAvatar>[_at('a.png', 'k1', 9), waiting], 'k1'), 'a.png');

    final CastAvatars avatars = _one(<CastAvatar>[_at('a.png', 'k1'), waiting]);
    expect(pendingCastAvatarOrigins(avatars), <CastAvatarOrigin>{_vol2});
    expect(
      resolvePendingCastAvatars(avatars, <String, CastAvatarOrigin>{
        'x': const CastAvatarOrigin(title: '第2巻', content: '别的版本'),
        'y': const CastAvatarOrigin(title: '第3巻', content: 'c2'),
      }),
      isFalse,
    );
    expect(
      resolvePendingCastAvatars(avatars, <String, CastAvatarOrigin>{
        'k2': _vol2,
      }),
      isTrue,
    );
    expect(pick(avatars['太郎']!, 'k1'), 'a.png');
    expect(pick(avatars['太郎']!, 'k2'), 'w.png');

    final CastAvatars taken = _one(<CastAvatar>[
      waiting,
      _at('mine.png', 'k2', 2),
    ]);
    resolvePendingCastAvatars(taken, <String, CastAvatarOrigin>{'k2': _vol2});
    expect(taken['太郎'], <CastAvatar>[_at('mine.png', 'k2', 2)]);
    expect(
      const CastAvatarOrigin(
        title: '',
      ).matches(const CastAvatarOrigin(title: '')),
      isFalse,
      reason: '源设备已删掉的书永远对不上',
    );
  });

  test('系列合并：角色名换成本机规范名，只补本机没有的起点', () {
    final SeriesCastProfile local = SeriesCastProfile(
      seriesKey: 'local',
      roster: <String, TtsCastCharacter>{
        '太郎': const TtsCastCharacter(name: '太郎', aliases: <String>['タロウ']),
      },
      voices: CastVoiceAssignment(
        avatars: _one(<CastAvatar>[_at('mine.png', 'k1')]),
      ),
    );
    mergeImportedSeriesProfile(
      local,
      SeriesCastProfile(
        seriesKey: 's1',
        voices: CastVoiceAssignment(
          avatars: <String, List<CastAvatar>>{
            'タロウ': <CastAvatar>[
              _at('theirs.png', 'k1'),
              _at('theirs3.png', 'k1', 3),
            ],
          },
        ),
      ),
    );
    expect(local.voices.avatars, <String, List<CastAvatar>>{
      '太郎': <CastAvatar>[_at('mine.png', 'k1'), _at('theirs3.png', 'k1', 3)],
    });
  });

  test('assignFrom 把整份档案放回（撤销导入）', () {
    final SeriesCastProfile source = SeriesCastProfile(
      seriesKey: 's',
      title: 't',
      defaultSeed: 7,
      members: <String>['k1'],
      roster: <String, TtsCastCharacter>{
        '太郎': const TtsCastCharacter(name: '太郎'),
      },
      voices: CastVoiceAssignment(
        defaultVoice: 'd',
        narrationVoice: 'n',
        byCharacter: <String, String>{'太郎': 'v'},
        byCharacterKind: <String, Map<CastLineKind, String>>{
          '太郎': <CastLineKind, String>{CastLineKind.spoken: 's'},
        },
        retryVoices: <String>['r'],
        avatars: _one(<CastAvatar>[_at('a.png', 'k1')]),
      ),
    );
    final SeriesCastProfile target = SeriesCastProfile(
      seriesKey: 's',
      voices: CastVoiceAssignment(
        avatars: <String, List<CastAvatar>>{
          '花子': <CastAvatar>[_at('b.png', 'k1')],
        },
      ),
    )..assignFrom(source);
    expect(target.toJson(), source.toJson());
    target.voices.avatars['太郎']!.clear();
    expect(source.voices.avatars['太郎'], hasLength(1), reason: '不共用列表');
  });
}
