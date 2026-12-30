/// 歌词模式（有声书播放页）次要按钮的可视化布局模型（与小说阅读器
/// `ReaderControlLayout`、漫画 `MangaControlLayout` 同一套泛型骨架
/// `ControlLayout<S, I>`）。
///
/// 播放键行（−10 秒 / 上一句 / 播放 / 下一句 / +10 秒）、进度条、⋯ 与 × 是播放页的
/// 固定件，不进布局；可编辑的是其余次要按钮落在哪儿：
///  * [LyricsControlSlot.toolbar]：播放卡里的工具条（MD3 播放卡次要按钮组 / Apple
///    宽屏面板底部小按钮行 / Apple 窄屏播放键两侧）；
///  * [LyricsControlSlot.top]：顶部（MD3 窄屏顶栏胶囊 / 宽屏底板右上角 / Apple 页眉）；
///  * [LyricsControlSlot.overflow]：收进 ⋯ 菜单（排在阅读器动作之前）；
///  * hidden：移出歌词页（快捷键照常可用）。
///
/// 宽屏（双栏）与窄屏（手机竖屏）各存一份：持久化键 `lyrics_control_layout` /
/// `lyrics_control_layout_compact`，JSON `{version:1, slots:{...}, removed:[...]}`
/// （与阅读器 / 漫画同形）。
library;

import 'dart:convert';

import 'package:fushi/src/controls/control_layout.dart';

enum LyricsControlSlot implements ControlSlotSpec {
  /// 顶部（窄屏顶栏胶囊 / 宽屏右上角）。
  top('top'),

  /// 播放卡工具条。
  toolbar('toolbar'),

  /// 「更多」菜单：恒在 ⋯ 里。
  overflow('overflow'),
  hidden('hidden');

  const LyricsControlSlot(this.storageValue);

  @override
  final String storageValue;

  /// 编辑器上的可放置区（含 hidden 托盘，便于菜单遍历）。
  static const List<LyricsControlSlot> editableSlots = <LyricsControlSlot>[
    top,
    toolbar,
    overflow,
    hidden,
  ];
}

enum LyricsControlItem implements ControlItemSpec<LyricsControlSlot> {
  /// 有声书播放音量。
  volume('volume'),

  /// 倍速面板。
  speed('speed'),

  /// 停 / 续阅读统计计时（与阅读器顶栏计时键、快捷键 P 同一入口）。
  studyTimer('studyTimer'),

  /// 重播当前句。
  replayCue('replayCue'),

  /// 歌词遮罩（听力沉浸模糊）。
  mask('mask'),

  /// Aa 歌词文字面板。
  typography('typography'),

  /// 阅读统计侧栏。
  statistics('statistics'),

  /// 回到书籍模式（正文）。窄屏顶栏 × 前固定摆着它，布局里只在宽屏渲染。
  bookMode('bookMode'),

  /// 宽屏左右互换（窄屏单栏时不渲染）。
  swapSides('swapSides'),

  /// 进度跳转：打开导航面板的「按字数跳转」（与正文同一面板；歌词模式下落到
  /// 目标字数所在的那句音频）。出厂在「更多」。
  positionJump('positionJump'),

  /// 「跳转记录」面板（返回 / 前进的完整列表；还没有跳转时置灰）。出厂在「更多」。
  jumpHistory('jumpHistory'),

  /// 音画同步面板：整本偏移 ±50ms / ±1s 步进（反馈 G5xYgLcp4p：在歌词模式里就能
  /// 调，不必去设置）。出厂宽屏在播放卡工具条、窄屏在「更多」。
  avSync('avSync'),

  /// 导出当前字幕：把播放器正在用的整本 cue 写成单时间轴 SRT（反馈 iUtGmIlZiD：
  /// 转录完直接去听，播放页上找不到导出字幕的入口）。出厂窄屏在播放卡工具条末尾
  /// （补上手机播放卡右下角的空位）、宽屏在「更多」。
  exportSubtitle('exportSubtitle'),

  /// 全屏歌词动画（聊天气泡等样式，与音乐歌词页同一套）。出厂宽屏在播放卡工具条、窄屏
  /// 两处都没有空位，排在「更多」最前。
  visualizer('visualizer');

  const LyricsControlItem(this.storageValue);

  @override
  final String storageValue;

  /// 歌词页没有「移走就再也找不到」的按钮：⋯ 与返回键是固定件，任何次要按钮都能
  /// 移出。
  @override
  bool get pinnedRequired => false;

  @override
  bool get pinnedOnTouch => false;

  @override
  bool get isSingleInstance => true;

  @override
  LyricsControlSlot get recoverySlot => LyricsControlSlot.toolbar;

  @override
  bool canMoveToSlot(
    LyricsControlSlot target, {
    bool isTouchControls = false,
  }) => true;
}

const ControlLayoutScheme<LyricsControlSlot, LyricsControlItem>
kLyricsControlScheme =
    ControlLayoutScheme<LyricsControlSlot, LyricsControlItem>(
      slots: LyricsControlSlot.values,
      hiddenSlot: LyricsControlSlot.hidden,
      items: LyricsControlItem.values,
    );

/// 歌词按钮布局：`ControlLayout` 的薄包装，负责出厂布局与 JSON 编解码。
class LyricsControlLayout {
  const LyricsControlLayout._(this.core);

  final ControlLayout<LyricsControlSlot, LyricsControlItem> core;

  factory LyricsControlLayout.fromCore(
    ControlLayout<LyricsControlSlot, LyricsControlItem> core,
  ) => LyricsControlLayout._(core);

  /// 宽屏出厂布局 = 布局化之前 MD3 宽屏的摆法（睡眠定时换成统计计时键）：播放卡
  /// 工具条 倍速 / 音量 / 同步 / 计时 / 重播 / 遮罩 / Aa / 歌词动画 / 统计，右上角 书籍模式 / 左右互换，
  /// 「更多」里 进度跳转 / 跳转记录 / 导出当前字幕（存量布局 JSON 缺这几颗时按此
  /// 回填）。
  static final LyricsControlLayout defaults = LyricsControlLayout._(
    ControlLayout<LyricsControlSlot, LyricsControlItem>.fromSlots(
      kLyricsControlScheme,
      <LyricsControlSlot, List<LyricsControlItem>>{
        LyricsControlSlot.toolbar: <LyricsControlItem>[
          LyricsControlItem.speed,
          LyricsControlItem.volume,
          LyricsControlItem.avSync,
          LyricsControlItem.studyTimer,
          LyricsControlItem.replayCue,
          LyricsControlItem.mask,
          LyricsControlItem.typography,
          LyricsControlItem.visualizer,
          LyricsControlItem.statistics,
        ],
        LyricsControlSlot.top: <LyricsControlItem>[
          LyricsControlItem.bookMode,
          LyricsControlItem.swapSides,
        ],
        LyricsControlSlot.overflow: <LyricsControlItem>[
          LyricsControlItem.positionJump,
          LyricsControlItem.jumpHistory,
          LyricsControlItem.exportSubtitle,
        ],
      },
    ),
  );

  /// 窄屏出厂布局 = 布局化之前 MD3 窄屏的摆法：顶栏胶囊 遮罩 / Aa / 统计，播放卡
  /// 头行 倍速 / 计时 / 重播，再加导出当前字幕（反馈 iUtGmIlZiD：手机播放卡右下角
  /// 正好空一格）。书籍模式（顶栏固定件）与左右互换（单栏无意义）出厂移出。
  static final LyricsControlLayout compactDefaults = LyricsControlLayout._(
    ControlLayout<LyricsControlSlot, LyricsControlItem>.fromSlots(
      kLyricsControlScheme,
      <LyricsControlSlot, List<LyricsControlItem>>{
        LyricsControlSlot.top: <LyricsControlItem>[
          LyricsControlItem.mask,
          LyricsControlItem.typography,
          LyricsControlItem.statistics,
        ],
        LyricsControlSlot.toolbar: <LyricsControlItem>[
          LyricsControlItem.speed,
          LyricsControlItem.studyTimer,
          LyricsControlItem.replayCue,
          LyricsControlItem.exportSubtitle,
        ],
        LyricsControlSlot.overflow: <LyricsControlItem>[
          LyricsControlItem.visualizer,
          LyricsControlItem.positionJump,
          LyricsControlItem.jumpHistory,
          // 音量与音画同步：窄屏顶栏胶囊与播放卡头行都没有空位，出厂收在「更多」。
          LyricsControlItem.volume,
          LyricsControlItem.avSync,
        ],
      },
      removedItems: <LyricsControlItem>{
        LyricsControlItem.bookMode,
        LyricsControlItem.swapSides,
      },
    ),
  );

  static Map<LyricsControlItem, LyricsControlSlot> _defaultAssignments(
    LyricsControlLayout base,
  ) => <LyricsControlItem, LyricsControlSlot>{
    for (final LyricsControlItem item in LyricsControlItem.values)
      item: base.core.slotOf(item),
  };

  List<LyricsControlItem> itemsIn(LyricsControlSlot slot) => core.itemsIn(slot);

  String encode() {
    final List<String> removed = core.encodeRemoved();
    return jsonEncode(<String, Object>{
      'version': 1,
      'slots': core.encodeSlots(),
      if (removed.isNotEmpty) 'removed': removed,
    });
  }

  /// 控制通道写入用的严格解码（[ControlLayout.decodeSlotsStrict]）：坏输入抛
  /// [FormatException]，不像 [decode] 那样回落出厂布局；JSON 里缺席的按钮按
  /// [fallback]（缺省 = 宽屏出厂布局） 的位置回填。
  static LyricsControlLayout decodeStrict(
    Object? raw, {
    LyricsControlLayout? fallback,
  }) => LyricsControlLayout._(
    ControlLayout.decodeSlotsStrict<LyricsControlSlot, LyricsControlItem>(
      kLyricsControlScheme,
      raw,
      versions: const <int>{1},
      fallbackAssignments: _defaultAssignments(fallback ?? defaults),
    ),
  );

  /// 空 / 坏 JSON → [fallback]（缺省 = 宽屏出厂布局）；一个可见按钮都没有且没有
  /// 显式移除 → [fallback]。JSON 里缺席的按钮按 [fallback] 的位置回填（以后新增
  /// 按钮时存量布局自动带上它）。
  static LyricsControlLayout decode(
    String json, {
    LyricsControlLayout? fallback,
  }) {
    final LyricsControlLayout base = fallback ?? defaults;
    if (json.trim().isEmpty) return base;
    try {
      final Object? raw = jsonDecode(json);
      if (raw is! Map<String, dynamic>) return base;
      final Object? slotsRaw = raw['slots'];
      if (slotsRaw is! Map<String, dynamic>) return base;
      final ControlLayout<LyricsControlSlot, LyricsControlItem>? core =
          ControlLayout.decodeSlots<LyricsControlSlot, LyricsControlItem>(
            kLyricsControlScheme,
            slotsRaw,
            removedRaw: raw['removed'],
            fallbackAssignments: _defaultAssignments(base),
          );
      return core == null ? base : LyricsControlLayout._(core);
    } catch (_) {
      return base;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is LyricsControlLayout && other.core == core;

  @override
  int get hashCode => core.hashCode;
}
