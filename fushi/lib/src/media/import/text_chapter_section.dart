import 'dart:async';
import 'dart:io';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/import_dialog_blocks.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_row_scroll_box.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_audio/fushi_audio_core.dart' show readTextWithEncoding;
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_preview.dart';
import 'package:material_ui/material_ui.dart';

/// 认标题（[previewTextHeadings] 的形状）；测试注入假的。
typedef TextHeadingPreview =
    Future<List<TextHeading>> Function(
      String content, {
      required TextChapterRule rule,
    });

/// 选了 TXT 之后「会切成哪些章」的预览：收起时一行「章节」+ 找到几章（或哪里不对），
/// 展开后能换标题写法 / 自己写正则，下面是认出来的章名。
///
/// 预览与导入走同一个识别函数，看到的就是导入后的目录。
///
/// 设计系统：外壳是导入对话框的表单色块 [ImportSectionBlock]，控件是自适应件（M3E /
/// Apple 两套由它们出），章名列表是纯内容层。
class TextChapterSection extends StatefulWidget {
  const TextChapterSection({
    required this.path,
    required this.onRuleChanged,
    this.initialRule = TextChapterRule.automatic,
    this.enabled = true,
    this.preview = previewTextHeadings,
    super.key,
  });

  /// 选中的 TXT。
  final String path;

  /// 用户还没动过写法时选中的那种：恢复正文丢了的书时是它存着的写法，其余为自动。
  /// 用户改选之后它再变也不跟。
  final TextChapterRule initialRule;

  /// 导入该用的写法（起手就是自动时不报，那是调用方的默认）；null = 自定义正则还不能用
  /// （没写 / 写错 / 太慢 / 还没验完）。换文件时回到 [initialRule]。
  final ValueChanged<TextChapterRule?> onRuleChanged;
  final bool enabled;
  final TextHeadingPreview preview;

  /// 停止输入多久后才拿正则去试。
  static const Duration patternDebounce = Duration(milliseconds: 400);

  @override
  State<TextChapterSection> createState() => _TextChapterSectionState();
}

enum _PreviewProblem { unreadable, invalidPattern, slowPattern, failed }

class _TextChapterSectionState extends State<TextChapterSection> {
  final TextEditingController _pattern = TextEditingController();
  Timer? _debounce;
  TextChapterFormat _format = TextChapterFormat.automatic;
  Future<String>? _content;
  List<TextHeading>? _headings;
  _PreviewProblem? _problem;
  bool _expanded = false;

  /// 用户动过写法（[TextChapterSection.initialRule] 不再起作用）。
  bool _chosen = false;

  /// 每次重新识别加一；晚到的旧结果据此丢弃。
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialRule == TextChapterRule.automatic) {
      unawaited(_detect(TextChapterRule.automatic));
    } else {
      _adoptInitialRule();
    }
  }

  @override
  void didUpdateWidget(TextChapterSection old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _content = null;
      _chosen = false;
    } else if (_chosen || old.initialRule == widget.initialRule) {
      return;
    }
    _debounce?.cancel();
    _adoptInitialRule();
  }

  void _adoptInitialRule() {
    final TextChapterRule rule = widget.initialRule;
    _format = rule.format;
    if (rule.format == TextChapterFormat.custom) {
      _pattern.text = rule.pattern;
      _tryCustom(rule);
      return;
    }
    widget.onRuleChanged(rule);
    unawaited(_detect(rule));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _pattern.dispose();
    super.dispose();
  }

  void _selectFormat(TextChapterFormat format) {
    if (!widget.enabled || format == _format) return;
    _debounce?.cancel();
    _chosen = true;
    _format = format;
    if (format == TextChapterFormat.custom) {
      _applyPattern();
      return;
    }
    final TextChapterRule rule = TextChapterRule(format);
    widget.onRuleChanged(rule);
    unawaited(_detect(rule));
  }

  void _onPatternChanged(String _) {
    if (!widget.enabled) return;
    _chosen = true;
    widget.onRuleChanged(null);
    _debounce?.cancel();
    _debounce = Timer(TextChapterSection.patternDebounce, _applyPattern);
  }

  void _applyPattern() {
    if (!widget.enabled) return;
    _debounce?.cancel();
    final String pattern = _pattern.text;
    if (pattern.isEmpty) {
      widget.onRuleChanged(null);
      setState(() {
        _generation++;
        _headings = const <TextHeading>[];
        _problem = null;
      });
      return;
    }
    _tryCustom(TextChapterRule.custom(pattern));
  }

  /// 自定义正则先试过一遍才交给导入：写错的、停不下来的都到不了转换那一步。
  void _tryCustom(TextChapterRule rule) {
    widget.onRuleChanged(null);
    unawaited(
      _detect(rule).then((bool usable) {
        if (usable) widget.onRuleChanged(rule);
      }),
    );
  }

  /// 按 [rule] 识别并更新列表；返回这次的结果是否可用（没有被更新的一次取代）。
  Future<bool> _detect(TextChapterRule rule) async {
    final int generation = ++_generation;
    if (mounted) {
      setState(() {
        _headings = null;
        _problem = null;
      });
    }
    List<TextHeading>? headings;
    // 没走到结果就出去的（解码要用的原生库加载不了，照样上抛）也要落到「识别出错」，不能停在
    // 「正在识别」。
    _PreviewProblem? problem = _PreviewProblem.failed;
    try {
      final String content = await (_content ??= readTextWithEncoding(
        File(widget.path),
      ));
      (headings, problem) = await _headingsOf(content, rule);
    } on FormatException {
      problem = _PreviewProblem.unreadable;
    } on FileSystemException catch (e, stack) {
      // 只认读文件自己的失败：解码要用的原生库加载不了不当成「文件读不了」。
      ErrorLogService.instance.log('TextChapterSection.detect', e, stack);
      problem = _PreviewProblem.unreadable;
    } finally {
      // 正文可能没读出来，下次换写法时重读。
      if (problem == _PreviewProblem.failed) _content = null;
      if (mounted && generation == _generation) {
        setState(() {
          _headings = headings;
          _problem = problem;
        });
      }
    }
    return mounted && generation == _generation && problem == null;
  }

  Future<(List<TextHeading>?, _PreviewProblem?)> _headingsOf(
    String content,
    TextChapterRule rule,
  ) async {
    final bool custom = rule.format == TextChapterFormat.custom;
    try {
      return (await widget.preview(content, rule: rule), null);
    } on FormatException {
      return (
        null,
        custom ? _PreviewProblem.invalidPattern : _PreviewProblem.unreadable,
      );
    } on TimeoutException {
      return (
        null,
        custom ? _PreviewProblem.slowPattern : _PreviewProblem.unreadable,
      );
    } catch (e, stack) {
      // 识别本身出错，不是文件的问题：记进错误日志，界面说明失败。
      ErrorLogService.instance.log('TextChapterSection.detect', e, stack);
      return (null, _PreviewProblem.failed);
    }
  }

  String _formatLabel(TextChapterFormat format) => switch (format) {
    TextChapterFormat.automatic => t.book_import_chapters_format_auto,
    TextChapterFormat.counted => t.book_import_chapters_format_counted,
    TextChapterFormat.numberedTitle => t.book_import_chapters_format_numbered,
    TextChapterFormat.numberOnly => t.book_import_chapters_format_number,
    TextChapterFormat.symbol => t.book_import_chapters_format_symbol,
    TextChapterFormat.custom => t.book_import_chapters_format_custom,
    TextChapterFormat.none => t.book_import_chapters_format_none,
  };

  @override
  Widget build(BuildContext context) {
    final FushiMotionScheme motion = context.fushiMotion;
    final List<TextHeading>? headings = _headings;
    final bool custom = _format == TextChapterFormat.custom;
    final String? patternError = switch (_problem) {
      _PreviewProblem.invalidPattern => t.book_import_chapters_pattern_invalid,
      _PreviewProblem.slowPattern => t.book_import_chapters_pattern_slow,
      _PreviewProblem.unreadable || _PreviewProblem.failed || null => null,
    };
    final String summary = switch (_problem) {
      _PreviewProblem.unreadable => t.book_import_chapters_unreadable,
      _PreviewProblem.failed => t.book_import_chapters_failed,
      _ when patternError != null => patternError,
      _ when headings == null => t.book_import_chapters_loading,
      _ when custom && _pattern.text.isEmpty =>
        t.book_import_chapters_pattern_needed,
      _ when headings.isEmpty => t.book_import_chapters_none,
      _ => t.book_import_chapters_count(count: headings.length),
    };
    return ImportSectionBlock(
      key: const ValueKey<String>('text-chapter-section'),
      tone: ImportTone.coral,
      moreExpanded: _expanded,
      moreFields: <Widget>[
        AdaptiveSettingsPickerRow<TextChapterFormat>(
          title: t.book_import_chapters_format,
          controlBelow: true,
          options: <AdaptiveSettingsPickerOption<TextChapterFormat>>[
            for (final TextChapterFormat format in TextChapterFormat.values)
              AdaptiveSettingsPickerOption<TextChapterFormat>(
                value: format,
                label: _formatLabel(format),
              ),
          ],
          selected: _format,
          onChanged: _selectFormat,
        ),
        if (custom)
          FushiTextField(
            key: const ValueKey<String>('text-chapter-pattern'),
            controller: _pattern,
            enabled: widget.enabled,
            autocorrect: false,
            labelText: t.book_import_chapters_pattern,
            hintText: r'^第.+章',
            helperText: t.book_import_chapters_pattern_hint,
            errorText: patternError,
            onChanged: _onPatternChanged,
            onSubmitted: (String _) => _applyPattern(),
          ),
        if (headings != null && headings.isNotEmpty)
          _headingList(context, FushiDesignTokens.of(context), headings),
      ],
      children: <Widget>[
        Semantics(
          expanded: _expanded,
          child: AdaptiveSettingsRow(
            title: t.book_import_chapters_title,
            subtitle: summary,
            // 左右内边距由表单色块出，与下面的字段行、章名对齐。
            horizontalPadding: 0,
            onTap: () => setState(() => _expanded = !_expanded),
            trailing: AnimatedRotation(
              turns: _expanded ? 0.5 : 0,
              duration: motion.spatialFast.duration,
              curve: motion.spatialFast.curve,
              child: const FushiIcon(FushiIcons.expandMore, size: 20),
            ),
          ),
        ),
      ],
    );
  }

  Widget _headingList(
    BuildContext context,
    FushiDesignTokens tokens,
    List<TextHeading> headings,
  ) {
    final TextStyle style = tokens.type.listSubtitle.copyWith(
      color: tokens.type.listTitle.color,
    );
    final double rowExtent =
        MediaQuery.textScalerOf(context).scale(style.fontSize ?? 14) *
            (style.height ?? 1.4) +
        12;
    final bool hasVolumes = headings.any(
      (TextHeading h) => h.level == TextHeadingLevel.volume,
    );
    return FushiRowScrollBox(
      semanticsLabel: t.book_import_chapters_title,
      rowExtent: rowExtent,
      rowCount: headings.length,
      builder: (ScrollController controller) => ListView.builder(
        controller: controller,
        primary: false,
        padding: EdgeInsets.zero,
        itemExtent: rowExtent,
        itemCount: headings.length,
        itemBuilder: (BuildContext context, int index) {
          final TextHeading heading = headings[index];
          final bool volume = heading.level == TextHeadingLevel.volume;
          return Padding(
            padding: EdgeInsetsDirectional.only(
              start: hasVolumes && !volume ? tokens.spacing.rowHorizontal : 0,
              end: tokens.spacing.rowHorizontal,
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                heading.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: volume
                    ? style.copyWith(fontWeight: FontWeight.w700)
                    : style,
              ),
            ),
          );
        },
      ),
    );
  }
}
