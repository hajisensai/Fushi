import 'package:fushi_engine/media/video/youtube_search.dart';
import 'package:test/test.dart';

Map<String, dynamic> _response(List<Object?> sections) => <String, dynamic>{
  'contents': <String, dynamic>{
    'twoColumnSearchResultsRenderer': <String, dynamic>{
      'primaryContents': <String, dynamic>{
        'sectionListRenderer': <String, dynamic>{'contents': sections},
      },
    },
  },
};

Map<String, dynamic> _section(List<Object?> items) => <String, dynamic>{
  'itemSectionRenderer': <String, dynamic>{'contents': items},
};

Map<String, dynamic> _browse(String id) => <String, dynamic>{
  'browseEndpoint': <String, dynamic>{'browseId': id},
};

Map<String, dynamic> _video(
  String id, {
  String? published,
  String? length = '3:46',
  Map<String, dynamic>? owner,
}) => <String, dynamic>{
  'videoRenderer': <String, dynamic>{
    'videoId': id,
    'title': <String, dynamic>{
      'runs': <Object?>[
        <String, dynamic>{'text': '曲 '},
        <String, dynamic>{'text': id},
      ],
    },
    'ownerText': <String, dynamic>{
      'runs': <Object?>[
        <String, dynamic>{
          'text': '频道',
          'navigationEndpoint': owner ?? _browse('UCowner'),
        },
      ],
    },
    if (length != null) 'lengthText': <String, dynamic>{'simpleText': length},
    if (published != null)
      'publishedTimeText': <String, dynamic>{'simpleText': published},
  },
};

void main() {
  test('直播回放的缩写日期不拖垮整次搜索', () {
    final List<YoutubeSearchHit> hits = parseYoutubeSearchResponse(
      _response(<Object?>[
        _section(<Object?>[
          _video('aaaaaaaaaaa', published: '3y ago'),
          _video(
            'bbbbbbbbbbb',
            published: 'Streamed 2y ago',
            length: '11:53:45',
          ),
          _video('ccccccccccc', length: null),
        ]),
      ]),
    );
    expect(hits.map((YoutubeSearchHit h) => h.videoId), <String>[
      'aaaaaaaaaaa',
      'bbbbbbbbbbb',
      'ccccccccccc',
    ]);
    expect(hits.first.title, '曲 aaaaaaaaaaa');
    expect(hits.first.channelName, '频道');
    expect(hits.first.channelId, 'UCowner');
    expect(hits.first.duration, const Duration(minutes: 3, seconds: 46));
    expect(
      hits[1].duration,
      const Duration(hours: 11, minutes: 53, seconds: 45),
    );
    expect(hits[2].duration, isNull, reason: '直播中没有时长');
  });

  test('推荐卡、读不懂的条目跳过，后面分区的视频照样读到', () {
    final List<YoutubeSearchHit> hits = parseYoutubeSearchResponse(
      _response(<Object?>[
        _section(<Object?>[
          <String, dynamic>{'shelfRenderer': <String, dynamic>{}},
          <String, dynamic>{'videoRenderer': <String, dynamic>{}},
        ]),
        _section(<Object?>[_video('ddddddddddd')]),
        <String, dynamic>{'continuationItemRenderer': <String, dynamic>{}},
      ]),
    );
    expect(hits.single.videoId, 'ddddddddddd');
  });

  test('合作视频取频道列表里的第一个频道', () {
    final Map<String, dynamic> dialog = <String, dynamic>{
      'showDialogCommand': <String, dynamic>{
        'listItems': <Object?>[
          <String, dynamic>{'innertubeCommand': _browse('UCfirst')},
          <String, dynamic>{'innertubeCommand': _browse('UCsecond')},
        ],
      },
    };
    expect(
      parseYoutubeSearchResponse(
        _response(<Object?>[
          _section(<Object?>[_video('eeeeeeeeeee', owner: dialog)]),
        ]),
      ).single.channelId,
      'UCfirst',
    );
  });

  test('没搜到是空列表，应答不认识才抛异常', () {
    expect(parseYoutubeSearchResponse(_response(<Object?>[])), isEmpty);
    expect(
      () => parseYoutubeSearchResponse(<String, dynamic>{}),
      throwsFormatException,
    );
  });
}
