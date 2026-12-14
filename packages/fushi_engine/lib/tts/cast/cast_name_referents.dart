/// 一句台词里各人名写法指的是谁（[CastNameReferents]）：逐句的事实，记在小说选角表
/// 的行（`TtsCastLine.nameRefs`）与漫画演出稿的行（`MangaScriptLine.nameRefs`）上。
///
/// 只在系列用词替换表里「同一写法有几条人名条目、各属不同角色」时才有意义
/// （`cast_text_substitution.dart` 的 `CastNameAmbiguity`）：合成时按它挑读法。由
/// 「判定名字指的是谁」（`cast_name_referent_pass.dart`）填，角色改名时跟着改。
library;

/// 写法 → 角色（系列角色表规范名）。
typedef CastNameReferents = Map<String, String>;

/// 宽松解析落盘的 `refs`：只收「非空字符串 → 非空字符串」。
CastNameReferents castNameReferentsFromJson(Object? raw) {
  if (raw is! Map) return const <String, String>{};
  return Map<String, String>.unmodifiable(<String, String>{
    for (final MapEntry<Object?, Object?> e in raw.entries)
      if (e.key case final String name when name.isNotEmpty)
        if (e.value case final String who when who.isNotEmpty) name: who,
  });
}

/// 角色改名 / 合并后的指代：指向 [from] 的改指 [to]；没有指向 [from] 的原样返回
/// （同一个对象，调用方据此判断要不要重建行）。
CastNameReferents renameCastNameReferents(
  CastNameReferents refs,
  String from,
  String to,
) => refs.containsValue(from)
    ? Map<String, String>.unmodifiable(<String, String>{
        for (final MapEntry<String, String> e in refs.entries)
          e.key: e.value == from ? to : e.value,
      })
    : refs;
