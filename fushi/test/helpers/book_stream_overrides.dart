import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';

/// [completedEpubBookKeysProvider] 在 widget 测试里的一次性替身：开测时从库里读一次读完集，
/// 之后不再推（与它改成 drift watch 流之前的 FutureProvider 同一语义）。
///
/// 为什么要替：生产里它是 `epub_books.completed_at` 的 drift `.watch()` 流。widget 测试结束时
/// flutter_test 用 `runApp(Container())` 卸载整棵树 → `ProviderContainer.dispose` → drift
/// `StreamQueryStore.markAsClosed` 排一个零延时 timer，`_verifyInvariants` 紧接着查
/// `timersPending` ⇒「A Timer is still pending even after the widget tree was disposed」，
/// 用例挂到 10 分钟超时（BUG-1495，与 `fushiBooksProvider` / `bookLastReadAtProvider` 打桩同因）。
/// 凡渲染书架页 / 首页 / 导航速览等订阅读完集的 widget 测试，在打桩 `fushiBooksProvider` 的同一
/// 份 overrides 里加上它。读完集随写库自动刷新的契约由
/// `test/media/collections/completed_book_keys_db_driven_test.dart`（ProviderContainer，非
/// widget 测试）守。
Override completedEpubBookKeysOneShotOverride() =>
    completedEpubBookKeysProvider.overrideWith(
      (Ref ref) => Stream<Set<String>>.fromFuture(
        ref.watch(fushiDatabaseProvider).getCompletedEpubBookKeys(),
      ),
    );
