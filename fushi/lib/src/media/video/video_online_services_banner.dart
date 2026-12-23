import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/video_online_services_preferences.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// One reminder shared by the video library's home, series and all sections.
class VideoOnlineServicesBanner extends StatefulWidget {
  const VideoOnlineServicesBanner({
    super.key,
    required this.preferences,
    required this.onRegister,
    required this.onOpenSettings,
  });

  final PreferencesRepository preferences;
  final Future<void> Function() onRegister;
  final Future<void> Function() onOpenSettings;

  @override
  State<VideoOnlineServicesBanner> createState() =>
      _VideoOnlineServicesBannerState();
}

class _VideoOnlineServicesBannerState extends State<VideoOnlineServicesBanner>
    with StateResourceScope<VideoOnlineServicesBanner> {
  @override
  void initState() {
    super.initState();
    listenTo(widget.preferences, _preferencesChanged, slot: #preferences);
  }

  @override
  void didUpdateWidget(covariant VideoOnlineServicesBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preferences != widget.preferences) {
      listenTo(widget.preferences, _preferencesChanged, slot: #preferences);
    }
  }

  /// 上次 build 时提醒是否显示：横幅只画这一件事，别的偏好变化不重建。
  bool _shown = false;

  void _preferencesChanged() {
    if (mounted &&
        shouldShowVideoOnlineServicesReminder(widget.preferences) != _shown) {
      setState(() {});
    }
  }

  Future<void> _dismiss() async {
    await dismissVideoOnlineServicesReminder(widget.preferences);
    if (mounted) setState(() {});
  }

  Future<void> _openSettings() async {
    await widget.onOpenSettings();
    if (mounted) setState(() {});
  }

  Future<void> _openOverview() async {
    await widget.onRegister();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    _shown = readWithoutSubscribing(
      '自己听偏好：_preferencesChanged 重算同一个判据，变了就重建',
      () => shouldShowVideoOnlineServicesReminder(widget.preferences),
    );
    if (!_shown) {
      return const SizedBox.shrink();
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      // 放在页头工具区的列里（不带页面左右边距），自己对齐页面内容边距。
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        0,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiInlineNotice(
        title: t.video_online_services_setup_title,
        message: t.video_online_services_setup_description,
        actions: <Widget>[
          FushiTextButton.icon(
            onPressed: _openOverview,
            icon: const FushiIcon(Icons.info_outline),
            label: Text(t.video_online_services_setup_register),
          ),
          FushiFilledButton.tonal(
            onPressed: _openSettings,
            child: Text(t.video_online_services_setup_settings),
          ),
          FushiTextButton(
            onPressed: _dismiss,
            child: Text(t.video_online_services_setup_dismiss),
          ),
        ],
      ),
    );
  }
}
