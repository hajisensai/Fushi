/// 按 [ImageProvider] 缓存一张图的派生分析结果（封面取色种子、背景图主体位置…）
/// 的唯一一份实现。与设计系统无关（纯数据层）。
///
/// 每个实例在构造时登记进 [ImageAnalysisCache.evictEverywhere]：同路径覆盖写图
/// 后的 `evictLocalCoverCache` 一次清掉所有这类缓存里该图的结果，新加的缓存只要
/// 用这个类就不会漏清（此前的封面取色缓存就漏了：换封面后卡面一直是旧封面的色，
/// 直到重启）。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'package:fushi/src/utils/cover_provider_epoch.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/image_provider_rgba.dart'
    show ImageLoadFailure;

/// 分析一张图；[loadTimeout] 是等图片加载的超时（null = 不设）。三种结局：
/// - 返回值：结论；
/// - 返回 null：「没有结论」（无可用像素、没有清楚的主体…）；
/// - 抛 [ImageLoadFailure]：图本身加载不出来（解码失败、网络错误、超时）。
/// 抛别的任何东西都是分析实现自己的错，见 [ImageAnalysisCache]。
typedef ImageAnalysis<T extends Object> =
    Future<T?> Function(ImageProvider image, Duration? loadTimeout);

/// 分析实现出错时的上报口：[cache] 是出错缓存的名字。
typedef ImageAnalysisErrorReporter =
    void Function(String cache, Object error, StackTrace stack);

void _logAnalysisError(String cache, Object error, StackTrace stack) =>
    ErrorLogService.instance.log('ImageAnalysisCache[$cache]', error, stack);

/// 一条已有定论的缓存项：[value] 为 null 时，[failed] 区分「分析出错」与
/// 「没有结论 / 图加载不出来」。
typedef _Entry<T> = ({T? value, bool failed});

/// 已算好的按最近使用淘汰（LRU，上限 [capacity]）；正在算的请求共用一个 Future，
/// 不计入上限（同一时刻在屏的卡片数量本身有限）。
///
/// 结局怎么记（调用方拿到的都是「值或 null」，null 一律按各自的默认画法画）：
/// - 结论、没有结论：记住；
/// - 图加载不出来（[ImageLoadFailure]）：记 null、不再重试，也不记日志——坏图 /
///   断网是常态，显示它的 `Image` 自己会报；
/// - 其余异常（原生内核拒收、isolate 出错、实现里的 bug）：经 [reportError] 记进
///   错误日志（带栈），并单独标成 [hasFailed]。同一张图同一个实现再算一遍结果
///   不会变，所以本次运行内不重试、不刷屏；但它不是「没有结论」，不混进同一个值里。
///
/// 换图：[evict] 丢掉已有定论的与正在算的。正在算的那份回来时按
/// [CoverProviderEpoch] 校验（开算时记下代际号，回来时不一致 = 期间换过图，与
/// `CoverProbeMemo` 同一口径）：旧图的结果不进缓存，也不交给等它的调用方，而是
/// 接着算新图、把**新图**的结果交回去——挂在屏上等结果的卡片拿到的永远是当前
/// 这张图的结论，不会因为恰好在途中换图而落回默认画法。
class ImageAnalysisCache<T extends Object> {
  ImageAnalysisCache({
    required this.name,
    required ImageAnalysis<T> analyze,
    this.capacity = 256,
    ImageAnalysisErrorReporter reportError = _logAnalysisError,
  }) : assert(capacity > 0),
       _analyze = analyze,
       _reportError = reportError {
    _instances.add(WeakReference<ImageAnalysisCache<Object>>(this));
  }

  /// 缓存的名字（只用于错误日志的来源）。
  final String name;

  /// 所有实例（弱引用：测试里临时建的缓存不被这张表留住）。
  static final List<WeakReference<ImageAnalysisCache<Object>>> _instances =
      <WeakReference<ImageAnalysisCache<Object>>>[];

  /// 换图后清掉每个缓存里 [provider] 的结果（`evictLocalCoverCache` 调）。
  /// 调用方须先推进 [CoverProviderEpoch]，让飞行中的旧结果作废。
  static void evictEverywhere(ImageProvider provider) {
    _instances.removeWhere(
      (WeakReference<ImageAnalysisCache<Object>> r) => r.target == null,
    );
    for (final WeakReference<ImageAnalysisCache<Object>> ref in _instances) {
      ref.target?.evict(provider);
    }
  }

  final ImageAnalysis<T> _analyze;
  final ImageAnalysisErrorReporter _reportError;

  /// 最多保留多少个已算好的结果。
  final int capacity;

  /// 等图片加载的超时；null = 不设超时。
  ///
  /// 缓存是进程级的，按设计不随页面销毁。组件测试跑在 FakeAsync 里，真实图永远
  /// 加载不完，10 秒超时定时器会挂到 widget 树销毁之后（`A Timer is still
  /// pending`）。测试套件统一置 null（`test/flutter_test_config.dart` 的
  /// `installNoCoverSeedLoadTimeout`）：加载不完的请求只是一直挂着。
  @visibleForTesting
  Duration? loadTimeout = const Duration(seconds: 10);

  // 默认 Map 按插入顺序迭代，命中时删了重插即「最近使用」。
  final Map<ImageProvider, _Entry<T>> _done = <ImageProvider, _Entry<T>>{};

  /// 正在算的请求，连同开算时的代际号（代际号对不上的不再共用，见 [resolve]）。
  final Map<ImageProvider, ({int epoch, Future<T?> future})> _pending =
      <ImageProvider, ({int epoch, Future<T?> future})>{};

  /// 当前缓存的已有定论的条目数（测试用）。
  @visibleForTesting
  int get length => _done.length;

  /// 已经有定论（结论 / 没有结论 / 加载不出来 / 分析出错都算）。
  bool isResolved(ImageProvider image) => _done.containsKey(image);

  /// 这张图的分析出过错（已记进错误日志，见类注释）。
  bool hasFailed(ImageProvider image) => _done[image]?.failed ?? false;

  /// 已算好的结果；没算过 / 没有结论 / 出错返回 null。
  T? peek(ImageProvider image) {
    final _Entry<T>? entry = _done.remove(image);
    if (entry == null) return null;
    _done[image] = entry;
    return entry.value;
  }

  /// 结果（已有定论直接给，否则算一次；同一代的并发请求共用一份）。
  Future<T?> resolve(ImageProvider image) {
    if (_done.containsKey(image)) return Future<T?>.value(peek(image));
    final int epoch = CoverProviderEpoch.of(image);
    final ({int epoch, Future<T?> future})? pending = _pending[image];
    if (pending != null && pending.epoch == epoch) return pending.future;
    final Future<T?> future = _compute(image, epoch);
    _pending[image] = (epoch: epoch, future: future);
    return future;
  }

  Future<T?> _compute(ImageProvider image, int epoch) async {
    T? value;
    (Object, StackTrace)? failure;
    try {
      value = await _analyze(image, loadTimeout);
    } on ImageLoadFailure {
      value = null;
    } catch (error, stack) {
      failure = (error, stack);
    }
    // 自己那条在途记录（期间换过图、新一代已经开算时，表里是别人的，不动）。
    if (_pending[image]?.epoch == epoch) _pending.remove(image);
    if (CoverProviderEpoch.of(image) != epoch) {
      // 期间换过图：手上是旧图的结果（或旧图上出的错），改算新图。
      return resolve(image);
    }
    if (failure != null) _reportError(name, failure.$1, failure.$2);
    _put(image, (value: value, failed: failure != null));
    return value;
  }

  void _put(ImageProvider image, _Entry<T> entry) {
    _done.remove(image);
    _done[image] = entry;
    while (_done.length > capacity) {
      _done.remove(_done.keys.first);
    }
  }

  /// 直接写入一条结果（测试用；正常路径经 [resolve]）。
  @visibleForTesting
  void store(ImageProvider image, T? value) =>
      _put(image, (value: value, failed: false));

  /// 丢掉 [image] 已有定论的与正在算的结果（换图后由 [evictEverywhere] 调）。
  void evict(ImageProvider image) {
    _done.remove(image);
    _pending.remove(image);
  }

  /// 清空（测试用）。
  @visibleForTesting
  void clear() {
    _done.clear();
    _pending.clear();
  }
}
