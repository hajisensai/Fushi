import 'dart:collection';

import 'package:flutter/widgets.dart' show ImageProvider;

/// 只认独立、肯定的短句。疑问、转折、否定、叙述或不确定的语境不猜。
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
