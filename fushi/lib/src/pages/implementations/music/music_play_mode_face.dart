/// 播放模式的图标与文字：播放条 / 歌词页 / 播放队列三处共用这一份，每种模式一个互不相同的
/// 图标（BUG：顺序播放与列表循环曾共用一个循环图标，只靠高亮区分）。
library;

import 'package:material_ui/material_ui.dart' show IconData;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/music_player_engine.dart'
    show MusicRepeatMode;
import 'package:fushi/src/utils/fushi_icons.dart';

/// [mode] 对应的图标与文字；两套设计系统的字形由图标字体的 Apple 映射给。
({IconData icon, String label}) musicRepeatModeFace(MusicRepeatMode mode) =>
    switch (mode) {
      MusicRepeatMode.off => (
        icon: FushiIcons.playInOrder,
        label: t.music_play_mode_sequential,
      ),
      MusicRepeatMode.all => (
        icon: FushiIcons.repeat,
        label: t.music_play_mode_repeat_all,
      ),
      MusicRepeatMode.one => (
        icon: FushiIcons.repeatOne,
        label: t.music_play_mode_repeat_one,
      ),
    };

/// 随机播放的图标与文字。
({IconData icon, String label}) musicShuffleFace() =>
    (icon: FushiIcons.shuffle, label: t.music_play_mode_shuffle);
