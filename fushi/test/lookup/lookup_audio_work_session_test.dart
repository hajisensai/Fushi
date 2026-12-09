// 反馈 6ofWIkd6O1 / AZeE3s35vj：有声书指定配置后，查词兜底声音要跟着作品配置走。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;

import '../srs/srs_test_support.dart';

void main() {
  test('作品会话期间查词发音取作品配置的兜底声音，显式视图优先', () async {
    final (db, _) = await openSrsTestStore();
    addTearDown(db.close);
    ProfileSettingsView viewOf(int id, String voice) {
      final Map<String, String> m = <String, String>{
        kMiningTtsFallbackVoicePref: voice,
      };
      return ProfileSettingsView(
        profileId: id,
        profileName: 'p$id',
        prefsMap: m,
        prefs: PreferencesRepository.readOnlySnapshot(db, m),
        ankiSettings: const AnkiSettings(),
        dictionaries: const <Dictionary>[],
      );
    }

    final WorkProfileScope scope = WorkProfileScope.instance;
    addTearDown(scope.debugReset);
    expect(lookupAudioProfileView(null), isNull);

    final Object owner = Object();
    final ProfileSettingsView bound = viewOf(99, 'preset:en');
    scope.begin(owner);
    scope.install(
      owner,
      WorkProfileSession(
        owner: owner,
        view: bound,
        writer: (int profileId, String key, String? raw) async {},
      ),
    );

    final ProfileSettingsView? got = lookupAudioProfileView(null);
    expect(got, same(bound));
    expect(
      lookupTtsFallbackVoiceOf(got!.prefs),
      const MiningTtsFallbackVoice.preset('en'),
    );
    final ProfileSettingsView explicit = viewOf(7, 'system');
    expect(lookupAudioProfileView(explicit), same(explicit));
  });
}
