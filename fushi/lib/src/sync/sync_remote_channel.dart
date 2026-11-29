/// 一条同步通道按**同步语义**分成的两种形态（架构重构 B1）。
///
/// - [LiveHostChannel]：互联 host。host 数据库是单份权威，各数据种类走各自的 live 端点；
/// - [FileStoreChannel]：云盘 / WebDAV / FTP 文件箱。没有权威方，每台设备各写各的文件。
///
/// 两种形态都带一份**资产层**（[SyncRemoteChannel.assets]：按命名空间存取字节 / JSON 的
/// [SyncAssetStore]），字体、可移植设置、待发制卡中转这类「两条通道同走资产层」的种类只用它。
///
/// 「这是不是互联后端」的类型判定只允许写在 [SyncRemoteChannel.of] 这一处：同步代码要按
/// 通道分叉时对 [SyncRemoteChannel] 做穷尽 `switch`，新增一种形态编译器会逼着每个分叉点
/// 表态（`sync_remote_channel_guard_test.dart` 钉住 `lib/src/sync` 下不再出现别的
/// `is InterconnectSyncBackend`）。
library;

import 'package:fushi_engine/sync/kinds/sync_kind.dart'
    show SyncChannelSemantics;
import 'package:fushi_engine/sync/sync_asset_store.dart' show SyncAssetStore;
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';

/// [backend] 是互联 host 时返回它，否则 null：[SyncRemoteChannel.of] 的可空投影，给
/// 「只有互联才做 / 才不做」的单分支用；两边都有事要做的地方对 [SyncRemoteChannel] 做
/// 穷尽 `switch`。
InterconnectSyncBackend? liveHostOf(SyncBackend backend) =>
    switch (SyncRemoteChannel.of(backend)) {
      LiveHostChannel(:final InterconnectSyncBackend host) => host,
      FileStoreChannel() => null,
    };

/// 一条同步通道的远端，按同步语义分型。
sealed class SyncRemoteChannel {
  const SyncRemoteChannel();

  /// 给 [backend] 分型。互联后端是 [LiveHostChannel]，其余（含包着云后端的混淆装饰器）
  /// 是 [FileStoreChannel]。
  factory SyncRemoteChannel.of(SyncBackend backend) =>
      backend is InterconnectSyncBackend
      ? LiveHostChannel(backend)
      : FileStoreChannel(backend);

  /// 鉴权、同步根与资产层所在的后端实例（两种形态都有）。
  SyncBackend get backend;

  /// 资产层：按命名空间存取字节 / JSON。
  SyncAssetStore get assets => backend;

  /// 种类登记表（`sync_kind.dart`）里这条通道对应的那一列。
  SyncChannelSemantics get semantics;
}

/// 互联 host：各数据种类经 [host] 的 live 端点读-合并-写。
final class LiveHostChannel extends SyncRemoteChannel {
  const LiveHostChannel(this.host);

  final InterconnectSyncBackend host;

  @override
  SyncBackend get backend => host;

  @override
  SyncChannelSemantics get semantics => SyncChannelSemantics.liveHost;
}

/// 文件箱：每本书一个文件夹 + 同步根下的命名空间文件，经 [store] 读写。
final class FileStoreChannel extends SyncRemoteChannel {
  const FileStoreChannel(this.store);

  final SyncBackend store;

  @override
  SyncBackend get backend => store;

  @override
  SyncChannelSemantics get semantics => SyncChannelSemantics.fileStore;
}
