/// "Link again" for a book whose format changed after it was linked
/// (BUG-1318).
///
/// A link's kind, progress unit and site entry are chosen from the book's
/// format when it is linked. After a book ↔ manga conversion the link is for
/// the other kind: it sends nothing
/// ([MediaTrackingService.formatStaleBookLinks]). Putting a link for the new
/// kind in its place means another site entry gets the progress, so it is
/// done only when the user confirms here (decision 2026-12-14).
///
/// One flow for every place that offers it: right after a conversion, the
/// Tracking page's "Needs attention" row and the Track sheet. It has no
/// widgets of its own (a shared confirm dialog and a toast), so it does not
/// depend on the design system.
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/tracking/media_tracking_labels.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart'
    show kTrackingProviderBangumi;
import 'package:fushi_core/fushi_core.dart' show MediaTrackingMappingRow;
import 'package:fushi_engine/media/tracking/book_tracking_link.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:material_ui/material_ui.dart';

/// Asks whether to link [bookKey] again as the kind its format now has, and
/// does it when the user says yes. Does nothing (and shows nothing) while
/// tracking is off or the book has no link made for another kind.
///
/// Returns true when the stale links were replaced.
Future<bool> confirmTrackingRelinkAfterFormatChange({
  required BuildContext context,
  required MediaTrackingService service,
  required String bookKey,
}) async {
  if (!service.isOn) return false;
  final List<MediaTrackingMappingRow> stale = await service
      .formatStaleBookLinks(bookKey);
  if (stale.isEmpty) return false;
  final BookTrackingOverview? book = await service.loadBookTracking(bookKey);
  if (book == null || !context.mounted) return false;
  String sitesOf(Iterable<String> providerIds) =>
      providerIds.toSet().map(service.siteNameOf).join(' · ');
  final String now = trackingKindLabel(book.kind.value);
  BangumiRelinkChoice? bangumi;
  for (final MediaTrackingMappingRow link in stale) {
    if (link.provider != kTrackingProviderBangumi) continue;
    final List<BangumiRelinkChoice> choices;
    try {
      choices = await service.bangumiRelinkChoices(link);
    } catch (error, stack) {
      ErrorLogService.instance.log('TrackingRelink.search', error, stack);
      if (context.mounted) {
        FushiToast.show(
          msg: t.media_tracking_track_search_failed,
          severity: ToastSeverity.warning,
        );
      }
      return false;
    }
    if (!context.mounted) return false;
    if (choices.isEmpty) {
      FushiToast.show(
        msg: t.media_tracking_retry_no_match,
        severity: ToastSeverity.warning,
      );
      return false;
    }
    bangumi = await showFushiChoiceDialog<BangumiRelinkChoice>(
      context: context,
      title: t.media_tracking_format_changed_relink,
      message: '${book.title} · ${service.siteNameOf(link.provider)} · $now',
      options: <FushiChoiceOption<BangumiRelinkChoice>>[
        for (final BangumiRelinkChoice choice in choices)
          FushiChoiceOption<BangumiRelinkChoice>(
            value: choice,
            label: choice.name,
            subtitle: '#${choice.id}',
          ),
      ],
    );
    if (bangumi == null || !context.mounted) return false;
  }
  if (!context.mounted) return false;
  final bool confirmed = await showFushiConfirmDialog(
    context: context,
    title: t.media_tracking_format_changed_title,
    message: t.media_tracking_format_changed_message(
      title: book.title,
      sites: <String>[
        for (final MediaTrackingMappingRow link in stale)
          if (link.provider == kTrackingProviderBangumi && bangumi != null)
            '${service.siteNameOf(link.provider)} → ${bangumi.name} (#${bangumi.id})'
          else
            service.siteNameOf(link.provider),
      ].join(' · '),
      was: <String>{
        for (final MediaTrackingMappingRow link in stale)
          trackingKindLabel(link.kind),
      }.join(' · '),
      now: now,
    ),
    confirmLabel: t.media_tracking_format_changed_relink,
    cancelLabel: t.cancel,
    icon: FushiIcons.link,
  );
  if (!confirmed) return false;
  final BookFormatRelinkResult result = await service
      .relinkBookAfterFormatChange(
        bookKey,
        confirmedLinks: stale,
        bangumi: bangumi,
      );
  if (result.replaced.isEmpty) return false;
  FushiToast.show(
    msg: result.linked.isEmpty
        ? t.media_tracking_format_changed_no_match
        : t.media_tracking_format_changed_relinked(
            sites: sitesOf(result.linked),
          ),
    severity: result.linked.isEmpty
        ? ToastSeverity.warning
        : ToastSeverity.success,
  );
  return true;
}
