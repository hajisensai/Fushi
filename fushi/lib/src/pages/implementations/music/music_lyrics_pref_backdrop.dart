/// 歌词页背景的「按偏好装配」：把背景那组偏好（样式 / 动效 / 饱和度 / 模糊）和自选背景图
/// 交给 [MusicLyricsBackdrop]。歌词页与设置页的实时预览都用这一个组件，两边读的偏好不会
/// 各写一份、漏接一项。
library;

import 'dart:async';

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/music/music_lyrics_backdrop_image.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/models/preferences_store.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_backdrop.dart';

/// 按 [prefs] 画歌词页背景；偏好或自选背景图变了就跟着重画。
///
/// 与设计系统无关：纯内容层（见 [MusicLyricsBackdrop]）。
class MusicLyricsPrefBackdrop extends StatefulWidget {
  const MusicLyricsPrefBackdrop({
    required this.prefs,
    required this.coverPath,
    this.embeddedFromPath,
    super.key,
  });

  final PreferencesStore prefs;

  /// 当前曲目的封面（见 [MusicLyricsBackdrop.coverPath]）。
  final String? coverPath;

  /// 没有 [coverPath] 时读内嵌封面的音频文件。
  final String? embeddedFromPath;

  @override
  State<MusicLyricsPrefBackdrop> createState() =>
      _MusicLyricsPrefBackdropState();
}

class _MusicLyricsPrefBackdropState extends State<MusicLyricsPrefBackdrop> {
  MusicLyricsBackdropImageStore? _store;

  @override
  void initState() {
    super.initState();
    unawaited(_openStore());
  }

  Future<void> _openStore() async {
    final MusicLyricsBackdropImageStore store;
    try {
      store = await MusicLyricsBackdropImageStore.open();
    } on MissingPluginException {
      // 没有 path_provider 的宿主（widget 测试）：没有数据目录，也就没有自选图。
      return;
    }
    if (!mounted) return;
    setState(() => _store = store);
  }

  @override
  Widget build(BuildContext context) {
    final MusicPreferences musicPrefs = MusicPreferences(widget.prefs);
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable?>[musicPrefs, _store?.image]),
      builder: (BuildContext context, Widget? _) => MusicLyricsBackdrop(
        coverPath: widget.coverPath,
        embeddedFromPath: widget.embeddedFromPath,
        imagePath: _store?.image.value,
        style: MusicLyricsBackdropStyle.fromPref(
          musicPrefs.musicLyricsBackdropStyle,
        ),
        animate: musicPrefs.musicLyricsBackdropAnimate,
        saturation: musicPrefs.musicLyricsBackdropSaturation,
        blur: musicPrefs.musicLyricsBackdropBlur,
      ),
    );
  }
}
