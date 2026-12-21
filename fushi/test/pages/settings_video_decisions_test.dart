import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_error_detail.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/settings/settings_schema_discord_presence.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi_engine/media/video/media_server/plex/plex_api.dart';

void main() {
  test('Discord switches share a section and keep search identities', () {
    final section = buildDiscordPresenceSections().single;
    expect(section.footer, t.discord_presence_footer);
    expect(
      section.items.map((item) => item.id),
      containsAll(<String>[
        'general.section.discord_presence_kinds',
        for (final PresenceKind kind in PresenceKind.values)
          'general.discord_presence_kind_${kind.name}',
      ]),
    );
  });

  test(
    'transport failures and access errors retain their technical details',
    () {
      for (final (Object error, String hint) in <(Object, String)>[
        (
          const JellyfinTransportException('offline'),
          t.media_server_connection_hint,
        ),
        (const PlexApiException(503, '/'), t.media_server_connection_hint),
        (const JellyfinApiException(401, '/'), t.media_server_sign_in_hint),
        (const JellyfinApiException(403, '/'), t.media_server_permission_hint),
      ]) {
        expect(mediaServerErrorDetail(error), '$hint\n$error');
      }
      const Object unknown = JellyfinApiException(404, '/');
      expect(mediaServerErrorDetail(unknown), unknown.toString());
    },
  );
}
