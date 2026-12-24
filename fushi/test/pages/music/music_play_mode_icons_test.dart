// BUG-6487：顺序播放与列表循环曾共用同一个循环图标（播放条 / 播放队列 / Apple 歌词页各写一份），
// 插件页的「随机播放」也画成了循环图标。每种播放模式的图标必须互不相同，且全 app 只有一份映射。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/pages/implementations/music/music_play_mode_face.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('四种播放模式的图标两两不同（Material 与 Apple 字形都是）', () {
    final List<IconData> icons = <IconData>[
      for (final MusicRepeatMode m in MusicRepeatMode.values)
        musicRepeatModeFace(m).icon,
      musicShuffleFace().icon,
    ];
    expect(icons.toSet(), hasLength(icons.length));
    expect(<IconData>{
      for (final IconData i in icons) kFushiSymbolAppleMap[i.codePoint]!.$1,
    }, hasLength(icons.length));
  });

  test('音乐页不再自己按循环模式挑图标，「随机播放」不画循环图标', () {
    final Directory dir = Directory('lib/src/pages/implementations/music');
    final List<String> offenders = <String>[];
    // 循环模式 → 图标的 switch 分支；与「随机播放」写在一起的循环图标。
    final RegExp ownMapping = RegExp(
      r'MusicRepeatMode\.\w+\s*(=>|\?)[^;]{0,60}FushiIcons\.repeat',
    );
    final RegExp shuffleAsRepeat = RegExp(
      r'(shuffle: true[^;]{0,120}FushiIcons\.repeat\b)|'
      r'(FushiIcons\.repeat\b[^;]{0,80}music_shuffle_play)',
    );
    int scanned = 0;
    for (final FileSystemEntity f in dir.listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.path.endsWith('music_play_mode_face.dart')) continue;
      scanned++;
      final String source = f.readAsStringSync();
      if (ownMapping.hasMatch(source) || shuffleAsRepeat.hasMatch(source)) {
        offenders.add(f.path);
      }
    }
    expect(scanned, greaterThan(20));
    expect(offenders, isEmpty);
  });
}
