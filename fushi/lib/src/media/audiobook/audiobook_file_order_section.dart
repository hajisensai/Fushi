/// 「这几个音频会按什么顺序播放」的唯一预览件（提案 6 第一步，BUG-6018）。
///
/// 选多个音频的每个入口（有声书导入、书籍导入、字幕书重新导入、重新定位音频、
/// 已附加有声书的只读视图）都画这一个件，喂的是**导入真正会用的那份列表**：
/// 新选 / 拖入 / 预填的文件先过 [orderAudiobookFiles]（唯一的定序函数），已存的
/// 列表原样传入（已存顺序即播放顺序，不再排）。所以这里只负责画，不排序。
library;

import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show showFushiConfirmDialog;
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show formatFushiPlaybackTime;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_audio/fushi_audio_core.dart' show orderAudiobookFiles;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// 一组音频的播放顺序：可折叠分组（标题「播放顺序」+ 文件数摘要），展开后是带序号
/// 的文件名列表（有时长就带时长），超过 [maxVisibleRows] 行在框内滚动。
///
/// 少于两个文件时什么都不画（空 / 单文件没有顺序可言，不添噪音）。
///
/// 设计系统：外壳是 [AdaptiveSettingsSection]（M3E 分段卡 / Apple 分组卡两套都由
/// 它出，折叠头也由它负责键盘 / 手柄可达）；里面的列表是纯内容层（文字 + 等宽序号），
/// 与设计系统无关，字色取 [FushiDesignTokens] 的类型角色（两套主题各自给色）。
class AudiobookFileOrderSection extends StatelessWidget {
  const AudiobookFileOrderSection({
    required this.paths,
    this.durationsMs,
    this.initiallyExpanded = false,
    this.hint,
    super.key,
  });

  /// 已是播放顺序的文件路径（见文件头：调用方不在这里排序）。
  final List<String> paths;

  /// 与 [paths] 下标对齐的时长（毫秒）；`null` 整体缺省或某项 `null` / ≤0 = 不显示
  /// 那一项的时长（入口还没探测过时长时不为它去探测）。
  final List<int?>? durationsMs;

  /// 初始是否展开。导入表单里默认收起（只露「播放顺序 · N 个文件」一行），
  /// 专门确认顺序的对话框（重新定位）里展开。
  final bool initiallyExpanded;

  /// 列表上方的说明；null = 默认说明（顺序怎么来、不对怎么办）。
  final String? hint;

  /// 框内最多直接露出的行数，再多就在框内滚动（半行露头提示还能滚）。
  static const double maxVisibleRows = 8.5;

  @override
  Widget build(BuildContext context) {
    if (paths.length < 2) return const SizedBox.shrink();
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('audiobook-file-order-section'),
      title: t.audiobook_file_order_title,
      titlePlacement: SettingsSectionTitlePlacement.inside,
      collapsible: true,
      initiallyExpanded: initiallyExpanded,
      summary: t.file_count(count: paths.length),
      children: <Widget>[
        AudiobookFileOrderList(
          paths: paths,
          durationsMs: durationsMs,
          hint: hint ?? t.audiobook_file_order_hint,
        ),
      ],
    );
  }
}

/// 选好文件、马上就要按这个顺序落库的入口（重新定位音频：选完即写，没有表单可以
/// 先看一眼）先用这个对话框确认顺序。少于两个文件时直接返回 true、不弹框。
///
/// 返回 true = 用户确认按这个顺序继续。
Future<bool> confirmAudiobookFileOrder({
  required BuildContext context,
  required List<String> paths,
  required String title,
  required String message,
  required String confirmLabel,
  IconData? icon,
}) async {
  if (paths.length < 2) return true;
  return showFushiConfirmDialog(
    context: context,
    title: title,
    icon: icon,
    confirmLabel: confirmLabel,
    content: AudiobookFileOrderSection(
      paths: paths,
      initiallyExpanded: true,
      hint: message,
    ),
  );
}

/// [AudiobookFileOrderSection] 展开后的列表本体（单测直接测它）。
///
/// 行高固定（随系统字号缩放），所以「放不放得下」在 build 时就知道：放不下时整个
/// 列表是一个焦点停靠点，↑ / ↓ 一行、PageUp / PageDown 一屏、Home / End 到头尾地
/// 滚动；已经滚到头时不吃这个方向键，焦点照常移到相邻控件。放得下时不占 Tab 位。
class AudiobookFileOrderList extends StatefulWidget {
  const AudiobookFileOrderList({
    required this.paths,
    required this.hint,
    this.durationsMs,
    super.key,
  });

  final List<String> paths;
  final List<int?>? durationsMs;
  final String hint;

  @override
  State<AudiobookFileOrderList> createState() => _AudiobookFileOrderListState();
}

class _AudiobookFileOrderListState extends State<AudiobookFileOrderList> {
  final ScrollController _controller = ScrollController();
  late final FocusNode _focusNode = FocusNode(
    debugLabel: 'audiobook-file-order-list',
    onKeyEvent: _onKeyEvent,
  );
  bool _focused = false;
  double _rowExtent = 0;

  @override
  void dispose() {
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_controller.hasClients) return KeyEventResult.ignored;
    final ScrollPosition position = _controller.position;
    final double page = position.viewportDimension - _rowExtent;
    final double? target = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => position.pixels + _rowExtent,
      LogicalKeyboardKey.arrowUp => position.pixels - _rowExtent,
      LogicalKeyboardKey.pageDown => position.pixels + page,
      LogicalKeyboardKey.pageUp => position.pixels - page,
      LogicalKeyboardKey.home => position.minScrollExtent,
      LogicalKeyboardKey.end => position.maxScrollExtent,
      _ => null,
    };
    if (target == null) return KeyEventResult.ignored;
    final double clamped = target.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    // 已在这一头：把键还给方向导航（焦点离开列表），不吞掉。
    if (clamped == position.pixels) return KeyEventResult.ignored;
    _controller.jumpTo(clamped);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TextStyle nameStyle = tokens.type.listSubtitle.copyWith(
      color: tokens.type.listTitle.color,
    );
    final TextStyle numberStyle = tokens.type.metadata.copyWith(
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final double lineHeight =
        scaler.scale(nameStyle.fontSize ?? 14) * (nameStyle.height ?? 1.4);
    _rowExtent = lineHeight + 12;
    final int count = widget.paths.length;
    final double fullHeight = _rowExtent * count;
    final double maxHeight =
        _rowExtent * AudiobookFileOrderSection.maxVisibleRows;
    final bool scrolls = fullHeight > maxHeight;

    final Set<String> sharedNames = _sharedBaseNames(widget.paths);
    final double numberWidth =
        scaler.scale(numberStyle.fontSize ?? 12) * 0.7 * '$count'.length + 8;
    final List<Widget> rows = <Widget>[
      for (int i = 0; i < count; i++)
        _maybeStagger(
          i,
          _row(
            context,
            index: i,
            total: count,
            label: _displayName(widget.paths[i], sharedNames),
            durationMs: _durationAt(i),
            numberWidth: numberWidth,
            nameStyle: nameStyle,
            numberStyle: numberStyle,
            horizontal: tokens.spacing.rowHorizontal,
          ),
        ),
    ];

    final Widget list = SizedBox(
      height: scrolls ? maxHeight : fullHeight,
      child: FushiScrollbar(
        controller: _controller,
        child: SingleChildScrollView(
          controller: _controller,
          primary: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
    );

    return Column(
      key: const ValueKey<String>('audiobook-file-order-list'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacing.rowHorizontal,
            tokens.spacing.rowVertical,
            tokens.spacing.rowHorizontal,
            4,
          ),
          child: Text(widget.hint, style: tokens.type.metadata),
        ),
        Semantics(
          container: true,
          label: t.audiobook_file_order_title,
          child: Focus(
            focusNode: _focusNode,
            canRequestFocus: scrolls,
            skipTraversal: !scrolls,
            onFocusChange: (bool value) => setState(() => _focused = value),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: FushiBorderRadius.control,
                border: _focused
                    ? Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 2,
                      )
                    : null,
              ),
              child: list,
            ),
          ),
        ),
        SizedBox(height: tokens.spacing.rowVertical / 2),
      ],
    );
  }

  int? _durationAt(int index) {
    final List<int?>? durations = widget.durationsMs;
    if (durations == null || index >= durations.length) return null;
    final int? ms = durations[index];
    return ms != null && ms > 0 ? ms : null;
  }

  /// 进场只给最前面几行（错峰本来就封顶在 [FushiMotion.staggerMaxItems]）：几百个
  /// 文件时不为折在框下方看不见的行各开一个动画控制器。
  Widget _maybeStagger(int index, Widget child) =>
      index <= FushiMotion.staggerMaxItems
      ? FushiStaggeredEntrance(index: index, child: child)
      : child;

  Widget _row(
    BuildContext context, {
    required int index,
    required int total,
    required String label,
    required int? durationMs,
    required double numberWidth,
    required TextStyle nameStyle,
    required TextStyle numberStyle,
    required double horizontal,
  }) {
    final String? duration = durationMs == null
        ? null
        : formatFushiPlaybackTime(Duration(milliseconds: durationMs));
    return Semantics(
      key: ValueKey<String>('audiobook-file-order-row-$index'),
      label: t.audiobook_file_order_item_semantics(
        index: index + 1,
        total: total,
        name: label,
      ),
      value: duration,
      excludeSemantics: true,
      child: SizedBox(
        height: _rowExtent,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontal),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: numberWidth,
                child: Text(
                  '${index + 1}',
                  textAlign: TextAlign.end,
                  style: numberStyle,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: nameStyle,
                ),
              ),
              if (duration != null) ...<Widget>[
                const SizedBox(width: 12),
                Text(duration, style: numberStyle),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 不同目录里同名的文件（`CD1/01.mp3` 与 `CD2/01.mp3`）：只显示文件名就分不出谁是
/// 谁，这些行带上所在目录名。
Set<String> _sharedBaseNames(List<String> paths) {
  final Set<String> seen = <String>{};
  final Set<String> shared = <String>{};
  for (final String path in paths) {
    final String name = p.basename(path);
    if (!seen.add(name)) shared.add(name);
  }
  return shared;
}

String _displayName(String path, Set<String> sharedNames) {
  final String name = p.basename(path);
  if (!sharedNames.contains(name)) return name;
  final String folder = p.basename(p.dirname(path));
  return folder.isEmpty || folder == '.' ? name : '$folder/$name';
}
