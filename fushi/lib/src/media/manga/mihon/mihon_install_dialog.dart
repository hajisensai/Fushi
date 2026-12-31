import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart'
    show onlineSourceLanguageSummary;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 安装确认框里用户选了什么。
enum MihonInstallDecision {
  /// 看过指纹，装。
  install,

  /// 先试用；看完还会再弹一次本框。
  preview,
}

/// 安装 / 更新一个扩展之前的确认（2026-12-25 重设计，板 s7）：来自哪个仓库、版本、几个
/// 来源、签名指纹。**每次都弹**，与签名是否已信任无关——已信任只换说明文字。
///
/// 返回 null = 取消。[canPreview] = 能先试用（没装过、且来自仓库）。
Future<MihonInstallDecision?> showMihonInstallDialog(
  BuildContext context, {
  required MihonInstallProposal proposal,
  required bool canPreview,
  String? storeName,
}) => showAppDialog<MihonInstallDecision>(
  context: context,
  builder: (BuildContext context) => _MihonInstallDialog(
    proposal: proposal,
    canPreview: canPreview,
    storeName: storeName,
  ),
);

/// 与设计系统无关：对话框、按钮各自分外观，这里只排版。
class _MihonInstallDialog extends StatelessWidget {
  const _MihonInstallDialog({
    required this.proposal,
    required this.canPreview,
    required this.storeName,
  });

  final MihonInstallProposal proposal;
  final bool canPreview;
  final String? storeName;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final MihonExtensionInspection inspection = proposal.inspection;
    final bool update = proposal.current != null;
    final List<MihonAvailableSource> sources =
        proposal.expected?.sources ?? const <MihonAvailableSource>[];
    final TextStyle sub = context.fushiType.bodyMedium.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final String meta = <String>[
      storeName ?? t.mihon_install_from_file,
      inspection.versionName,
      if (sources.isNotEmpty)
        '${onlineSourceLanguageSummary(<String>[for (final MihonAvailableSource source in sources) source.language])} '
            '${t.mihon_install_source_count(n: sources.length)}',
    ].join(' · ');
    final Widget? preview = canPreview
        ? FushiFilledButton.tonal(
            key: const ValueKey<String>('mihon_install_preview'),
            onPressed: () =>
                Navigator.pop(context, MihonInstallDecision.preview),
            child: Text(t.mihon_install_preview_first),
          )
        : null;
    final Widget cancel = FushiFilledButton.tonal(
      onPressed: () => Navigator.pop(context),
      child: Text(t.dialog_cancel),
    );
    final Widget confirm = FushiFilledButton(
      key: const ValueKey<String>('mihon_install_confirm'),
      onPressed: () => Navigator.pop(context, MihonInstallDecision.install),
      child: Text(
        update
            ? t.mihon_extension_update
            : proposal.signerTrusted
            ? t.mihon_extension_install
            : t.mihon_install_trust,
      ),
    );
    return FushiDialog(
      insetPadding: const EdgeInsets.all(20),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(30)),
      ),
      constraints: const BoxConstraints(maxWidth: 520),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(30, 28, 30, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              spacing: 16,
              children: <Widget>[
                FushiPolygonMark(name: inspection.name, size: 52),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        update
                            ? t.mihon_install_title_update(
                                name: inspection.name,
                              )
                            : t.mihon_install_title(name: inspection.name),
                        style: context.fushiType.titleLarge.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(meta, style: sub),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Text(
              proposal.signerTrusted
                  ? t.mihon_extension_warning
                  : t.mihon_install_first_signer,
              style: context.fushiType.bodyLarge.copyWith(height: 1.55),
            ),
            const SizedBox(height: 18),
            DecoratedBox(
              decoration: BoxDecoration(
                color: FushiDesignTokens.of(context).surfaces.group,
                borderRadius: FushiM3eShape.cardRadius,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 14,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: <Widget>[
                    Text(t.mihon_signer_fingerprint, style: sub),
                    FushiSelectableText(
                      inspection.signerSha256,
                      style: context.fushiType.bodyMedium.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) =>
                  constraints.maxWidth >= 400
                  // 三个按钮的译文长到一行放不下时自己竖着排。
                  ? OverflowBar(
                      alignment: preview == null
                          ? MainAxisAlignment.end
                          : MainAxisAlignment.spaceBetween,
                      overflowAlignment: OverflowBarAlignment.end,
                      spacing: 8,
                      overflowSpacing: 8,
                      children: <Widget>[
                        ?preview,
                        OverflowBar(
                          spacing: 8,
                          overflowSpacing: 8,
                          overflowAlignment: OverflowBarAlignment.end,
                          children: <Widget>[cancel, confirm],
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: <Widget>[confirm, ?preview, cancel],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
