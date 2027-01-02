import 'dart:async';

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart' show srsCardCssColor;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/src/webview/webview_new_window.dart';
import 'package:fushi/src/webview/webview_pointer_scroll_interceptor.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

/// Anki 字段值的两种看法：渲染后的预览（默认）/ 原始 HTML 源码。
enum AnkiFieldViewMode { preview, source }

/// 测试开关：false 时预览退化成去标签纯文本（单测环境没有 WebView 平台视图）。
@visibleForTesting
bool ankiFieldPreviewUsesWebView = true;

/// 折叠态的最大高度（预览）与最大行数（源码 / 纯文本）。
const double kAnkiFieldCollapsedHeight = 220;
const int kAnkiFieldCollapsedLines = 8;

/// 字段值预览页的 HTML 文档：与制卡 / 复习卡面同一条路径——把字段 HTML 原样放进
/// WebView 渲染，所以 yomitan 释义的样式、`<ul>`、`<ruby>` 都按浏览器规则出来；
/// 页面禁脚本（CSP）、禁外链请求，只放行 `data:` / 内联样式。正文色取宿主主题的
/// [foreground]（通常 `colorScheme.onSurface`），不另立色值。
String buildAnkiFieldPreviewHtml(String value, {required Color foreground}) {
  final String fg = srsCardCssColor(foreground);
  return '<!doctype html><html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<meta http-equiv="Content-Security-Policy" '
      'content="default-src \'none\'; style-src \'unsafe-inline\'; '
      'img-src data:; font-src data:;">'
      '<style>html,body{margin:0;padding:0;background:transparent;'
      'color:$fg;font:14px/1.5 sans-serif;word-break:break-word;}'
      'body{padding:4px 0;}img{max-width:100%;height:auto;}'
      '</style></head><body>$value</body></html>';
}

/// 一个字段值：默认渲染预览，可切源码；内容过长时折叠、可展开。
///
/// 与设计系统无关：只是布局 + 文本 / WebView 内容层，控件（展开按钮）走公共
/// [FushiTextButton]。
class AnkiFieldValueView extends StatefulWidget {
  const AnkiFieldValueView({
    super.key,
    required this.label,
    required this.value,
    required this.mode,
  });

  final String label;
  final String value;
  final AnkiFieldViewMode mode;

  @override
  State<AnkiFieldValueView> createState() => _AnkiFieldValueViewState();
}

class _AnkiFieldValueViewState extends State<AnkiFieldValueView> {
  bool _expanded = false;

  /// renderer 死亡的统一处置：预览只是一份静态文档，没有易失状态要抢救，重建后
  /// `initialData` 原样重载、`onLoadStop` 重新量高即可。
  late final WebViewDeathGuard _deathGuard = WebViewDeathGuard(
    surface: 'anki-field-value-preview',
    afterRebuild: () {
      if (mounted) setState(() {});
    },
  );

  /// WebView 报回的内容高度；null = 还没量到。
  double? _contentHeight;

  bool get _webPreview =>
      widget.mode == AnkiFieldViewMode.preview && ankiFieldPreviewUsesWebView;

  bool get _collapsible {
    if (_webPreview) {
      return (_contentHeight ?? 0) > kAnkiFieldCollapsedHeight;
    }
    return widget.value.length > 240 ||
        '\n'.allMatches(widget.value).length >= kAnkiFieldCollapsedLines;
  }

  @override
  void didUpdateWidget(AnkiFieldValueView old) {
    super.didUpdateWidget(old);
    if (old.mode != widget.mode || old.value != widget.value) {
      _contentHeight = null;
    }
  }

  Widget _buildBody(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    if (_webPreview) {
      final double height = _contentHeight == null
          ? kAnkiFieldCollapsedHeight / 2
          : (_expanded || _contentHeight! <= kAnkiFieldCollapsedHeight
                ? _contentHeight!
                : kAnkiFieldCollapsedHeight);
      return SizedBox(
        height: height,
        // 这块高度跟内容走、折叠时靠「展开」看全，自己不滚：滚轮留给外层列表，否则
        // WebView 先认领，鼠标停在预览上整页就滚不动。
        child: WebViewPointerScrollInterceptScope(
          onPointerScroll: (PointerScrollEvent event) => true,
          child: KeyedSubtree(
            key: _deathGuard.rebuildKey,
            child: InAppWebView(
              key: ValueKey<String>('anki-field-web-${widget.label}'),
              initialData: InAppWebViewInitialData(
                data: buildAnkiFieldPreviewHtml(
                  widget.value,
                  foreground: theme.colorScheme.onSurface,
                ),
                mimeType: 'text/html',
                encoding: 'utf-8',
              ),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                supportZoom: false,
                disableContextMenu: true,
                transparentBackground: true,
                horizontalScrollBarEnabled: false,
              ),
              shouldOverrideUrlLoading: (_, NavigationAction action) async {
                // 预览只显示，不跳转（about:blank / data 初始加载放行）。
                final String scheme = action.request.url?.scheme ?? '';
                return scheme == 'about' || scheme == 'data'
                    ? NavigationActionPolicy.ALLOW
                    : NavigationActionPolicy.CANCEL;
              },
              // 字段 HTML 来自导入的牌组（不可信）： 不可信内容不开新窗口（BUG-6140 同类；不开窗的应答只经 declineWebViewNewWindow，BUG-5963）。
              onCreateWindow:
                  (
                    InAppWebViewController controller,
                    CreateWindowAction action,
                  ) => declineWebViewNewWindow(controller, action),
              onLoadStop: (InAppWebViewController controller, _) async {
                final Object? h = await controller.evaluateJavascript(
                  source: 'document.documentElement.scrollHeight',
                );
                if (!mounted || h is! num) return;
                setState(() => _contentHeight = h.toDouble());
              },
              onWebContentProcessDidTerminate: (InAppWebViewController _) =>
                  unawaited(_deathGuard.handleWebContentTerminated()),
              onRenderProcessGone:
                  (InAppWebViewController _, RenderProcessGoneDetail detail) =>
                      unawaited(
                        _deathGuard.handleDeath(
                          didCrash: detail.didCrash,
                          rendererPriorityAtExit: detail.rendererPriorityAtExit,
                        ),
                      ),
            ),
          ),
        ),
      );
    }
    final bool source = widget.mode == AnkiFieldViewMode.source;
    final String text = source
        ? widget.value
        : BaseAnkiRepository.previewFromFieldValue(
            widget.value,
            maxLen: widget.value.length + 1,
          );
    return FushiSelectableText(
      text.isEmpty ? widget.value : text,
      maxLines: _expanded || !_collapsible ? null : kAnkiFieldCollapsedLines,
      style: source
          ? theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')
          : theme.textTheme.bodyMedium,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          widget.label,
          style: context.fushiType.labelMediumEmphasized.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 2),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: _buildBody(context),
        ),
        if (_collapsible)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FushiTextButton(
              key: ValueKey<String>('anki-field-more-${widget.label}'),
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(
                _expanded
                    ? t.card_source_review_field_collapse
                    : t.card_source_review_field_expand,
              ),
            ),
          ),
      ],
    );
  }
}
