/// 进程内唯一的偏好缓存（架构重构 F2 / F4，见
/// `docs/specs/2026-11-28-architecture-redesign.md`）。
///
/// `preferences` 表以前在内存里有五份以上互不相识的整表镜像（偏好仓库、主题、每个媒体源、
/// 阅读器设置、服务端），各自整表读、各自缓存，变更靠切换方手写「要刷新谁」的名单挨个
/// 通知——漏一项就是「切完 Profile 要重启才生效」。[PrefsCore] 把它们收成一份：
///
/// * **一份缓存**：一条连接一个实例（[FushiDatabase.prefsCore]），整表只读一次；连接自己的
///   偏好写入口（`setPref` / `setPrefs` / `deletePref` ……）提交后都把新值发布进这份缓存，
///   所以经哪个入口写都不会有第二份过期副本。缓存分两层：**已提交层**只由持久层的提交
///   报告（[commitBaseWrites]）按库里的**执行顺序**推进，事务回滚的写永远进不来；经本类写
///   （[setRaw] 等）是乐观的，调用那一刻新值挂在**在途层**（[PrefWriteTicket]）上盖住已提交
///   值，这次写所在的最外层事务提交 / 回滚时摘掉——提交了已提交层就是它，回滚了自动露出
///   库里的真值。
/// * **先装载再读**：没装载过的实例一读就抛 [PrefsNotLoadedError]，拿默认值冒充用户设置
///   （BUG-207）写不出来。「装载了没有」不对外暴露成可分支的值：读入口装载前
///   都抛（lint 由体派生，不靠标记），要断言用 [requireLoaded]。
/// * **叠加层是它上面的视图**：作品级配置会话（[PrefsOverlay]）接管的键，读先看叠加层、
///   写改道进叠加层，全局值不动。
/// * **按生效值变化发按键信号**：单键写入、整表重载、叠加层进出三种来源都只在某个键的
///   **生效值**真的变了时通知这个键的订阅者（[addKeyListener]）。
/// * **偏好快照替换事件**：切 Profile、设置同步导入、别的进程改过、叠加层进出、备份恢复都
///   走 [reload] / 叠加层通知这一条管线，按登记顺序重放 [PrefMirror]，再发
///   [PrefsSnapshotReplaced]。新增一个派生状态只写一条登记，没有名单可漏。
///
/// 本文件纯 Dart：app 与无头服务端各持有自己那条连接的实例，跨进程一致性仍靠
/// `prefs_version`（[reloadIfVersionChanged]）。
library;

import 'dart:async';

import 'package:fushi_core/src/database/pref_codec.dart';
import 'package:fushi_core/src/prefs/load_state.dart';
import 'package:fushi_core/src/prefs/pref_key.dart';
import 'package:fushi_core/src/prefs/raw_pref_access.dart';
import 'package:fushi_failures/fushi_failures.dart';

/// [PrefsCore] 的持久层：`preferences` 表的整表读与按键写。
abstract interface class PrefsBacking {
  /// 整表（键 → 原始编码值）。
  @rawPrefAccess
  Future<Map<String, String>> readAllPrefs();

  /// 单行现读（按行重读别的进程会写的键）。
  @rawPrefAccess
  Future<String?> readPref(String key);

  /// 跨进程水位行的键；null = 这个持久层没有水位。水位是持久层的事实（哪一行、由谁在
  /// 写事务里推进都是它定的），[PrefsCore] 只从这里取，不另收一份。
  String? get versionKey;

  /// [versionKey] 那一行的现读。不收键参数：读哪一行由持久层自己定，所以不是原语读取面
  /// ——[PrefsCore.reloadIfVersionChanged] 只问「别的进程改过没有」，不按调用方的键读偏好。
  /// 只在 [versionKey] 非 null 时被调用。
  Future<String?> readVersionRow();

  /// 写一组键（一个逻辑设置的多个键必须同事务落盘）。[ticket] 是这次乐观写的在途凭据：
  /// 会发提交报告（[PrefsCore.commitBaseWrites]）的持久层把它原样带进报告并先
  /// [PrefWriteTicket.holdForCommit]；不发报告的持久层不用管它，Future 完成即视为已提交。
  Future<void> writePrefs(Map<String, String> entries, PrefWriteTicket ticket);

  /// 删一行。[ticket] 同 [writePrefs]。
  Future<void> deletePrefRow(String key, PrefWriteTicket ticket);
}

/// 一次乐观写的在途凭据：从发起到它所在的最外层事务提交 / 回滚之间，[PrefsCore] 用它的
/// 值盖住已提交层。
final class PrefWriteTicket {
  PrefWriteTicket._(this._entries);

  final Map<String, String?> _entries;
  bool _open = true;
  bool _heldForCommit = false;

  /// 持久层接手：这张凭据的结论跟着它所在事务的提交报告 / 回滚通知走，不随写入的 Future。
  void holdForCommit() => _heldForCommit = true;
}

/// 提交报告里的一次全局行写入（[PrefsCore.commitBaseWrites]）。
final class PrefRowsWrite {
  /// [entries] 值为 null = 删除这一行；[ticket] 是这次写对应的乐观凭据（直写没有）。
  const PrefRowsWrite(this.entries, [this.ticket]);

  /// 键 → 新原始值（null = 删除）。
  final Map<String, String?> entries;

  /// 对应的乐观凭据。
  final PrefWriteTicket? ticket;
}

/// 叠在全局偏好上的会话覆盖层（app 侧是作品级配置会话 `WorkProfileScope`）。
///
/// [covers] 是与会话无关的静态判据（哪些键归叠加层管）；[isActive] 时这些键的读写都走
/// 叠加层，全局值不参与。装上 / 撤下 / 换会话时通知监听者。
abstract interface class PrefsOverlay {
  /// 当前有没有生效的会话。
  bool get isActive;

  /// [key] 是否归叠加层管（与当前有没有会话无关）。
  bool covers(String key);

  /// 会话里 [key] 的原始编码值；没有会话或会话里没有这个键 = null。
  String? overlayRaw(String key);

  /// 当前会话全部键值的副本；没有会话 = 空。
  Map<String, String> overlaySnapshot();

  /// 会话内写 [key]（[raw] 为 null = 删除）：内存同步改，持久层异步写。
  Future<void> write(String key, String? raw);

  /// 会话装上 / 撤下 / 换了一份时回调。
  void addListener(void Function() listener);

  /// 撤掉 [addListener] 挂的回调。
  void removeListener(void Function() listener);
}

/// 作品会话等不写 preferences 表的叠加层在同步写口推进版本。
/// 换会话也作废旧凭据。调用方只收到本次调用链实际改动的版本。
mixin PrefOverlayRevision {
  int _overlayRevision = 0;
  final Object _overlayWriteKey = Object();

  int get overlayRevision => _overlayRevision;

  void advanceOverlayRevision() {
    final Object? beforeWrite = Zone.current[_overlayWriteKey];
    if (beforeWrite is void Function(int)) beforeWrite(_overlayRevision);
    _overlayRevision++;
  }

  void replaceOverlaySession() {
    _overlayRevision++;
  }

  Future<T> observeOverlayWrites<T>(
    Future<T> Function() body,
    void Function(int) beforeWrite,
  ) => runZoned(
    body,
    zoneValues: <Object?, Object?>{_overlayWriteKey: beforeWrite},
  );
}

/// 偏好快照被整体换掉的来源。
enum PrefsSnapshotCause {
  /// 切 Profile（`profile_settings` 快照写进了 `preferences`）。
  profileSwitch,

  /// 设置同步 / 服务配置导入写进了别的设备的值。
  settingsImport,

  /// 别的进程 / engine 改过（`prefs_version` 水位变了）。
  crossProcess,

  /// 作品级配置叠加层装上 / 撤下 / 换了一份。全局表没动，只是生效值换了。
  workOverlay,

  /// 备份恢复 / 合并导入**在活着的连接上**改写了表。app 现行的恢复 / 合并导入链路是
  /// 关库 → 在文件层换库 → 重启进程，新进程冷启动装载（[PrefsCore.load]）时镜像各自登记并
  /// 推导一次，不经这个来源；不关库就地恢复的宿主（F6 `DatabaseSession` 换代）发它。
  backupRestore,

  /// 调用方只知道「表被别处改过」的整表重读（调试、测试、一次性修复）。
  reload;

  /// 全局表本身被换掉的那几种来源（[workOverlay] 以外的全部）。
  static const Set<PrefsSnapshotCause> baseReplacing = <PrefsSnapshotCause>{
    profileSwitch,
    settingsImport,
    crossProcess,
    backupRestore,
    reload,
  };

  /// 全部来源。
  static const Set<PrefsSnapshotCause> all = <PrefsSnapshotCause>{
    profileSwitch,
    settingsImport,
    crossProcess,
    workOverlay,
    backupRestore,
    reload,
  };
}

/// 一次偏好快照替换（[PrefsCore.addSnapshotListener]）。
final class PrefsSnapshotReplaced {
  /// 见各字段。
  const PrefsSnapshotReplaced({
    required this.cause,
    required this.changedKeys,
    required this.generation,
  });

  /// 来源。
  final PrefsSnapshotCause cause;

  /// 这次替换里生效值变了的键。
  final Set<String> changedKeys;

  /// 本实例第几次快照替换（从 1 起，单调递增）。
  final int generation;

  /// 全局表本身换了（不是只有叠加层进出）。
  bool get baseReplaced => cause != PrefsSnapshotCause.workOverlay;

  @override
  String toString() =>
      'PrefsSnapshotReplaced($cause, #$generation, '
      '${changedKeys.length} keys)';
}

/// 从偏好派生、必须持有副本的进程状态（静态字段、单例上的字段、原生侧句柄、注册表）。
///
/// 登记语句写在消费方旁边。[apply] 在这些时候被调用：
///
/// * 登记时（[PrefsCore.registerMirror] 的 `applyNow`）；
/// * [keys] 里任何一个键的生效值变了（单键写入、静默重载）；
/// * 一次快照替换的来源落在 [causes] 里——不管 [keys] 变没变都调，重放是幂等的。
///
/// [apply] 的参数是触发它的快照来源；null = 登记时或单键变化。
final class PrefMirror {
  /// 见类文档。
  const PrefMirror({
    required this.name,
    required this.apply,
    this.keys = const <String>{},
    this.causes = PrefsSnapshotCause.baseReplacing,
  });

  /// 诊断名。app 两个进程各自该登记哪些镜像写在 app 侧的 `AppPrefMirror` 枚举里（每项
  /// 带宿主进程与来源），守卫 `prefs_single_cache_guard_test` 钉住整份名单与登记口。
  final String name;

  /// 派生自哪些键；空 = 只跟快照替换走。
  final Set<String> keys;

  /// 哪些来源的快照替换要重放。
  final Set<PrefsSnapshotCause> causes;

  /// 重新从偏好推导这份状态。
  final FutureOr<void> Function(PrefsSnapshotCause? cause) apply;
}

/// [PrefsCore.registerMirror] 的登记句柄。
final class PrefMirrorRegistration {
  PrefMirrorRegistration._(this._core, this._mirror, this.ready);

  final PrefsCore _core;
  final PrefMirror _mirror;

  /// 登记时那次 [PrefMirror.apply] 完成时（`applyNow: false` 时已完成）。
  final Future<void> ready;

  /// 撤销登记。
  void dispose() => _core._mirrors.remove(_mirror);
}

/// 见库文档。
final class PrefsCore {
  /// 建在 [backing] 上的实例。跨进程水位（[reloadIfVersionChanged]）由持久层声明
  /// （[PrefsBacking.versionKey]）。
  ///
  /// [liveValue]：已提交 / 在途的原始值（库里的形态）→ 读者拿到的原始值。路径类偏好键
  /// （第 3 批 D2，`PrefKey.pathShape`）在库里存逻辑路径文本，读出时在这里换回本机路径；
  /// 缓存里始终是库里的形态，跟提交报告、跨进程重读对得上。
  PrefsCore(
    PrefsBacking backing, {
    String Function(String key, String raw)? liveValue,
  }) : _backing = backing,
       _liveValue = liveValue;

  /// 固定快照上的只读实例（某个非激活 Profile 的设置视图、测试）：不落盘、不叠加层，
  /// 任何写入抛 [UnsupportedError]。
  ///
  /// [liveValue] 与活动实例同义且必须给（快照里的值同样是库里的形态，路径类键是逻辑路径
  /// 文本）：所有实例的读出语义一致。生产代码经 `FushiDatabase.fixedPrefsCore` 取得，
  /// 与本连接的 [PrefsCore] 用同一个换算；值里没有路径的测试快照传 null。
  PrefsCore.fixed(
    Map<String, String> values, {
    required String Function(String key, String raw)? liveValue,
  }) : _backing = null,
       _liveValue = liveValue {
    _base.addAll(values);
    _loaded = true;
  }

  /// 镜像重放 / 监听回调里抛出的错误去哪（app 接到错误日志）；缺省交给当前 zone。
  static void Function(String where, Object error, StackTrace stack) errorSink =
      _defaultErrorSink;

  static void _defaultErrorSink(String where, Object error, StackTrace stack) {
    Zone.current.handleUncaughtError(error, stack);
  }

  final PrefsBacking? _backing;

  final String Function(String key, String raw)? _liveValue;

  String? _live(String key, String? raw) {
    final String Function(String key, String raw)? live = _liveValue;
    return raw == null || live == null ? raw : live(key, raw);
  }

  /// 跨进程水位行的键（取自持久层，[PrefsBacking.versionKey]）；null = 没有水位（固定快照、
  /// 不带水位的持久层）。
  String? get versionKey => _backing?.versionKey;

  /// 是否固定快照上的只读实例。
  bool get isReadOnly => _backing == null;

  /// 已提交层：库里全局行的镜像，只由装载与提交报告推进。
  final Map<String, String> _base = <String, String>{};

  /// 在途层：键 → 还没有结论的乐观写（发起顺序），最后一张的值盖住已提交值。
  final Map<String, List<PrefWriteTicket>> _pending =
      <String, List<PrefWriteTicket>>{};
  bool _loaded = false;

  /// 整表至少读过一次（或本来就是固定快照）才返回，否则抛 [PrefsNotLoadedError]。
  ///
  /// 只用来断言（「只收已装载的缓存」这类交接口）；「装载了没有」不对外暴露成可以分支的
  /// 值——要先装载就 `await load()`，不先问。
  void requireLoaded() {
    if (_loaded) return;
    throw PrefsNotLoadedError(
      'PrefsCore read before load(): preferences are not loaded yet, a read '
      'here would pass defaults off as user settings. Await load() first '
      '(PreferencesRepository.loadFromDb / ServerPrefs.open / PrefsCore.load).',
    );
  }

  /// 核对数据库里刚锁定的那一版；叠加层、在途写和同一毫秒内删后重建都不能覆盖。
  bool matchesCommittedRow(String key, String? stored, {int? lastOrder}) {
    requireLoaded();
    return !_overlaid(key) &&
        !_pending.containsKey(key) &&
        _base[key] == stored &&
        (lastOrder == null || (_committedOrder[key] ?? 0) <= lastOrder);
  }

  /// 需要给本次操作生成回执时，读口先看当前事务已经执行的 SQL。
  /// 例如主题是直接写库、提交后才发布，没有乐观凭据可读。仅事务自己的
  /// zone 能读这层，外部读者仍等提交报告；异步回调逃逸后不再使用它。
  final Object _transactionReadKey = Object();

  Future<T> withTransactionWrites<T>(
    List<PrefRowsWrite> Function() writes,
    Future<T> Function() body,
  ) => runZoned(
    body,
    zoneValues: <Object?, Object?>{_transactionReadKey: writes},
  );

  List<PrefRowsWrite> get _localWrites {
    final Object? read = Zone.current[_transactionReadKey];
    return read is List<PrefRowsWrite> Function()
        ? read()
        : const <PrefRowsWrite>[];
  }

  /// 全局生效值（在途层盖已提交层），不看叠加层。
  String? _globalRaw(String key) {
    final List<PrefRowsWrite> local = _localWrites;
    for (int i = local.length - 1; i >= 0; i--) {
      final Map<String, String?> values = local[i].entries;
      if (values.containsKey(key)) return values[key];
    }
    final List<PrefWriteTicket>? pending = _pending[key];
    return pending == null ? _base[key] : pending.last._entries[key];
  }

  /// 全局生效值整表；没有在途写时就是已提交层本身（不拷贝）。
  Map<String, String> _globalMap() {
    final List<PrefRowsWrite> local = _localWrites;
    if (_pending.isEmpty && local.isEmpty) return _base;
    final Map<String, String> merged = Map<String, String>.of(_base);
    for (final MapEntry<String, List<PrefWriteTicket>> e in _pending.entries) {
      final String? raw = e.value.last._entries[e.key];
      if (raw == null) {
        merged.remove(e.key);
      } else {
        merged[e.key] = raw;
      }
    }
    for (final PrefRowsWrite write in local) {
      for (final MapEntry<String, String?> entry in write.entries.entries) {
        final String? raw = entry.value;
        if (raw == null) {
          merged.remove(entry.key);
        } else {
          merged[entry.key] = raw;
        }
      }
    }
    return merged;
  }

  int _loadsInFlight = 0;

  /// 重载期间发生的写入（键 → 值，null = 删除）：重载读到的可能是写入之前的表。
  final Map<String, String?> _journal = <String, String?>{};

  int _reconciledVersion = -1;

  PrefsOverlay? _overlay;
  bool _overlayActive = false;
  Map<String, String> _overlaySnapshot = const <String, String>{};
  int _bypassOverlay = 0;

  final Map<String, (String raw, Object? key, Object? value)> _typed =
      <String, (String, Object?, Object?)>{};
  final Map<String, (String raw, Object? value)> _untyped =
      <String, (String, Object?)>{};

  final Map<String, List<void Function()>> _keyListeners =
      <String, List<void Function()>>{};
  final List<(String prefix, void Function() listener)> _prefixListeners =
      <(String, void Function())>[];
  final List<void Function(Set<String> keys)> _changeListeners =
      <void Function(Set<String>)>[];
  final List<void Function(PrefsSnapshotReplaced event)> _snapshotListeners =
      <void Function(PrefsSnapshotReplaced)>[];
  final List<PrefMirror> _mirrors = <PrefMirror>[];

  int _generation = 0;
  int _suppressKeyedMirrors = 0;

  /// 在飞的替换管线的尾巴；空闲时为 null。**不**在空闲时留一个已完成的 Future 给下一次去
  /// `.then`：Future 的回调调度归它出生的 zone 管，跨 zone 接在一个陈旧 Future 后面，新
  /// 管线能不能起跑就取决于那个 zone 还转不转（widget 测试的 fake-async zone 就不转）。
  Future<void>? _pipelineTail;
  static final Object _pipelineZoneKey = Object();

  // ── 叠加层 ──────────────────────────────────────────────────────

  /// 当前挂着的叠加层。
  PrefsOverlay? get overlay => _overlay;

  bool _disposed = false;

  /// 连接已关闭（[dispose] 过）。
  bool get isDisposed => _disposed;

  /// 挂上叠加层（幂等；换一个会先撤旧的）。只读实例与已关闭连接的实例不参与叠加。
  void attachOverlay(PrefsOverlay overlay) {
    if (isReadOnly || _disposed || identical(_overlay, overlay)) return;
    _overlay?.removeListener(_onOverlayChanged);
    _overlay = overlay;
    _overlayActive = overlay.isActive;
    _overlaySnapshot = overlay.overlaySnapshot();
    overlay.addListener(_onOverlayChanged);
  }

  /// 撤掉叠加层。
  void detachOverlay() {
    _overlay?.removeListener(_onOverlayChanged);
    _overlay = null;
    _overlayActive = false;
    _overlaySnapshot = const <String, String>{};
  }

  /// 连接关闭：撤叠加层、清空全部订阅与镜像登记。进程级的叠加层与静态镜像不能一直握着
  /// 已关闭连接的实例；之后缓存仍可读（关库收尾期间晚到的读不崩），不再发任何信号。
  void dispose() {
    _disposed = true;
    detachOverlay();
    _keyListeners.clear();
    _prefixListeners.clear();
    _changeListeners.clear();
    _snapshotListeners.clear();
    _mirrors.clear();
  }

  bool _overlaid(String key) {
    final PrefsOverlay? overlay = _overlay;
    return overlay != null &&
        _bypassOverlay == 0 &&
        overlay.isActive &&
        overlay.covers(key);
  }

  /// [key] 此刻是否由叠加层接管（读写都不碰全局值）。
  bool isOverlaid(String key) => _overlaid(key);

  /// 同步执行 [read]，期间所有读都是**全局**值、不叠会话。给替别的设备 / 浏览器扩展干活的
  /// 链路用：本机此刻打开着哪部作品与对端无关。
  T withoutOverlay<T>(T Function() read) {
    _bypassOverlay++;
    try {
      return read();
    } finally {
      _bypassOverlay--;
    }
  }

  void _onOverlayChanged() {
    final PrefsOverlay? overlay = _overlay;
    if (overlay == null) return;
    final bool wasActive = _overlayActive;
    final Map<String, String> before = _overlaySnapshot;
    _overlayActive = overlay.isActive;
    _overlaySnapshot = overlay.overlaySnapshot();
    final Set<String> changed = <String>{};
    String? effective(String key, bool active, Map<String, String> values) =>
        active ? values[key] : _globalRaw(key);
    final Set<String> candidates = <String>{
      ...before.keys,
      ..._overlaySnapshot.keys,
      for (final String key in _globalMap().keys)
        if (overlay.covers(key)) key,
    };
    for (final String key in candidates) {
      if (!overlay.covers(key)) continue;
      if (effective(key, wasActive, before) !=
          effective(key, _overlayActive, _overlaySnapshot)) {
        changed.add(key);
      }
    }
    _suppressKeyedMirrors++;
    try {
      _emitKeys(changed);
    } finally {
      _suppressKeyedMirrors--;
    }
    unawaited(
      _serial(() => _runSnapshot(PrefsSnapshotCause.workOverlay, changed)),
    );
  }

  // ── 读 ──────────────────────────────────────────────────────────

  /// debug 专用：每个读入口读了哪个键就报一次（整表读报 [kWholeTableRead]，按前缀列键报
  /// `<前缀>*`）。app 用它核对「画面读到的」与「声明订阅的」；只在 assert 里调用，
  /// release 下不存在。
  static bool Function(String key)? debugOnRead;

  /// [debugOnRead] 里代表「读了整份偏好」的键。
  static const String kWholeTableRead = '*';

  /// 固定快照不是活状态，读它不报。
  bool _debugRead(String key) => isReadOnly || (debugOnRead?.call(key) ?? true);

  /// [key] 的生效原始编码值（叠加层接管的键取会话值）；没有这一行 = null。没装载过就读抛
  /// [PrefsNotLoadedError]（所有读入口都经这里或 [baseRawOf] / [effectiveSnapshot] /
  /// [keysWithPrefix]）。
  String? rawOf(String key) {
    requireLoaded();
    assert(_debugRead(key));
    return _live(key, _effectiveRaw(key));
  }

  String? _effectiveRaw(String key) =>
      _overlaid(key) ? _overlay!.overlayRaw(key) : _globalRaw(key);

  /// [key] 的**全局**原始编码值，不看叠加层。
  String? baseRawOf(String key) {
    requireLoaded();
    assert(_debugRead(key));
    return _live(key, _globalRaw(key));
  }

  /// 一条**库内形态**原始值（别的配置的 `profile_settings` 快照行、整表快照里的值）的读出
  /// 换算，与 [rawOf] 同一个换算：路径类键换成本机路径，其余原样。手里拿着快照又要当生效值
  /// 读的视图（阅读器设置按别的配置读）经它，不各自把逻辑路径当本机路径用。
  String liveValueOf(String key, String stored) => _live(key, stored)!;

  /// [key] 有没有生效值。
  bool containsKey(String key) => rawOf(key) != null;

  /// 类型化读：按 [key] 自己的编解码与默认值解码，同一原始值只解一次。
  T get<T>(PrefKey<T> key) {
    final String? raw = rawOf(key.name);
    if (raw == null) return key.defaultValue;
    final (String, Object?, Object?)? hit = _typed[key.name];
    if (hit != null && hit.$1 == raw && identical(hit.$2, key)) {
      return hit.$3 as T;
    }
    final T value = key.decode(raw);
    _typed[key.name] = (raw, key, value);
    return value;
  }

  /// 按 [defaultValue] 的类型解码（[PrefCodec.decode]）；没有这一行返回 [defaultValue]。
  T decode<T>(String key, T defaultValue) {
    final String? raw = rawOf(key);
    return raw == null ? defaultValue : PrefCodec.decode<T>(raw, defaultValue);
  }

  /// 不带类型提示的解码（[PrefCodec.decodeUntyped]），同一原始值只解一次；没有 = null。
  Object? getUntyped(String key) {
    final String? raw = rawOf(key);
    if (raw == null) return null;
    final (String, Object?)? hit = _untyped[key];
    if (hit != null && hit.$1 == raw) return hit.$2;
    final Object? value = PrefCodec.decodeUntyped(raw);
    _untyped[key] = (raw, value);
    return value;
  }

  /// 整份生效偏好的只读副本（全局值叠上当前会话）。
  Map<String, String> effectiveSnapshot() {
    requireLoaded();
    assert(_debugRead(kWholeTableRead));
    return _effectiveMap();
  }

  Map<String, String> _effectiveMap() {
    final PrefsOverlay? overlay = _overlay;
    final Map<String, String> global = _globalMap();
    if (overlay == null || _bypassOverlay != 0 || !overlay.isActive) {
      return Map<String, String>.unmodifiable(global);
    }
    return Map<String, String>.unmodifiable(<String, String>{
      for (final MapEntry<String, String> e in global.entries)
        if (!overlay.covers(e.key)) e.key: e.value,
      ...overlay.overlaySnapshot(),
    });
  }

  /// 生效键里以 [prefix] 开头的那些。
  Iterable<String> keysWithPrefix(String prefix) sync* {
    requireLoaded();
    assert(_debugRead('$prefix*'));
    final PrefsOverlay? overlay = _overlay;
    final bool overlaid =
        overlay != null && _bypassOverlay == 0 && overlay.isActive;
    for (final String key in _globalMap().keys) {
      if (!key.startsWith(prefix)) continue;
      if (overlaid && overlay.covers(key)) continue;
      yield key;
    }
    if (overlaid) {
      for (final String key in overlay.overlaySnapshot().keys) {
        if (key.startsWith(prefix)) yield key;
      }
    }
  }

  // ── 写 ──────────────────────────────────────────────────────────

  void _ensureWritable(String operation) {
    if (isReadOnly) {
      throw InvariantError('PrefsCore.$operation on a read-only snapshot');
    }
  }

  /// 写一个键的原始编码值：叠加层接管的键改道进会话，否则写全局。返回的 Future 之前
  /// 生效值已经是新值、信号已经发出；Future 完成 = 语句已执行（在事务里调时，落盘与否跟着
  /// 最外层事务：回滚了生效值自动退回库里的真值并再发一次信号）。
  Future<void> setRaw(String key, String raw) =>
      setRawMany(<String, String>{key: raw});

  /// [setRaw] 的多键版：一个逻辑设置的全部全局键同事务落盘。
  Future<void> setRawMany(Map<String, String> entries) {
    _ensureWritable('setRawMany');
    if (entries.isEmpty) return Future<void>.value();
    final Map<String, String> base = <String, String>{};
    final List<Future<void>> writes = <Future<void>>[];
    final Set<String> changed = <String>{};
    for (final MapEntry<String, String> e in entries.entries) {
      if (_overlaid(e.key)) {
        if (_overlay!.overlayRaw(e.key) != e.value) changed.add(e.key);
        writes.add(_overlay!.write(e.key, e.value));
        _overlaySnapshot = <String, String>{..._overlaySnapshot}
          ..[e.key] = e.value;
      } else {
        base[e.key] = e.value;
      }
    }
    _emitKeys(changed);
    if (base.isNotEmpty) {
      writes.add(
        _optimisticWrite(
          base,
          (PrefWriteTicket ticket) => _backing!.writePrefs(base, ticket),
        ),
      );
    }
    return writes.length == 1 ? writes.single : Future.wait<void>(writes);
  }

  /// 写**全局**行，不看叠加层（描述本安装 / 本设备的键：会话期间也必须落到全局那一份）。
  Future<void> setBaseRaw(String key, String raw) {
    _ensureWritable('setBaseRaw');
    final Map<String, String> entries = <String, String>{key: raw};
    return _optimisticWrite(
      entries,
      (PrefWriteTicket ticket) => _backing!.writePrefs(entries, ticket),
    );
  }

  /// 删**全局**行，不看叠加层。
  Future<void> removeBase(String key) {
    _ensureWritable('removeBase');
    return _optimisticWrite(<String, String?>{
      key: null,
    }, (PrefWriteTicket ticket) => _backing!.deletePrefRow(key, ticket));
  }

  /// 全局行的乐观写，落库由调用方自己做（[write] 里经连接的写入口 / 事务：比较后写、
  /// 重读合并后写这类不是「把这个值写下去」的写）。[entries]（null = 删除）从此刻起盖住
  /// 已提交值；[write] 结束（成功或抛出）时摘掉，生效值回到已提交层——[write] 里真正落库
  /// 的值由连接的提交报告推进，没写成的自动露出库里的真值。
  Future<T> optimistic<T>(
    Map<String, String?> entries,
    Future<T> Function() write,
  ) async {
    _ensureWritable('optimistic');
    final PrefWriteTicket ticket = _openTicket(entries);
    try {
      return await write();
    } finally {
      _closeTickets(<PrefWriteTicket>[ticket]);
    }
  }

  /// **测试夹具专用**：把一批现成的行并进已提交层、当作已装载（不读、不写持久层；没提到
  /// 的键不动）。它绕开了「先装载再读」，生产代码一处都不许引用——lint
  /// `fushi_preferences_via_prefs_core` 的 `seed-rows` 按解析出的方法钉死为 0；只读快照视图
  /// 上的内存内迁移用 [mergeIntoFixed]。缓存是整条连接共用的，所以这里只并入、不整表替换。
  /// 生效值变了的键照常发信号。
  void seedRows(Map<String, String> rows) => _mergeRows(rows);

  /// 只读快照实例（[PrefsCore.fixed]）上的内存内并入（迁移结果只留在这份视图里）。活连接
  /// 的缓存只由装载与提交报告推进，在它上面调直接抛。
  void mergeIntoFixed(Map<String, String> rows) {
    if (!isReadOnly) {
      throw InvariantError(
        'PrefsCore.mergeIntoFixed on a live cache: a live cache only advances '
        'through load() and commit reports',
      );
    }
    _mergeRows(rows);
  }

  void _mergeRows(Map<String, String> rows) {
    _loaded = true;
    if (_reconciledVersion < 0) _reconciledVersion = loadedVersion;
    final Map<String, String?> before = <String, String?>{
      for (final String key in rows.keys) key: _effectiveRaw(key),
    };
    _base.addAll(rows);
    _baseEpoch++;
    if (_loadsInFlight > 0) _journal.addAll(rows);
    _emitChangedSince(before);
  }

  /// 类型化写（[PrefKey.encode]；编码为 null 的值按删除处理）。
  Future<void> set<T>(PrefKey<T> key, T value) {
    final String? raw = key.encode(value);
    return raw == null ? remove(key.name) : setRaw(key.name, raw);
  }

  /// 按 [PrefCodec.encode] 写。
  Future<void> setEncoded(String key, Object? value) =>
      setRaw(key, PrefCodec.encode(value));

  /// 删一个键：叠加层接管的键删在会话里，否则删全局行。
  Future<void> remove(String key) {
    _ensureWritable('remove');
    if (_overlaid(key)) {
      final bool changed = _overlay!.overlayRaw(key) != null;
      final Future<void> write = _overlay!.write(key, null);
      _overlaySnapshot = <String, String>{..._overlaySnapshot}..remove(key);
      if (changed) _emitKeys(<String>{key});
      return write;
    }
    return removeBase(key);
  }

  // ── 在途层与提交报告 ──────────────────────────────────────────────

  /// 已提交层里每个键最后一次被哪个提交序号写过（删除也记）。
  final Map<String, int> _committedOrder = <String, int>{};
  int _lastOrder = 0;

  void _emitChangedSince(Map<String, String?> before) {
    final Set<String> changed = <String>{
      for (final MapEntry<String, String?> e in before.entries)
        if (_effectiveRaw(e.key) != e.value) e.key,
    };
    _emitKeys(changed);
  }

  PrefWriteTicket _openTicket(Map<String, String?> entries) {
    final PrefWriteTicket ticket = PrefWriteTicket._(
      Map<String, String?>.of(entries),
    );
    final Map<String, String?> before = <String, String?>{
      for (final String key in entries.keys) key: _effectiveRaw(key),
    };
    for (final String key in entries.keys) {
      (_pending[key] ??= <PrefWriteTicket>[]).add(ticket);
    }
    _emitChangedSince(before);
    return ticket;
  }

  void _dropTicket(PrefWriteTicket ticket) {
    if (!ticket._open) return;
    ticket._open = false;
    for (final String key in ticket._entries.keys) {
      final List<PrefWriteTicket>? pending = _pending[key];
      if (pending == null) continue;
      pending.remove(ticket);
      if (pending.isEmpty) _pending.remove(key);
    }
  }

  void _closeTickets(Iterable<PrefWriteTicket> tickets) {
    final Map<String, String?> before = <String, String?>{
      for (final PrefWriteTicket ticket in tickets)
        if (ticket._open)
          for (final String key in ticket._entries.keys)
            key: _effectiveRaw(key),
    };
    tickets.forEach(_dropTicket);
    _emitChangedSince(before);
  }

  Future<void> _optimisticWrite(
    Map<String, String?> entries,
    Future<void> Function(PrefWriteTicket ticket) write,
  ) async {
    final PrefWriteTicket ticket = _openTicket(entries);
    try {
      await write(ticket);
    } catch (_) {
      // 语句没执行成，或它所在的事务层回滚了（那一层已经通知过，重复摘是空操作）。
      _closeTickets(<PrefWriteTicket>[ticket]);
      rethrow;
    }
    if (!ticket._heldForCommit) {
      // 不发提交报告的持久层：Future 完成 = 已提交。
      commitBaseWrites(_lastOrder + 1, <PrefRowsWrite>[
        PrefRowsWrite(ticket._entries, ticket),
      ]);
    }
  }

  /// 持久层的提交报告：一个最外层事务已经提交，[writes] 是它按执行顺序改过的全局行。
  /// [order] 是这次提交在库里的串行序号（持久层在持有写锁时取，单调递增）：报告晚到（号小
  /// 的排在号大的后面到）时，不盖掉同一个键上号更大的提交。
  ///
  /// 整批先全部写进已提交层、摘掉对应的在途凭据，再对生效值变了的键的并集发**一次**信号：
  /// 监听者看不到应用了一半的事务。
  void commitBaseWrites(int order, List<PrefRowsWrite> writes) {
    if (order > _lastOrder) _lastOrder = order;
    final Map<String, String?> before = <String, String?>{
      for (final PrefRowsWrite write in writes)
        for (final String key in write.entries.keys) key: _effectiveRaw(key),
    };
    for (final PrefRowsWrite write in writes) {
      for (final MapEntry<String, String?> e in write.entries.entries) {
        if ((_committedOrder[e.key] ?? 0) > order) continue;
        _committedOrder[e.key] = order;
        final String? raw = e.value;
        if (raw == null) {
          _base.remove(e.key);
        } else {
          _base[e.key] = raw;
        }
        if (_loadsInFlight > 0) _journal[e.key] = raw;
      }
      final PrefWriteTicket? ticket = write.ticket;
      if (ticket != null) _dropTicket(ticket);
    }
    _emitChangedSince(before);
  }

  /// 持久层的回滚通知：[tickets] 所在的事务层回滚了，这些乐观写没有落库。摘掉它们，生效值
  /// 退回已提交层（变了的键发信号）。
  void abandonWrites(Iterable<PrefWriteTicket> tickets) =>
      _closeTickets(tickets);

  // ── 装载与快照替换 ────────────────────────────────────────────────

  /// 整表读进缓存（静默：按键信号照发，不算快照替换）。启动装载与「只想重读一遍」用。
  Future<void> load() {
    _ensureWritable('load');
    return _serial(() => _reload(null));
  }

  /// 全局表被整体换过：整表重读，按键 diff 发信号，按登记顺序重放 [PrefMirror]，再发
  /// [PrefsSnapshotReplaced]。同一时刻只跑一条替换管线（与叠加层进出串行）。
  Future<void> reload(PrefsSnapshotCause cause) {
    _ensureWritable('reload');
    assert(
      cause != PrefsSnapshotCause.workOverlay,
      'workOverlay is emitted by the overlay itself',
    );
    return _serial(() => _reload(cause));
  }

  /// 别的进程改过才重载：现读一行水位，与上次对账的值不同就 [reload]
  /// （[PrefsSnapshotCause.crossProcess]）。返回是否重载过。
  Future<bool> reloadIfVersionChanged() async {
    final String? key = versionKey;
    if (key == null || isReadOnly) return false;
    final int persisted = _decodeVersion(await _backing!.readVersionRow());
    if (persisted == _reconciledVersion) return false;
    await reload(PrefsSnapshotCause.crossProcess);
    // 对齐到刚读到的值：读与重载之间又有人写的话，下一次仍能看出来。
    _reconciledVersion = persisted;
    return true;
  }

  /// 把水位行重读进缓存并对齐对账值。装载之后本进程自己又写过（一次性修复）时调一次，
  /// 否则「水位不同 = 别的进程改过」会在下一次检查时误报。
  Future<void> syncVersionWatermark() async {
    final String? key = versionKey;
    if (key == null || isReadOnly) return;
    _reconciledVersion = _decodeVersion(await _rereadBaseRow(key));
  }

  /// 缓存里的水位值（最近一次装载 / [syncVersionWatermark] 读到的；0 = 没装载过）。
  int get loadedVersion {
    final String? key = versionKey;
    return key == null ? 0 : _decodeVersion(_base[key]);
  }

  static int _decodeVersion(String? raw) =>
      raw == null ? 0 : PrefCodec.decode<int>(raw, 0);

  /// 从持久层按行重读 [keys]（别的进程会写、本进程又要读的少数键），返回生效值变了的键。
  @rawPrefOpaqueAccess
  Future<Set<String>> reloadKeys(Iterable<String> keys) async {
    _ensureWritable('reloadKeys');
    final Set<String> changed = <String>{};
    for (final String key in keys) {
      final String? before = _effectiveRaw(key);
      await _rereadBaseRow(key);
      if (_effectiveRaw(key) != before) changed.add(key);
    }
    _emitKeys(changed);
    return changed;
  }

  /// 整表装载 / [seedRows] 每落一次加一：按行重读据此知道「读在路上时已提交层被整份换过」。
  int _baseEpoch = 0;

  /// 把 [key] 这一行从持久层重读进已提交层，返回落进去的值。
  ///
  /// 读是异步的：读在路上时这条连接又提交过这个键（提交报告先到）、或整表被重新装载过，
  /// 手里这个值可能是那之前的——不落，重读一遍（提交报告只在提交之后发，所以之后发起的读
  /// 至少看得到那次提交）。与 [commitBaseWrites] 的序号守卫是同一条规则：已提交层只往新走。
  @rawPrefAccess
  Future<String?> _rereadBaseRow(String key) async {
    while (true) {
      final int order = _committedOrder[key] ?? 0;
      final int epoch = _baseEpoch;
      final String? raw = await _backing!.readPref(key);
      if ((_committedOrder[key] ?? 0) != order || _baseEpoch != epoch) continue;
      if (raw == null) {
        _base.remove(key);
      } else {
        _base[key] = raw;
      }
      return raw;
    }
  }

  /// 最近一条替换管线（重载 / 叠加层进出，含镜像重放）跑完时。在管线里（某个镜像的
  /// 重放中）问，得到的是这条管线里就地跑的嵌套替换（镜像装上了作品会话之类）跑完时。
  Future<void> get settled =>
      (Zone.current[_pipelineZoneKey] == this ? _nestedTail : _pipelineTail) ??
      Future<void>.value();

  Future<void>? _nestedTail;

  Future<void> _serial(Future<void> Function() body) {
    // 管线里的镜像再触发装载 / 叠加层进出时就地跑，不排到自己后面等自己。
    if (Zone.current[_pipelineZoneKey] == this) {
      final Future<void> run = body();
      final Future<void>? previous = _nestedTail;
      final Future<void> tail =
          (previous == null ? run : previous.then((_) => run)).catchError(
            (Object _) {},
          );
      _nestedTail = tail;
      unawaited(
        tail.whenComplete(() {
          if (identical(_nestedTail, tail)) _nestedTail = null;
        }),
      );
      return run;
    }
    Future<void> start() =>
        runZoned(body, zoneValues: <Object?, Object?>{_pipelineZoneKey: this});
    final Future<void>? previous = _pipelineTail;
    // 空闲时也隔一个微任务再起跑（调用方——叠加层的 notifyListeners——先走完），但那个
    // 微任务属于调用方当前的 zone。
    final Future<void> run = previous == null
        ? Future<void>.microtask(start)
        : previous.then((_) => start());
    final Future<void> tail = run.catchError((Object _) {});
    _pipelineTail = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_pipelineTail, tail)) _pipelineTail = null;
      }),
    );
    return run;
  }

  Future<void> _reload(PrefsSnapshotCause? cause) async {
    final Map<String, String> before = Map<String, String>.of(_effectiveMap());
    _loadsInFlight++;
    final Map<String, String> all;
    try {
      all = await _backing!.readAllPrefs();
    } finally {
      _loadsInFlight--;
    }
    _base
      ..clear()
      ..addAll(all);
    for (final MapEntry<String, String?> e in _journal.entries) {
      final String? raw = e.value;
      if (raw == null) {
        _base.remove(e.key);
      } else {
        _base[e.key] = raw;
      }
    }
    if (_loadsInFlight == 0) _journal.clear();
    _baseEpoch++;
    _loaded = true;
    _reconciledVersion = loadedVersion;
    final Map<String, String> after = _effectiveMap();
    final Set<String> changed = <String>{
      for (final MapEntry<String, String> e in after.entries)
        if (before[e.key] != e.value) e.key,
      for (final String key in before.keys)
        if (!after.containsKey(key)) key,
    };
    if (cause == null) {
      _emitKeys(changed);
      return;
    }
    _suppressKeyedMirrors++;
    try {
      _emitKeys(changed);
    } finally {
      _suppressKeyedMirrors--;
    }
    await _runSnapshot(cause, changed);
  }

  Future<void> _runSnapshot(
    PrefsSnapshotCause cause,
    Set<String> changedKeys,
  ) async {
    final PrefsSnapshotReplaced event = PrefsSnapshotReplaced(
      cause: cause,
      changedKeys: Set<String>.unmodifiable(changedKeys),
      generation: ++_generation,
    );
    for (final PrefMirror mirror in List<PrefMirror>.of(_mirrors)) {
      if (!mirror.causes.contains(cause)) continue;
      await _applyMirror(mirror, cause);
    }
    for (final void Function(PrefsSnapshotReplaced) listener
        in List<void Function(PrefsSnapshotReplaced)>.of(_snapshotListeners)) {
      try {
        listener(event);
      } catch (e, stack) {
        errorSink('PrefsCore.snapshotListener', e, stack);
      }
    }
  }

  Future<void> _applyMirror(
    PrefMirror mirror,
    PrefsSnapshotCause? cause,
  ) async {
    try {
      await mirror.apply(cause);
    } catch (e, stack) {
      errorSink('PrefMirror(${mirror.name})', e, stack);
    }
  }

  // ── 订阅 ────────────────────────────────────────────────────────

  void _emitKeys(Set<String> keys) {
    if (keys.isEmpty) return;
    for (final String key in keys) {
      _typed.remove(key);
      _untyped.remove(key);
    }
    void call(void Function() listener, String where) {
      try {
        listener();
      } catch (e, stack) {
        errorSink(where, e, stack);
      }
    }

    for (final String key in keys) {
      final List<void Function()>? listeners = _keyListeners[key];
      if (listeners == null) continue;
      for (final void Function() listener in List<void Function()>.of(
        listeners,
      )) {
        call(listener, 'PrefsCore.keyListener($key)');
      }
    }
    if (_prefixListeners.isNotEmpty) {
      for (final (String prefix, void Function() listener)
          in List<(String, void Function())>.of(_prefixListeners)) {
        if (keys.any((String key) => key.startsWith(prefix))) {
          call(listener, 'PrefsCore.prefixListener($prefix)');
        }
      }
    }
    for (final void Function(Set<String>) listener
        in List<void Function(Set<String>)>.of(_changeListeners)) {
      try {
        listener(keys);
      } catch (e, stack) {
        errorSink('PrefsCore.changeListener', e, stack);
      }
    }
    if (_suppressKeyedMirrors == 0) {
      for (final PrefMirror mirror in List<PrefMirror>.of(_mirrors)) {
        if (mirror.keys.any(keys.contains)) {
          unawaited(_applyMirror(mirror, null));
        }
      }
    }
  }

  /// [key] 的生效值变了就回调（同步，在写入调用栈里）。
  void addKeyListener(String key, void Function() listener) =>
      (_keyListeners[key] ??= <void Function()>[]).add(listener);

  /// 撤掉 [addKeyListener]。
  void removeKeyListener(String key, void Function() listener) {
    final List<void Function()>? listeners = _keyListeners[key];
    if (listeners == null) return;
    listeners.remove(listener);
    if (listeners.isEmpty) _keyListeners.remove(key);
  }

  /// 任何以 [prefix] 开头的键的生效值变了就回调（一批变化只回调一次）。
  void addPrefixListener(String prefix, void Function() listener) =>
      _prefixListeners.add((prefix, listener));

  /// 撤掉 [addPrefixListener]。
  void removePrefixListener(String prefix, void Function() listener) =>
      _prefixListeners.removeWhere(
        ((String, void Function()) entry) =>
            entry.$1 == prefix && entry.$2 == listener,
      );

  /// 任何键的生效值变了就回调，带这一批变了的键。
  void addChangeListener(void Function(Set<String> keys) listener) =>
      _changeListeners.add(listener);

  /// 撤掉 [addChangeListener]。
  void removeChangeListener(void Function(Set<String> keys) listener) =>
      _changeListeners.remove(listener);

  /// 偏好快照被整体换掉后回调（镜像已重放完）。
  void addSnapshotListener(
    void Function(PrefsSnapshotReplaced event) listener,
  ) => _snapshotListeners.add(listener);

  /// 撤掉 [addSnapshotListener]。
  void removeSnapshotListener(
    void Function(PrefsSnapshotReplaced event) listener,
  ) => _snapshotListeners.remove(listener);

  /// 已发生的快照替换次数。
  int get snapshotGeneration => _generation;

  /// 登记一份从偏好派生的进程状态。[applyNow] 时立刻按当前偏好推导一次。
  PrefMirrorRegistration registerMirror(
    PrefMirror mirror, {
    bool applyNow = true,
  }) {
    _mirrors.add(mirror);
    return PrefMirrorRegistration._(
      this,
      mirror,
      applyNow ? _applyMirror(mirror, null) : Future<void>.value(),
    );
  }

  /// 已登记的镜像名（登记顺序）。
  List<String> get mirrorNames => <String>[
    for (final PrefMirror mirror in _mirrors) mirror.name,
  ];
}
