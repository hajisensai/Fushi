library fushi_anki;

// 零 Flutter 子集（引擎 / 无头服务端只 import 这一层）。
export 'fushi_anki_core.dart';

// 以下依赖 Flutter（foundation / services / shared_preferences），只供 app 使用。
export 'src/ankidroid/anki_repository.dart';
export 'src/ankidroid/ankidroid_apps.dart';
export 'src/ankiconnect/anki_desktop_launcher.dart';
export 'src/ankiconnect/ankiconnect_installer.dart';
export 'src/shared_preferences_anki_settings_store.dart';
