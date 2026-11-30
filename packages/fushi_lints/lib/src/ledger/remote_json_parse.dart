import 'ledger.dart';

/// `fushi_remote_json_parse` 的账。规则说明见
/// `lib/src/rules/remote_json_parse.dart`。
///
/// 2026-11-30 迁入时把全部现存实例按根因改掉（消费方改走取值入口），没有豁免。
abstract final class RemoteJsonParse {
  static const String ruleName = 'fushi_remote_json_parse';

  /// 取值入口交出的值违反不变式：推断出的结果类型在结构上含原始 JSON
  /// （`Object?` / `dynamic`）或惰性值（函数、`Future` / `Stream`、非 `List` / `Set` 的
  /// `Iterable`），或解析回调区域里产生的惰性值（收窄的 `cast` / `castFrom` 活视图等）
  /// 沿数据流流出区域（返回、进模型类构造、交给看不到体的函数、存进字段……）；
  /// 标了 [parserAnnotation] 的声明在声明处按同一判据违反时也记这一类。
  static const String rawResult = 'raw_result';

  /// 远端 JSON 原语的结果没有直接交给 `parseRemoteJson`，也不在原语的实现 / 取值
  /// 入口里。
  static const String rawEscape = 'raw_escape';

  // ── 解析出的元素（库 URI + 容器 + 名字）──

  static const String remoteJsonLibrary =
      'package:fushi_engine/sync/remote_json.dart';
  static const String parseFunction = 'parseRemoteJson';

  /// 标在别的库拿来当解析回调（或在解析回调里收到原始 JSON）的声明上的常量
  /// （同在 [remoteJsonLibrary]）：规则在声明处按解析回调查它，调用处才放行。
  static const String parserAnnotation = 'remoteJsonParser';

  static const String assetStoreLibrary =
      'package:fushi_engine/sync/sync_asset_store.dart';
  static const String assetStoreClass = 'SyncAssetStore';
  static const String assetStoreRaw = 'getJsonAsset';
  static const String assetJsonExtension = 'SyncAssetJson';
  static const String assetJsonFunnel = 'readJsonAsset';

  /// 应用包（`fushi/`）里的库按包内路径认（规则只在应用包里比对它们，包名就是
  /// 当前库的包名）。
  static const String appPackageDir = 'fushi/';

  static const String fileTrioLibrary =
      'src/sync/sync_backend_file_trio_mixin.dart';
  static const String fileTrioMixin = 'SyncBackendFileTrioMixin';
  static const String fileTrioRaw = 'readJsonById';

  /// 互联 host 后端：本库里 `dart:convert` 的解码与 `_decodeRemoteJson` 是原语，
  /// `_readRemoteJson` / `_tryReadRemoteJson` 与 `_HostReply` 的 `decode*` 是取值入口。
  static const String interconnectLibrary =
      'src/sync/interconnect_sync_backend.dart';
  static const String interconnectRawFunction = '_decodeRemoteJson';
  static const Set<String> interconnectFunnelFunctions = <String>{
    '_readRemoteJson',
    '_tryReadRemoteJson',
  };
  static const String interconnectReplyClass = '_HostReply';
  static const Set<String> interconnectReplyFunnels = <String>{
    'decode',
    'decodeObject',
    'decodeList',
    'tryDecode',
  };

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/', 'packages/fushi_engine/lib/'],
    kinds: <String>{rawResult, rawEscape},
    allowances: exemptions,
  );
}
