/// 当前这首歌词实际带了哪些副行数据（翻译 / 罗马音 / 注音），以及把它交给歌词设置行的
/// 作用域。
///
/// 歌词页快捷面板（[MusicLyricsExtrasScope] 由面板在自己的设置行之上提供）里，「显示
/// 翻译 / 罗马音 / 注音」三行的说明按当前这首换成「这首歌词没有翻译」之类——注音只来自
/// 歌词源自带的 ruby（QRC 注音轨 / ASS / TTML），不现算。设置页没有作用域，说明是静态的。
/// 开关本身不禁用：这是对所有歌曲生效的偏好，这首没有不妨碍为下一首先打开。
/// 作用域订阅歌词页持有的 [ValueListenable]：面板开着时切歌，说明跟着新歌词刷新。
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:fushi_music/fushi_music.dart'
    show LyricLine, LyricSyllable, LyricTimeline;
import 'package:material_ui/material_ui.dart';

/// 一首歌词实际带了哪些副行数据。
@immutable
class MusicLyricsExtras {
  const MusicLyricsExtras({
    required this.translation,
    required this.romanization,
    required this.ruby,
  });

  /// 扫一遍时间轴：任一行有翻译 / 罗马音、任一音节有注音即算有。
  factory MusicLyricsExtras.of(LyricTimeline? timeline) {
    bool translation = false;
    bool romanization = false;
    bool ruby = false;
    for (final LyricLine l in timeline?.lines ?? const <LyricLine>[]) {
      translation |= (l.primaryTranslation ?? '').trim().isNotEmpty;
      romanization |= (l.romanization ?? '').trim().isNotEmpty;
      if (!ruby) {
        ruby = l.syllables.any(
          (LyricSyllable s) => (s.ruby ?? '').trim().isNotEmpty,
        );
      }
      if (translation && romanization && ruby) break;
    }
    return MusicLyricsExtras(
      translation: translation,
      romanization: romanization,
      ruby: ruby,
    );
  }

  /// 还没有歌词（加载中 / 这首没歌词）：三项都没有。
  static const MusicLyricsExtras none = MusicLyricsExtras(
    translation: false,
    romanization: false,
    ruby: false,
  );

  final bool translation;
  final bool romanization;
  final bool ruby;

  @override
  bool operator ==(Object other) =>
      other is MusicLyricsExtras &&
      other.translation == translation &&
      other.romanization == romanization &&
      other.ruby == ruby;

  @override
  int get hashCode => Object.hash(translation, romanization, ruby);
}

/// 把「当前这首有哪些副行」交给下面的设置行（[musicLyricsExtrasOf]）。
class MusicLyricsExtrasScope
    extends InheritedNotifier<ValueListenable<MusicLyricsExtras>> {
  const MusicLyricsExtrasScope({
    required ValueListenable<MusicLyricsExtras> extras,
    required super.child,
    super.key,
  }) : super(notifier: extras);
}

/// 最近的 [MusicLyricsExtrasScope] 里当前这首的副行数据；不在歌词页面板里为 null。
/// 读的一方登记依赖：切歌后跟着重建。
MusicLyricsExtras? musicLyricsExtrasOf(BuildContext context) => context
    .dependOnInheritedWidgetOfExactType<MusicLyricsExtrasScope>()
    ?.notifier
    ?.value;
