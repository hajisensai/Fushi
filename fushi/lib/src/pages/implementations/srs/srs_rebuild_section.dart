/// 「同步与历史」里的安全重建一组（拍板 pr5320-ask2）：开始 / 接着做 / 丢掉，进度与取消，挡住切换的位置与原因，没带过去的媒体，
/// 别的设备重建好的库，换回保留的旧库。删除保留的旧库在 设置 › 存储（`srs_kept_libraries.dart`）。
library;

import 'dart:async';

import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_rebuild_manifest.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_kept_libraries.dart';
import 'package:fushi/src/srs/srs_rebuild_app.dart';
import 'package:fushi/src/srs/srs_run_logged.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 缺原文的媒体最多列出几个名字。
const int kSrsRebuildMissingNamesShown = 10;

class SrsRebuildSection extends StatelessWidget {
  const SrsRebuildSection({
    required this.controller,
    required this.state,
    required this.onStateChanged,
    required this.locationTitle,
    super.key,
  });

  final SrsRebuildController controller;

  /// 当前复习库的重建状态（`srsRebuildStateProvider`，由页面读：本文件不依赖 AppModel 一侧）；没读到 = null。
  final SrsRebuildState? state;

  /// [state] 过时了，请页面重读。
  final VoidCallback onStateChanged;

  /// 位置身份 → 人读名（同步通道；文件夹的名字随位置自带）。
  final String Function(String locationId) locationTitle;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (BuildContext context, Widget? _) {
      final SrsRebuildState? state = this.state;
      final SrsRebuildJob job = controller.service.job;
      final SrsRebuildManifest? found = controller.service.found;
      final List<SrsRetainedLibrary> back = <SrsRetainedLibrary>[
        for (final SrsRetainedLibrary r
            in state?.retained ?? const <SrsRetainedLibrary>[])
          if (r.revertable) r,
      ];
      // 写动作只对界面上这份库做。
      final SrsRebuildTarget? at = state?.target;
      final bool unfinished = !job.running && state?.stagingUid != null;
      return FushiAnimatedSize(
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            AdaptiveSettingsSection(
              title: t.srs_rebuild_title,
              children: <Widget>[
                if (job.running)
                  _Progress(
                    job: job,
                    locationTitle: _titleOf,
                    onCancel: at == null
                        ? null
                        : () => srsRunLogged(
                            'SrsRebuild.cancel',
                            () => controller.cancel(at),
                          ),
                  )
                else if (at != null)
                  AdaptiveSettingsNavigationRow(
                    key: const ValueKey<String>('srs_rebuild_start'),
                    title: unfinished
                        ? t.srs_rebuild_resume
                        : t.srs_rebuild_action,
                    subtitle: unfinished
                        ? t.srs_rebuild_resume_hint
                        : t.srs_rebuild_hint,
                    icon: FushiIcons.verified,
                    showIcon: true,
                    onTap: () => srsRunLogged(
                      'SrsRebuild.start',
                      () => _start(context, at, ask: !unfinished),
                    ),
                  ),
                if (unfinished && at != null)
                  AdaptiveSettingsNavigationRow(
                    key: const ValueKey<String>('srs_rebuild_drop'),
                    title: t.srs_rebuild_drop,
                    icon: FushiIcons.delete,
                    showIcon: true,
                    onTap: () => srsRunLogged('SrsRebuild.drop', () async {
                      await controller.cancel(at);
                      onStateChanged();
                    }),
                  ),
                if (found != null && !job.running)
                  AdaptiveSettingsRow(
                    key: const ValueKey<String>('srs_rebuild_found'),
                    title: controller.service.review == null
                        ? t.srs_rebuild_found_title
                        : t.srs_rebuild_review_title,
                    subtitle: srsRebuildFoundText(found),
                    subtitleMaxLines: 4,
                    icon: FushiIcons.cloudSync,
                    showIcon: true,
                    onTap: () => srsRunLogged(
                      'SrsRebuild.follow',
                      () => controller.resumeFollow(context),
                    ),
                  ),
                if (state?.review case final String review
                    when !job.running && at != null) ...<Widget>[
                  AdaptiveSettingsRow(
                    key: const ValueKey<String>('srs_rebuild_pending_clear'),
                    title: t.srs_rebuild_pending_title,
                    subtitle:
                        '${t.srs_rebuild_pending_status(count: state!.pending)}'
                        ' · ${t.srs_rebuild_pending_hint}',
                    subtitleMaxLines: 4,
                    icon: FushiIcons.deleteSweep,
                    showIcon: true,
                    onTap: () => srsRunLogged(
                      'SrsRebuild.clearPending',
                      () => confirmAndClearSrsPending(context, controller, at),
                    ),
                  ),
                  AdaptiveSettingsRow(
                    key: const ValueKey<String>('srs_rebuild_pending_keep'),
                    title: t.srs_rebuild_pending_keep,
                    subtitle: t.srs_rebuild_pending_keep_hint,
                    subtitleMaxLines: 3,
                    icon: FushiIcons.verified,
                    showIcon: true,
                    onTap: () => srsRunLogged(
                      'SrsRebuild.keepPending',
                      () => keepSrsPending(controller, at, review),
                    ),
                  ),
                ],
                if (!job.running && at != null)
                  for (final SrsRetainedLibrary r in back)
                    AdaptiveSettingsRow(
                      key: ValueKey<String>('srs_rebuild_back_${r.collection}'),
                      title: t.srs_rebuild_revert,
                      subtitle: srsKeptLibraryText(context, r),
                      subtitleMaxLines: 3,
                      icon: FushiIcons.restoreBackup,
                      showIcon: true,
                      onTap: () => srsRunLogged(
                        'SrsRebuild.revert',
                        () => confirmAndRevertSrsLibrary(
                          context,
                          controller,
                          at,
                          r,
                        ),
                      ),
                    ),
              ],
            ),
            for (final Widget w in _result(job)) w,
          ],
        ),
      );
    },
  );

  String _titleOf(SrsRebuildLocation l) =>
      l.title.isNotEmpty ? l.title : locationTitle(l.id);

  /// 上一次的结果里要用户看的：哪些位置挡着、哪些媒体没带过去。
  List<Widget> _result(SrsRebuildJob job) => switch (job.end) {
    SrsRebuildEnded(
      outcome: SrsRebuildWaiting(:final List<SrsRebuildBlocked> blocked),
    ) =>
      <Widget>[
        FushiInlineNotice(
          key: const ValueKey<String>('srs_rebuild_blocked'),
          severity: FushiNoticeSeverity.warning,
          title: t.srs_rebuild_blocked_title,
          message: <String>[
            for (final SrsRebuildBlocked b in blocked)
              '${_titleOf(b.location)}: ${srsRebuildBlockText(b.reason)}',
            t.srs_rebuild_blocked_hint,
          ].join('\n'),
        ),
      ],
    SrsRebuildEnded(
      outcome: SrsRebuildSwitched(:final List<String> missingMedia),
    )
        when missingMedia.isNotEmpty =>
      <Widget>[
        FushiInlineNotice(
          key: const ValueKey<String>('srs_rebuild_missing_media'),
          severity: FushiNoticeSeverity.warning,
          message:
              '${t.srs_rebuild_missing_media(count: missingMedia.length)}\n'
              '${missingMedia.take(kSrsRebuildMissingNamesShown).join(', ')}'
              '${missingMedia.length > kSrsRebuildMissingNamesShown ? ', …' : ''}',
        ),
      ],
    _ => const <Widget>[],
  };

  Future<void> _start(
    BuildContext context,
    SrsRebuildTarget at, {
    required bool ask,
  }) async {
    if (ask &&
        !await showFushiConfirmDialog(
          context: context,
          title: t.srs_rebuild_title,
          message: t.srs_rebuild_confirm_body,
          confirmLabel: t.srs_rebuild_action,
          icon: FushiIcons.verified,
        )) {
      return;
    }
    await controller.start(at);
  }
}

/// 在跑的那一次：哪一步、在哪个位置、做了多少，能取消。
class _Progress extends StatelessWidget {
  const _Progress({
    required this.job,
    required this.locationTitle,
    required this.onCancel,
  });

  final SrsRebuildJob job;
  final String Function(SrsRebuildLocation location) locationTitle;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final SrsRebuildProgress? p = job.progress;
    final SrsRebuildLocation? at = p?.location;
    final int total = p?.total ?? 0;
    return Column(
      key: const ValueKey<String>('srs_rebuild_progress'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsRow(
          title: job.cancelling
              ? t.srs_rebuild_cancelling
              : srsRebuildStepText(p),
          subtitle: <String>[
            if (at != null) locationTitle(at),
            if (total > 0) '${p!.done} / $total',
            t.srs_rebuild_running_hint,
          ].join(' · '),
          subtitleMaxLines: 4,
          icon: FushiIcons.cloudSync,
          showIcon: true,
          animateSubtitle: true,
          trailing: FushiIconButton(
            key: const ValueKey<String>('srs_rebuild_cancel'),
            icon: FushiIcons.close,
            tooltip: t.srs_rebuild_cancel,
            enabled: !job.cancelling && onCancel != null,
            onTap: onCancel ?? () {},
          ),
        ),
        FushiLinearProgressIndicator(
          value: total > 0 ? p!.done / total : null,
          semanticsLabel: srsRebuildStepText(p),
        ),
      ],
    );
  }
}
