import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/playback/clip_audio_player.dart';

import '../../helpers/fake_just_audio.dart';

Future<ClipAudioPlayer> _loaded() async {
  installFakeJustAudio();
  final ClipAudioPlayer clip = ClipAudioPlayer();
  final File file = File(
    '${Directory.systemTemp.path}/fushi-clip-${DateTime.now().microsecondsSinceEpoch}.mp3',
  )..writeAsBytesSync(const <int>[0]);
  addTearDown(() async {
    await clip.dispose();
    if (file.existsSync()) file.deleteSync();
  });
  await clip.setFilePath(file.path);
  return clip;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('平台播放请求失败后按钮状态退回未播放，再点会重新请求', () async {
    final ClipAudioPlayer clip = await _loaded();
    failFakeAudioPlay(Exception('no device'));
    await expectLater(clip.toggle(), throwsException);
    expect(clip.isSounding, isFalse);

    failFakeAudioPlay(null);
    unawaited(clip.toggle());
    await pumpEventQueue();
    expect(clip.isSounding, isTrue);
  });

  test('在出声时按播放键是暂停', () async {
    final ClipAudioPlayer clip = await _loaded();
    unawaited(clip.toggle());
    await pumpEventQueue();
    expect(clip.isSounding, isTrue);
    await clip.toggle();
    expect(clip.isSounding, isFalse);
  });
}
