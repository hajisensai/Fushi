import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_intrinsic_size.dart';

/// 取色器的 Hex 输入框：`#RRGGBB`，[enableAlpha] 时 `#RRGGBBAA`。外面改了颜色就
/// 跟着更新；正在输入、还没输完时不动用户的字。
class FushiHexColorField extends StatefulWidget {
  const FushiHexColorField({
    super.key,
    required this.color,
    required this.onColorChanged,
    this.enableAlpha = false,
  });

  final Color color;
  final ValueChanged<Color> onColorChanged;
  final bool enableAlpha;

  /// 行高估算（取色器按它给色板留高）：输入框聚焦时辅助钮比最小高多出一点。
  static double height(BuildContext context) =>
      fushiInputSizeHeight(context, FushiInputSize.small) + 2;

  @override
  State<FushiHexColorField> createState() => _FushiHexColorFieldState();
}

class _FushiHexColorFieldState extends State<FushiHexColorField> {
  late final TextEditingController _controller = TextEditingController(
    text: _format(widget.color),
  );

  String _format(Color color) {
    final String argb = color
        .toARGB32()
        .toRadixString(16)
        .padLeft(8, '0')
        .toUpperCase();
    final String rgb = '#${argb.substring(2)}';
    return widget.enableAlpha ? '$rgb${argb.substring(0, 2)}' : rgb;
  }

  Color? _parse(String text) {
    final String hex = text.replaceFirst('#', '');
    final int? value = int.tryParse(hex, radix: 16);
    if (value == null) return null;
    return switch (hex.length) {
      6 => Color(0xFF000000 | value),
      8 when widget.enableAlpha => Color((value & 0xFF) << 24 | value >> 8),
      _ => null,
    };
  }

  @override
  void didUpdateWidget(FushiHexColorField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color == widget.color) return;
    if (_parse(_controller.text)?.toARGB32() == widget.color.toARGB32()) return;
    _controller.text = _format(widget.color);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 150,
    child: FushiTextField(
      controller: _controller,
      hintText: widget.enableAlpha ? '#RRGGBBAA' : '#RRGGBB',
      size: FushiInputSize.small,
      inputFormatters: <TextInputFormatter>[
        UpperCaseTextFormatter(),
        FilteringTextInputFormatter.allow(RegExp('[#0-9A-F]')),
        LengthLimitingTextInputFormatter(widget.enableAlpha ? 9 : 7),
      ],
      onChanged: (String text) {
        final Color? color = _parse(text);
        if (color != null) widget.onColorChanged(color);
      },
    ),
  );
}

/// 包内取色器（色板 + 滑条）配上自己的 [FushiHexColorField]（包内那个是旧
/// Material 的下划线输入框）。
class FushiColorPicker extends StatefulWidget {
  const FushiColorPicker({
    super.key,
    required this.pickerColor,
    required this.onColorChanged,
    required this.paletteWidth,
    required this.paletteHeight,
    this.enableAlpha = false,
    this.portraitOnly = true,
  });

  final Color pickerColor;
  final ValueChanged<Color> onColorChanged;
  final double paletteWidth;
  final double paletteHeight;
  final bool enableAlpha;
  final bool portraitOnly;

  static const double hexGap = 8;

  @override
  State<FushiColorPicker> createState() => _FushiColorPickerState();
}

class _FushiColorPickerState extends State<FushiColorPicker> {
  late Color _color = widget.pickerColor;

  @override
  void didUpdateWidget(FushiColorPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pickerColor != widget.pickerColor) {
      _color = widget.pickerColor;
    }
  }

  void _set(Color color) {
    setState(() => _color = color);
    widget.onColorChanged(color);
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      ColorPicker(
        pickerColor: _color,
        onColorChanged: _set,
        portraitOnly: widget.portraitOnly,
        colorPickerWidth: widget.paletteWidth,
        pickerAreaHeightPercent: widget.paletteHeight / widget.paletteWidth,
        enableAlpha: widget.enableAlpha,
        displayThumbColor: true,
        labelTypes: const <ColorLabelType>[],
      ),
      FushiHexColorField(
        color: _color,
        onColorChanged: _set,
        enableAlpha: widget.enableAlpha,
      ),
      const SizedBox(height: FushiColorPicker.hexGap),
    ],
  );
}

/// 对话框里内嵌的整块取色器（色板 + 色相条 + Hex 输入），按对话框**实际给到的**
/// 内容区尺寸自适应排版（反馈 PM-iIH9G0b）。
///
/// 包内 [ColorPicker] 的色板是写死的 `colorPickerWidth × colorPickerWidth *
/// pickerAreaHeightPercent`（默认 300×300），各调用处原来直接把它塞进
/// `SingleChildScrollView`：手机横屏（384dp 高）时对话框内容区只剩 ~100dp，色板
/// 被裁成一条、下面的色相条（换色系）与 Hex 输入完全看不见，而色板本身吃掉竖向
/// 拖动——滚动视图也滚不下去，用户只能在被裁掉的色板里「盲拖」。
///
/// 这里改为由内容区约束反推尺寸：
/// - 竖排：色板宽取 `min(可用宽, 300)`，高取「可用高 − 色相条/Hex 固定高度」，
///   保证色相条和 Hex 输入始终在可见区内；
/// - 横屏且高度不够全尺寸竖排时：在「竖排压缩」与包内横排布局（色板在左、色相条
///   与 Hex 在右，色板高度贴满可用高度）之间挑一屏放得下且色板面积更大的那种。
///
/// 外层仍包一层 `SingleChildScrollView` 兜底（超大字号等估算不到的情况可滚动），
/// 但正常尺寸下整块取色器一屏放得下，不再依赖滚动。
class FushiDialogColorPicker extends StatelessWidget {
  /// 创建自适应取色器。
  const FushiDialogColorPicker({
    super.key,
    required this.pickerColor,
    required this.onColorChanged,
    this.enableAlpha = false,
  });

  /// 初始颜色。
  final Color pickerColor;

  /// 拖动 / 输入时的颜色回调（与 [ColorPicker.onColorChanged] 同义）。
  final ValueChanged<Color> onColorChanged;

  /// 是否显示透明度滑条。
  final bool enableAlpha;

  /// 色板的首选边长（与包内默认 `colorPickerWidth` 一致）。
  static const double preferredPaletteExtent = 300;

  /// 色板最小高度：再小就点不准了，宁可让外层滚动。
  static const double minPaletteExtent = 72;

  /// 包内横排布局右栏写死的宽度：`20 + ColorIndicator(50) + 滑条(260) + 10`。
  static const double sideControlsWidth = 340;

  /// 低于该高度的窗口视作「矮屏」（手机横屏等）：调用方据此省掉对话框的 hero
  /// 图标，把纵向空间让给取色器（见 [compactHeight]）。
  static const double compactHeightBreakpoint = 480;

  /// 当前窗口是否矮屏。取色对话框在矮屏下应省略 hero 图标。
  static bool compactHeight(BuildContext context) =>
      MediaQuery.sizeOf(context).height < compactHeightBreakpoint;

  /// 竖排时色板以外的固定高度：色相条行（上下各 5 padding + max(指示圆 50,
  /// 滑条 40 × 条数)）+ 包内底部 20 留白 + Hex 输入行。
  static double portraitChromeHeight(BuildContext context, bool enableAlpha) {
    final double sliders = enableAlpha ? 80 : 40;
    return 10 + math.max(50, sliders) + 20 + _hexRowHeight(context);
  }

  static double _hexRowHeight(BuildContext context) =>
      FushiHexColorField.height(context) + FushiColorPicker.hexGap;

  @override
  Widget build(BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    final bool landscape = screen.width > screen.height;
    // 首选宽度与固有高只用于对话框的 IntrinsicWidth 量宽；真正的宽高以下面
    // LayoutBuilder 拿到的约束为准（对话框会把超出的首选宽度夹回去）。
    final double preferredWidth = landscape && compactHeight(context)
        ? preferredPaletteExtent + sideControlsWidth
        : preferredPaletteExtent;
    return SizedBox(
      width: preferredWidth,
      child: FushiIntrinsicSize(
        // 对话框正文常是「说明 + 取色器」的列，列量宽时会问每个子节点的固有
        // 高；LayoutBuilder 不支持固有尺寸（BUG-6355）。这里按竖排全尺寸回答
        // （色板首选边长 + 色相条 / Hex 行），真正的宽高仍由下面按约束排。
        width: preferredWidth,
        height:
            preferredPaletteExtent + portraitChromeHeight(context, enableAlpha),
        answersDryLayout: false,
        child: LayoutBuilder(
          builder: (BuildContext layoutContext, BoxConstraints constraints) {
            return SingleChildScrollView(
              child: _buildSized(layoutContext, constraints, landscape),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSized(
    BuildContext context,
    BoxConstraints constraints,
    bool landscape,
  ) {
    final double width = constraints.maxWidth;
    final double height = constraints.maxHeight;
    final double chrome = portraitChromeHeight(context, enableAlpha);
    final double portraitExtent = math.min(width, preferredPaletteExtent);
    final bool fitsPortrait =
        !height.isFinite || height >= portraitExtent + chrome;
    // 竖排压缩色板高度后的色板高（< minPaletteExtent 即竖排一屏放不下）。
    final double portraitPaletteHeight = height.isFinite
        ? math.min(height - chrome, portraitExtent)
        : portraitExtent;
    // 横排：右栏写死 sideControlsWidth，色板吃剩下的宽、贴满可用高。
    final double sidePaletteWidth = math.min(
      width - sideControlsWidth,
      preferredPaletteExtent,
    );
    final double sidePaletteHeight = math.min(
      height - _hexRowHeight(context),
      sidePaletteWidth,
    );
    // 横屏且竖排放不下全尺寸时，在「竖排压缩」与「横排」里挑**一屏放得下且色板
    // 面积更大**的那种：只按固定最小宽度判横排，会在对话框内容区偏窄时（Apple
    // sheet 最宽 520 − 两侧 24 内边距 = 472）退回一屏放不下的竖排，色板又吃掉
    // 竖向拖动、滚不到色相条（PM-iIH9G0b Apple 设计系统横屏）。
    final bool sideFits = sidePaletteWidth >= minPaletteExtent;
    final bool portraitFits = portraitPaletteHeight >= minPaletteExtent;
    final bool side =
        landscape &&
        !fitsPortrait &&
        sideFits &&
        (!portraitFits ||
            sidePaletteWidth * sidePaletteHeight >=
                portraitExtent * portraitPaletteHeight);
    if (side) {
      return _picker(
        portraitOnly: false,
        paletteWidth: sidePaletteWidth,
        paletteHeight: math.max(sidePaletteHeight, minPaletteExtent),
      );
    }
    final double paletteHeight = math.max(
      portraitPaletteHeight,
      math.min(minPaletteExtent, portraitExtent),
    );
    return _picker(
      portraitOnly: true,
      paletteWidth: portraitExtent,
      paletteHeight: paletteHeight,
    );
  }

  Widget _picker({
    required bool portraitOnly,
    required double paletteWidth,
    required double paletteHeight,
  }) {
    return FushiColorPicker(
      pickerColor: pickerColor,
      onColorChanged: onColorChanged,
      portraitOnly: portraitOnly,
      paletteWidth: paletteWidth,
      paletteHeight: paletteHeight,
      enableAlpha: enableAlpha,
    );
  }
}
