import 'package:fushi_core/entity_write_gate.dart';

/// 同一生态的扩展、仓库和源设置互相影响。管理器和控制通道在相同的写入边界
/// 比较、修改、重读缓存；各生态互不阻塞。下载队列支持批量暂停，按队列互斥。
final EntityWriteGate<String> onlineWriteGate = EntityWriteGate<String>();

Future<T> withMangaQueueWrite<T>(Future<T> Function() action) =>
    onlineWriteGate.runReentrant('mangaDownloads', action);
