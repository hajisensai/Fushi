import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi_core/fushi_core.dart' show PrefsSnapshotCause;
import 'package:fushi/src/creator/creator_model.dart';
import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/src/prefs/pref_providers.dart' show anyPrefChangeProvider;
import 'package:fushi/src/utils/state_resource_scope.dart';

/// A page template which assumes use of [BasePageState] by which all pages
/// in the app will conveniently share base functionality.
abstract class BasePage extends ConsumerStatefulWidget {
  /// Create an instance of this page.
  const BasePage({super.key});

  // Abstract: every concrete page must supply its own state. A default
  // `=> BasePageState()` let `class Foo extends BasePage {}` compile and then
  // crash at runtime in the throwing build() (HBK-AUDIT-036).
  @override
  BasePageState<BasePage> createState();
}

/// 一个页面跟着 [AppModel] 的哪些状态重建。
///
/// `AppModel` 把偏好、主题、同步、下载中心等几十处变化转发成同一个通知；整页订它，改任何
/// 一个设置都会把整页重建一遍（首页约 1500 个组件，120 本书的书架约 2600 个）。页面用
/// [AppModelScope.select] 写明自己画了什么，别处的通知到不了它。
final class AppModelScope {
  const AppModelScope._(this._listenable, this._declared);

  /// 只跟着 [read] 的结果重建：每次 AppModel 通知时重算，按 `==` 比较（返回记录 / 标量 /
  /// 有值相等的类型；列表、Map 编码成字符串）。
  ///
  /// 偏好整表被换掉（切配置、导入设置、恢复备份、别的进程改过）、或换了一代库（重新开库
  /// = 新的偏好仓库）时恒重建，不靠逐项比较。
  ///
  /// 每个页面建成**一个**顶层 / 静态 final，不要在 getter 里现建：同一个实例才是同一个订阅。
  ///
  /// 漏写一项，画面就停在旧值：debug / 测试里 build 读到了没写进来的状态会报错
  /// （`app_state_read_audit.dart`）。
  AppModelScope.select(
    Object? Function(AppModel model, PreferencesRepository prefs) read,
  ) : this._select(read, DeclaredReads());

  AppModelScope._select(
    Object? Function(AppModel model, PreferencesRepository prefs) read,
    DeclaredReads declared,
  ) : this._(
        Provider<Object?>((Ref<Object?> ref) {
          final PreferencesRepository prefs = ref.watch(
            preferencesRepositoryProvider,
          );
          return ref.watch(
            appProvider.select(
              (AppModel model) => (
                prefs,
                _prefsReplacedCount(),
                declared.record(() => read(model, prefs)),
              ),
            ),
          );
        }),
        declared,
      );

  /// 跟着一个域服务的 Provider（`app_model.dart` 顶部那一组）重建：画面只来自那个服务。
  AppModelScope.following(ProviderListenable<Object?> service)
    : this._(service, DeclaredReads());

  /// 随每一次偏好变化重建。只给设置宿主页（详情页、主页、搜索、阅读器里的设置弹窗）：
  /// 设置行画的就是偏好本身，页面上哪几项由 schema 现算，列不出固定清单。从别处来的改动
  /// （切配置、同步设置、命令行、另一处同名开关）因此当场反映。
  static final AppModelScope anyPref = AppModelScope.following(
    anyPrefChangeProvider,
  );

  /// 只拿模型调方法 / 在回调里读，画面不含它的状态：不随通知重建。
  static final AppModelScope handleOnly = AppModelScope._(
    appProvider.notifier,
    DeclaredReads(),
  );

  /// 随每一次 AppModel 通知重建。只给读得又多又散、列不全的页面，声明处写明原因；
  /// 数量由 `provider_app_model_scope_guard_test` 冻结，只减不增。
  static final AppModelScope everything = AppModelScope._(
    appProvider,
    DeclaredReads.everything(),
  );

  final ProviderListenable<Object?> _listenable;

  /// 这份声明读到的状态。
  final DeclaredReads _declared;

  static int _prefsReplacedCount() {
    int count = 0;
    for (final PrefsSnapshotCause cause in PrefsSnapshotCause.baseReplacing) {
      count += prefsSnapshotEpoch(cause).value;
    }
    return count;
  }
}

/// A base class for providing all pages in the app with a collection
/// of shared functions and variables. In large part, this was implemented to
/// define shortcuts for common lengthy methods across UI code.
///
/// initState 里挂的外部订阅 / 监听 / Timer 一律经 [StateResourceScope] 登记
/// （`listenTo` / `ownSubscription` / `ownTimer` / `onTeardown`）：initState 半途
/// 抛错时框架不调 dispose，登记过的资源由失败路径回滚（BUG-5604）。
abstract class BasePageState<T extends BasePage> extends ConsumerState<T>
    with FushiPagePlaceholders<T>, StateResourceScope<T> {
  late final AppModel _cachedAppModel;
  late final CreatorModel _cachedCreatorModel;

  @override
  void initState() {
    super.initState();
    // 每个页面都核对，一次都没订的也算（那样读到的全是漏订）。
    assert(AppStateReadAudit.declare(context as Element, DeclaredReads()));
    _cachedAppModel = ref.read(appProvider);
    _cachedCreatorModel = ref.read(creatorProvider);
  }

  /// 本页画面跟着 [AppModel] 的哪些状态重建（见 [AppModelScope]）。每个页面自己声明：
  /// build 里（含 builder 闭包、没有自己订阅的子组件）读到什么就写什么。
  @protected
  AppModelScope get appModelScope;

  /// 按 [appModelScope] 订阅一次。经 [appModel] 取模型的页面不必自己调；build 里只经
  /// `ref.read` / [appModelNoUpdate] 读的页面调它。
  @protected
  void watchAppModelScope() {
    final AppModelScope scope = appModelScope;
    assert(AppStateReadAudit.declare(context as Element, scope._declared));
    ref.watch(scope._listenable);
  }

  /// Access the global model responsible for app-wide state management,
  /// subscribing to [appModelScope]. Falls back to cached instance after
  /// dispose to prevent ProviderSubscription.read on closed subscription.
  AppModel get appModel {
    if (mounted) watchAppModelScope();
    return _cachedAppModel;
  }

  /// Access the global model responsible for creator state management.
  /// Falls back to cached instance after dispose.
  CreatorModel get creatorModel {
    if (!mounted) return _cachedCreatorModel;
    return ref.watch(creatorProvider);
  }

  /// Access the global model responsible for app-wide state management without
  /// listening to state updates. Safe to use in dispose().
  AppModel get appModelNoUpdate => _cachedAppModel;

  /// Access the global model responsible for creator state management without
  /// listening to state updates. Safe to use in dispose().
  CreatorModel get creatorModelNoUpdate => _cachedCreatorModel;

  /// Shortcut for accessing the app-wide theme-defined text theme.
  TextTheme get textTheme => Theme.of(context).textTheme;

  /// Shortcut for accessing the app-wide theme.
  ThemeData get theme => Theme.of(context);

  // build() is intentionally NOT implemented here — it is abstract (inherited
  // from State). Subclasses must provide it; a missing override is now a
  // compile error instead of a runtime UnimplementedError (HBK-AUDIT-036).

  // buildError / buildLoading 已提为 [FushiPagePlaceholders] mixin（审计
  // §1-K「页面骨架两套」）：自立骨架页不必挂 BasePage 也能复用同一份占位。
  // BasePage 家族历史的 25×25 主色加载圈由各调用点以
  // `buildLoading(size: 25, color: theme.colorScheme.primary)` 保留。
}
