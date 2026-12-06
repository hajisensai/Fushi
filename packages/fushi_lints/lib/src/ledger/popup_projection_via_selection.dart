import 'ledger.dart';

/// `fushi_popup_projection_via_selection` 的账。规则说明见
/// `lib/src/rules/popup_projection_via_selection.dart`。
abstract final class PopupProjection {
  static const String ruleName = 'fushi_popup_projection_via_selection';

  /// 唯一的 kind：直接引用 `LookupDocument.toPopupJson`（调用或 tear-off）。
  static const String toPopupJson = 'toPopupJson';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
      toPopupJson,
      1,
      '替浏览器扩展 / 对端查词的服务出口：复用的完整结果按请求方的词典选择查出（缓存键带'
          '选择指纹），引擎里已按那份选择过滤，发给请求方、不交给本机渲染方',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 只管 app：渲染方（弹窗 WebView、原生卡片）都在这里。服务端与引擎包里的
    // 投影是「按请求方选择查出、发给请求方」的出口。
    scope: <String>['fushi/lib/'],
    kinds: <String>{toPopupJson},
    allowances: exemptions,
  );
}
