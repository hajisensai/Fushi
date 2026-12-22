import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi/src/models/app_model.dart';

/// 全部视频里还排着队的卡片张数（首页「视频」入口的角标，拍板台 xkMf63Vd5C 选 b）：播放器里
/// 「制作 N 张排队卡片」随控制栏隐藏之后，靠它提醒还有没落的卡。首帧读一次，队列表 / 视频行
/// 每变一次重读一次。
final StreamProvider<int> queuedMineCountProvider = StreamProvider<int>((
  Ref ref,
) async* {
  final WebMineQueueStore store = WebMineQueueStore(
    ref.watch(appProvider.select((AppModel app) => app.database)),
  );
  yield await store.queuedCount();
  await for (final void _ in store.queuedCountChanges()) {
    yield await store.queuedCount();
  }
});

/// 排队张数的同步读数；还没读到 / 读失败按 0（不画角标）。
int queuedMineCountOf(WidgetRef ref) =>
    ref.watch(queuedMineCountProvider).valueOrNull ?? 0;
