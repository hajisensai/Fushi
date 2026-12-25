/// 来源失败的两种说法：部分失败的提示条、全部失败的整页提示。视频 / 书 / 漫画 / 游戏共用。
///
/// 与设计系统无关：外观在 [FushiInlineNotice] / [FushiPlaceholderMessage] 里。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_widgets.dart'
    show discoveryProviderWarningMessage;
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/media/external_provider.dart';

/// 部分来源失败：别的来源的结果照常列着，这里点名是谁、给重试。撞限流时说「等一会
/// 儿」，没配置 / 没授权时说「不可用」，都不说「连不上」（BUG-2430）。[displayNameFor] 印展示名而不是接线 id。
class DiscoveryFailureNotice extends StatelessWidget {
  const DiscoveryFailureNotice({
    required this.failures,
    required this.displayNameFor,
    required this.onRetry,
    super.key,
  });

  final List<ExternalProviderFailure> failures;
  final String Function(String providerId) displayNameFor;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    // 网络之外的原因（限流、没配置 / 没授权）说「连不上」是错的：点名 + 说清性质。
    final bool offline = failures.any(
      (ExternalProviderFailure f) => switch (f.kind) {
        ExternalProviderFailureKind.rateLimited ||
        ExternalProviderFailureKind.quotaExceeded ||
        ExternalProviderFailureKind.unavailable ||
        ExternalProviderFailureKind.unauthorized ||
        ExternalProviderFailureKind.forbidden ||
        ExternalProviderFailureKind.unsupported => false,
        _ => true,
      },
    );
    final String names = <String>{
      for (final ExternalProviderFailure f in failures)
        displayNameFor(f.providerId),
    }.join(' · ');
    return FushiInlineNotice(
      severity: FushiNoticeSeverity.warning,
      icon: FushiIcons.cloudOff,
      title: offline ? null : names,
      message: offline
          ? t.discovery_source_failed_notice(source: names)
          : discoveryProviderWarningMessage(failures),
      actions: <Widget>[
        FushiTextButton(
          key: const ValueKey<String>('discovery_warning_retry'),
          onPressed: onRetry,
          child: Text(t.retry),
        ),
      ],
    );
  }
}

/// 一个来源都没连上：说清楚是几个、多半是什么原因，一次全部重试。
class DiscoveryAllSourcesFailed extends StatelessWidget {
  const DiscoveryAllSourcesFailed({
    required this.names,
    required this.onRetry,
    required this.retryKey,
    super.key,
  });

  /// 连不上的来源的展示名。
  final Set<String> names;
  final VoidCallback onRetry;
  final Key retryKey;

  @override
  Widget build(BuildContext context) {
    final bool single = names.length == 1;
    return FushiPlaceholderMessage(
      icon: FushiIcons.cloudOff,
      tone: FushiPlaceholderTone.error,
      message: single
          ? t.discovery_source_failed(source: names.single)
          : t.discovery_sources_failed(n: names.length),
      detail: single
          ? t.discovery_sources_failed_hint
          : '${t.discovery_sources_failed_hint}\n${names.join(' · ')}',
      action: FushiFilledButton.icon(
        key: retryKey,
        onPressed: onRetry,
        icon: const FushiIcon(FushiIcons.refresh),
        label: Text(single ? t.retry : t.web_video_mine_queue_retry_all),
      ),
    );
  }
}
