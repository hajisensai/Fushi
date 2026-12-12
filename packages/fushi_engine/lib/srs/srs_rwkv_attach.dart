/// RWKV 排程的装配：app 与无头服务端（fushi_server）共用这一份，宿主只注入位置、HTTP 客户端与日志。
///
/// 「RWKV 牌组按 RWKV 回忆率出卡、没就绪就不出、绝不退回 FSRS-7 的到期日」由 store 的排队一处保证
/// （`SrsDbStore._instantInput`）；它只在 store 挂了 RWKV 服务（[SrsDbStore.rwkv]）时生效。所以每个对外出卡的
/// 宿主都必须在把库交出去之前调 [srsAttachRwkv]——没挂的 store 上 RWKV 牌组按存下的 FSRS-7 到期日排，那只留给
/// 不出卡的场合（裸 store 的单测、离线工具）。
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_rwkv_models.dart';
import 'package:fushi_engine/srs/srs_rwkv_service.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:fushi_engine/foundation/storage_area.dart';

// [SrsRwkvBackend] 签名里的类型：经 [srsAttachRwkv] 的 openBackend 换后端的一方（测试替身）不必另外依赖
// fushi_rwkv。
export 'package:fushi_rwkv/fushi_rwkv.dart' show RwkvRows, RwkvScoreLookup;

/// RWKV 权重目录（`<support>/srs_rwkv/models`）：按需下载；也可以事先把权重文件放进来（校验通过即用）。
Directory srsRwkvModelsDir(Directory support) => Directory(
  p.join(EngineStorageArea.srsRwkv.pathUnder(support.path), 'models'),
);

/// RWKV 状态快照目录（每个 profile 一份主快照 + 至多两份检查点）。每档模型一个目录
/// （[SrsRwkvModelSize.stateDirName]）：Small 沿用 `<support>/srs_rwkv/state`（它曾是默认档位），Tiny 是
/// `state-tiny`——切换时新旧两个服务（旧的关闭时存快照、新的恢复 / 重放）不写同一个文件，切回来也能直接恢复
/// 上次的快照。别的档位没用了的快照目录由 [SrsRwkvModels.deleteOrphanedStates] 清掉。
Directory srsRwkvStateDir(
  Directory support, [
  SrsRwkvModelSize size = SrsRwkvModelSize.fallback,
]) => Directory(
  p.join(EngineStorageArea.srsRwkv.pathUnder(support.path), size.stateDirName),
);

/// 删掉本机 [profileUid] 在**每一档**模型下的 RWKV 状态快照（`<档位目录>/rwkv-<uid>-*`，见 [srsRwkvStateDir]）：
/// 那份复习库没了（删配置、并进共享库）之后调。只删当前档位会把切过档的另一档快照留成孤儿。
Future<void> srsDeleteRwkvSnapshots(
  Directory support,
  String profileUid,
) async {
  final String prefix = 'rwkv-$profileUid-';
  for (final SrsRwkvModelSize size in SrsRwkvModelSize.values) {
    final Directory dir = srsRwkvStateDir(support, size);
    if (!dir.existsSync()) continue;
    await for (final FileSystemEntity e in dir.list(followLinks: false)) {
      if (e is File && p.basename(e.path).startsWith(prefix)) {
        await e.delete();
      }
    }
  }
}

/// 设备的 RWKV 模型档位设置文件（`<support>/srs_rwkv/model_size`，内容是 [SrsRwkvModelSize.persistedName]）。
/// 放在 support 目录而不是 app 偏好里：app 与无头服务端（fushi_server）读同一个位置、同一套规则。
File srsRwkvModelSizeFile(Directory support) => File(
  p.join(EngineStorageArea.srsRwkv.pathUnder(support.path), 'model_size'),
);

/// 读档位；文件不存在 / 读不了 / 内容认不出时是默认的 [SrsRwkvModelSize.fallback]（Tiny）。
///
/// 默认档位 2026-11-27 从 Small 改成 Tiny 时**不**给老用户补写设置文件：没有设置文件的老用户随之换到 Tiny。
/// 同一次升级里 Small 的权重也从 sm98 换成了 sm113，旧快照无论哪一档都按权重指纹被拒、要全量重放一次，所以
/// 换到 Tiny 不多付代价；补写「small」反而会把用户要的新默认挡在老用户门外。
SrsRwkvModelSize readSrsRwkvModelSize(Directory support) {
  final File file = srsRwkvModelSizeFile(support);
  try {
    return SrsRwkvModelSize.fromPersisted(file.readAsStringSync());
  } on FileSystemException {
    return SrsRwkvModelSize.fallback;
  }
}

/// 写档位（写临时文件再改名，不留半个文件）。生效要宿主重建 RWKV 服务（app 里 invalidate 档位 provider）。
Future<void> writeSrsRwkvModelSize(
  Directory support,
  SrsRwkvModelSize size,
) async {
  final File file = srsRwkvModelSizeFile(support);
  await file.parent.create(recursive: true);
  final File tmp = File('${file.path}.tmp');
  await tmp.writeAsString(size.persistedName, flush: true);
  await tmp.rename(file.path);
}

/// 把 RWKV 排程服务挂到 [store] 上并返回它。对象本身很轻：后台 runtime、权重下载与全量回放只在
/// [srsRwkvStartIfUsed]（库里有 RWKV 牌组）或第一次给 RWKV 牌组排队时启动。
///
/// 同时置上 [SrsDbStore.hostsRwkv]：之后服务被摘下（换档位 / 换库重建）的间隙里 RWKV 牌组按「没准备好」排。
/// 先交库、后装配的宿主（app：服务的 provider 依赖库的 provider）要在交库之前自己置上它。
///
/// 宿主在关库 / 不再提供这份库之前 `await service.close()`（存快照、关后台 runtime）；关了的服务永远「没就绪」，
/// 这之后的排队不出 RWKV 牌组的复习卡。
///
/// [models] 缺省按 [support] 的档位设置（[readSrsRwkvModelSize]）与 [createClient] 新建；快照目录跟着
/// `models.size` 走（[srsRwkvStateDir]）。[log] 收诊断消息；[threads] 0 = 全部核心。
/// [openBackend] 是测试接缝（把后台 runtime 换成替身），生产不传。
SrsRwkvService srsAttachRwkv(
  SrsDbStore store, {
  required Directory support,
  SrsRwkvModels? models,
  HttpClient Function()? createClient,
  void Function(String message)? log,
  int threads = 0,
  Future<SrsRwkvBackend> Function(File weights)? openBackend,
}) {
  final SrsRwkvModels weights =
      models ??
      SrsRwkvModels(
        dir: srsRwkvModelsDir(support),
        size: readSrsRwkvModelSize(support),
        createClient: createClient,
      );
  final SrsRwkvService service = SrsRwkvService(
    store: store,
    models: weights,
    snapshotDir: srsRwkvStateDir(support, weights.size),
    threads: threads,
    openBackend: openBackend,
    log: log,
  );
  store
    ..hostsRwkv = true
    ..rwkv = service;
  return service;
}

/// 库里有按 RWKV 排程的牌组（参数归属牌组的本机算法是 RWKV）。
Future<bool> srsRwkvUsed(SrsDbStore store) async {
  final SrsDeckTree tree = await store.deckTree();
  return tree.decks.any(
    (SrsDeckView d) => tree.paramsOwner(d.id).localAlgorithm.usesRwkv,
  );
}

/// 库里有 RWKV 牌组就开始准备（下载权重 / 恢复快照 / 全量回放），不等它跑完；返回是否启动了。
/// 没有 RWKV 牌组时不启动：之后第一次给 RWKV 牌组排队时再启动。
Future<bool> srsRwkvStartIfUsed(
  SrsDbStore store,
  SrsRwkvService service, {
  required void Function(Object error, StackTrace stack) onError,
}) async {
  if (!await srsRwkvUsed(store)) return false;
  // 准备失败会转成「出错」状态；这里只兜没预料到的异常。
  unawaited(service.start().then<void>((_) {}, onError: onError));
  return true;
}
