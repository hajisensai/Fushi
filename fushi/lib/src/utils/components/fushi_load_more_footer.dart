// 分页列表的页尾：加载更多 / 加载中 / 失败重试 / 到底，几种状态一样高。
//
// 状态、等待时长与切换手感对齐 mochi-compose（Apache-2.0，
// https://github.com/feice11/mochi-compose）的 list/MochiLoadMore.kt。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

enum FushiLoadMoreStatus {
  /// 还有下一页，等用户点或等滚到底。
  idle,
  loading,

  /// 上一次没拿到；已有内容保留，给「重试」。
  failed,

  /// 没有更多。
  end;

  /// 页面各自存的几个 bool 换成一个状态。[failed] 压过 [loading]：重试时调用方会先
  /// 清掉失败标记。三个都必填：漏传 [failed] 的页面失败后没有任何提示（BUG-6886）。
  static FushiLoadMoreStatus of({
    required bool hasMore,
    required bool loading,
    required bool failed,
  }) => failed
      ? FushiLoadMoreStatus.failed
      : loading
      ? FushiLoadMoreStatus.loading
      : hasMore
      ? FushiLoadMoreStatus.idle
      : FushiLoadMoreStatus.end;
}

/// 分页列表的页尾。所有分页列表都用它，不再各写一份转圈和重试。
///
/// 自动翻页的列表同样要给出「加载更多」：键盘 / 手柄焦点走到页尾、或内容不满一屏
/// 没有滚动事件时，靠它手动拉下一页。确实不需要按钮的传 [showButton] = false，这时
/// 等 300ms 才转圈，一闪而过的加载不打扰人。转圈一旦出现至少停 500ms。
///
/// 三种设计系统同一份：按钮与转圈本身走各自的分派组件，这里只管排版与切换；墨水屏与
/// 「减弱动态效果」下直接换。
class FushiLoadMoreFooter extends StatefulWidget {
  const FushiLoadMoreFooter({
    required this.status,
    required this.onLoadMore,
    super.key,
    this.showButton = true,
    this.loadText,
    this.failedText,
    this.endText,
    this.buttonKey,
    this.retryKey,
  });

  final FushiLoadMoreStatus status;

  /// 「加载更多」与「重试」都走它。
  final VoidCallback onLoadMore;
  final bool showButton;

  /// null = 通用的「加载更多」。
  final String? loadText;

  /// 失败说明，放在「重试」前面；null = 只有「重试」。
  final String? failedText;

  /// 到底时的一行字；null = 留白。
  final String? endText;
  final Key? buttonKey;
  final Key? retryKey;

  static const Duration loadingDelay = Duration(milliseconds: 300);
  static const Duration loadingHold = Duration(milliseconds: 500);

  @override
  State<FushiLoadMoreFooter> createState() => _FushiLoadMoreFooterState();
}

class _FushiLoadMoreFooterState extends State<FushiLoadMoreFooter>
    with StateResourceScope<FushiLoadMoreFooter> {
  late FushiLoadMoreStatus _shown = widget.status;

  /// 转圈还要停留多久。进入列表时就在加载的不用停。
  Timer? _wait;
  static const Object _waitSlot = 'wait';
  bool _holding = false;

  @override
  void didUpdateWidget(FushiLoadMoreFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status == widget.status) return;
    if (widget.status == FushiLoadMoreStatus.loading) {
      if (_shown == FushiLoadMoreStatus.loading) return;
      // 刚点过按钮的要马上有回应；空白处才等一会儿再转圈。
      if (widget.showButton || _shown == FushiLoadMoreStatus.failed) {
        _showLoading();
      } else {
        _wait?.cancel();
        _wait = ownTimer(
          Timer(FushiLoadMoreFooter.loadingDelay, () {
            if (mounted) setState(_showLoading);
          }),
          slot: _waitSlot,
        );
      }
      return;
    }
    // 停留期内等到点再换，换成那时的状态。
    if (_holding) return;
    _wait?.cancel();
    _shown = widget.status;
  }

  void _showLoading() {
    _wait?.cancel();
    _shown = FushiLoadMoreStatus.loading;
    _holding = true;
    _wait = ownTimer(
      Timer(FushiLoadMoreFooter.loadingHold, () {
        _holding = false;
        if (mounted && _shown != widget.status) {
          setState(() => _shown = widget.status);
        }
      }),
      slot: _waitSlot,
    );
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle text = context.fushiType.bodySmall.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    // 按最高的一种（两行失败说明）留高度，字号放大后各状态仍然一样高。
    final double row = math.max(
      56,
      MediaQuery.textScalerOf(context).scale(text.fontSize ?? 12) *
              (text.height ?? 1.4) *
              2 +
          16,
    );
    return Semantics(
      liveRegion: _shown == FushiLoadMoreStatus.failed,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: row, minWidth: double.infinity),
        child: AnimatedSwitcher(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          reverseDuration: fushiMotionDuration(context, FushiMotion.short),
          transitionBuilder: (Widget child, Animation<double> p) =>
              _BlurSwap(progress: p, child: child),
          layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
            alignment: Alignment.center,
            children: <Widget>[
              // 退场中的一份不再收点击、不再念：状态已经变了。
              for (final Widget old in previous)
                IgnorePointer(
                  key: old.key,
                  child: ExcludeFocus(child: ExcludeSemantics(child: old)),
                ),
              ?current,
            ],
          ),
          child: Padding(
            key: ValueKey<FushiLoadMoreStatus>(_shown),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _content(context, text),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, TextStyle text) {
    switch (_shown) {
      case FushiLoadMoreStatus.idle:
        return widget.showButton
            ? _button(
                widget.loadText ?? t.discovery_load_more,
                widget.buttonKey,
                text,
              )
            : const SizedBox.shrink();
      case FushiLoadMoreStatus.loading:
        return const SizedBox.square(
          dimension: 20,
          child: FushiCircularProgressIndicator(strokeWidth: 2),
        );
      case FushiLoadMoreStatus.failed:
        final String? message = widget.failedText;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (message != null)
              Flexible(
                child: Text(
                  message,
                  style: text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            _button(t.retry, widget.retryKey, text),
          ],
        );
      case FushiLoadMoreStatus.end:
        final String? message = widget.endText;
        return message == null
            ? const SizedBox.shrink()
            : Text(
                message,
                style: text,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              );
    }
  }

  // 与说明文字同一字号，靠颜色和字重区分。
  Widget _button(String label, Key? key, TextStyle text) => FushiTextButton(
    key: key,
    style: TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      minimumSize: const Size(48, 48),
      textStyle: text.copyWith(fontWeight: FontWeight.w600),
    ),
    onPressed: widget.onLoadMore,
    child: Text(label),
  );
}

/// 糊着缩小退场、从略小放大着变清楚进场。静止时不挂任何图层。
class _BlurSwap extends StatelessWidget {
  const _BlurSwap({required this.progress, required this.child});

  final Animation<double> progress;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: progress,
    child: child,
    builder: (BuildContext context, Widget? child) {
      final double p = FushiMotion.standard.transform(
        progress.value.clamp(0.0, 1.0),
      );
      final double blur = 3.5 * (1 - p);
      return Opacity(
        opacity: p,
        child: Transform.scale(
          scale: 0.96 + 0.04 * p,
          child: ImageFiltered(
            enabled: blur > 0.05,
            imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: child,
          ),
        ),
      );
    },
  );
}
