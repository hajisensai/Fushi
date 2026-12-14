import 'dart:async';

/// 一卷新入库的漫画，它的整卷文字识别归谁。
///
/// 导入方在调落库口时声明，随入库事件带给订阅者：订阅者（app 的「导入后自动识别
/// 文字」）看不到导入方接下来要做什么，靠读 `manga.json` 是否为空去猜会猜错——
/// OCR 导入向导是「先落库、再自己识别」，落库那一刻卷同样没有文字层。
enum MangaImportOcrOwner {
  /// 导入方不管识别：由订阅者按用户设置决定要不要排。绝大多数导入入口都是这一种。
  subscribers,

  /// 导入方自理：它接着就要自己识别这一卷，或者用户在导入时明确选了「不识别」。
  /// 订阅者不得再为这一卷排识别（同书并发两份整卷 OCR 会互相覆写 `manga.json`）。
  importer,
}

/// 入库事件的载荷。
final class MangaImportedEvent {
  const MangaImportedEvent({
    required this.bookKey,
    this.ocrOwner = MangaImportOcrOwner.subscribers,
  });

  /// 新入库漫画卷的 bookKey。
  final String bookKey;

  /// 这一卷的整卷文字识别归谁（见 [MangaImportOcrOwner]）。
  final MangaImportOcrOwner ocrOwner;

  @override
  String toString() => 'MangaImportedEvent($bookKey, ocrOwner: $ocrOwner)';
}

/// 「一卷漫画刚入库」的进程内事件。
///
/// 漫画进库的入口很多（导入对话框、拖入、来源库扫描、发现源、ctl / CLI 路由、PDF
/// 直进漫画库……），但落库只有两个口：[MangaImporter] 的拷图插行，和 app 侧
/// 「PDF → 漫画」的串联导入。这两个口各发一次事件，「导入之后要做的事」（app 的
/// 「导入后自动识别文字」）只订阅这里，不必逐个入口去接，新增入口也漏不掉。
///
/// 不算导入、不发事件的：同名卷的就地恢复 / 就地重建（书早就在库里）、孤儿书目录
/// 重新登记、书架上手动把一本书「转成漫画」、同步 / 备份恢复带来的行。
///
/// 广播流、同步投递前不缓存：没有订阅者（无头服务端）时事件直接丢弃。落库都在
/// 持有数据库的那个 isolate 上，订阅者要在同一个 isolate 里。
abstract final class MangaImportEvents {
  static final StreamController<MangaImportedEvent> _imported =
      StreamController<MangaImportedEvent>.broadcast();

  /// 新入库的漫画卷。
  static Stream<MangaImportedEvent> get imported => _imported.stream;

  /// 落库口在行已提交之后调用。
  static void notifyImported(MangaImportedEvent event) => _imported.add(event);
}
