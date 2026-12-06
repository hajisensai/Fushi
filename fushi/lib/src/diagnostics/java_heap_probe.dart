// 内存采样探针（[PreviousExitLog.startMemorySampling]）：Android Java 堆用量 `java=已用/上限MB`。
//
// BUG-5910：漫画阅读器 WebView 拦截响应的页图字节经平台通道在 Java 堆里各拷一份（每张一两 MB），
// 堆顶到 `maxMemory`（常见 256 MB）就 `OutOfMemoryError` 闪退。采样里只有进程 RSS / anon / malloc，
// Java 堆涨不涨看不出来，闪退报告分不清「Java 堆到顶」与「原生 / 图形内存」。
//
// Java 堆的用量只有 JVM 自己知道（`Runtime.totalMemory - freeMemory`），读它要过平台通道（异步），
// 而采样探针是同步的：探针交出最近一次读数，[JavaHeapProbe.start] 的定时器在后台按
// [kJavaHeapRefreshInterval] 刷新。刷新间隔比 30 s 的采样密得多，因为这类泄漏几秒就能把堆顶满，
// 崩前最后一次采样要看到的是崩前几秒的堆，不是半分钟前的。

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:fushi_platform/fushi_channels.dart';

/// Java 堆读数的刷新间隔（一次通道往返在主线程上是微秒级）。
const Duration kJavaHeapRefreshInterval = Duration(seconds: 5);

/// 一次 Java 堆读数（字节）。
@immutable
class JavaHeapReading {
  const JavaHeapReading({required this.usedBytes, required this.maxBytes});

  final int usedBytes;
  final int maxBytes;

  /// `java=已用/上限MB`。
  String describe() => 'java=${usedBytes >> 20}/${maxBytes >> 20}MB';
}

/// 把 `ProcessExitChannel.javaHeap` 的返回值解析成读数；形状不对返回 null。
@visibleForTesting
JavaHeapReading? parseJavaHeapPayload(Object? payload) {
  if (payload is! Map) return null;
  final Object? used = payload['used'];
  final Object? max = payload['max'];
  if (used is! int || max is! int || used < 0 || max <= 0) return null;
  return JavaHeapReading(usedBytes: used, maxBytes: max);
}

/// Android Java 堆探针：同步交出最近一次读数，后台定时刷新。
abstract final class JavaHeapProbe {
  static JavaHeapReading? _last;
  static Timer? _timer;
  static bool _refreshing = false;

  /// 开始后台刷新（只在 Android 主引擎上有意义；重复调用无副作用）。
  static void start({MethodChannel? channel, bool? isAndroid}) {
    if (!(isAndroid ?? Platform.isAndroid) || _timer != null) return;
    final MethodChannel target = channel ?? FushiChannels.processExit;
    unawaited(refresh(target));
    _timer = Timer.periodic(
      kJavaHeapRefreshInterval,
      (_) => unawaited(refresh(target)),
    );
  }

  /// 读一次 Java 堆。通道没装（`:popup` 等引擎）就停掉定时器；读失败保留上一次读数。
  static Future<void> refresh(MethodChannel channel) async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final JavaHeapReading? reading = parseJavaHeapPayload(
        await channel.invokeMethod<Object?>('javaHeap'),
      );
      if (reading != null) _last = reading;
    } on MissingPluginException {
      stop();
    } on PlatformException {
      // 取证不能变成新的错误源：这一轮没读到，下一轮再读。
    } finally {
      _refreshing = false;
    }
  }

  /// 停止刷新并清掉读数（测试用；生产进程活多久采多久）。
  static void stop() {
    _timer?.cancel();
    _timer = null;
  }

  @visibleForTesting
  static void resetForTest() {
    stop();
    _last = null;
    _refreshing = false;
  }

  /// [MemoryProbe]：`java=已用/上限MB`；还没读到（非 Android / 通道没装）返回 null。
  static String? probe() => _last?.describe();
}
