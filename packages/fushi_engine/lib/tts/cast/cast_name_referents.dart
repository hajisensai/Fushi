/// 一句台词里各人名写法指的是谁（[CastNameReferents]）：逐句的事实，记在小说选角表
/// 的行（`TtsCastLine.nameRefs`）与漫画演出稿的行（`MangaScriptLine.nameRefs`）上。
///
/// 只在系列用词替换表里「同一写法有几条人名条目、各属不同角色」时才有意义
/// （`cast_text_substitution.dart` 的 `CastNameAmbiguity`）：合成时按它挑读法。由
/// 「判定名字指的是谁」（`cast_name_referent_pass.dart`）填。
///
/// 记的是**系列角色名**，不属于哪一本 / 哪一卷自己的说话人名字空间：各本 / 各卷的角色
/// 改名、合并都不改它，系列里改了名的由匹配时经系列角色表解析（旧名是新名的别名，见
/// `cast_text_substitution.dart` 库注释）。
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
