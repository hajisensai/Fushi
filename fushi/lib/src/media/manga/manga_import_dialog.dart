import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/utils/own_route_exit.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi_engine/media/import/import_carrier.dart';
import 'package:fushi/src/media/import/import_dialog_blocks.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/media/import/import_dialog_frame.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/media/import/import_flow_mixin.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/manga/import/manga_folder_batch.dart';
import 'package:fushi/src/media/manga/manga_module.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart'
    show MangaImportException;
import 'package:fushi_engine/media/manga/mokuro_legacy_html.dart'
    show isLegacyMokuroHtmlVolume, kMokuroLegacyHtmlExtension;
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart'
    show kMangaAudioPackageExtension;
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_entry.dart'
    show MangaAudioWorkbenchEntry;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/sync/interconnect_manga_ocr_client.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 把已经在磁盘上的页图目录 [directories] 交给 [MangaImportDialog] 导入（书名取目录名）。
/// 返回是否真的导入了至少一卷。书籍侧的「一包书」解包后遇到漫画就走这里——它由调用方
/// 以回调注入 `showBookArchiveImportDialog`，压缩包导入框本身不 import 漫画 UI。
Future<bool> showMangaDirectoriesImportDialog({
  required BuildContext context,
  required FushiDatabase db,
  required List<String> directories,
}) async {
  final bool? imported = await showAppDialog<bool>(
    context: context,
    builder: (_) => MangaImportDialog(db: db, initialPaths: directories),
  );
  return imported == true;
}

/// 漫画导入对话框。
///
/// 与 [BookImportDialog] 分家的理由不是「代码重复」——两者共用 [ImportFlowMixin]
/// 骨架、[ImportDialogFrame] 外框、同名书冲突解决和 `EpubBooks` 表，共用的部分一
/// 点没少。分家是因为**载体不同、可填字段就不同**：漫画没有字幕、没有音频、没有
/// 有声书对齐窗口，而书籍没有 OCR。此前两者挤在同一个对话框里，从漫画库点「导入
/// 漫画」弹出的框有三行对漫画毫无意义的字幕/音频/对齐控件，且「这是漫画」这个在
/// 入口就已知的事实被丢掉，一路走到导入执行阶段再靠扩展名 + 真读包嗅回来。
///
/// 本对话框只暴露漫画 importer 真正消费的两个参数：路径 + 标题。载体的三种细分
/// （页图目录 / `.mokuro` / 图片压缩包）由 [classifyImportCarrier] 在**选中那一刻**
/// 定死，[_doImport] 只是照着分派，不再二次嗅探。
class MangaImportDialog extends StatefulWidget {
  const MangaImportDialog({
    required this.db,
    this.initialPath,
    this.initialPaths = const <String>[],
    this.mangaOcrRemoteRunner,
    this.ocrEntryDesktopOverride,
    this.imageArchiveProbe,
    super.key,
  });

  final FushiDatabase db;

  /// 拖放/书籍框转交时预填的漫画路径（目录 / `.cbz` / `.zip` 页图包 / `.mokuro`）。
  final String? initialPath;

  /// 拖放多选时预填的一组漫画路径。≥2 个可导的卷时进「逐卷批量」模式（每卷各成
  /// 一本、书名取各自名字），只有一个时与 [initialPath] 等价。
  final List<String> initialPaths;

  /// 测试缝：注入远程 OCR runner（探测已配对 host 能力 + 代跑）。null = 生产路径，
  /// 由 [resolveMangaOcrWizardEngines] 按 [db] 构造 [InterconnectMangaOcrClient]。
  final MangaOcrRemoteRunner? mangaOcrRemoteRunner;

  /// 测试缝：覆盖「是否桌面平台」判定。null = 用真实 [isDesktopPlatform]。
  final bool? ocrEntryDesktopOverride;

  /// 测试缝：`.zip` / `.epub` 的异步开包判定。null = 生产路径
  /// [MangaModule.probeImageArchive]（后台 isolate + 书库根下的探测目录）。
  final Future<bool> Function(String path)? imageArchiveProbe;

  @override
  State<MangaImportDialog> createState() => _MangaImportDialogState();
}

class _MangaImportDialogState extends State<MangaImportDialog>
    with ImportFlowMixin<MangaImportDialog> {
  final TextEditingController _titleCtrl = TextEditingController();

  String? _path;
  String? _pathName;
  ImportCarrier? _carrier;

  /// 用户一次选中 / 拖入的多卷（≥2）。非空时本框是「逐卷批量」模式：[_path] /
  /// [_carrier] 为 null，导入走 [MangaModule.importBatchPaths]。与 [_path] 互斥——
  /// 收下单个路径时清空它，收下一批时清空单路径。
  List<String> _batchPaths = const <String>[];

  /// [ImportCarrier.mangaBatchFolder] 时这批有几卷。选中那一刻数一次并记住——
  /// 目录枚举是 IO，不能长在 `build` 里。
  int _batchVolumeCount = 0;

  /// 用户是否手打过标题。打过就永不被自动派生覆盖。
  ///
  /// 书籍框那套五值 [ImportTitleSource] 是为「EPUB / 字幕 / 音频标签」三个来源
  /// 抢同一个标题框而生的；漫画框只有一个来源（漫画路径），退化成一个 bool 即可，
  /// 不搬那套跨来源优先级机器。
  bool _titleFromUser = false;

  bool _pickerActive = false;

  /// 正在后台定性的候选路径的显示名；null = 没有在定性的。
  ///
  /// 定性（`.epub` / `.zip` 要真开包）跑在后台 isolate，大 EPUB 要一两秒：这期间
  /// 选择块显示这个文件名 + 小转圈「正在识别格式…」、导入按钮置灰，用户知道已经
  /// 收到、不会以为没选上而反复点。只由当前一代收下（[_adoptGeneration]）清掉。
  String? _probingName;

  /// 当前选中的目录若是 iOS 整卷拷进来的暂存副本（BUG-2786），在这里记着，关框时删。
  ///
  /// 为什么不在每次导入结束就删：导入失败时对话框不关、路径还在，用户会原样重试——
  /// 那时副本已经没了，重试只会换来一句莫名其妙的「找不到文件」。成功时对话框随即
  /// 关闭，[dispose] 照样删掉，两种结局都不留残留。
  PickedImportDirectory? _staging;

  /// 走 [ImportCarrierResolver] 而不是每次裸调 `classifyImportCarrier`（与书籍框
  /// 同款，守卫 `manga_import_carrier_memo_guard_test.dart`）：`.zip` / `.epub`
  /// 的定性要真开包，而同一路径在一次导入里会被问到不止一次——预填 / 拖入循环 /
  /// 收下路径，每问一次就开一次包。
  ///
  /// 只给异步判据（manga-3 / Issue #6307）：开包与目录页图扫描都跑在后台 isolate，
  /// 选中大 EPUB 或大目录界面不再停住；resolver 没有同步判据，误调同步 `resolve` 会
  /// 直接抛错而不是悄悄回到 UI isolate 上开包或递归列目录。
  late final ImportCarrierResolver _carrierResolver = ImportCarrierResolver(
    isDirectory: (String pth) => Directory(pth).existsSync(),
    probeImageArchive:
        widget.imageArchiveProbe ??
        (String pth) => MangaModule.probeImageArchive(widget.db, pth),
    probeDirectoryHasPageImages: MangaModule.directoryHasPageImages,
    directoryCarrierFileCount: MangaModule.directoryCarrierFileCount,
    directoryMokuroFileCount: MangaModule.directoryMokuroFileCount,
  );

  @override
  void initState() {
    super.initState();
    final List<String> initialAll = <String>[
      if (widget.initialPath != null) widget.initialPath!,
      ...widget.initialPaths,
    ];
    final List<String> batch = _batchCandidates(initialAll);
    if (batch.length >= 2) {
      _setBatch(batch);
      return;
    }
    final String? initial = initialAll.isEmpty ? null : initialAll.first;
    if (initial != null) {
      // 预填路径来自已判定为漫画的上游（拖放决策层 / 书籍框转交），这里仍重跑一次
      // 分类以拿到细分载体；万一上游给了非漫画路径，宁可留空也不静默导错东西
      // （所以不弹「不支持的格式」）。首帧就显示「正在识别格式…」（见 [_classify]）。
      _probingName = p.basename(initial);
      unawaited(_adoptPath(initial, reportRejection: false));
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    unawaited(_discardStaging());
    super.dispose();
  }

  /// 第 [generation] 次收下里定性 [path]，定性期间选择块显示「正在识别格式…」。
  ///
  /// 结果回来时若这一代已作废（[_isStaleAdoption]），加载态归取代它的那一代管，
  /// 这里不动；否则清掉加载态（与调用方随后的 setState 落在同一帧）。
  Future<ImportCarrier> _classify(String path, int generation) async {
    final String name = p.basename(path);
    // initState 里收下预填路径时首帧还没出、不能 setState：那里已先把加载态赋好，
    // 这里同名就不再 setState。
    if (_probingName != name) setState(() => _probingName = name);
    final ImportCarrier carrier = await _carrierResolver.resolveAsync(path);
    if (mounted && generation == _adoptGeneration) {
      setState(() => _probingName = null);
    }
    return carrier;
  }

  /// 每次开始收下一个路径 / 一批路径时加一。定性是异步的：用户在上一次定性还没
  /// 回来时又选了别的（或拖进一批），晚到的旧结果不得覆盖新选择。
  int _adoptGeneration = 0;

  /// 第 [generation] 次收下的定性结果回来时是否已作废：对话框已关、被更新的选择
  /// 取代，或定性期间用户已对**旧选择**点了「导入」——导入在起跑时就把路径拷成了
  /// 局部量，这时再收下新路径只会让界面显示的和正在导入的不是同一本；选文件 /
  /// 拖入收下成功后的 `_discardStaging` 还会删掉正在导入的那份暂存副本（旧选择是
  /// iOS 上拷进容器的文件夹时）。
  bool _isStaleAdoption(int generation) =>
      !mounted || importing || generation != _adoptGeneration;

  /// 多选里**可能是一卷**的路径：目录或漫画载体扩展名。只看扩展名、不开包——
  /// N 个包在 UI 线程逐个开会卡死；真定性推迟到逐卷导入（那时反正要解压），
  /// 不是漫画的卷（文字 EPUB / 词典 zip）在汇总里如实计为跳过。
  static List<String> _batchCandidates(List<String> paths) => <String>[
    for (final String path in paths)
      if (Directory(path).existsSync() ||
          kMangaCarrierFileExtensions.contains(
            p.extension(path).toLowerCase(),
          ) ||
          isLegacyMokuroHtmlVolume(path))
        path,
  ];

  /// 进入逐卷批量模式（不含 setState，调用方决定是否包一层）。
  void _setBatch(List<String> paths) {
    _adoptGeneration++;
    _probingName = null;
    _batchPaths = List<String>.unmodifiable(paths);
    _path = null;
    _carrier = null;
    _batchVolumeCount = 0;
    _pathName = paths.map(p.basename).join('、');
  }

  /// 载体判成 `.mokuro` 的**目录**（直接子层恰好一个 `.mokuro`，BUG-2785）换成那个
  /// 文件——`importMokuro` 吃的是文件。其余原样返回。
  String _importPathFor(String path, ImportCarrier carrier) {
    if (carrier != ImportCarrier.mangaMokuro) return path;
    if (!Directory(path).existsSync()) return path;
    return MangaModule.directorySingleMokuroPath(path) ?? path;
  }

  Future<void> _discardStaging() async {
    final PickedImportDirectory? staging = _staging;
    _staging = null;
    await staging?.discardStaging();
  }

  /// 目录取目录名，文件取去扩展名的文件名。
  String _deriveTitle(String path) {
    if (Directory(path).existsSync()) return p.basename(path);
    return p.basenameWithoutExtension(path);
  }

  @override
  Widget build(BuildContext context) {
    // 导入进行中禁止返回键 / 点遮罩 / Esc 关闭（HBK-AUDIT-037，见 buildImportPopGuard）。
    return buildImportPopGuard(
      child: FushiFileDropTarget(
        enabled: !importing,
        debugLabel: 'manga-import-dialog',
        onDrop: _handleDialogDrop,
        child: ImportDialogFrame(
          tone: ImportTone.violet,
          title: t.manga_import_action,
          subtitle: t.manga_import_hint,
          body: _buildForm(),
          // 「OCR 导入漫画」是另一条独立流程：按钮区左侧 tonal，与取消 / 导入分开。
          secondaryActions: <Widget>[
            FushiFilledButton.tonalIcon(
              onPressed: importing ? null : _openOcrWizard,
              icon: const FushiIcon(FushiIcons.ocr),
              label: Text(t.manga_ocr_wizard_title),
            ),
          ],
          actions: <Widget>[
            FushiSheetAction.cancel(
              child: FushiDialogAction(
                label: t.dialog_cancel,
                onPressed: importing ? null : () => Navigator.pop(context),
              ),
            ),
            buildImportAction(
              context,
              onImport: _doImport,
              enabled: _probingName == null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildForm() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiEntranceScope(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiStaggeredEntrance(index: 0, child: _mangaRow()),
          SizedBox(height: tokens.spacing.card),
          // 批量目录没有「一个标题」可填——每卷用自己的文件名。与其留一个填了也
          // 不生效的输入框，不如换成说明这批要导几卷。
          if (_batchPaths.isNotEmpty)
            Text(
              t.manga_import_selection_batch_hint(n: _batchPaths.length),
              style: tokens.type.metadata,
            )
          else if (_carrier == ImportCarrier.mangaBatchFolder)
            Text(
              t.manga_import_batch_hint(n: _batchVolumeCount),
              style: tokens.type.metadata,
            )
          else
            FushiStaggeredEntrance(
              index: 1,
              child: FushiFormSection(
                children: <Widget>[
                  FushiTextField(
                    controller: _titleCtrl,
                    labelText: t.srt_import_title_hint,
                    enabled: !importing,
                    onChanged: (String _) => _titleFromUser = true,
                  ),
                ],
              ),
            ),
          if (importing) ...buildProgressSection(context, tokens),
        ],
      ),
    );
  }

  Widget _mangaRow() {
    final FushiCoverBlockColors colors = ImportPickBlock.colorsOf(
      context,
      ImportTone.violet,
    );
    final String? probing = _probingName;
    final String? name = _pathName;
    return ImportPickBlock(
      groupTitle: t.import_group_manga_file,
      tone: ImportTone.violet,
      title: probing ?? name ?? t.manga_import_pick_file,
      subtitle: probing != null
          ? t.import_format_detecting
          : name == null
          ? null
          : t.manga_import_pick_file,
      icon: FushiIcons.books,
      dropHint: t.book_import_drop_hint,
      selected: probing == null && name != null,
      busy: probing != null,
      enabled: !importing,
      onTap: _pickFile,
      onClear: () {
        unawaited(_discardStaging());
        _clearSelection();
      },
      // 漫画载体可以是**文件**（.cbz/.zip/.mokuro）也可以是**目录**（一卷页图），
      // 两种选择器在系统层是两个不同的对话框，故并列两个带字入口而非合成一个
      // （原先是两枚只靠 tooltip 区分的图标）。
      below: ImportTileActions(
        colors: colors,
        actions: <ImportTileAction>[
          ImportTileAction(
            icon: FushiIcons.file,
            label: t.manga_import_pick_file,
            enabled: !importing,
            onTap: _pickFile,
          ),
          ImportTileAction(
            icon: FushiIcons.folderOpen,
            label: t.manga_import_pick_folder,
            enabled: !importing,
            onTap: _pickFolder,
          ),
        ],
      ),
    );
  }

  // ── 选择 ────────────────────────────────────────────────────────────────

  /// 漫画**文件**扩展名（不带点，小写）——从 [kMangaCarrierFileExtensions] 这个
  /// 唯一真相源派生，不再手抄一份：文件选择器能选中的，和目录批量导入会捡起的，
  /// 必须是同一集合，否则「单选能导、放进文件夹就被漏掉」。
  ///
  /// `.zip` / `.epub` 在此列是因为图片型压缩包与词典包/普通电子书同形，选中后由
  /// [classifyImportCarrier] 真读包定性；不是漫画的会被 [_adoptPath] 挡回。
  /// `.pdf` 在此列是因为一卷扫描版漫画常常就是一份 PDF（逐页栅格化即页图）。
  /// `.html` 只在选择器这里多收：mokuro 0.1 旧版产物的 manifest 就是 `<卷名>.html`
  /// （jidoujisho 用户手里的多是这种）。它不进 [kMangaCarrierFileExtensions]——目录
  /// 批量里随便一个 html 不该算一卷，旧版产物在那边由 [mangaCarrierFilesIn] 按
  /// 同级 `_ocr/` 判据单独认。选中的 html 不是 mokuro 产物时由 [_isOrphanedMokuro]
  /// 挡回。
  static final Set<String> _mangaFileExtensions = <String>{
    for (final String ext in kMangaCarrierFileExtensions) ext.substring(1),
    kMokuroLegacyHtmlExtension.substring(1),
    // 有声漫画包：选中后转给它自己的导入页（[_handOffAudioPackage]）。
    kMangaAudioPackageExtension.substring(1),
  };

  Future<void> _pickFile() async {
    if (_pickerActive) return;
    _pickerActive = true;
    try {
      final AppModel appModel = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(appProvider);
      final String? path = await pickRealFilePath(
        context: context,
        appModel: appModel,
        allowedExtensions: _mangaFileExtensions,
      );
      if (path == null || !mounted) return;
      if (_isOrphanedMokuro(path)) {
        FushiToast.show(
          msg: t.manga_import_mokuro_needs_folder,
          severity: ToastSeverity.error,
        );
        return;
      }
      if (await _adoptPath(path)) unawaited(_discardStaging());
    } finally {
      _pickerActive = false;
    }
  }

  /// 单选的 mokuro manifest（`.mokuro` / 旧版 `.html`）旁边没有它的页图：收下它只会
  /// 在点「导入」时才炸一句缺图（错误里还是一串缓存路径）——在选中这一刻就说清楚
  /// 该怎么选。判据与导入门同一个（[MangaModule.canImportPath]），同级真有页图时
  /// 照常放行。
  ///
  /// 不分平台：iOS 的 file_picker 把单个文件挪进 `NSTemporaryDirectory()`
  /// （BUG-2786）；Android 的 SAF 在 provider 给不出真实路径时（「下载」「最近」等
  /// 入口、云盘）同样只交回 `cache/saf_pick/` 里的一份单文件副本。两种都是「文件
  /// 孤零零地来了」。不是 mokuro 产物的普通 `.html` 也走这里——漫画框只为 mokuro
  /// 收 html。
  bool _isOrphanedMokuro(String path) {
    final String ext = p.extension(path).toLowerCase();
    return (ext == '.mokuro' || ext == kMokuroLegacyHtmlExtension) &&
        !MangaModule.canImportPath(path);
  }

  Future<void> _pickFolder() async {
    if (_pickerActive) return;
    _pickerActive = true;
    try {
      final AppModel appModel = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(appProvider);
      // 走 pickImportDirectory 而不是 pickRealDirectoryPath：iOS 上后者交回的沙盒外
      // 路径 dart:io 读不了（BUG-2786），前者在访问窗口内把整卷拷进 app 容器。
      final PickedImportDirectory? picked;
      try {
        picked = await pickImportDirectory(
          context: context,
          appModel: appModel,
          stagingName: 'manga',
        );
      } on DirectoryImportCopyException catch (e) {
        // 拷贝失败不是取消：必须让用户看见，否则「点了没反应」。
        debugPrint('[fushi-import] manga folder copy failed: $e');
        FushiToast.show(
          msg: t.import_folder_copy_failed(error: e.message),
          severity: ToastSeverity.error,
        );
        return;
      }
      if (picked == null) return;
      if (!mounted) {
        await picked.discardStaging();
        return;
      }
      final PickedImportDirectory? previous = _staging;
      if (previous != null &&
          previous.stagingRoot?.path == picked.stagingRoot?.path) {
        // 同一个 stagingName 下原生先删后建：旧副本已被新副本覆盖（删旧的就是删新的，
        // 不能删），指向旧副本的那次选择随之作废。_staging 非 null ⇔ _path 在它里面。
        _staging = null;
        _clearSelection();
      } else {
        await _discardStaging();
      }
      if (picked.stagingRoot != null) _staging = picked;
      if (!await _adoptPath(picked.path)) await _discardStaging();
    } finally {
      _pickerActive = false;
    }
  }

  void _clearSelection() {
    _adoptGeneration++;
    setState(() {
      _probingName = null;
      _batchPaths = const <String>[];
      _path = null;
      _pathName = null;
      _carrier = null;
      _batchVolumeCount = 0;
    });
  }

  /// 收下一个候选路径：先定性，非漫画直接挡回并说明，绝不静默吞掉。
  /// 返回是否收下；定性期间被更新的选择取代、对话框已关、或用户已对旧选择点了
  /// 「导入」，都返回 false（[_isStaleAdoption]）。
  ///
  /// [reportRejection]：非漫画时是否弹「不支持的格式」（预填路径不弹，见 [initState]）。
  Future<bool> _adoptPath(
    String candidate, {
    bool reportRejection = true,
  }) async {
    final int generation = ++_adoptGeneration;
    final ImportCarrier carrier = await _classify(candidate, generation);
    if (_isStaleAdoption(generation)) return false;
    if (!carrier.isMangaCapable) {
      if (!reportRejection) return false;
      // 有加密的 Kindle 书定不了性，「不支持的格式」不是真正的原因。
      final KindleBookRejectedException? locked = carrier == ImportCarrier.epub
          ? await kindleBookRejection(candidate)
          : null;
      if (_isStaleAdoption(generation)) return false;
      if (locked != null) {
        FushiToast.show(
          msg: importFailureMessage(locked),
          severity: ToastSeverity.error,
        );
        return false;
      }
      final String ext = p.extension(candidate).toLowerCase();
      FushiToast.show(
        msg: t.import_unsupported_file_format(
          ext: ext.isEmpty ? candidate : ext,
        ),
        severity: ToastSeverity.error,
      );
      return false;
    }
    if (carrier == ImportCarrier.mangaAudioPackage) {
      _handOffAudioPackage(candidate);
      return false;
    }
    final String path = _importPathFor(candidate, carrier);
    setState(() {
      _batchPaths = const <String>[];
      _path = path;
      _pathName = p.basename(path);
      _carrier = carrier;
      _batchVolumeCount = carrier == ImportCarrier.mangaBatchFolder
          ? MangaModule.directoryCarrierFileCount(path)
          : 0;
      if (!_titleFromUser) {
        _titleCtrl.text = _deriveTitle(path);
      }
    });
    return true;
  }

  /// 有声漫画包不是「一卷漫画」：关掉本框，打开有声漫画包的导入页（逐卷认本机同一卷、
  /// 列出会替换什么、确认后导入），不在这里按单卷导。
  void _handOffAudioPackage(String path) {
    final NavigatorState navigator = Navigator.of(context);
    closeOwnRoute(context, false);
    unawaited(
      MangaAudioWorkbenchEntry.importPackage(navigator.context, path: path),
    );
  }

  void _handleDialogDrop(List<String> paths, Offset _) =>
      unawaited(_adoptDropped(paths));

  Future<void> _adoptDropped(List<String> paths) async {
    if (importing) return;
    // 拖进本框的东西只有一种可能有意义：漫画。多选（≥2 个像卷的路径）→ 逐卷批量，
    // 不再只收第一个、其余静默丢掉。
    final List<String> batch = _batchCandidates(paths);
    if (batch.length >= 2) {
      setState(() => _setBatch(batch));
      unawaited(_discardStaging());
      return;
    }
    // 单个：取第一个能定性成漫画的路径。
    final int generation = ++_adoptGeneration;
    for (final String path in paths) {
      final bool manga = (await _classify(path, generation)).isMangaCapable;
      if (_isStaleAdoption(generation)) return;
      if (manga) {
        // 同一路径的判定已在记忆里，这里不再开包。
        if (await _adoptPath(path)) unawaited(_discardStaging());
        return;
      }
    }
    if (paths.isNotEmpty) {
      final String ext = p.extension(paths.first).toLowerCase();
      FushiToast.show(
        msg: t.import_unsupported_file_format(
          ext: ext.isEmpty ? paths.first : ext,
        ),
        severity: ToastSeverity.error,
      );
    }
  }

  // ── OCR ─────────────────────────────────────────────────────────────────

  /// 打开 OCR 导入漫画向导：向导内选裸图片文件夹跑整卷 OCR 后无缝落库；成功
  /// （返回 bookKey）则连同关闭本导入框并回传 true，让书架刷新。
  Future<void> _openOcrWizard() async {
    final String? bookKey = await MangaModule.openOcrImportWizard(
      context: context,
      db: widget.db,
      remoteRunnerOverride: widget.mangaOcrRemoteRunner,
      desktopOverride: widget.ocrEntryDesktopOverride,
    );
    if (bookKey != null && mounted) {
      closeOwnRoute(context, true);
    }
  }

  // ── 导入 ────────────────────────────────────────────────────────────────

  /// 同名书弹窗回调。是→加后缀，否/关闭→取消这本书。与书籍框逐字同语义。
  Future<DuplicateChoice> _askOnDuplicate(String proposedTitle) async {
    if (!mounted) return DuplicateChoice.cancel;
    final bool keep = await showFushiConfirmDialog(
      context: context,
      title: t.book_import_duplicate_title,
      message: t.book_import_duplicate_message(name: proposedTitle),
      cancelLabel: t.book_import_duplicate_cancel,
      confirmLabel: t.book_import_duplicate_keep,
    );
    return keep ? DuplicateChoice.suffix : DuplicateChoice.cancel;
  }

  /// 逐卷导入一个整卷文件目录，返回给用户看的汇总文案。
  ///
  /// 一卷都没进来时**抛异常**而不是返回「成功 0 卷」：那种情况下这次导入就是失败，
  /// 必须走 [runImport] 的错误路径（红 toast + 不关框），否则用户会以为导好了。
  Future<String> _importBatchFolder(String path) async => _summarizeBatch(
    await MangaModule.importBatchFolder(
      db: widget.db,
      path: path,
      onVolumeProgress: _reportVolumeProgress,
    ),
  );

  /// 多选 / 拖入的一组卷：逐卷导入后报汇总并关框；一卷都没进来走失败路径。
  /// 重复固定跳过（批量不逐卷弹询问框），故不需要 [_askOnDuplicate]。
  Future<void> _doImportSelectionBatch(List<String> paths) async {
    await runImport(
      logTag: 'MangaImportDialog.importBatch',
      debugMessage: (Object e) => 'MangaImportDialog batch error: $e',
      action: () async {
        reportProgress(0, '');
        debugPrint('[fushi-import] manga selection batch: ${paths.length}');
        final String summary = _summarizeBatch(
          await MangaModule.importBatchPaths(
            db: widget.db,
            paths: paths,
            onVolumeProgress: _reportVolumeProgress,
          ),
        );
        reportProgress(1, t.import_step_done);
        if (mounted) {
          FushiToast.show(msg: summary, severity: ToastSeverity.success);
          closeOwnRoute(context, true);
        }
      },
    );
  }

  /// 报告 → 给用户看的汇总文案；一卷都没进来时抛 [MangaImportException]。
  String _summarizeBatch(MangaBatchImportReport report) {
    for (final MangaBatchVolumeResult volume in report.volumes) {
      debugPrint(
        '[fushi-import] manga batch volume: '
        '${volume.status.name} ${volume.name}'
        '${volume.error == null ? '' : ' error=${volume.error}'}',
      );
    }
    final String summary = t.manga_import_batch_done(
      imported: report.importedCount,
      skipped: report.duplicateCount + report.notMangaCount,
      failed: report.failedCount,
    );
    if (report.isEmpty) {
      throw MangaImportException(summary);
    }
    return summary;
  }

  void _reportVolumeProgress(int done, int total) {
    if (total <= 0) return;
    reportProgress(
      (done / total).clamp(0.0, 1.0),
      t.import_step_copying_file(name: '$done / $total'),
    );
  }

  /// PDF 逐页栅格化的进度（`(done, total)` 是页）。与 [_reportCopyProgress] 分开
  /// 是因为文案单位不同：那边报的是「正在复制 <文件名>」，这边报的是第几页。
  void _reportPageProgress(int done, int total) {
    if (total <= 0) return;
    reportProgress(
      (done / total).clamp(0.0, 1.0),
      t.import_step_copying_file(name: '$done / $total'),
    );
  }

  void _reportCopyProgress(int done, int total) {
    if (total <= 0) return;
    reportProgress(
      (done / total).clamp(0.0, 1.0),
      t.import_step_copying_file(name: _pathName ?? ''),
    );
  }

  Future<void> _doImport() async {
    if (_batchPaths.isNotEmpty) {
      await _doImportSelectionBatch(_batchPaths);
      return;
    }
    final String? path = _path;
    final ImportCarrier? carrier = _carrier;
    if (path == null || carrier == null) {
      FushiToast.show(
        msg: t.manga_import_missing_input,
        severity: ToastSeverity.error,
      );
      return;
    }
    final String title = _titleCtrl.text.trim();
    // 批量目录没有单一标题（每卷用自己的文件名），标题框也不显示，自然不校验。
    if (title.isEmpty && carrier != ImportCarrier.mangaBatchFolder) {
      FushiToast.show(
        msg: t.srt_import_missing_title,
        severity: ToastSeverity.error,
      );
      return;
    }

    await runImport(
      logTag: 'MangaImportDialog.import',
      debugMessage: (Object e) => 'MangaImportDialog error: $e',
      isCancelled: (Object e) => e is DuplicateImportCancelledException,
      onCancelled: () {
        if (mounted) {
          FushiToast.show(
            msg: t.book_import_duplicate_cancelled,
            severity: ToastSeverity.info,
          );
          closeOwnRoute(context, false);
        }
      },
      action: () async {
        reportProgress(0, '');
        debugPrint('[fushi-import] manga route: carrier=$carrier path=$path');
        // 漫画（cbz/zip/mokuro/PDF 转页图）同样不产出 EPUB，用中性文案。
        reportProgress(0.5, t.import_step_importing_book);

        // 批量目录导完要报「成功/跳过/失败各几卷」，单卷路径仍报那句通用成功。
        String? batchSummary;

        // 载体在选中那一刻已定死，这里只照着分派——不再二次嗅探扩展名或读包。
        switch (carrier) {
          case ImportCarrier.mangaFolder:
            await MangaModule.importImageFolder(
              db: widget.db,
              path: path,
              title: title,
              policy: DuplicatePolicy.ask(_askOnDuplicate),
              onProgress: _reportCopyProgress,
            );
          case ImportCarrier.mangaMokuro:
            await MangaModule.importMokuro(
              db: widget.db,
              path: path,
              title: title,
              policy: DuplicatePolicy.ask(_askOnDuplicate),
              onProgress: _reportCopyProgress,
            );
          case ImportCarrier.mangaArchive:
            await MangaModule.importArchive(
              db: widget.db,
              path: path,
              title: title,
              policy: DuplicatePolicy.ask(_askOnDuplicate),
              onProgress: _reportCopyProgress,
            );
          case ImportCarrier.mangaBatchFolder:
            batchSummary = await _importBatchFolder(path);
          case ImportCarrier.pdf:
            // 一份 PDF 进漫画库 = 按 PDF 导入 + 立刻转成漫画（逐页栅格化）。
            // 两步都是现成零件，且书目录里留着 document.pdf，「转回 PDF」仍成立。
            await MangaModule.importPdfAsManga(
              db: widget.db,
              path: path,
              title: title,
              policy: DuplicatePolicy.ask(_askOnDuplicate),
              onProgress: _reportPageProgress,
            );
          case ImportCarrier.mangaAudioPackage:
          case ImportCarrier.audiobookPackage:
          case ImportCarrier.epub:
          case ImportCarrier.text:
            // 不可达：[_adoptPath] / [initState] 只收下 isMangaCapable 的载体，
            // 有声漫画包在 [_adoptPath] 就转给了它自己的导入页。
            throw StateError(
              'non-manga carrier in MangaImportDialog: $carrier',
            );
        }

        reportProgress(1, t.import_step_done);
        if (mounted) {
          FushiToast.show(
            msg: batchSummary ?? t.srt_import_success,
            severity: ToastSeverity.success,
          );
          closeOwnRoute(context, true);
        }
      },
    );
  }
}
