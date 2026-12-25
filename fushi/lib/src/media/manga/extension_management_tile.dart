import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_sliver_width_builder.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';

/// 一行元信息：跳过空片段后用 ` · ` 串成**单行**。
///
/// 扩展行以前是「语言 · 版本」`\n`「完整 URL」两行硬换行，副标题独占两行、
/// 行高冲到 ~89px，手机一屏只剩六条；URL 还带 `https://` 前缀把有效信息
/// 挤出可视区。收成一行后行高回到 ~62px，且与本仓其它列表（下载任务卡
/// `download_task_card.dart`、章节行 `manga_chapter_list.dart`）同一写法。
String mangaSourceMetaLine(Iterable<String?> parts) => parts
    .map((String? part) => part?.trim() ?? '')
    .where((String part) => part.isNotEmpty)
    .join(' · ');

/// 源地址的可读短形：去掉 scheme / `www.` / 末尾斜杠，保留主机（+ 非根路径）。
/// 解析不动的（Aidoku 只有包 id、没有 baseUrl）原样返回。
String mangaSourceHostLabel(String value) {
  final String raw = value.trim();
  if (raw.isEmpty) return '';
  final Uri? uri = Uri.tryParse(raw);
  if (uri == null || uri.host.isEmpty) return raw;
  final String host = uri.host.startsWith('www.')
      ? uri.host.substring(4)
      : uri.host;
  final String path = uri.path == '/' ? '' : uri.path;
  return '$host$path';
}

/// 扩展目录里的一行（漫画 / 视频的 Mihon 扩展、小说的 LNReader 插件共用）：图标、名称
/// （后跟 NSFW）、一行说明，行尾是动作。2026-12-25 重设计，板 s2 / q2。
///
/// - 没装：预览（文字，宽屏才画——窄屏在安装确认框里选「先预览」）+ 安装；
/// - 有更新：更新 +「⋯」（停用 / 卸载）；
/// - 已装：「⋯」（卸载）+ 开关。
///
/// 点行展开 / 收起 [details]（版本、扩展库版本、站点、包含的源）。安装中在行底展开一条
/// 进度。
///
/// 与设计系统无关：行、按钮、开关各自分外观。
class MangaExtensionManagementTile extends StatefulWidget {
  const MangaExtensionManagementTile({
    required this.title,
    required this.index,
    required this.count,
    super.key,
    this.subtitle,
    this.iconUrl,
    this.contentWarning = false,
    this.busy = false,
    this.enabled,
    this.onEnabledChanged,
    this.secondaryLabel,
    this.onSecondary,
    this.primaryLabel,
    this.onPrimary,
    this.menuActions = const <FushiFlatMenuAction>[],
    this.menuKey,
    this.details = const <String>[],
    this.toggleKey,
  });

  final String title;

  /// 在本组里的位置与总行数。
  final int index;
  final int count;
  final String? subtitle;
  final String? iconUrl;
  final bool contentWarning;
  final bool busy;

  /// null = 不画开关（没装，或开关收在「⋯」里）。
  final bool? enabled;
  final ValueChanged<bool>? onEnabledChanged;

  /// 辅助动作（预览），文字按钮，只在宽行画。
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  /// 主动作（安装 / 更新）。
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final List<FushiFlatMenuAction> menuActions;
  final Key? menuKey;

  /// 点行展开的说明行；空 = 行不可点。
  final List<String> details;

  /// 挂在可点的行上。
  final Key? toggleKey;

  /// 窄于此宽度时不画 [secondaryLabel]。
  static const double compactActionsBreakpoint = 420;

  @override
  State<MangaExtensionManagementTile> createState() =>
      _MangaExtensionManagementTileState();
}

class _MangaExtensionManagementTileState
    extends State<MangaExtensionManagementTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) => FushiFlatRow(
    key: widget.toggleKey,
    index: widget.index,
    count: widget.count,
    minHeight: 70,
    onTap: widget.details.isEmpty
        ? null
        : () => setState(() => _expanded = !_expanded),
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => _buildBody(
        context,
        narrow:
            constraints.maxWidth <
            MangaExtensionManagementTile.compactActionsBreakpoint,
      ),
    ),
  );

  Widget _slot(
    BuildContext context, {
    required bool open,
    required Widget child,
  }) {
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    return FushiAnimatedSize(
      duration: spring.duration,
      curve: spring.curve,
      alignment: Alignment.topCenter,
      child: open ? child : const SizedBox(width: double.infinity),
    );
  }

  Widget _buildBody(BuildContext context, {required bool narrow}) {
    final String url = widget.iconUrl ?? '';
    final Widget fallback = FushiPolygonMark(name: widget.title);
    final String? secondary = widget.secondaryLabel;
    final String? primary = widget.primaryLabel;
    final bool? enabled = widget.enabled;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiFlatRowLayout(
          mark: url.isEmpty
              ? fallback
              : FushiPolygonMark(
                  name: widget.title,
                  // 🔴 不要换回 Image.network（BUG-1715）：NetworkImage 走 Flutter
                  // 内部 HttpClient，接不进应用代理出口；桌面上索引经代理能拉到、
                  // 图标直连 raw.githubusercontent.com 却失败，列表就全是占位图标。
                  image: Image(
                    image: AppHttpImage(url),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => fallback,
                    loadingBuilder:
                        (_, Widget child, ImageChunkEvent? progress) =>
                            progress == null ? child : fallback,
                  ),
                ),
          text: FushiFlatRowText(
            title: widget.title,
            subtitle: widget.subtitle,
            badge: widget.contentWarning
                ? FushiTag(
                    key: const ValueKey<String>('extension_tile_nsfw_badge'),
                    text: t.extension_nsfw_badge,
                    tone: FushiTagTone.error,
                    dense: true,
                  )
                : null,
          ),
          trailing: <Widget>[
            if (secondary != null && !narrow) ...<Widget>[
              FushiTextButton(
                size: FushiButtonSize.s,
                onPressed: widget.onSecondary,
                child: Text(secondary),
              ),
              const SizedBox(width: 6),
            ],
            if (primary != null)
              FushiFilledButton.tonal(
                size: FushiButtonSize.s,
                onPressed: widget.onPrimary,
                child: Text(primary),
              ),
            if (widget.menuActions.isNotEmpty)
              KeyedSubtree(
                key: widget.menuKey,
                child: FushiFlatOverflowMenu(actions: widget.menuActions),
              ),
            if (enabled != null)
              FushiSwitch(value: enabled, onChanged: widget.onEnabledChanged),
          ],
        ),
        _slot(
          context,
          open: _expanded,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
              start: kFushiPolygonMarkSize + 16,
              bottom: 12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final String line in widget.details)
                  Text(
                    line,
                    style: context.fushiType.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
        _slot(
          context,
          open: widget.busy,
          child: const Padding(
            key: ValueKey<String>('extension_tile_busy_progress'),
            padding: EdgeInsets.only(bottom: 8),
            child: FushiLinearProgressIndicator(),
          ),
        ),
      ],
    );
  }
}

/// 把「表头 + 若干扩展行」拍平的目录行表切成分组：返回每一行在所属分组里的
/// （组内位置, 组内总行数）。[isHeader] 逐行标明是不是仓库表头；表头是本组第
/// 0 行，后面跟到下一个表头之前的扩展行依次 1、2…。表头之前没有表头的行自成
/// 一组。漫画 / 视频（Mihon）与小说（LNReader）的扩展目录共用。
List<(int, int)> extensionGroupSlots(Iterable<bool> isHeader) {
  final List<bool> headers = isHeader.toList(growable: false);
  final List<(int, int)> slots = List<(int, int)>.filled(headers.length, (
    0,
    1,
  ));
  int start = 0;
  while (start < headers.length) {
    int end = start + 1;
    while (end < headers.length && !headers[end]) {
      end++;
    }
    final int count = end - start;
    for (int i = start; i < end; i++) {
      slots[i] = (i - start, count);
    }
    start = end;
  }
  return slots;
}

/// 把目录行表排成「显示行」：仓库表头独占一行；表头之间的扩展按 [columns] 个
/// 一组并成一行。返回每个显示行包含的原始行下标。纯函数，便于测试。
List<List<int>> extensionCatalogLines(List<bool> isHeader, int columns) {
  final int perLine = columns < 1 ? 1 : columns;
  final List<List<int>> lines = <List<int>>[];
  List<int>? open;
  for (int i = 0; i < isHeader.length; i++) {
    if (isHeader[i]) {
      lines.add(<int>[i]);
      open = null;
      continue;
    }
    if (open == null || open.length >= perLine) {
      open = <int>[i];
      lines.add(open);
    } else {
      open.add(i);
    }
  }
  return lines;
}

/// 扩展目录的懒建 sliver：分组标题整行，扩展在宽屏并成两列（窄屏 / Apple 单列）。
///
/// 🔴 仍然是 [SliverList.builder]（BUG-1441：keiyoushi 一家 1900+ 条，必须懒建）：
/// 多列不是 [SliverGrid]——行高不一（说明可展开），网格的定高格子装不下；这里把同一
/// 显示行的几个扩展放进一个 [ExtensionCatalogRow]，行高随最高的那个。
class ExtensionCatalogSliver extends StatelessWidget {
  const ExtensionCatalogSliver({
    required this.isHeader,
    required this.itemBuilder,
    super.key,
  });

  /// 逐行：是不是分组标题（独占一行、不并列）。
  final List<bool> isHeader;

  /// [place] 是这一行在本组扩展里的位置（不含标题）。
  final Widget Function(
    BuildContext context,
    int index,
    ({int index, int count}) place,
  )
  itemBuilder;

  @override
  Widget build(BuildContext context) => FushiSliverWidthBuilder(
    builder: (BuildContext context, double crossAxisExtent) {
      final int columns = fushiFlatListColumns(context, crossAxisExtent);
      final List<List<int>> lines = extensionCatalogLines(isHeader, columns);
      final List<(int, int)> slots = extensionGroupSlots(isHeader);
      Widget item(BuildContext context, int index) {
        final (int slot, int count) = slots[index];
        // 有标题的组：标题占第 0 格，扩展从 1 数起。
        final int offset = isHeader[index - slot] ? 1 : 0;
        return itemBuilder(context, index, (
          index: math.max(0, slot - offset),
          count: count - offset,
        ));
      }

      return SliverList.builder(
        itemCount: lines.length,
        itemBuilder: fushiStaggeredItemBuilder((
          BuildContext context,
          int index,
        ) {
          final List<int> line = lines[index];
          if (columns == 1 || isHeader[line.first]) {
            return item(context, line.first);
          }
          // 同一显示行等高。不用 IntrinsicHeight（行内部有 LayoutBuilder，拿不到固有
          // 尺寸），也不用 `Table` + `fill`——fill 格不参与行高，整行全是 fill 时行高
          // 为 0，目录「打不开」。
          return ExtensionCatalogRow(
            columns: columns,
            gap: kFushiFlatColumnGap,
            children: <Widget>[for (final int i in line) item(context, i)],
          );
        }),
      );
    },
  );
}

/// 扩展目录的一个多列显示行：[columns] 个等宽槽位（槽间 [gap]），子项依次占
/// 前几个槽（不足 [columns] 个时右侧留空），**整行等高**——先以「定宽、高度
/// 不限」排出每个子项，取最高者，再以该高度为**下限**重排全部子项。
///
/// 子项可以自带 [LayoutBuilder]（不要求固有尺寸）；行高恒为最高子项的高度，
/// 不会塌成 0。
class ExtensionCatalogRow extends MultiChildRenderObjectWidget {
  const ExtensionCatalogRow({
    required this.columns,
    required this.gap,
    required super.children,
    super.key,
  }) : assert(columns >= 1);

  final int columns;
  final double gap;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderExtensionCatalogRow(
        columns: columns,
        gap: gap,
        textDirection: Directionality.of(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderExtensionCatalogRow renderObject,
  ) {
    renderObject
      ..columns = columns
      ..gap = gap
      ..textDirection = Directionality.of(context);
  }
}

class _ExtensionCatalogRowParentData
    extends ContainerBoxParentData<RenderBox> {}

class _RenderExtensionCatalogRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ExtensionCatalogRowParentData>,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          _ExtensionCatalogRowParentData
        > {
  _RenderExtensionCatalogRow({
    required int columns,
    required double gap,
    required TextDirection textDirection,
  }) : _columns = columns,
       _gap = gap,
       _textDirection = textDirection;

  int get columns => _columns;
  int _columns;
  set columns(int value) {
    if (value == _columns) return;
    _columns = value;
    markNeedsLayout();
  }

  double get gap => _gap;
  double _gap;
  set gap(double value) {
    if (value == _gap) return;
    _gap = value;
    markNeedsLayout();
  }

  TextDirection get textDirection => _textDirection;
  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ExtensionCatalogRowParentData) {
      child.parentData = _ExtensionCatalogRowParentData();
    }
  }

  @override
  void performLayout() {
    final double width = constraints.maxWidth;
    final double slot = math.max(0, (width - gap * (columns - 1)) / columns);
    double height = 0;
    RenderBox? child = firstChild;
    while (child != null) {
      child.layout(BoxConstraints.tightFor(width: slot), parentUsesSize: true);
      height = math.max(height, child.size.height);
      child = childAfter(child);
    }
    int index = 0;
    child = firstChild;
    while (child != null) {
      // 只抬到行高、不封顶。钉成紧约束会让卡片成为布局边界：之后卡片自己长高
      // （安装进度条弹簧展开、「包含的源」展开）传不到这里，行高停在旧值，内容在
      // 卡片里溢出。
      child.layout(
        BoxConstraints(minWidth: slot, maxWidth: slot, minHeight: height),
        parentUsesSize: true,
      );
      final double start = index * (slot + gap);
      (child.parentData! as _ExtensionCatalogRowParentData).offset = Offset(
        textDirection == TextDirection.rtl ? width - start - slot : start,
        0,
      );
      index++;
      child = childAfter(child);
    }
    size = constraints.constrain(Size(width, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// 扩展目录里超过这个条数的仓库分组默认收起。
///
/// 不是拍脑袋的魔数，编码的是一条产品规则：**一眼扫得完的分组就没必要收起**。
/// 装了三五个扩展的自建仓库全收起来只会让用户多点一下；而 keiyoushi 一家就
/// 1900+ 个扩展，铺开时这一页除了滚动什么也做不了（用户「这里支持下根据仓库
/// 折叠」）。收起态下表头仍显示扩展条数，不会让人以为列表空了。漫画 / 视频
/// （Mihon）与小说（LNReader）的扩展目录共用这一条。
const int kExtensionStoreAutoCollapseThreshold = 20;
