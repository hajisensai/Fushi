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
import 'package:fushi/src/utils/misc/fushi_toast.dart';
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
  final bool confirmed = await showFushiConfirmDialog(
    context: context,
    title: t.media_tracking_format_changed_title,
    message: t.media_tracking_format_changed_message(
      title: book.title,
      sites: sitesOf(<String>[
        for (final MediaTrackingMappingRow link in stale) link.provider,
      ]),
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
      .relinkBookAfterFormatChange(bookKey);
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
