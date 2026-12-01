import 'ledger.dart';

/// `fushi_import_section_order` 的账：规则说明见
/// `lib/src/rules/import_section_order.dart`。
abstract final class ImportSectionOrder {
  static const String ruleName = 'fushi_import_section_order';

  /// 唯一的 kind：一条 import 排在了比它靠后的分段之后。
  static const String outOfSection = 'import-out-of-section';

  /// 挂了插件的全部包（`fushi/` 与 `packages/` 下的纯 Dart 包），整包——`lib/`、
  /// `test/`、`tool/`、`bin/`、`integration_test/` 都管。插件没挂的包（Flutter
  /// 插件包、`fushi_lints` 自己）不在内；挂载列表变了门会提示这里跟上。
  static const List<String> packages = <String>[
    'fushi/',
    'packages/fushi_anki/',
    'packages/fushi_audio/',
    'packages/fushi_cli/',
    'packages/fushi_compute/',
    'packages/fushi_core/',
    'packages/fushi_corpus/',
    'packages/fushi_dictionary/',
    'packages/fushi_engine/',
    'packages/fushi_ffi_view/',
    'packages/fushi_music/',
    'packages/fushi_p2p/',
    'packages/fushi_rwkv/',
    'packages/fushi_server/',
    'packages/fushi_srs/',
    'packages/fushi_torrent/',
    'packages/fushi_web_core/',
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: packages,
    kinds: <String>{outOfSection},
    allowances: <Allowance>[],
  );
}
