// The app's bundled OpenSubtitles application key, handed to the engine.
//
// The engine (packages/fushi_engine) holds no baked secret: the key lives in
// the untracked opensubtitles_secret.dart (template
// opensubtitles_secret.example.dart; fushi/tool/gen_i18n.dart materializes it,
// CI's provide-baked-secrets writes the real value). main() installs it before
// anything can build an OpenSubtitles client or ask whether one is configured.
import 'package:fushi/src/media/video/subtitle/opensubtitles_secret.dart';
import 'package:fushi_engine/media/video/subtitle/open_subtitles_client.dart';

/// Makes [kBuiltinOpenSubtitlesApiKey] the engine's embedded application key
/// (empty = no built-in key; a user key still works).
void installBakedOpenSubtitlesKey() {
  OpenSubtitlesConfig.embeddedApiKey = kBuiltinOpenSubtitlesApiKey;
}
