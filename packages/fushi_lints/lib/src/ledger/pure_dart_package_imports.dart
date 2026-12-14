import 'ledger.dart';

/// `fushi_pure_dart_package_imports` 的账：规则说明见
/// `lib/src/rules/pure_dart_package_imports.dart`。
abstract final class PureDartPackages {
  static const String ruleName = 'fushi_pure_dart_package_imports';

  /// 受约束的包（`packages/<名字>`），整包 `lib/` 与 `bin/`。
  static const Set<String> packages = <String>{
    'fushi_engine',
    'fushi_server',
    'fushi_core',
    'fushi_audio',
  };

  static const String dartUi = 'dart:ui';

  static const List<String> forbiddenPrefixes = <String>[
    'package:flutter/',
    'package:flutter_riverpod/',
    'package:riverpod/',
    'package:fushi/',
    'package:path_provider/',
    'package:shared_preferences/',
    'package:flutter_onnxruntime/',
    'package:ffmpeg_kit_next_flutter',
    'package:bonsoir/',
    'package:file_picker/',
    'package:share_plus/',
    'package:url_launcher/',
    'package:flutter_charset_detector/',
    'package:package_info_plus/',
    'package:device_info_plus/',
    'package:permission_handler/',
    'package:media_kit',
    'package:flutter_inappwebview',
    'package:just_audio',
    'package:audio_session/',
    'package:flutter_archive/',
    'package:win32/',
    'package:sqlite3_flutter_libs/',
    'package:fushi_audio/fushi_audio.dart',
    'package:fushi_anki/fushi_anki.dart',
    'package:fushi_dictionary/fushi_dictionary.dart',
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      for (final String package in packages) ...<String>[
        'packages/$package/lib/',
        'packages/$package/bin/',
      ],
    ],
    kinds: <String>{dartUi, ...forbiddenPrefixes},
    allowances: const <Allowance>[],
  );
}
