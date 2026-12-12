import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/video_stream_subtitle_audio.dart';

// BUG-6009：自动对轴 / 波形的流音频与整集音频同一个选源函数，认外挂音轨。
void main() {
  const String main = 'https://cdn.example/video.m3u8';
  const String ext = 'https://cdn.example/audio_ja.m4a';
  bool relay(String _) => true;

  StreamAlignAudioInput? resolve({
    String? audio,
    bool Function(String)? usesRelay,
    int? index = 1,
    int count = 2,
  }) => resolveStreamAlignAudioInput(
    miningSource: main,
    miningAudioSource: audio,
    usesPlaybackRelay: usesRelay ?? relay,
    currentAudioStreamIndex: index,
    realAudioStreamCount: count,
  );

  test('external audio track wins and is not -mapped', () {
    final StreamAlignAudioInput input = resolve(audio: ext, index: null)!;
    expect(input.source, ext);
    expect(input.audioOnly, isTrue);
    expect(input.audioStreamIndex, isNull);
    expect(input.audioStreamCount, isNull);
  });

  test('without external audio the main stream and track index are used', () {
    final StreamAlignAudioInput input = resolve()!;
    expect(input.source, main);
    expect(input.audioOnly, isFalse);
    expect(input.audioStreamIndex, 1);
    expect(input.audioStreamCount, 2);
  });

  test('cache key differs between main stream and external track', () {
    expect(resolve()!.cacheKey, isNot(resolve(audio: ext)!.cacheKey));
    expect(resolve(audio: ext)!.cacheKey, contains('ext'));
  });

  test('not relay-readable or not a network stream -> null', () {
    expect(resolve(usesRelay: (String _) => false), isNull);
    expect(
      resolveStreamAlignAudioInput(
        miningSource: '/local/a.mkv',
        miningAudioSource: null,
        usesPlaybackRelay: relay,
        currentAudioStreamIndex: null,
        realAudioStreamCount: 1,
      ),
      isNull,
    );
  });
}
