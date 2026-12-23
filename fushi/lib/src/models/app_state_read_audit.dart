/// 漏订审计：build 里读了一项 AppModel / 偏好状态，却没有写进自己声明的订阅。
///
/// 页面与组件只跟着自己声明的状态重建（[AppModelScope]、`appProvider.select` ……）。声明是
/// 手写的，漏一项画面就停在旧值，编译器和类型都看不出来。这里在 debug 下核对两份清单：
///
/// * **读到的**：[PrefsCore.debugOnRead]（偏好读取的唯一漏斗）与 [AppStateReadAudit.reportRead]
///   （`AppModel` 自己的可变状态）报上来的键，记在当时正在 build 的那个元素上。LayoutBuilder /
///   sliver 的 builder 闭包在布局阶段跑，记在跑它的那个元素上。
/// * **订了的**：声明的 `select` 求值时读到的键。
///
/// 每帧结束时，从读的那个元素往上找到最近一个**声明了订阅的元素**（[BasePageState] 子类、
/// watch 过 [AuditedAppProvider] / [AuditedServiceProvider] 的 Consumer），一路上谁都没订
/// 这个键就报 [UndeclaredAppStateRead]：测试直接红，开发时进控制台。
///
/// 不算读：回调、initState / didChangeDependencies、provider 的 create、select 里的读取。
/// 明知不随状态重建的一次性读取包在 [readWithoutSubscribing] 里，写明理由。
///
/// 全部入口只在 assert 里调用，profile / release 下没有任何开销。
library;

// 包一层 provider 才拦得到「谁在什么时候订了哪几项」，riverpod 2 没有给这件事的公开扩展点；
// 只转发给被包的那个，不改它的行为。升级 riverpod 时要连同这个文件一起核对。
// ignore_for_file: invalid_use_of_internal_member, subtype_of_sealed_class

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Node 是 ProviderListenable.addListener / read 的参数类型，没有公开导出。
// ignore: implementation_imports
import 'package:flutter_riverpod/src/internals.dart' show Node;
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi_core/fushi_core.dart' show PrefsCore;

/// 一份声明的订阅读到过哪些键。订阅每次重算都继续往里记（条件分支里后来才读到的键也算）。
final class DeclaredReads {
  /// 空清单。[carries] 另外认下一批不靠求值记录的键（整体订阅：[everythingRead] 等）。
  DeclaredReads([this._carries]);

  /// 随每一次 AppModel 通知重建：任何键都算订了。
  DeclaredReads.everything() : _carries = everythingRead;

  final bool Function(String key)? _carries;

  /// 任何键。
  static bool everythingRead(String key) => true;

  /// 偏好表里的任何键。
  static bool anyPref(String key) => !key.startsWith(kAppModelStateKeyPrefix);

  final Set<String> _keys = <String>{};

  bool _covers(String key) =>
      _keys.contains(key) || (_carries?.call(key) ?? false);

  /// 执行 [body]，把期间的读取记成「订了」。
  T record<T>(T Function() body) {
    if (!kDebugMode) return body();
    AppStateReadAudit._recording.add(this);
    try {
      return body();
    } finally {
      AppStateReadAudit._recording.removeLast();
    }
  }
}

/// 在 build 里读一项状态但**有意**不经声明的订阅。[why] 写明为什么不会停在旧值、或停在
/// 旧值为什么没有问题。
T readWithoutSubscribing<T>(String why, T Function() read) {
  assert(why.trim().isNotEmpty);
  return kDebugMode ? DeclaredReads().record(read) : read();
}

/// build 里读了没订的状态。
final class UndeclaredAppStateRead extends Error {
  /// 见字段。
  UndeclaredAppStateRead({
    required this.key,
    required this.reader,
    required this.owner,
    required this.callers,
  });

  /// 偏好键名，或 `AppModel.<状态>`。
  final String key;

  /// 读它的组件类型。
  final Type reader;

  /// 该由谁订：最近一个声明了订阅的页面 / 组件。
  final Type owner;

  /// 读取处的调用栈（只留本仓的几帧）。
  final String callers;

  @override
  String toString() =>
      '$owner 的 build 读了「$key」却没有订阅它：这项状态变了，画面会停在旧值。\n'
      '${reader == owner ? '' : '读它的是子组件 $reader。\n'}'
      '把它写进 $owner 的 AppModelScope / appProvider.select；确实只读一次、不必跟着变的，'
      '用 readWithoutSubscribing 写明理由。\n$callers';
}

final class _Audited {
  /// 自己声明过订阅。
  bool declares = false;
  final Set<DeclaredReads> declared = <DeclaredReads>{};

  /// 已核对过、订了的键。
  final Set<String> settled = <String>{};

  /// 已报过的键。
  final Set<String> reported = <String>{};
}

typedef _PendingRead = ({StackTrace stack, bool byBuilderClosure});

/// 见库文档。
abstract final class AppStateReadAudit {
  static final List<DeclaredReads> _recording = <DeclaredReads>[];
  static final Expando<_Audited> _elements = Expando<_Audited>(
    'AppStateReadAudit',
  );
  static final Map<Element, Map<String, List<_PendingRead>>> _pending =
      <Element, Map<String, List<_PendingRead>>>{};
  static bool _installed = false;
  static bool _verdictScheduled = false;
  static Element? _lastRebuilt;

  /// 同一元素同一个键一帧里留几处调用栈：够在「provider 里读的」之外认出直接读的那处。
  static const int _kStacksPerKey = 8;

  /// DevTools 的「Track widget builds」要独占重建钩子（已有人占着它就断言失败）：要用它时
  /// 带 `--dart-define=FUSHI_APP_STATE_READ_AUDIT=false` 起 app。
  static const bool _enabled = bool.fromEnvironment(
    'FUSHI_APP_STATE_READ_AUDIT',
    defaultValue: true,
  );

  /// 接上读取漏斗与重建钩子。只在 debug 下有效；`main()` 与测试套件各调一次。
  static void install() {
    assert(() {
      if (!_enabled) return true;
      _installed = true;
      PrefsCore.debugOnRead = reportRead;
      _armRebuildHook();
      return true;
    }());
  }

  /// 框架只有一个重建钩子；别人（测试、DevTools）占用期间让给它，空出来再接回。
  static void _armRebuildHook() => debugOnRebuildDirtyWidget ??= _onRebuild;

  static void _onRebuild(Element element, bool _) => _lastRebuilt = element;

  /// [key] 刚被读了一次。
  static bool reportRead(String key) {
    if (!_installed) return true;
    if (_recording.isNotEmpty) {
      _recording.last._keys.add(key);
      return true;
    }
    _armRebuildHook();
    final (Element, bool)? reading = _readingElement();
    if (reading == null) return true;
    final (Element element, bool byBuilderClosure) = reading;
    if (_elements[element]?.settled.contains(key) ?? false) return true;
    final List<_PendingRead> reads =
        (_pending[element] ??= <String, List<_PendingRead>>{})[key] ??=
            <_PendingRead>[];
    if (reads.length < _kStacksPerKey) {
      reads.add((
        stack: StackTrace.current,
        byBuilderClosure: byBuilderClosure,
      ));
    }
    if (!_verdictScheduled) {
      _verdictScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) => _judge());
    }
    return true;
  }

  /// 此刻正在跑谁的 build；第二项 = 布局阶段的 builder 闭包（要再看调用栈排除生命周期方法）。
  static (Element, bool)? _readingElement() {
    final Element? last = _lastRebuilt;
    if (last != null && last.mounted && last.debugDoingBuild) {
      return (last, false);
    }
    final Object? creator = RenderObject.debugActiveLayout?.debugCreator;
    final Element? host = creator is DebugCreator ? creator.element : last;
    if (host == null || !host.mounted) return null;
    return (host.owner?.debugBuilding ?? false) ? (host, true) : null;
  }

  static _Audited _of(Element element) => _elements[element] ??= _Audited();

  /// [element] 声明了订阅 [declared]。
  static bool declare(Element element, DeclaredReads declared) {
    _of(element)
      ..declares = true
      ..declared.add(declared);
    return true;
  }

  static bool _declareForBuilding(DeclaredReads declared) {
    if (!_installed) return true;
    _armRebuildHook();
    final Element? last = _lastRebuilt;
    if (last is ConsumerStatefulElement &&
        last.mounted &&
        last.debugDoingBuild) {
      declare(last, declared);
    }
    return true;
  }

  static void _judge() {
    _verdictScheduled = false;
    final Map<Element, Map<String, List<_PendingRead>>> pending =
        Map<Element, Map<String, List<_PendingRead>>>.of(_pending);
    _pending.clear();
    for (final MapEntry<Element, Map<String, List<_PendingRead>>> entry
        in pending.entries) {
      final Element reader = entry.key;
      if (!reader.mounted) continue;
      final List<Element> chain = _chainToOwner(reader);
      final Element owner = chain.last;
      if (!(_elements[owner]?.declares ?? false)) continue;
      for (final MapEntry<String, List<_PendingRead>> read
          in entry.value.entries) {
        final String key = read.key;
        if (chain.any((Element e) => _covers(e, key))) {
          _of(reader).settled.add(key);
          continue;
        }
        final String? callers = _directRead(read.value);
        if (callers == null || !_of(owner).reported.add(key)) continue;
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: UndeclaredAppStateRead(
              key: key,
              reader: reader.widget.runtimeType,
              owner: owner.widget.runtimeType,
              callers: callers,
            ),
            library: 'fushi',
            context: ErrorDescription('核对 build 读到的状态与声明的订阅'),
          ),
        );
      }
    }
  }

  /// [reader] 到最近一个声明了订阅的祖先（含两端）；路由 / 弹层边界之外的祖先重建带不动它，
  /// 不再往上找。
  static List<Element> _chainToOwner(Element reader) {
    final List<Element> chain = <Element>[reader];
    if (_elements[reader]?.declares ?? false) return chain;
    reader.visitAncestorElements((Element ancestor) {
      if (ancestor.widget is Overlay) return false;
      chain.add(ancestor);
      return !(_elements[ancestor]?.declares ?? false);
    });
    return chain;
  }

  static bool _covers(Element element, String key) {
    final _Audited? audited = _elements[element];
    if (audited != null &&
        audited.declared.any((DeclaredReads d) => d._covers(key))) {
      return true;
    }
    final Object? listenable = switch (element.widget) {
      final AnimatedWidget w => w.listenable,
      final ValueListenableBuilder<Object?> w => w.valueListenable,
      _ => null,
    };
    return listenable is StateKeyListenable && listenable.listensTo(key);
  }

  static final RegExp _lifecycleFrame = RegExp(
    r'\.(initState|didChangeDependencies|didUpdateWidget|createState|'
    r'deactivate|dispose|reassemble) \(',
  );

  static final RegExp _builderFrame = RegExp(
    r'ChildBuilderDelegate\.build \(|_LayoutBuilderElement\.',
  );

  /// [reads] 里第一处真在 build 里直接读的调用栈摘要；全在 provider 的 create 里、或在
  /// 挂载子组件的生命周期方法里 = null。
  static String? _directRead(List<_PendingRead> reads) {
    for (final _PendingRead read in reads) {
      final List<String> frames = '${read.stack}'.split('\n');
      bool direct = !read.byBuilderClosure;
      for (final String frame in frames) {
        if (frame.contains('ProviderElementBase.buildState')) {
          direct = false;
          break;
        }
        if (!read.byBuilderClosure) {
          if (frame.contains('ComponentElement.performRebuild')) break;
          continue;
        }
        if (_lifecycleFrame.hasMatch(frame)) break;
        if (_builderFrame.hasMatch(frame)) {
          direct = true;
          break;
        }
      }
      if (!direct) continue;
      return frames
          .where(
            (String f) =>
                f.contains('package:fushi/') &&
                !f.contains('app_state_read_audit.dart') &&
                !f.contains('preferences_repository.dart'),
          )
          .take(6)
          .join('\n');
    }
    return null;
  }
}

/// `select` 的订阅：选择函数读到的键记成「订了」，记在订它的那个组件上。
final class _AuditedSelector<Selected>
    with ProviderListenable<Selected>, AlwaysAliveProviderListenable<Selected> {
  _AuditedSelector(this._watched, this._plain, this._declared, this._source);

  /// 选择函数包过一层记录的那份，只用来订阅。
  final ProviderListenable<Selected> _watched;

  /// 原样的那份：`ref.read(p.select(…))` 不是订阅，读到的键照常算读。
  final ProviderListenable<Selected> _plain;
  final DeclaredReads _declared;
  final Object _source;

  /// 正在经 `select` 订的 provider：它内部先整体订 provider 再挑值，那一次不是整体订阅。
  static Object? _selecting;

  static bool _takeSelecting(Object provider) {
    if (!identical(_selecting, provider)) return false;
    _selecting = null;
    return true;
  }

  @override
  ProviderSubscription<Selected> addListener(
    Node node,
    void Function(Selected? previous, Selected next) listener, {
    required void Function(Object error, StackTrace stackTrace)? onError,
    required void Function()? onDependencyMayHaveChanged,
    required bool fireImmediately,
  }) {
    if (node is ProviderContainer) {
      AppStateReadAudit._declareForBuilding(_declared);
    }
    _selecting = _source;
    try {
      return _watched.addListener(
        node,
        listener,
        onError: onError,
        onDependencyMayHaveChanged: onDependencyMayHaveChanged,
        fireImmediately: fireImmediately,
      );
    } finally {
      _selecting = null;
    }
  }

  @override
  Selected read(Node node) => _plain.read(node);
}

/// [AuditedAppProvider] / [AuditedServiceProvider] 共用：整体订与 `select` 都留下声明。
mixin _AuditedSubscriptions<T> on AlwaysAliveProviderBase<T> {
  /// 整体 watch 它的组件跟着哪些键重建。
  DeclaredReads get _whole;

  @override
  AlwaysAliveProviderListenable<Selected> select<Selected>(
    Selected Function(T value) selector,
  ) {
    final AlwaysAliveProviderListenable<Selected> plain = super.select(
      selector,
    );
    if (!kDebugMode) return plain;
    final DeclaredReads declared = DeclaredReads();
    return _AuditedSelector<Selected>(
      super.select((T value) => declared.record(() => selector(value))),
      plain,
      declared,
      this,
    );
  }

  @override
  ProviderSubscription<T> addListener(
    Node node,
    void Function(T? previous, T next) listener, {
    required void Function(Object error, StackTrace stackTrace)? onError,
    required void Function()? onDependencyMayHaveChanged,
    required bool fireImmediately,
  }) {
    assert(() {
      if (!_AuditedSelector._takeSelecting(this) && node is ProviderContainer) {
        AppStateReadAudit._declareForBuilding(_whole);
      }
      return true;
    }());
    return super.addListener(
      node,
      listener,
      onError: onError,
      onDependencyMayHaveChanged: onDependencyMayHaveChanged,
      fireImmediately: fireImmediately,
    );
  }
}

/// 应用模型的 provider（`appProvider`）。
// ignore: subtype_of_sealed_class
final class AuditedAppProvider<T extends ChangeNotifier>
    extends ChangeNotifierProvider<T>
    with _AuditedSubscriptions<T> {
  /// 同 [ChangeNotifierProvider]。
  AuditedAppProvider(super.create);

  @override
  final DeclaredReads _whole = DeclaredReads.everything();

  /// 在 build 里取句柄 = 声明「画面不含它的状态」，之后读到的都要另外订。
  @override
  AlwaysAliveRefreshable<T> get notifier {
    assert(AppStateReadAudit._declareForBuilding(DeclaredReads()));
    return super.notifier;
  }
}

/// 一个域服务的 provider（`app_model.dart` 顶部那一组）。跟着服务自己的通知重建；服务替别人
/// 读的偏好变了它不一定通知，所以经服务读到的偏好键照样要订。
// ignore: subtype_of_sealed_class
final class AuditedServiceProvider<T> extends Provider<T>
    with _AuditedSubscriptions<T> {
  /// 同 [Provider]；[carries] = 哪些键一变它必定通知（偏好仓库自己：任何偏好）。
  AuditedServiceProvider(super.create, {bool Function(String key)? carries})
    : _whole = DeclaredReads(carries);

  @override
  final DeclaredReads _whole;
}
