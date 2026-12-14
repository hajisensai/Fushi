import 'ledger.dart';

/// `fushi_manga_chapter_navigation_boundary` 的账。规则说明见
/// `lib/src/rules/manga_chapter_navigation_boundary.dart`。
///
/// kind 带着所在成员名（`outside_boundary:<成员>` / `unguarded_ref:<成员>`），豁免是「文件 × 成员 ×
/// 个数」。每条写明为什么这一处不需要导航边界。
abstract final class MangaChapterNavigationBoundary {
  static const String ruleName = 'fushi_manga_chapter_navigation_boundary';

  /// 导航原语不在边界里（kind 前缀，后接所在成员名）。
  static const String outsideBoundaryKind = 'outside_boundary';

  /// `...Unguarded` 方法在导航边界之外被引用（kind 前缀，后接所在成员名）。
  static const String unguardedRefKind = 'unguarded_ref';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart',
      'outside_boundary:_loadOnlineBookFromShelf',
      2,
      '首次打开书架条目（选章 + 开章）：失败的呈现是整页「加载失败」态（loaderHostPresentLoadFailure，带重试），'
          '不是导航失败的 toast；try / on Exception 记日志后进这个态',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/'],
    kinds: null,
    allowances: exemptions,
  );
}
