/// 查词表面「能播什么」的单一来源（BUG-5944）：已启用音频源 + 查词生效的 TTS 兜底声音
/// （手动设置值，没设过按查词语言取出厂值：英语 = 系统语音）。
///
/// 单独成文件、只依赖偏好与兜底声音判据，是为了让 `models/` 下的浏览器扩展装配
/// （`browser_extension_host.dart`）也能直接用它而不经 [resolveLookupAudioUrl] 所在的
/// `lookup_audio_playback.dart` 把 import 链连回 AppModel（`import_cycle_guard_test`）。
/// `lookup_audio_playback.dart` 原样转出这两个符号。
library;

import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show lookupTtsFallbackVoiceOf;
import 'package:fushi_engine/foundation/pref_store.dart';

/// [lookupWordAudioEntries] 里代表「TTS 兜底声音」的那一项（不是可请求的 URL，
/// 只当标记；解析一律走 `resolveLookupAudioUrl`）。
const String kLookupTtsFallbackAudioEntry = 'fushi://tts-fallback';

/// 查词表面能从哪里拿到单词音频，按 `resolveLookupAudioUrl` 的解析顺序：已启用的
/// 音频源，然后是查词生效的 TTS 兜底声音（[lookupTtsFallbackVoiceOf]）。
///
/// 这是弹窗 `window.audioSources`（in-app 弹窗与 app 外查词窗共用的注入）和浏览器
/// 扩展查词响应 `audioSources` 的唯一来源；popup.js / 扩展只看它非空就渲染 ♪、
/// 触发自动朗读。BUG-5944：以前下发的只有已启用音频源——源全关、只选了兜底声音时
/// ♪ 整颗不渲染、自动朗读不响，兜底声音在查词里永远够不着，而单击 ♪ 走的
/// `resolveLookupAudioUrl` 明明能合成。两边从同一份「能播什么」派生，就不会再分叉。
///
/// [prefs]：兜底声音按哪份配置读（App 当前配置，或浏览器扩展所选配置的偏好）。
/// [lookupLanguage]：本次查词语言（`AppModel.effectiveLookupLanguage`），没手动设过
/// 兜底声音时按它取出厂值——必须与 `resolveLookupAudioUrl` 用同一个语言，否则 ♪
/// 渲染与单击能否出声又会分叉。
LookupWordAudioEntries lookupWordAudioEntries({
  required List<String> enabledSources,
  required PrefStore prefs,
  required String? lookupLanguage,
}) => LookupWordAudioEntries._(
  List<String>.unmodifiable(<String>[
    ...enabledSources,
    if (lookupTtsFallbackVoiceOf(prefs, lookupLanguage: lookupLanguage) != null)
      kLookupTtsFallbackAudioEntry,
  ]),
);

/// 查词表面「能播什么」的值类型：构造函数私有，**只能**经 [lookupWordAudioEntries]
/// 得到。浏览器扩展装配的 `audioSourcesProvider` 签名收的就是它
/// （`LookupWordAudioEntries Function()`），所以任何装配点想绕过兜底声音、直接下发
/// 已启用音频源（BUG-5944 的写法）在类型上就编不过，不靠扫源码文本的守卫。
final class LookupWordAudioEntries {
  const LookupWordAudioEntries._(this.entries);

  /// 下发给弹窗 / 扩展的 `audioSources` 线上值（冻结名，JS 侧只看是否非空）。
  final List<String> entries;
}
