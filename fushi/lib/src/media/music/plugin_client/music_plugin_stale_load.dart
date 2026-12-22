/// 插件页面「先给上次的、再换新的」加载（stale-while-revalidate）：[MusicPluginSource] 的
/// `cachedXxx` 给上次成功的结果（磁盘缓存），`xxx` 向插件取新的。纯加载逻辑，与设计系统无关。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

/// 返回先就绪的那一份：缓存命中且早于新结果到达时先给缓存，之后新结果经 [onFresh] 交回
/// （页面换上它）；新结果失败而缓存已给出时经 [onFreshError] 报告、页面保留缓存。缓存没有
/// （或读取失败）时就等新结果，新结果的失败照常抛给调用方。
///
/// 给出了缓存时调 [onCachedShown]（页面据此显示「刷新中」）。
///
/// 读缓存失败不是用户要处理的错误（旧版本格式、文件损坏等），经 [onCacheError] 交调用方记日志，
/// 按没有缓存处理。
Future<T> musicPluginStaleThenFresh<T>({
  required Future<T?> cached,
  required Future<T> fresh,
  required void Function(T fresh) onFresh,
  required void Function(Object error) onFreshError,
  void Function(Object error)? onCacheError,
  void Function()? onCachedShown,
}) {
  final Completer<T> first = Completer<T>();
  bool gaveCached = false;
  cached.then(
    (T? v) {
      if (v == null || first.isCompleted) return;
      gaveCached = true;
      first.complete(v);
      onCachedShown?.call();
    },
    onError: (Object e) {
      onCacheError?.call(e);
    },
  );
  fresh.then(
    (T v) {
      if (!first.isCompleted) {
        first.complete(v);
      } else if (gaveCached) {
        onFresh(v);
      }
    },
    onError: (Object e, StackTrace st) {
      if (!first.isCompleted) {
        first.completeError(e, st);
      } else if (gaveCached) {
        onFreshError(e);
      }
    },
  );
  return first.future;
}

/// 读缓存失败的日志（[musicPluginStaleThenFresh] 的 `onCacheError` 缺省用它）。
void logMusicPluginCacheError(Object error) {
  debugPrint('music plugin cache read failed: $error');
}
