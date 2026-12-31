import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart'
    show LocalAudioReferenceKeys, PrefOverlayRevision, PrefsOverlay;
import 'package:fushi_engine/media/media_pref_keys.dart'
    show
        dbSourcePrefKey,
        kGamepadGlyphBrandPrefShortKey,
        kLyricsModeHintShownPrefShortKey,
        kReaderSourcePersistedKey,
        kShortcutBindingsPrefShortKey;

import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show kTtsFallbackSpeedPref;
import 'package:fushi/src/models/popup_header_buttons.dart'
    show kPopupHeaderButtonsPrefKey;
import 'package:fushi/src/models/preference_keys.dart'
    show
        kMiningTtsFallbackVoicePref,
        kSentenceTtsLanguageVoicesPref,
        kSentenceTtsVoicePref,
        kTtsLanguageVoicesPref,
        kWorkProfileSessionPrefKey;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/models/theme_notifier.dart' show ThemeNotifier;
import 'package:fushi/src/profile/combo/combo_editing.dart'
    show WorkComboContext;
import 'package:fushi/src/profile/combo/combo_repository.dart'
    show ComboScope, SettingKey;
import 'package:fushi/src/profile/combo/fushi_settings_tree.dart'
    show fushiSettingsTree;
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

export 'package:fushi/src/models/preference_keys.dart'
    show kWorkProfileSessionPrefKey;
export 'package:fushi/src/profile/combo/combo_editing.dart'
    show WorkComboContext;

/// 把一条作品级配置设置写回它所属配置（Profile）的持久层；[raw] 为 null = 删除。
typedef WorkProfilePrefWriter =
    Future<void> Function(int profileId, String key, String? raw);

/// 把作品级配置的 Anki 制卡设置（[ProfileKeys.ankiSettingsToMap] 那几个配置拥有的字段）写回
/// 它所属配置的持久层。
typedef WorkProfileAnkiWriter =
    Future<void> Function(int profileId, Map<String, String> ankiMap);

/// 从持久层现读作品会话此刻接管的 Anki 字段（按绑定层重新解析）；null = 制卡叶子全部继承
/// 默认组合，Anki 设置读 live。
typedef WorkProfileAnkiReader = Future<Map<String, String>?> Function();

/// 把绑定层编成 [kWorkProfileSessionPrefKey] 的值（不含写入次数）：按
/// [ComboScope.bindingLayers]（作品、媒体类型、语言）逗号分隔，没有的层留空。
String encodeWorkProfileSessionLayers(Map<ComboScope, int> layers) => <String>[
  for (final ComboScope s in ComboScope.bindingLayers)
    layers[s]?.toString() ?? '',
].join(',');

/// 解析 [kWorkProfileSessionPrefKey] 的值得到绑定层；空 / 坏值 = 没有会话（空 map）。
///
/// 兼容旧格式 `<配置 id>:<写入次数>`（升级时主进程刚发布过的旧值）：当作作品层的那一份。
Map<ComboScope, int> parseWorkProfileSessionLayers(String raw) {
  final int colon = raw.indexOf(':');
  final String head = colon < 0 ? raw : raw.substring(0, colon);
  final List<String> parts = head.split(',');
  if (parts.length == 1) {
    final int? id = int.tryParse(parts.single);
    return id != null && id > 0
        ? <ComboScope, int>{ComboScope.work: id}
        : const <ComboScope, int>{};
  }
  if (parts.length != ComboScope.bindingLayers.length) {
    return const <ComboScope, int>{};
  }
  final Map<ComboScope, int> out = <ComboScope, int>{};
  for (int i = 0; i < parts.length; i++) {
    if (parts[i].isEmpty) continue;
    final int? id = int.tryParse(parts[i]);
    if (id == null || id <= 0) return const <ComboScope, int>{};
    out[ComboScope.bindingLayers[i]] = id;
  }
  return out;
}

/// 反馈 kEFPY4cuKZ：一次「打开作品」期间生效的作品级设置。
///
/// 组合模型（拍板台 design-combo-node-split，阶段 2）：作品 / 媒体类型 / 语言三个绑定层各自
/// 命中的组合逐叶子解析（作品 → 媒体类型 → 语言 → 默认组合，见
/// `ProfileRepository.loadWorkComboView`），不再整包取一份 Profile。会话期间对某个键的写入
/// 落到这个键所属叶子的**来源组合**；叶子还在继承默认组合时落到优先级最高的绑定层（在那里
/// 拆出该叶子），所以作品会话永远不改全局设置（[targetProfileIdFor]）。
///
/// 它是**会话作用域的覆盖层**，不是一次全局切换：App 的激活配置、`preferences` 表、
/// `dictionary_metadata` 表、live Anki 设置一概不动。会话期间改从这里读的设置——
///
/// * 阅读样式与字体：阅读器命名空间 `src:reader_fushi:*`（含字体目录与各用途字体表）；
/// * 有声书悬浮字幕样式：`floating_lyric_*`（窗口位置除外）；
/// * 主题：[ThemeNotifier.isProfileThemePrefKey]；
/// * 视频字幕样式：[WorkProfileScope.videoSubtitleStylePrefKeys]；
/// * 复习制卡目标：[WorkProfileScope.srsMiningPrefKeys]（目标 / 牌组 / 笔记类型 / 字段映射）；
/// * 单词音频源：[WorkProfileScope.wordAudioPrefKeys]；
/// * Anki 制卡设置：牌组 / 笔记类型 / 字段映射 / 标签 / 查重范围（[ankiOverrides]）；
/// * 查词：词典启用 / 顺序过滤（[view] 的 `lookupFilters`）；
/// * 按配置停放的设备本地键里随作品走的那些（[WorkProfileScope.workParkedDeviceLocalPrefKeys]：
///   查词 / 制卡发音兜底声音）：读绑定配置停放的值，会话内写入落到它的停放键。
///
/// 会话期间对这些设置的写入落到组合自己的行，离开作品时会话整个丢掉，读回落到全局——没有
/// 任何「切回去」的写入，崩溃 / 杀进程也不会把全局配置留在作品配置上。
class WorkProfileSession {
  /// [layers]：参与解析的绑定层（层 → Profile id），缺省 = 只有作品层的 [view] 那一份。
  /// [leafSources]：叶子 id → 来源 Profile id（null = 默认组合）；缺省 = 每个叶子都来自
  /// 优先级最高的那层（单份 Profile 整体生效，测试与手工构造用）。
  WorkProfileSession({
    required this.owner,
    required this.view,
    required WorkProfilePrefWriter writer,
    WorkProfileAnkiWriter? ankiWriter,
    WorkProfileAnkiReader? ankiReader,
    Map<ComboScope, int>? layers,
    Map<String, int?>? leafSources,
  }) : _writer = writer,
       _ankiWriter = ankiWriter,
       _ankiReader = ankiReader,
       layers = Map<ComboScope, int>.unmodifiable(
         layers ?? <ComboScope, int>{ComboScope.work: view.profileId},
       ),
       _leafSources = leafSources == null
           ? null
           : Map<String, int?>.of(leafSources),
       prefs = <String, String>{
         for (final MapEntry<String, String> e in view.prefsMap.entries)
           if (WorkProfileScope.coversPrefKey(e.key)) e.key: e.value,
       },
       ankiOverrides = view.ankiSnapshot.isEmpty
           ? null
           : Map<String, String>.of(view.ankiSnapshot);

  /// 会话的持有者（阅读器页 / 视频页 / 漫画页 / gal hook 会话控制器……）。
  final Object owner;

  /// 绑定配置的只读设置视图（查词过滤取它）。
  final ProfileSettingsView view;

  /// 优先级最高的绑定层的 Profile id（诊断 / 视图身份；写入目标按叶子选，见
  /// [targetProfileIdFor]）。
  int get profileId => view.profileId;

  /// 参与解析的绑定层（层 → Profile id），已去掉指向默认组合（激活配置）的层。
  final Map<ComboScope, int> layers;

  /// 叶子 id → 来源 Profile id（null = 默认组合）；null = 全部来自最高层。
  final Map<String, int?>? _leafSources;

  /// 优先级最高的绑定层的 Profile id。
  int get _topProfileId {
    for (final ComboScope s in ComboScope.bindingLayers) {
      final int? id = layers[s];
      if (id != null) return id;
    }
    return profileId;
  }

  /// 叶子 [leafId] 的来源 Profile；null = 默认组合（激活配置）。
  int? sourceProfileIdOf(String leafId) {
    final Map<String, int?>? sources = _leafSources;
    if (sources == null) return _topProfileId;
    return sources[leafId];
  }

  /// 会话内写 [key] 落到哪份组合：所属叶子的来源组合；叶子还在继承默认组合时落到优先级
  /// 最高的绑定层（在那里拆出该叶子）——作品会话绝不写全局。
  int targetProfileIdFor(SettingKey key) {
    final String? leaf = fushiSettingsTree.leafOf(key);
    if (leaf == null) return _topProfileId;
    return sourceProfileIdOf(leaf) ?? _topProfileId;
  }

  /// 写进 [target] 之后 [key] 所属叶子的来源就是它（继承中的叶子在那里被拆出来了）。
  void _markWritten(SettingKey key, int target) {
    final Map<String, int?>? sources = _leafSources;
    final String? leaf = fushiSettingsTree.leafOf(key);
    if (sources == null || leaf == null) return;
    sources[leaf] = target;
  }

  /// 会话期间生效的作品级键（原始编码值，键同 `preferences` 表）。会话内写入只改这里 +
  /// 绑定配置的快照。
  final Map<String, String> prefs;

  /// 会话接管的 Anki 字段（[ProfileKeys.ankiSettingsToMap] 形）；null = 制卡叶子全部继承默认
  /// 组合（或绑定配置的快照里没有 Anki 字段），Anki 设置照旧读 live。会话内改 Anki 设置后变为
  /// 非 null。
  Map<String, String>? ankiOverrides;

  final WorkProfilePrefWriter _writer;
  final WorkProfileAnkiWriter? _ankiWriter;
  final WorkProfileAnkiReader? _ankiReader;
}

/// 进程内唯一的作品级配置覆盖层登记处（见 [WorkProfileSession]）。
///
/// 多个作品同时「打开」时（阅读器开着又启动了游戏），**最近进入**的会话生效；任一持有者
/// 离开只撤掉自己那一层。
///
/// 偏好这一半是 [PrefsCore] 的叠加层（[PrefsOverlay]）：作品级键的读先看会话、写改道进会话，
/// 装上 / 撤下时由 [PrefsCore] 按键 diff 发信号并发「偏好快照替换」事件。偏好的读写一律经
/// `appPrefsCore`，**不要**在别处直接问本类「这个键归不归会话管」再自己分流——那正是以前
/// 四份镜像缓存各写一遍、漏一处就读写错层的写法。本类另外承载的（查词视图、Anki 字段）
/// 照旧直接读。
///
/// 进程（isolate）级状态：Android `:popup` 进程 / 悬浮词典 engine 各有一份，主进程经
/// [kWorkProfileSessionPrefKey] 发布当前会话，弹窗侧镜像进同一套覆盖层。
class WorkProfileScope extends ChangeNotifier
    with PrefOverlayRevision
    implements PrefsOverlay {
  WorkProfileScope._();

  /// 进程唯一实例（与 `ReaderFushiSource.readerSettings` 同为进程级状态）。
  static final WorkProfileScope instance = WorkProfileScope._();

  final List<WorkProfileSession> _sessions = <WorkProfileSession>[];

  /// 已发起进入、视图尚未解析完的持有者：解析期间持有者就离开了，迟到的视图不得再装上。
  final Set<Object> _pending = Set<Object>.identity();

  /// 持有者 → 它进入作品会话时的解析入参（[enterCombos] 给了才有）。会话为 null（作品没有不同于
  /// 激活配置的绑定）时也留着：「本作品配置」此时显示跟随默认，生效值表照样按它打开。
  final Map<Object, WorkComboContext> _contexts =
      Map<Object, WorkComboContext>.identity();

  /// [leaveWhen] 挂的结束监听（持有者 → 撤监听）。
  final Map<Object, VoidCallback> _endWatchers =
      Map<Object, VoidCallback>.identity();

  static final String _readerPrefix = dbSourcePrefKey(
    kReaderSourcePersistedKey,
    '',
  );

  /// 阅读器命名空间 `src:reader_fushi:*` 里**不属于作品**的键（完整 `preferences` 表键）。
  ///
  /// 判据：这个设置描述的是用户 / 输入设备 / 本安装，而不是「怎么读这部作品」——打开
  /// 哪部作品都不该换掉它，在作品里改它也必须改到 App 当前生效的那一份。它们照常随
  /// **激活配置**快照（切 App 配置时跟着换，见 `AppModel.refreshPrefCache`），只是不进
  /// 作品会话覆盖层：会话期间读写都直达全局 `preferences`。
  ///
  /// GitHub #3089（反馈 e4QDDy1tKZ）：此前整个阅读器前缀都算作品级键，从播放器设置面板
  /// 进快捷键页改键时 `MediaSource.setPreference` 把绑定写进作品绑定配置的快照，启动时
  /// `loadShortcutRegistry` 读全局，于是重启后改的键「失效」。
  ///
  /// * 快捷键绑定 JSON：快捷键是全 App 的输入映射（阅读器 / 视频 / 漫画 / 全局共用一份）；
  /// * 手柄按钮图品牌：只决定快捷键设置页的显示，跟手柄走；
  /// * 歌词模式一次性提示标记：「看过提示」是用户状态，写进某部作品的配置会让别的场合
  ///   再弹一次。
  static final Set<String> appLevelReaderPrefKeys = <String>{
    for (final String shortKey in <String>[
      kShortcutBindingsPrefShortKey,
      kGamepadGlyphBrandPrefShortKey,
      kLyricsModeHintShownPrefShortKey,
    ])
      dbSourcePrefKey(kReaderSourcePersistedKey, shortKey),
  };

  /// 视频字幕样式（字幕外观 JSON + 「尊重 ASS 自带样式」）。字幕字体在阅读器命名空间的
  /// `video_sub_fonts`，随字体一起走。
  static const Set<String> videoSubtitleStylePrefKeys = <String>{
    'video_subtitle_style',
    'video_respect_ass_style',
  };

  /// 挖词目标 = Fushi 复习时的制卡目标：目标本身 + 牌组 / 笔记类型 / 字段映射。牌组与笔记
  /// 类型 id 属于某一份复习库；会话期间制卡落进作品绑定层 + 激活配置按 `srs.library` 解析出的那份库
  /// （默认共享库，`_readSrsMiner` / `srs_library_resolver.dart`）。
  static const Set<String> srsMiningPrefKeys = <String>{
    PreferencesRepository.srsMiningTargetKey,
    'srs_mining_deck_id',
    'srs_mining_note_type_id',
    'srs_mining_field_mappings',
  };

  /// 单词音频源（反馈 AZeE3s35vj，拍板选 a）：来源列表（含旧版纯 URL 列表）、本地发音库登记与 TTS
  /// 兜底倍速。登记表跟着来源列表一起走——来源列表按路径引用登记表里的库，另一份配置才有的库
  /// 不在激活配置的登记表里，只换来源列表就把它当成没装。原生侧的库句柄由
  /// `AppPrefMirror.localAudioNativeLibraryHandle` 跟着会话重绑；同步 / 整理登记表这类与打开着
  /// 哪部作品无关的操作走 `LocalAudioManager.global`。
  static const Set<String> wordAudioPrefKeys = <String>{
    LocalAudioReferenceKeys.sources,
    'audio_sources',
    LocalAudioReferenceKeys.libraries,
    LocalAudioReferenceKeys.legacyPath,
    'local_audio_db_display_name',
    kTtsFallbackSpeedPref,
  };

  /// [key]（`preferences` 表键）是否作品级键：会话期间读写都走覆盖层。设备本地键
  /// （[ProfileKeys.isExcludedPref]）从不随配置走，也就从不进覆盖层；阅读器命名空间里
  /// 的应用级键（[appLevelReaderPrefKeys]）随激活配置走、不随作品走。
  static bool isWorkScopedPrefKey(String key) {
    if (ProfileKeys.isExcludedPref(key)) return false;
    if (key.startsWith(_readerPrefix)) {
      return !appLevelReaderPrefKeys.contains(key);
    }
    // 窗口矩形 `floating_lyric_window_rect` 是设备本地键，第一行已经挡掉，不用点名。
    if (key.startsWith('floating_lyric_')) return true;
    // 查词弹窗词条头按钮排布（#4448，拍板台 b1JDe8McbS）：每一层都能单独设置，作品层也算。
    if (key == kPopupHeaderButtonsPrefKey) return true;
    return videoSubtitleStylePrefKeys.contains(key) ||
        srsMiningPrefKeys.contains(key) ||
        wordAudioPrefKeys.contains(key) ||
        ThemeNotifier.isProfileThemePrefKey(key);
  }

  /// 按配置停放的设备本地键（`ProfileRepository.perProfileDeviceLocalPrefs`）里**随作品会话走**
  /// 的那些（反馈 6ofWIkd6O1 / BUG-6006）：会话期间读绑定配置停放的值（视图
  /// `ProfileRepository.loadWorkComboView` 已按最高绑定层取好），写入落到最高绑定层的停放键
  /// （`ProfileRepository.writeWorkScopedPref`）——全局 live 值不动。
  ///
  /// 兜底声音：有声书指定了配置，查词 ♪ / 自动发音 / 制卡单词音频 / 复习卡 TTS 的兜底声音都要
  /// 跟着那份配置走；所有消费方照常经 `prefsRepo` 读，由覆盖层统一接管，不各自去问作品视图。
  /// 页面背景图片（同为停放键）暂不在列：它的孤儿图片清扫按 live / 停放键扫，接进会话前要
  /// 先改清扫口径（BUG-6006 ③）。
  static const Set<String> workParkedDeviceLocalPrefKeys = <String>{
    kMiningTtsFallbackVoicePref,
    kTtsLanguageVoicesPref,
    kSentenceTtsVoicePref,
    kSentenceTtsLanguageVoicesPref,
  };

  /// 作品会话覆盖层接管的全部偏好键：作品级键（[isWorkScopedPrefKey]）+ 随作品走的停放键
  /// （[workParkedDeviceLocalPrefKeys]）。
  static bool coversPrefKey(String key) =>
      isWorkScopedPrefKey(key) || workParkedDeviceLocalPrefKeys.contains(key);

  /// 当前生效的会话；null = 没有打开的作品带着作品级配置。
  WorkProfileSession? get active => _sessions.isEmpty ? null : _sessions.last;

  /// [owner] 进入作品会话时登记的解析入参；没进过 / 已离开时 null。
  WorkComboContext? contextOf(Object owner) => _contexts[owner];

  /// [owner] 的会话（不一定是最近进入、此刻生效的那层）；作品跟随默认时 null。
  WorkProfileSession? sessionOf(Object owner) {
    for (final WorkProfileSession s in _sessions) {
      if (identical(s.owner, owner)) return s;
    }
    return null;
  }

  /// 本机查词应按哪份配置的视图过滤词典；null = App 当前生效的词典设置。
  ProfileSettingsView? get lookupView => active?.view;

  // ── PrefsOverlay ────────────────────────────────────────────────

  @override
  bool get isActive => active != null;

  @override
  bool covers(String key) => coversPrefKey(key);

  /// 会话里 [key] 的原始编码值；null = 没有会话，或绑定配置里没有这个键（按默认值，与切到
  /// 该配置后的行为一致）。
  @override
  String? overlayRaw(String key) => active?.prefs[key];

  @override
  Map<String, String> overlaySnapshot() {
    final WorkProfileSession? session = active;
    return session == null
        ? const <String, String>{}
        : Map<String, String>.of(session.prefs);
  }

  /// 会话内写入次数（每次 [write] / [writeAnki] 递增）。装上 / 撤下会话走 [notifyListeners]，
  /// 会话内写入不触发整套缓存重读，只经它告诉跨进程发布者「绑定配置的快照变了」。
  final ValueNotifier<int> writeRevision = ValueNotifier<int>(0);

  /// 会话内写入作品级键 [key]（[raw] 为 null = 删除）：内存同步改、绑定配置的持久层异步写。
  /// 只由 [PrefsCore] 在确认会话接管这个键之后调用。
  @override
  Future<void> write(String key, String? raw) async {
    final WorkProfileSession? session = active;
    if (session == null) return;
    advanceOverlayRevision();
    if (raw == null) {
      session.prefs.remove(key);
    } else {
      session.prefs[key] = raw;
    }
    final int target;
    if (workParkedDeviceLocalPrefKeys.contains(key)) {
      // 停放键不属于任何组合叶子：读的是最高绑定层的停放值，写也落到那一层。
      target = session._topProfileId;
    } else {
      final SettingKey settingKey = SettingKey(ProfileKeys.categoryPref, key);
      target = session.targetProfileIdFor(settingKey);
      session._markWritten(settingKey, target);
    }
    try {
      await session._writer(target, key, raw);
    } catch (e, stack) {
      ErrorLogService.instance.log('WorkProfileScope.write', e, stack);
    }
    writeRevision.value++;
  }

  /// 当前会话接管的 Anki 字段；null = 没有会话，或绑定配置不覆盖 Anki 设置。
  Map<String, String>? get ankiOverrides => active?.ankiOverrides;

  /// 现读当前会话接管的 Anki 字段（经会话的持久层读取器，读到后刷新 [ankiOverrides]）；null =
  /// 没有会话，或绑定配置不覆盖 Anki 设置。读失败留痕后用内存里的那份。
  ///
  /// 制卡链的读改写（`WorkScopedAnkiSettingsStore`）走这里而不是 [ankiOverrides]：Android 弹窗
  /// 进程在同一会话里改过绑定配置的牌组时，主进程内存里那份是旧的，拿它读改写会把弹窗的改动
  /// 整组覆盖掉。
  Future<Map<String, String>?> readAnki() async {
    final WorkProfileSession? session = active;
    if (session == null) return null;
    final WorkProfileAnkiReader? reader = session._ankiReader;
    if (reader == null) return session.ankiOverrides;
    try {
      final Map<String, String>? fresh = await reader();
      session.ankiOverrides = fresh == null || fresh.isEmpty ? null : fresh;
    } catch (e, stack) {
      ErrorLogService.instance.log('WorkProfileScope.readAnki', e, stack);
    }
    return session.ankiOverrides;
  }

  /// 会话内写入 Anki 制卡设置里配置拥有的字段 [ankiMap]（整组）：内存同步改、持久层异步写。
  /// 没有会话时什么都不做（调用方写 live）。
  ///
  /// [base] 是写入前此刻生效的那组字段（调用方现读的）；只有相对它变了的字段才写，并按各自
  /// 叶子的来源组合分组落库（[WorkProfileSession.targetProfileIdFor]）——没改的叶子不被顺手
  /// 拆进最高层。缺省 = 当前 [ankiOverrides]（没有时视为全部变了）。
  Future<void> writeAnki(
    Map<String, String> ankiMap, {
    Map<String, String>? base,
  }) async {
    final WorkProfileSession? session = active;
    if (session == null) return;
    advanceOverlayRevision();
    final Map<String, String> before =
        base ?? session.ankiOverrides ?? const <String, String>{};
    session.ankiOverrides = Map<String, String>.of(ankiMap);
    final Map<int, Map<String, String>> byTarget = <int, Map<String, String>>{};
    for (final MapEntry<String, String> e in ankiMap.entries) {
      if (before[e.key] == e.value) continue;
      final SettingKey key = SettingKey(ProfileKeys.categoryAnki, e.key);
      (byTarget[session.targetProfileIdFor(key)] ??=
              <String, String>{})[e.key] =
          e.value;
    }
    for (final MapEntry<int, Map<String, String>> group in byTarget.entries) {
      for (final String k in group.value.keys) {
        session._markWritten(
          SettingKey(ProfileKeys.categoryAnki, k),
          group.key,
        );
      }
    }
    final WorkProfileAnkiWriter? writer = session._ankiWriter;
    if (writer == null) return;
    try {
      for (final MapEntry<int, Map<String, String>> group in byTarget.entries) {
        await writer(group.key, group.value);
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('WorkProfileScope.writeAnki', e, stack);
    }
    writeRevision.value++;
  }

  /// 进入 [resolveLayers] 给出的绑定层的作品会话（[owner] 持有）：逐叶子解析成只读视图装成
  /// 覆盖层（`ProfileRepository.loadWorkComboView`），写入经 [repository] 按叶子来源落到各自
  /// 的组合。没有不同于激活配置的绑定层、解析失败时撤掉 [owner] 之前的那层。返回 false =
  /// [owner] 在解析期间已离开，什么都没装（解析放在 [begin] 之后跑，正是为了接住这种离开）。
  ///
  /// 本进程的作品入口（`ProfileViewModel.enterWorkSession`）与 Android 弹窗进程镜像主进程
  /// 的会话（`AppModel.mirrorMainProcessWorkSession`）共用这一条，不各写一份。
  Future<bool> enterCombos({
    required Object owner,
    required ProfileRepository repository,
    required Future<Map<ComboScope, int>> Function() resolveLayers,
    WorkComboContext? context,
  }) async {
    begin(owner);
    if (context != null) _contexts[owner] = context;
    WorkProfileSession? session;
    try {
      final WorkComboView? combo = await repository.loadWorkComboView(
        await resolveLayers(),
      );
      if (combo != null) {
        final Map<ComboScope, int> layers = combo.stack.layers;
        session = WorkProfileSession(
          owner: owner,
          view: combo.view,
          writer: repository.writeWorkScopedPref,
          ankiWriter: repository.writeWorkScopedAnkiSettings,
          ankiReader: () => repository.readWorkScopedAnki(layers),
          layers: layers,
          leafSources: <String, int?>{
            for (final String leaf in combo.stack.settings.sources.keys)
              leaf: combo.stack.sourceProfileIdOf(leaf),
          },
        );
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('WorkProfileScope.enterCombos', e, stack);
    }
    return install(owner, session);
  }

  /// 主进程要发布给 Android 弹窗进程的当前会话值（[kWorkProfileSessionPrefKey]）：
  /// `<作品层 id>,<媒体类型层 id>,<语言层 id>:<会话内写入次数>`（没有的层留空），没有会话 =
  /// 空串。弹窗进程按同样的绑定层重新解析，与主进程得到同一份生效值；写入次数让弹窗进程在
  /// 同一会话里改过组合后也能经 `prefs_version` 看到变化、重新镜像。
  String get publishedSessionValue {
    final WorkProfileSession? session = active;
    return session == null
        ? ''
        : '${encodeWorkProfileSessionLayers(session.layers)}:'
              '${writeRevision.value}';
  }

  /// 弹窗进程：按主进程发布的值 [published]（[publishedSessionValue] 形）装上 / 换掉 / 撤下
  /// [owner] 的会话——走与主进程同一条 [enterCombos]，不另写一份作品配置逻辑。坏值 / 空值 =
  /// 主进程没有会话，撤掉。
  Future<void> mirrorPublishedSession({
    required Object owner,
    required String published,
    required ProfileRepository repository,
  }) async {
    final Map<ComboScope, int> layers = parseWorkProfileSessionLayers(
      published,
    );
    if (layers.isEmpty) {
      leave(owner);
      return;
    }
    await enterCombos(
      owner: owner,
      repository: repository,
      resolveLayers: () async => layers,
    );
  }

  /// 登记 [owner] 即将进入（视图解析前调用），与 [install] 配对。
  void begin(Object owner) {
    _pending.add(owner);
  }

  /// 装上 [owner] 的会话；[session] 为 null = 该作品没有不同于激活配置的绑定（撤掉
  /// [owner] 之前的那层）。[owner] 在解析期间已经离开时什么都不做，返回 false。
  bool install(Object owner, WorkProfileSession? session) {
    if (!_pending.remove(owner)) return false;
    final WorkProfileSession? before = active;
    _sessions.removeWhere((WorkProfileSession s) => identical(s.owner, owner));
    if (session != null) _sessions.add(session);
    if (!identical(before, active)) {
      replaceOverlaySession();
      notifyListeners();
    }
    return true;
  }

  /// [owner] 离开作品：撤掉它的会话（不在栈顶也照撤）。
  void leave(Object owner) {
    _pending.remove(owner);
    _contexts.remove(owner);
    final VoidCallback? unwatch = _endWatchers.remove(owner);
    unwatch?.call();
    final WorkProfileSession? before = active;
    _sessions.removeWhere((WorkProfileSession s) => identical(s.owner, owner));
    if (!identical(before, active)) {
      replaceOverlaySession();
      notifyListeners();
    }
  }

  /// [listenable] 每次通知时问一次 [ended]，为 true 就 [leave] [owner]。用于没有页面生命
  /// 周期的会话（gal hook：游戏退出 / 停止捕获即离开作品）。注册时已结束则立即离开。
  void leaveWhen(Object owner, Listenable listenable, bool Function() ended) {
    _endWatchers.remove(owner)?.call();
    void check() {
      if (ended()) leave(owner);
    }

    listenable.addListener(check);
    _endWatchers[owner] = () => listenable.removeListener(check);
    check();
  }

  /// 测试收尾：清空全部会话与监听。
  @visibleForTesting
  void debugReset() {
    for (final VoidCallback unwatch in _endWatchers.values) {
      unwatch();
    }
    _endWatchers.clear();
    _pending.clear();
    _contexts.clear();
    final bool hadSession = _sessions.isNotEmpty;
    _sessions.clear();
    replaceOverlaySession();
    writeRevision.value = 0;
    if (hadSession) notifyListeners();
  }
}
