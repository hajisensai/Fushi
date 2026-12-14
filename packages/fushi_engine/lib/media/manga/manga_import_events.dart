import 'dart:async';

/// 「一卷漫画刚入库」的进程内事件：载荷是新书的 bookKey。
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
  static final StreamController<String> _imported =
      StreamController<String>.broadcast();

  /// 新入库漫画卷的 bookKey。
  static Stream<String> get imported => _imported.stream;

  /// 落库口在行已提交之后调用。
  static void notifyImported(String bookKey) => _imported.add(bookKey);
}
