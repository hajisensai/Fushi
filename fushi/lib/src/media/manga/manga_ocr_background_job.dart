import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/media/manga/manga_json_writeback.dart'
    show MangaJsonDocument, MangaJsonPagePatch;
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';

/// 阅读器持有的非模态整卷 OCR 任务。订阅 [events] 才真正启动底层识别；
/// 取消订阅会沿用各执行器既有的取消语义，在页边界停止并保留逐页缓存。
class MangaOcrBackgroundJob {
  const MangaOcrBackgroundJob({
    required this.bookKey,
    required this.managedDirectory,
    required this.engine,
    required this.events,
    this.focus,
    this.follower,
    this.title,
    this.resume,
    this.readerAutomatic = false,
  });

  final String bookKey;
  final String managedDirectory;
  final MangaOcrEngineId engine;
  final Stream<MangaOcrBackgroundEvent> events;

  /// 读者当前页的改道通道（与构造 [events] 的 `MangaOcrJobSpec.focus` 是同一个
  /// 实例）；null = 这个任务不跟读者走（远端 / 外部 CLI / 旧入口）。
  final MangaOcrPageFocus? focus;

  /// 任务之外的收尾步骤（目前只有大模型识别）；null = 没有。由注册表驱动，见
  /// [MangaOcrJobFollower]。
  final MangaOcrJobFollower? follower;

  /// 任务显示名（卷名 / 「作品 章名」），OCR 任务管理页用；null = 调用方没给，
  /// 管理页回落到书名 + 目录名。
  final String? title;

  /// 「暂停后继续」的重建口：返回一个**尚未订阅**的同目录新任务（只补缺页，
  /// 逐页缓存里已识别的页直接复用）。底层事件流只能订阅一次，暂停（真停）之后
  /// 原任务不能再跑，继续时必须重建。null = 这个任务不支持暂停，管理页只给取消。
  /// 生产路径一律经 `mangaOcrBackgroundJob`（manga_ocr_job_stream.dart）构造。
  final MangaOcrBackgroundJob Function()? resume;

  /// 阅读器「打开即识别」自动排的（没有用户点击）。作品停用文字识别时只停这一类
  /// （[MangaOcrJobRegistry.cancelReaderAutomatic]），用户点出来的、下载 / 导入钩子
  /// 排的照跑。
  final bool readerAutomatic;

  /// 同一个目录再补一轮（识别期间页图变过）：[resume] 重建的只补缺页任务，保留
  /// [readerAutomatic]——不是用户点出来的，作品停用文字识别时仍要能停掉它。
  /// 不支持重建时为 null。
  MangaOcrBackgroundJob? followUp() {
    final MangaOcrBackgroundJob? next = resume?.call();
    if (next == null || next.readerAutomatic == readerAutomatic) return next;
    return MangaOcrBackgroundJob(
      bookKey: next.bookKey,
      managedDirectory: next.managedDirectory,
      engine: next.engine,
      events: next.events,
      focus: next.focus,
      follower: next.follower,
      title: next.title,
      resume: next.resume,
      readerAutomatic: readerAutomatic,
    );
  }
}

/// 跟随步骤改好的一页：[pageIndex] 是该页在整卷结果里的序号。
typedef MangaOcrPageUpdate = ({int pageIndex, MokuroImage page});

/// 跟着整卷任务走、但**不占任务寿命**的后处理步骤（大模型重读）。
///
/// 为什么不做成事件流包装：包装在流里，任务的 finished 就得等它清空、全局 OCR
/// 名额也被它一直占着；而外部 mokuro / 配对主机的进度事件不带页内容，所有工作
/// 都被推到 finished 之后串行。拆出来以后由注册表按这个契约驱动：
/// - 任务进行中每个带页的进度交给 [onProgress]，改好的页从 [updates] 回来；
/// - finished 落盘前 [takeRewrites] 交出已改好的页，由落盘那边并进整卷结果（不等任何
///   请求）；
/// - 落盘后 [onPersisted] 交出书根 manga.json：剩下的页在任务**结束之后**继续
///   处理，每改好一页经 manga.json 写锁读改写落盘，再从 [updates] 发出；
/// - [cancel] 中止一切（任务取消、删书、同目录起了新任务），之后不再写盘。
abstract interface class MangaOcrJobFollower {
  void onProgress(MangaOcrBackgroundEvent event);

  List<MangaJsonPagePatch> takeRewrites();

  void onPersisted(String mangaJsonPath, MangaJsonDocument written);

  Stream<MangaOcrPageUpdate> get updates;

  /// 所有工作做完（或被取消）时完成，不带错误。
  Future<void> get done;

  Future<void> cancel();
}

/// 后台 OCR 的统一事件。支持增量引擎时 [pageIndex]/[page] 随进度事件返回，
/// 阅读器可立即替换该页的透明文字层；不支持增量的执行器在最终事件一次性刷新。
///
/// [pageIndex] 是**执行器页表**里的页号（执行器按 `enumerateMangaPages` 枚举目录），
/// 与书的 manga.json 页表不一定一一对应：目录里多一张不在页表里的图，两边页号就
/// 错开。消费方要把结果挂到书的哪一页，按 [page] 的 url 算页身份
/// （`mangaPageId`）去对，不得拿 [pageIndex] 当书的页号（反馈 -5BJ11GqOk）。
class MangaOcrBackgroundEvent {
  const MangaOcrBackgroundEvent.progress({
    required this.pagesDone,
    required this.pagesTotal,
    this.pageIndex,
    this.page,
    this.acceleration,
    this.uploading = false,
  }) : resultPath = null,
       sources = null,
       external = false,
       finished = false;

  const MangaOcrBackgroundEvent.finished({
    required this.pagesTotal,
    required String this.resultPath,
    required MangaPageSnapshot this.sources,
    required this.external,
    this.acceleration,
  }) : pagesDone = pagesTotal,
       pageIndex = null,
       page = null,
       uploading = false,
       finished = true;

  final int pagesDone;
  final int pagesTotal;
  final int? pageIndex;
  final MokuroImage? page;
  final String? resultPath;

  /// 识别的是哪些页图：起跑、读第一张页图之前拍的快照（finished 事件必带）。落盘前
  /// 凭它剔掉识别期间图换过的页（`mergeMangaOcrResult`）。
  final MangaPageSnapshot? sources;
  final bool external;
  final bool finished;

  /// true = 还在把页图传给已配对主机（远程引擎的第一阶段），[pagesDone] 是**已上传**
  /// 页数而不是已识别页数；随后的识别阶段计数会从 0 重新数到 [pagesTotal]。
  /// 显示进度的地方必须按它换文案，否则同一条「OCR x/y」会走两遍（BUG-3605）。
  /// 其它引擎恒为 false。
  final bool uploading;

  /// 本地 ONNX 引擎实际生效的推理加速状态；其它引擎为 null（BUG-1163）。
  final MangaOcrAcceleration? acceleration;
}
