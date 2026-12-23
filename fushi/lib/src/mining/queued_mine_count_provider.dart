import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

/// 全部视频里还排着队的卡片张数（首页「视频」入口的角标，拍板台 xkMf63Vd5C 选 b）：播放器里
/// 「制作 N 张排队卡片」随控制栏隐藏之后，靠它提醒还有没落的卡。首帧读一次，队列表 / 视频行
/// 每变一次重读一次。
///
/// 库由调用方给（换库即换一份），本文件不 import AppModel。
final StreamProviderFamily<int, FushiDatabase> queuedMineCountProvider =
    StreamProvider.family<int, FushiDatabase>((
      Ref ref,
      FushiDatabase database,
    ) async* {
      final WebMineQueueStore store = WebMineQueueStore(database);
      yield await store.queuedCount();
      await for (final void _ in store.queuedCountChanges()) {
        yield await store.queuedCount();
      }
    });

/// 排队张数的同步读数；还没读到 / 读失败按 0（不画角标）。
int queuedMineCountOf(WidgetRef ref, FushiDatabase database) =>
    ref.watch(queuedMineCountProvider(database)).valueOrNull ?? 0;
