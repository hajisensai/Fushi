import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:test/test.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;

/// 多语言配音的 YouTube 视频默认播原声（BUG-6934，反馈 dP4CaMsjHC）。
yt.AudioOnlyStreamInfo _stream(
  String id, {
  required int kbps,
  String? name,
  bool isDefault = false,
  String? acont,
}) => yt.AudioOnlyStreamInfo.fromJson(
  // 音轨 / 分片 / MediaType 三个类型依赖包没有导出，借它的 JSON 往返造对象。
  jsonDecode(
        jsonEncode(<String, Object?>{
          'videoId': yt.VideoId('dQw4w9WgXcQ'),
          'tag': 251,
          'url': Uri.https(
            'r1.googlevideo.com',
            '/videoplayback',
            <String, String>{
              'id': id,
              if (acont != null) 'xtags': 'acont=$acont:lang=xx',
            },
          ).toString(),
          'container': yt.StreamContainer.webM,
          'size': const yt.FileSize(1000),
          'bitrate': yt.Bitrate(kbps * 1000),
          'audioCodec': 'opus',
          'qualityLabel': '',
          'fragments': const <Object>[],
          'codec': 'audio/webm',
          'audioTrack': name == null
              ? null
              : <String, Object>{
                  'displayName': name,
                  'id': id,
                  'audioIsDefault': isDefault,
                },
        }),
      )
      as Map<String, dynamic>,
);

String _pick(List<yt.AudioOnlyStreamInfo> streams) =>
    pickYoutubeAudioStream(streams).url.queryParameters['id']!;

void main() {
  test('YouTube 把配音标成默认时仍取原声（码率更低也取）', () {
    expect(
      _pick(<yt.AudioOnlyStreamInfo>[
        _stream('ja', kbps: 160, name: 'Japanese', isDefault: true),
        _stream('en-low', kbps: 50, name: 'English (US) original'),
        _stream('en', kbps: 130, name: 'English (US) original'),
        _stream('es', kbps: 170, name: 'Spanish'),
      ]),
      'en',
    );
  });

  test('直链 xtags 的 acont 优先于显示名', () {
    expect(
      _pick(<yt.AudioOnlyStreamInfo>[
        _stream(
          'ja',
          kbps: 160,
          name: 'Japanese (original dub)',
          isDefault: true,
          acont: 'dubbed-auto',
        ),
        _stream('en', kbps: 130, name: 'English', acont: 'original'),
      ]),
      'en',
    );
  });

  test('没有原声标记：回落 YouTube 标默认的那组', () {
    expect(
      _pick(<yt.AudioOnlyStreamInfo>[
        _stream('es', kbps: 170, name: 'Spanish'),
        _stream('en', kbps: 130, name: 'English', isDefault: true),
      ]),
      'en',
    );
  });

  test('只有非默认音轨时也能选出一条，不抛错', () {
    expect(
      _pick(<yt.AudioOnlyStreamInfo>[
        _stream('a', kbps: 50, name: 'Spanish'),
        _stream('b', kbps: 130, name: 'French'),
      ]),
      'b',
    );
  });

  test('单音轨视频：最高码率', () {
    expect(
      _pick(<yt.AudioOnlyStreamInfo>[
        _stream('low', kbps: 50),
        _stream('high', kbps: 160),
        _stream('mid', kbps: 130),
      ]),
      'high',
    );
  });

  test('音频流只经 pickYoutubeAudioStream 选，不直接用 withHighestBitrate', () {
    final RegExp direct = RegExp(r'audioOnly\s*\.withHighestBitrate');
    // 本包测试的工作目录是包根。
    for (final String root in <String>['lib', '../../fushi/lib']) {
      for (final File f
          in Directory(root)
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        expect(direct.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
      }
    }
  });
}
