import 'package:flutter_test/flutter_test.dart';

/// 偏好仓库（`PreferencesRepository`）在页面 / 设置行 / 控制路由里的取用写法。
///
/// 3f0cff6520（AppModel 直取棘轮，2026-12-07）起，页面不再写
/// `appModel.prefsRepo.x`，而是经单一 getter `_prefs`
/// （`PreferencesRepository get _prefs => …`）、局部提取 `prefs`，或设置行的
/// `c.prefs` / `settings.prefs` 取用。源码守卫要锁的是「这个形参接的是这个偏好」，
/// 不是接收者怎么拼——接收者一换写法，逐字匹配 `appModel.prefsRepo.x` 的守卫就全部
/// 失效（BUG-5916：七个守卫在 develop 上红着，没人看见）。
///
/// 接收者：`appModel.prefsRepo`、`_prefs` / `prefs`，或 `<标识符>.prefs` /
/// `<标识符>._prefs`。
const String kPrefsReceiverPattern =
    r'(?:\b_?appModel\.prefsRepo|(?:\b\w+\.)?\b_?prefs)';

/// `<prefix><偏好仓库>.<member>` 的正则；[member] 后面不得紧跟标识符字符
/// （`miningAudioQuality` 不会误中 `miningAudioQualityTier`）。[prefix] 按字面匹配，
/// 如 `'imageTier: '`、`'value: '`。
RegExp prefsAccessPattern(String member, {String prefix = ''}) => RegExp(
  '${RegExp.escape(prefix)}$kPrefsReceiverPattern\\.${RegExp.escape(member)}'
  r'(?!\w)',
);

/// [src] 里有没有 `<prefix><偏好仓库>.<member>`。
bool hasPrefsAccess(String src, String member, {String prefix = ''}) =>
    prefsAccessPattern(member, prefix: prefix).hasMatch(src);

/// 匹配器版本：`expect(src, readsPrefs('miningAudioHeadPadMs', prefix: 'headPadMs: '))`。
Matcher readsPrefs(String member, {String prefix = ''}) =>
    matches(prefsAccessPattern(member, prefix: prefix));
