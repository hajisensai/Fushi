import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 宿主本地状态没读出来（[OnlineSourceHost.loadError] 非 null）时代替仓库 /
/// 扩展 / 已装源列表的错误态，带「重试」。
///
/// 读失败时列表是空占位：画成「还没有仓库 / 源」会引用户去重新添加，而添加必然
/// 被拒。扩展目录、仓库页、已装源段共用这一处（以前只有 LNReader 的页面认这个
/// 状态，BUG-5042 那类「有的入口看、有的不看」由此收口）。
///
/// 与设计系统无关：内容层组合（[FushiPlaceholderMessage] + [FushiFilledButton]
/// 各自已分 M3E / Cupertino 两套）。
class OnlineHostLoadErrorNotice extends StatefulWidget {
  const OnlineHostLoadErrorNotice({required this.host, super.key});

  final OnlineSourceHost<Object?, Object?> host;

  @override
  State<OnlineHostLoadErrorNotice> createState() =>
      _OnlineHostLoadErrorNoticeState();
}

class _OnlineHostLoadErrorNoticeState extends State<OnlineHostLoadErrorNotice> {
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    try {
      // 不抛：失败照旧记在 loadError 并通知监听者，本组件随宿主重建。
      await widget.host.initialise();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) => FushiPlaceholderMessage(
    key: const ValueKey<String>('online-host-load-failed'),
    icon: FushiIcons.error,
    tone: FushiPlaceholderTone.error,
    message: t.novel_sources_state_load_failed,
    action: FushiFilledButton.icon(
      onPressed: _retrying ? null : () => unawaited(_retry()),
      icon: const FushiIcon(FushiIcons.refresh),
      label: Text(t.retry),
    ),
  );
}
