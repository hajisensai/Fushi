/// 根注册表 [RootRegistry]（第 3 批 D2-core，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1「运行期解析」）。
///
/// 设计稿把它放在 fushi_engine；这里放在 fushi_core，因为读写路径列的不只是引擎：
/// `fushi_audio`（有声书 / 字幕书仓库）等只依赖 fushi_core 的包同样要在仓库边界换算，
/// 依赖方向不允许它们反向引用引擎。它是纯 Dart（只做字符串换算），放哪一层都不碰平台。
///
/// 库里的路径列存逻辑路径 [StoredPath]（`fushi-root://` / `fushi-src://` / `fushi-ext:`
/// / URI）。把它变成本机文件路径的**唯一**地方是这里的 [RootRegistry.resolve]；把选择器
/// / 扫描器 / 对端交来的绝对路径写进库前，经 [RootRegistry.toStored] 换成逻辑路径。两个
/// 方向的换算规则只有一份（fushi_core `StoredPathMapper`，v183 迁移用同一份）。
///
/// 宿主在根解析完成后登记（app：`AppPaths` 解析后、开库前；服务端：`ServerPaths`）；库里定义
/// 的根（来源根 `media_sources.root_path`、下载根偏好 `download_save_root`）在开库后登记并随
/// 库变化更新（[bindDatabaseDefinedRoots]）。每个 isolate 一份：没登记
/// 就解析是编程错误，直接抛 [InvariantError]，不静默兜底（落错目录比抛异常更难查）。
library;

import 'dart:async';
import 'dart:isolate';

import 'package:fushi_failures/fushi_failures.dart' show InvariantError;
import 'package:fushi_subtitle_ref/fushi_subtitle_ref.dart';
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart'
    show runIsolateJob;
import 'package:meta/meta.dart' show visibleForTesting;

import '../database/database.dart';
import '../database/database_background_work.dart'
    show DatabaseWorkCancelledException, DatabaseWorkToken;
import '../database/database_host_context.dart';
import '../database/stored_path_roots.dart';
import '../prefs/prefs_core.dart';
import 'stored_path.dart';
import 'stored_path_mapper.dart';
import 'stored_path_shape.dart';
import 'stored_path_values.dart';

/// 根注册表（见库文档）。
final class RootRegistry {
  RootRegistry._();

  StorageRootTable? _roots;
  DatabaseDefinedRoots _databaseRoots = DatabaseDefinedRoots.none;
  FushiDatabase? _boundDatabase;
  StoredPathMapper? _mapper;
  StoredPathMapper? _rootDefinitionMapper;

  /// 宿主登记过受管根没有。
  bool get isRegistered => _roots != null;

  /// 当前的换算器（根或来源变了就换新的）。
  StoredPathMapper get mapper =>
      _mapper ??
      (throw InvariantError(
        'RootRegistry: storage roots are not registered in this isolate; the '
        'host must call rootRegistry.registerRoots(...) before resolving '
        'stored paths',
      ));

  /// 宿主登记的受管根表。没登记时抛 [InvariantError]（同 [mapper]）。
  StorageRootTable get hostRoots {
    mapper; // 没登记就抛 InvariantError。
    return _roots!;
  }

  /// 登记（或在数据根迁移后重新登记）本宿主的受管根（含同一处的别名写法与默认下载根）。
  void registerRoots(StorageRootTable roots) {
    _roots = roots;
    _rebuild();
  }

  /// 登记库里定义的根（本地来源根、下载根偏好），整体替换。
  void registerDatabaseRoots(DatabaseDefinedRoots roots) {
    _databaseRoots = roots;
    if (_roots != null) _rebuild();
  }

  void _rebuild() {
    // 与 v183 `d2/*` 段同一个拼法（fushi_core `buildStoredPathMapper`）；运行期没有旧根
    // 提示（iOS 旧容器只在迁移时认）。
    _mapper = buildStoredPathMapper(_roots!, _databaseRoots);
    _rootDefinitionMapper = rootDefinitionMapper(_roots!, _databaseRoots);
  }

  /// [path] 在本机上的绝对路径（[UriPath] 原样）。根 / 来源没登记时抛
  /// [UnresolvableStoredPathException]。
  String resolve(StoredPath path) => mapper.resolve(path);

  /// [path] 为 null 时 null，否则同 [resolve]。
  String? resolveNullable(StoredPath? path) =>
      path == null ? null : mapper.resolve(path);

  /// 同 [resolve]，解析不了（来源已删、宿主没有该根）时 null。
  String? tryResolve(StoredPath path) => mapper.tryResolve(path);

  /// [path] 为 null 或解析不了时 null，否则同 [resolve]。
  String? tryResolveNullable(StoredPath? path) =>
      path == null ? null : mapper.tryResolve(path);

  /// 路径值元素 [element]（路径清单 / 播放列表 / 快照封面 / 字幕文件）在本机的路径：元素为
  /// null、读不出（[UnreadablePathElement]，不指向任何文件）或本机解析不了时 null。
  String? tryResolveElement(StoredPathElement? element) => switch (element) {
    final StoredPath path => mapper.tryResolve(path),
    UnreadablePathElement() || null => null,
  };

  /// 本机读文件 / 判存在用的路径文本：[path] 为 null（列里没有路径）或本机解析不了（来源已删、
  /// 宿主没有该根）时是空串——两种情形在读者那里是同一个「本机没有这个文件」分支（空串哨兵
  /// 列 `video_books.video_path`、`epub_books.extract_dir`……在 v182 就是这个约定）。
  ///
  /// 没有「解析不了就返回逻辑路径文本」的回退（设计 §3.1）。用途限于本机文件：
  /// - 只用来起名字（标题 / 文件名推断）用 [storedPathNamingText]；
  /// - 出 wire 的字段用 [tryResolve]，解析不了就不发该字段（或按协议发 null）；
  /// - 写回库传原来的 [StoredPath]，**不得**把这里的结果再经 [toStored] 写回（解析不了时
  ///   是空串，会把路径抹掉）；
  /// - 认身份（同一个文件）比 [StoredPath] 本身（值相等），不比这里的文本。
  ///
  /// [path] 也可以是路径值的元素：读不出的元素（[UnreadablePathElement]）不指向任何文件，
  /// 同样是空串。
  String localPathOrEmpty(StoredPathElement? path) =>
      tryResolveElement(path) ?? '';

  /// [paths] 逐个 [localPathOrEmpty]：下标不变（cue 的文件下标、播放列表的集号按它排），
  /// 读不出 / 本机解析不了的元素是空串。同 [localPathOrEmpty]，结果不得再经 [toStored] 写回。
  List<String> localPathsOrEmpty(Iterable<StoredPathElement> paths) => <String>[
    for (final StoredPathElement path in paths) localPathOrEmpty(path),
  ];

  /// 把一个本机绝对路径（或 URI、或已是逻辑路径的文本）换成要写进库的 [StoredPath]。
  /// [value] 不得为空。
  StoredPath toStored(String value) => mapper.classify(value);

  /// 把一个**根的定义**（下载根偏好与它的历史）换成 [StoredPath]：不能相对 `downloads`
  /// 根自己表达（见 fushi_core `rootDefinitionMapper`）。
  StoredPath toStoredRootDefinition(String value) {
    mapper; // 没登记就抛 InvariantError（同 [mapper]）。
    return _rootDefinitionMapper!.classify(value);
  }

  /// [values] 逐个 [toStored]（刚落盘 / 选择器交来的一组本机路径，顺序不变）。
  List<StoredPath> toStoredAll(Iterable<String> values) => <StoredPath>[
    for (final String value in values) toStored(value),
  ];

  /// [value] 为 null 或空串时 null，否则同 [toStored]。
  StoredPath? toStoredNullable(String? value) =>
      value == null || value.isEmpty ? null : mapper.classify(value);

  /// [db] 是本注册表绑定的库（[bindDatabaseDefinedRoots]）时，现读它定义的根并整体替换。
  ///
  /// fushi_core 里改来源表 / 下载根偏好的写入口都在**自己的事务里改完之后**（库里定义的根
  /// 已经是新的）与**最外层事务结束之后**（提交或回滚）各调一次：写入口返回时注册表已经是
  /// 新的，紧接着写进来的路径按新根判（不依赖异步的 `tableUpdates` 流）；回滚后回到库里的
  /// 真值。别的库（备份副本、合并预览）的写入不动注册表。
  Future<void> refreshDatabaseRootsOf(FushiDatabase db) async {
    if (!identical(db, _boundDatabase)) return;
    registerDatabaseRoots(await readDatabaseDefinedRoots(db));
  }

  /// 回到没登记的状态（测试用）。
  @visibleForTesting
  void reset() {
    _boundDatabase = null;
    _roots = null;
    _databaseRoots = DatabaseDefinedRoots.none;
    _mapper = null;
    _rootDefinitionMapper = null;
  }
}

/// 本 isolate 的根注册表。
final RootRegistry rootRegistry = RootRegistry._();

/// 本 isolate 根登记的可发送快照：起 isolate 的入口在起跑前 [IsolateRootsSnapshot.capture]，
/// 子 isolate 在跑任何调用方代码之前 [adopt]。
///
/// 只给 fushi_core 里起 isolate 的入口用（[runIsolateWithRoots] / [computeWithRoots] /
/// `spawnOwnedIsolate` / `spawnJobScopedIsolate`），`fushi_core.dart` 不导出它：调用方不自己
/// 拼「裸起 isolate + 手动登记」，只有这几个入口（lint `fushi_isolate_with_roots`）。
///
/// 子 isolate 里登记的是起跑那一刻的快照；后台计算期间宿主改根（数据根迁移、改下载根）不会
/// 同步进去，这与改根前要先停掉后台任务的现有约束一致。
final class IsolateRootsSnapshot {
  IsolateRootsSnapshot._(this._roots, this._databaseRoots);

  /// 取本 isolate 当前的登记（没登记时快照也是「没登记」）。
  factory IsolateRootsSnapshot.capture() =>
      IsolateRootsSnapshot._(rootRegistry._roots, rootRegistry._databaseRoots);

  final StorageRootTable? _roots;
  final DatabaseDefinedRoots _databaseRoots;

  /// 在当前（新起的）isolate 里按快照登记。快照是「没登记」时什么都不做。
  void adopt() {
    final StorageRootTable? roots = _roots;
    if (roots == null) return;
    rootRegistry
      ..registerDatabaseRoots(_databaseRoots)
      ..registerRoots(roots);
  }
}

/// 在后台 isolate 里跑 [computation]，先把本 isolate 的根登记（宿主受管根 + 库里定义的根）
/// 原样带过去再跑。
///
/// 裸 `Isolate.run` / `compute` 起的 isolate 静态字段是全新的，[rootRegistry] 没登记：闭包里
/// （含它**传递调用**到的任何函数）一碰路径列的换算就抛 [InvariantError]。所以凡是能走到 fushi_core
/// 的代码（依赖闭包含 fushi_core 的包：app、引擎、服务端……），一次性后台计算一律经这里或
/// [computeWithRoots]，常驻 / 按任务起的 worker 经 `spawnOwnedIsolate` / `spawnJobScopedIsolate`，
/// 不直接调 `Isolate.run` / `Isolate.spawn` / `compute`（lint `fushi_isolate_with_roots`，
/// packages/fushi_lints）。本 isolate 没登记时子 isolate 同样没登记。
Future<R> runIsolateWithRoots<R>(
  FutureOr<R> Function() computation, {
  String? debugName,
}) {
  final IsolateRootsSnapshot roots = IsolateRootsSnapshot.capture();
  return Isolate.run<R>(() {
    roots.adopt();
    return computation();
  }, debugName: debugName);
}

/// Flutter `compute(callback, message)` 的等价物，另外带上根登记（同 [runIsolateWithRoots]）。
///
/// 与在调用点写 `runIsolateWithRoots(() => callback(message))` 的区别：这里的闭包建在本函数
/// 里，只捕获 [callback]、[message] 与根快照；调用点的闭包会捕获调用方整个作用域的上下文
/// （同一方法里别的闭包引用了 `this` 时连 `this` 一起发过去，碰上不可发送的字段就抛）。
Future<R> computeWithRoots<M, R>(
  FutureOr<R> Function(M message) callback,
  M message, {
  String? debugName,
}) {
  final IsolateRootsSnapshot roots = IsolateRootsSnapshot.capture();
  return Isolate.run<R>(() {
    roots.adopt();
    return callback(message);
  }, debugName: debugName);
}

/// 共享回信信封版的按任务 worker（`fushi_isolate_reply` 的 `runIsolateJob`：进度消息、可中止、
/// 失败以原异常对象过边界）的带根入口，签名与 `runIsolateJob` 相同。
///
/// `runIsolateJob` 在零依赖包里、不认识根登记，裸调起的 isolate 一碰路径列换算就抛（同
/// [runIsolateWithRoots] 的说明），所以能走到 fushi_core 的代码一律经这里（lint
/// `fushi_isolate_with_roots` 把裸 `runIsolateJob` 列为禁用入口）。[job] 须是顶层 / 静态函数，
/// 包装闭包建在本函数里，只捕获 [job] 与根快照。
Future<R> runIsolateJobWithRoots<A, R>(
  FutureOr<R> Function(A argument, void Function(Object? progress) emit) job,
  A argument, {
  void Function(Object? progress)? onProgress,
  Future<Object>? abort,
  String debugName = 'isolate-job',
}) {
  final IsolateRootsSnapshot roots = IsolateRootsSnapshot.capture();
  return runIsolateJob<A, R>(
    (A arg, void Function(Object? progress) emit) {
      roots.adopt();
      return job(arg, emit);
    },
    argument,
    onProgress: onProgress,
    abort: abort,
    debugName: debugName,
  );
}

/// 只用来**起名字**（标题、专辑名从文件名 / 目录名推断）的路径文本：本机解析得了用本机
/// 路径，否则用逻辑路径里的相对段 / 外部路径 / URI——文件名与上级目录名在两种写法里相同。
/// [path] 为 null（没有路径）或是读不出的路径值元素（[UnreadablePathElement]）时空串。不得拿它
/// 开文件、出 wire 或写回库。
String storedPathNamingText(StoredPathElement? path) => switch (path) {
  null || UnreadablePathElement() => '',
  final StoredPath stored =>
    rootRegistry.tryResolve(stored) ??
        switch (stored) {
          RootedPath(:final String rel) || SourcePath(:final String rel) => rel,
          ExternalPath(:final String absolute) => absolute,
          UriPath(:final String uri) => uri,
        },
};

/// 字幕来源 [source] 在本机的运行时身份（播放器的选择状态、互联 / 状态同步的 wire 值）：
/// 不是路径的态原样，本地字幕文件是本机路径；本地文件读不出（[UnreadablePathElement]）或本机
/// 解析不了（宿主没有该根 / 来源）时 null——调用方按「文件不在」处理，出 wire 时不发该值。没有
/// 来源（[source] 为 null）同样 null：要区分「无偏好」与「有来源但本机给不出」（同步导出就要），
/// 看 [source] 本身是不是 null。
///
/// 写回库**不得**把这里的结果再经 [storedSubtitleSourceOf] 绕一圈：没改的值传库里原来的
/// [StoredSubtitleSource]。
SubtitleTrackRef? localSubtitleTrackOf(StoredSubtitleSource? source) =>
    source?.toTrackRef(rootRegistry.tryResolveElement);

/// [localSubtitleTrackOf] 的 wire 编码（[SubtitleTrackRef.persisted]）；null 同上。
String? localSubtitleSourceText(StoredSubtitleSource? source) =>
    localSubtitleTrackOf(source)?.persisted;

/// 字幕来源里字幕文件在本机的路径；不是文件（关闭 / 内嵌轨 / host 外挂）、没有来源、文件读不出
/// 或本机解析不了时 null。
String? localSubtitleFileOf(StoredSubtitleSource? source) => switch (source) {
  StoredSubtitleFile(:final StoredPathElement path) =>
    rootRegistry.tryResolveElement(path),
  _ => null,
};

/// [localSubtitleTrackOf] 的逆：本机运行时身份（播放器 / 对端交来的选择）→ 库内模型，本地文件
/// 经写入边界判根（[RootRegistry.toStored]）。
StoredSubtitleSource storedSubtitleSourceOfTrack(SubtitleTrackRef ref) =>
    StoredSubtitleSource.fromTrackRef(ref, rootRegistry.toStored);

/// [storedSubtitleSourceOfTrack] 的 wire 文本版：[local] 是 [SubtitleTrackRefCodec] 编码。空 /
/// 纯空白是「无偏好」，要可空结果用 [storedSubtitleSourceOrNull]；这里与 [StoredSubtitleSource
/// .parse] 同口径，读成原样保留的 [SubtitleTrackUnrecognized]（不抛）。
StoredSubtitleSource storedSubtitleSourceOf(String local) =>
    storedSubtitleSourceOfTrack(
      SubtitleTrackRef.parse(local) ?? SubtitleTrackUnrecognized(local),
    );

/// 打开历史快照封面（[MediaOpenSnapshot.image]）的本机文本形态（`MediaItem.imageUrl`）：
/// 远端地址原样，本地封面是本机路径的 `file://` URI；封面读不出（[UnreadablePathElement]）或
/// 本机解析不了时 null（不显示封面）。同 [localSubtitleSourceText]，结果不得再经
/// [storedImageUrlOf] 写回没改过的值。
String? localImageUrlOf(StoredPathElement image) => switch (image) {
  UriPath(:final String uri) => uri,
  _ => switch (rootRegistry.tryResolveElement(image)) {
    final String path => FileUriPathCodec.fileUriOf(path),
    null => null,
  },
};

/// [localImageUrlOf] 的逆：`MediaItem.imageUrl`（http(s) 地址或本地封面的 `file://` URI）
/// → 库内 [StoredPath]，本地封面经写入边界判根。[local] 不得为空。
StoredPath storedImageUrlOf(String local) =>
    rootRegistry.toStored(FileUriPathCodec.filePathOf(local) ?? local);

/// [storedSubtitleSourceOf] 的可空版：[local] 为 null / 空白（没有选择）时 null。
StoredSubtitleSource? storedSubtitleSourceOrNull(String? local) =>
    switch (SubtitleTrackRef.parse(local)) {
      null => null,
      final SubtitleTrackRef ref => storedSubtitleSourceOfTrack(ref),
    };

/// [bindDatabaseDefinedRoots] 的绑定；这一代连接关闭时 [cancel]。
final class DatabaseRootsBinding {
  DatabaseRootsBinding._(this._db, this._tables, this._snapshots);

  final FushiDatabase _db;
  final StreamSubscription<void> _tables;
  final void Function(PrefsSnapshotReplaced event) _snapshots;

  /// 解除绑定：不再跟随这条连接。库里定义的根默认保留最后一次读到的值；[forgetRoots] 为
  /// true 且注册表此刻仍绑在这条连接上时一并清掉（测试库随库关闭清场，见
  /// `FushiDatabase.forTesting*`）。注册表已改绑别的库时不动它。
  ///
  /// 不等表更新订阅的取消结果：它没有要等的收尾（drift 的表更新流取消即止，交回的是
  /// 根 Zone 里早已完成的 future）。订阅上在途的那次重读是本连接登记的后台工作
  /// （[bindDatabaseDefinedRoots]），关库的封口 + quiesce 才是「它已退出」的保证。等那个
  /// 根 Zone 的 future 只会把关库方此后的续体挪出它自己的 Zone（widget 测试的假异步里
  /// 关库因此永远走不完）。
  Future<void> cancel({bool forgetRoots = false}) {
    _db.prefsCore.removeSnapshotListener(_snapshots);
    if (identical(rootRegistry._boundDatabase, _db)) {
      rootRegistry._boundDatabase = null;
      if (forgetRoots) {
        rootRegistry.registerDatabaseRoots(DatabaseDefinedRoots.none);
      }
    }
    unawaited(_tables.cancel());
    return Future<void>.value();
  }
}

/// 把 [db] 里定义的根（本地来源根、下载根偏好，fushi_core [readDatabaseDefinedRoots]）登记进
/// [rootRegistry]，并跟着它们的变化更新。三条路各管一种变化：
///
/// - **本连接**的写入：fushi_core 的写入口在写完后同步刷新（[RootRegistry.refreshDatabaseRootsOf]，
///   `FushiDatabase.insertMediaSource` / `deleteMediaSource` / 偏好写入口），写入口返回时注册表已是新的；
/// - **同一 isolate 里别的写法**（直接对表下语句）：`tableUpdates` 流兜底；
/// - **别的进程 / 连接**：来源表写入与下载根偏好都抬跨进程水位 `prefs_version`，本进程的偏好
///   缓存按水位重载（[PrefsSnapshotCause.crossProcess] 等）后在这里重读。
///
/// 返回的绑定在这一代连接关闭时取消。
///
/// 第二条路只兜写库方自己没刷新的变化（[FushiDatabase.watchDefinedRootsChangedUnhandled]）：
/// 本连接事务里的写（偏好写一律如此，来源表的增删也是）由写入口在事务结束后自己重读；
/// 来源表的改行不改根，不重读。
///
/// 变化驱动的重读跑在**引起变化的那一方**的 Zone 里，drift 的连接绑定换回 [db] 自己
/// （[_refreshZone]）：
///
/// - 表更新订阅的回调不进订阅方的 Zone（[_callbacksInDispatcher]）——drift 的表更新流是同步
///   广播，回调就跑在写库的那一方（事务则是提交方）的调用栈与 Zone 里；偏好快照回调本来就
///   在触发重载的那一方的 Zone 里被调。重读因此与写库方同进同退：widget 测试里用例体（假
///   时钟）写的，重读也在假时钟里被 pump 推完；`runAsync` 里写的，在真事件循环里跑完。
///   钉死任何一个 Zone 都不对：订阅 / 开库 / 构造库的 Zone 与之后谁写库无关，重读落在另一个
///   时钟里就会与写库方在 drift 的执行器锁上交错——一方的续体排进没人推的队列，锁永远不放，
///   关库永远等不到。订阅不暂停（不用 `asyncMap`）：暂停后积压的更新改由恢复方的 Zone 投递，
///   重读之间的先后由 [_SerialRefresh] 排。
/// - 写库方在 drift 的作用域里（事务提交时派发表更新）、或在那里绑定（测试库在 `beforeOpen`
///   里绑，`FushiDatabase` 的 `_bindsDefinedRootsOnOpen`）时，那个 Zone 带着只在作用域内有效
///   的执行器；重读换回库的常规执行器，作用域结束后发出的语句才等得到结果。首读仍走开库中的
///   执行器（开库中普通查询会等开库完成，互等）。
Future<DatabaseRootsBinding> bindDatabaseDefinedRoots(FushiDatabase db) async {
  rootRegistry._boundDatabase = db;
  rootRegistry.registerDatabaseRoots(await readDatabaseDefinedRoots(db));
  // 变化驱动的重读是这条连接上的后台工作（[FushiDatabase.runBackgroundWork]）：关库先封口、
  // 再等它退出，不会有漏登记的读打在正在关的库上。关库打断的那一次（
  // [DatabaseWorkCancelledException]）就是这条绑定的终点——绑定随连接一起解除，没有要
  // 重读的了；别的失败照常冲出。
  final _SerialRefresh refresh = _SerialRefresh(
    () => _refreshZone(db).run(() async {
      try {
        await db.runBackgroundWork<void>(
          'rootRegistry.refreshDatabaseRoots',
          (DatabaseWorkToken _) => rootRegistry.refreshDatabaseRootsOf(db),
        );
      } on DatabaseWorkCancelledException {
        return;
      }
    }),
  );

  final StreamSubscription<void> tables = Zone.current
      .fork(specification: _callbacksInDispatcher)
      .run(
        () => db.watchDefinedRootsChangedUnhandled().listen(
          (void _) => refresh.request(),
        ),
      );
  void onSnapshot(PrefsSnapshotReplaced event) {
    if (!event.baseReplaced) return;
    refresh.request();
  }

  db.prefsCore.addSnapshotListener(onSnapshot);
  return DatabaseRootsBinding._(db, tables, onSnapshot);
}

/// 重读排成一列：在跑时再来的请求合并成跑完后的一次（重读读的是整份现状，合并不丢变化），
/// 两次重读不并发——并发时后发的可能先读完，先发的读到的旧根反把它盖掉。补跑的那一次接着
/// 在前一次的 Zone 里跑。
final class _SerialRefresh {
  _SerialRefresh(this._run);

  final Future<void> Function() _run;
  bool _running = false;
  bool _again = false;

  void request() {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      do {
        _again = false;
        await _run();
      } while (_again);
    } finally {
      _running = false;
    }
  }
}

/// 按它 fork 出来的 Zone 里 listen 的订阅，数据 / 错误回调不进入那个 Zone，留在派发方的
/// Zone 里跑（见 [bindDatabaseDefinedRoots]）。只覆写回调的执行（`runUnary` / `runBinary`，
/// 流派发数据与错误用的就是这两个）；`run` 照常进入，listen 本身在那里建立订阅。回调抛出的
/// 错误仍交给那个 Zone 的未捕获错误处理（即绑定方的 Zone）。
const ZoneSpecification _callbacksInDispatcher = ZoneSpecification(
  runUnary: _runUnaryInDispatcher,
  runBinary: _runBinaryInDispatcher,
);

R _runUnaryInDispatcher<R, T>(
  Zone self,
  ZoneDelegate parent,
  Zone zone,
  R Function(T arg) f,
  T arg,
) => f(arg);

R _runBinaryInDispatcher<R, T1, T2>(
  Zone self,
  ZoneDelegate parent,
  Zone zone,
  R Function(T1 arg1, T2 arg2) f,
  T1 arg1,
  T2 arg2,
) => f(arg1, arg2);

/// drift 存「当前连接使用者」的 Zone 键（drift `lib/src/runtime/api/connection_user.dart`
/// 的 `_zoneRootUserKey`，`resolvedEngine` 据它把查询路由到 `beforeOpen` / 事务的执行器）。
/// 写入口都在事务里写，提交时的表更新就在事务的 Zone 里派发，不换回来的话重读打在已结束的
/// 事务上（drift：`A transaction was used after being closed`）。drift 版本在 pubspec 钉在
/// 2.33.x；键改名时 `root_registry_test` 里经写入口写来源表 / 下载根偏好的用例会照此变红。
const Symbol _driftConnectionUserKey = #DatabaseConnectionUser;

/// 当前（引起变化的那一方的）Zone，但 drift 的连接绑定换回 [db] 本身：在 `beforeOpen` /
/// 事务作用域里时，在这个 Zone 里发的查询走库的常规执行器，不走只在那个作用域里有效的
/// 执行器；作用域外等同于当前 Zone。
Zone _refreshZone(FushiDatabase db) => Zone.current.fork(
  zoneValues: <Object?, Object?>{_driftConnectionUserKey: db},
);

/// 写入边界遇到解不开的值（值本该是 JSON 却解不开）：路径类值落库前必须经形态换算，换不了
/// 就不写——把未换算的绝对路径写进库会绕开类型守卫（设计 §3.1）。这是调用方的编程错误
/// （写入方自己产出的值），不是数据损坏，所以抛出、不吞。
final class UnstorablePathValueException implements Exception {
  /// 见字段。
  const UnstorablePathValueException(this.shape, this.value, this.cause);

  /// 值的形态。
  final PathValueShape shape;

  /// 解不开的值。
  final String value;

  /// 形态换算抛出的原因。
  final FormatException cause;

  @override
  String toString() =>
      'UnstorablePathValueException(${shape.runtimeType}): ${cause.message}';
}

/// 写入边界：值 [value] 里按形态 [shape] 找到的每个本机路径换成逻辑路径文本（`StoredPath`
/// 编码）。编码 / JSON 列与路径类偏好值落库前调；JSON 解不开时抛
/// [UnstorablePathValueException]（不把未换算的值写进库）。
String storePathValue(PathValueShape shape, String value) {
  try {
    return shape.rewrite(value, _storing(shape));
  } on FormatException catch (e) {
    throw UnstorablePathValueException(shape, value, e);
  }
}

/// 偏好原始值（带 `PrefCodec` 标签）的 [storePathValue]。
String storePrefPathValue(PathValueShape shape, String raw) {
  try {
    return rewritePrefPathValue(raw, shape, _storing(shape));
  } on FormatException catch (e) {
    throw UnstorablePathValueException(shape, raw, e);
  }
}

/// 偏好原始值（带 `PrefCodec` 标签）的读取边界（[storePrefPathValue] 的逆：逻辑路径文本 →
/// 本机路径）。整个值解不开时原值交回并计数（[PathValueReadDiagnostics]）。
String resolvePrefPathValue(PathValueShape shape, String raw) {
  try {
    return rewritePrefPathValue(raw, shape, _resolving);
  } on FormatException catch (e) {
    PathValueReadDiagnostics.record(
      'preference ${shape.runtimeType}',
      e.message,
    );
    return raw;
  }
}

PathElementMapper _storing(PathValueShape shape) => StoringPathElements(
  shape is RootDefinitionShape
      ? rootRegistry.toStoredRootDefinition
      : rootRegistry.toStored,
);

const PathElementMapper _resolving = ResolvingPathElements(_tryResolve);

String? _tryResolve(StoredPath path) => rootRegistry.tryResolve(path);
