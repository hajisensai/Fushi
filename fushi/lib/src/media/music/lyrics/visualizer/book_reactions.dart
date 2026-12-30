import 'dart:collection';

import 'package:flutter/widgets.dart' show ImageProvider;
import 'package:fushi_engine/tts/cast/cast_line_kind.dart' show CastEmotion;

/// 有声书角色的表情图。选角表标注了情绪的句子按标注取（[ofEmotion]）；没标注的按台词判断
/// （[of]）。
enum BookMood {
  smile,
  laugh,
  sad,
  angry;

  static final RegExp _edges = RegExp(r'^[「『“\s]+|[」』”！!。\s]+$');
  static final RegExp _praise = RegExp(
    r'^(?:うん[、，]?|ほんと(?:に)?|本当に|すごく|とても|めちゃくちゃ|真|好|太)?'
    r'(?:可愛い|かわいい|嬉しい|うれしい|似合ってる|ありがとう|可爱|开心|谢谢)(?:ね|よ|な|です|啊|了)?$',
  );

  /// 标注的情绪 → 表情；没有把握对应上的为 null。喜悦的句子念的就是笑声时用大笑那张。
  static BookMood? ofEmotion(CastEmotion emotion, String text) =>
      switch (emotion) {
        CastEmotion.joy => of(text) == laugh ? laugh : smile,
        CastEmotion.sadness => sad,
        CastEmotion.anger => angry,
        CastEmotion.neutral ||
        CastEmotion.surprise ||
        CastEmotion.fear ||
        CastEmotion.disgust ||
        CastEmotion.embarrassment ||
        CastEmotion.tenderness ||
        CastEmotion.tension => null,
      };

  /// 只认独立、肯定的短句。疑问、转折、否定、叙述或不确定的语境不猜。
  static BookMood? of(String text) {
    final String phrase = text.trim().replaceAll(_edges, '');
    if (_praise.hasMatch(phrase)) return smile;
    return switch (phrase) {
      'あはは' || 'ははは' || '哈哈哈' => laugh,
      '悲しい' || '悲しいよ' || '寂しい' || '好难过' => sad,
      'むかつく' || 'ムカつく' || '腹が立つ' || '气死我了' => angry,
      _ => null,
    };
  }
}

typedef BookReaction = (int, BookMood);

/// 保持头像 Map 的读接口，表情始终跟随本章实际选中的那张头像。
class BookPortraits extends UnmodifiableMapView<int, ImageProvider> {
  BookPortraits(Map<int, ImageProvider> portraits, this.reactions)
    : super(portraits);
  final Map<BookReaction, ImageProvider> reactions;
}
