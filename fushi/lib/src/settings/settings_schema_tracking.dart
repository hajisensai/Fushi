import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/tracking/media_tracking_settings_body.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/i18n/strings.g.dart';

SettingsDestination buildMediaTrackingDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.mediaTracking,
    title: t.settings_destination_tracking,
    summary: t.media_tracking_summary,
    icon: FushiIcons.tracking,
    sections: const <SettingsSection>[],
    body: (SettingsContext settingsContext) =>
        MediaTrackingSettingsBody(appModel: settingsContext.appModel),
    bodySearchEntries: <SettingsBodySearchEntry>[
      SettingsBodySearchEntry(
        id: 'media_tracking.account',
        title: t.media_tracking_account,
        subtitle: t.media_tracking_access_token_hint,
      ),
      SettingsBodySearchEntry(
        id: 'media_tracking.mappings',
        title: t.media_tracking_page_open_title,
        subtitle: t.media_tracking_page_open_hint,
      ),
    ],
  );
}
