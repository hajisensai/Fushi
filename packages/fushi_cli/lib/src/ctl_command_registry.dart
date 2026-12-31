import 'package:fushi_cli/src/commands/audiobook_package_commands.dart';
import 'package:fushi_cli/src/commands/book_metadata_commands.dart';
import 'package:fushi_cli/src/commands/combo_commands.dart';
import 'package:fushi_cli/src/commands/data_commands.dart';
import 'package:fushi_cli/src/commands/disc_commands.dart';
import 'package:fushi_cli/src/commands/feedback_commands.dart';
import 'package:fushi_cli/src/commands/dictionary_commands.dart';
import 'package:fushi_cli/src/commands/game_commands.dart';
import 'package:fushi_cli/src/commands/leaderboard_commands.dart';
import 'package:fushi_cli/src/commands/remote_debug_commands.dart';
import 'package:fushi_cli/src/commands/library_commands.dart';
import 'package:fushi_cli/src/commands/media_links_commands.dart';
import 'package:fushi_cli/src/commands/music_commands.dart';
import 'package:fushi_cli/src/commands/online_commands.dart';
import 'package:fushi_cli/src/commands/op_commands.dart';
import 'package:fushi_cli/src/commands/settings_commands.dart';
import 'package:fushi_cli/src/commands/srs_commands.dart';
import 'package:fushi_cli/src/commands/tts_commands.dart';
import 'package:fushi_cli/src/commands/tts_studio_commands.dart';
import 'package:fushi_cli/src/commands/url_import_commands.dart';
import 'package:fushi_cli/src/commands/video_commands.dart';
import 'package:fushi_cli/src/commands/video_discovery_commands.dart';
import 'package:fushi_cli/src/commands/voice_pack_commands.dart';
import 'package:fushi_cli/src/commands/web_commands.dart';
import 'package:fushi_cli/src/ctl_commands.dart';

/// 全部按域注册的命令组。每个域只改自己的 `commands/<域>_commands.dart`。
const List<CtlCommandGroup> kCtlCommandGroups = <CtlCommandGroup>[
  ...libraryCommandGroups,
  ...dictionaryCommandGroups,
  ...settingsCommandGroups,
  ...comboCommandGroups,
  ...dataCommandGroups,
  ...onlineCommandGroups,
  ...videoCommandGroups,
  ...animeCommandGroups,
  ...gameCommandGroups,
  ...opCommandGroups,
  ...musicCommandGroups,
  ...srsCommandGroups,
  ...ttsCommandGroups,
  ...ttsStudioCommandGroups,
  ...voicePackCommandGroups,
  ...audiobookPackageCommandGroups,
  ...bookMetadataCommandGroups,
  ...mediaLinksCommandGroups,
  ...discCommandGroups,
  ...urlImportCommandGroups,
  ...webCommandGroups,
  ...feedbackCommandGroups,
  ...leaderboardCommandGroups,
  ...remoteDebugCommandGroups,
];
