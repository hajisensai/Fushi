/// 一块条目合成一次提交，坏的那几条不拖垮整块。
library;

import 'dart:math' show min;

import 'package:fushi_core/fushi_core.dart'
    show DatabaseWorkCancelledException, FushiDatabase;

/// 用 [commit] 提交 [items]，返回与 [items] 同序的结果。
///
/// [commit] 必须整批原子（一个事务）：抛出即这一批什么都没落库。抛出时对半拆开重来，直到
/// 剩下单独一条仍失败，交给 [onFailed] 给出它的结果（或由它抛出，停在这里：前面的已经
/// 落库）。没有坏条目时就是一次提交；每条坏的多出约 log2(块大小) 次。
///
/// 库要关（[DatabaseWorkCancelledException]）不是条目的错，不拆不记，原样抛出。
Future<List<R>> commitIsolatingFailures<T, R>(
  List<T> items, {
  required Future<List<R>> Function(List<T> items) commit,
  required R Function(T item, Object error, StackTrace stackTrace) onFailed,
}) async {
  if (items.isEmpty) return <R>[];
  try {
    return await commit(items);
  } on DatabaseWorkCancelledException {
    rethrow;
  } catch (error, stack) {
    if (items.length == 1) return <R>[onFailed(items.single, error, stack)];
  }
  final int half = items.length ~/ 2;
  return <R>[
    for (final List<T> part in <List<T>>[
      items.sublist(0, half),
      items.sublist(half),
    ])
      ...await commitIsolatingFailures(
        part,
        commit: commit,
        onFailed: onFailed,
      ),
  ];
}

/// 依次对 [items] 各跑一次 [write]，每 [blockSize] 个合进 [database] 的一个事务：事务数与
/// 监听者收到的变更按块计。后一个依赖前一个写下的状态、不能重排重跑时用它，否则用
/// [commitIsolatingFailures]。
///
/// 某一个抛出：它自己的写入撤销，它前面的（含同一块里的）照常落库，然后抛出、停在这里。
Future<void> writeInBlocks<T>(
  FushiDatabase database,
  List<T> items,
  Future<void> Function(T item) write, {
  int blockSize = 20,
}) async {
  for (int start = 0; start < items.length; start += blockSize) {
    final (Object, StackTrace)? failure = await database.transaction(() async {
      for (final T item in items.sublist(
        start,
        min(start + blockSize, items.length),
      )) {
        try {
          await database.transaction(() => write(item));
        } on DatabaseWorkCancelledException {
          rethrow;
        } catch (error, stack) {
          return (error, stack);
        }
      }
      return null;
    });
    if (failure case (final Object error, final StackTrace stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }
}
