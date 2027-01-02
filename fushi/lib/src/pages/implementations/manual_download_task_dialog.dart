import 'dart:async';
import 'dart:io';

import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/media/downloads/download_execution_target.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_policy.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/pages/implementations/download_notice.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/torrent/magnet_utils.dart';
import 'package:fushi_engine/media/torrent/torrent_metainfo.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataMediaKind;
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/torrent/torrent_file_selection.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/sync/interconnect_download_client.dart';
import 'package:fushi/src/sync/interconnect_host_failure_text.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/pages/implementations/download_backend_setup_dialog.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi_core/fushi_core.dart' show MediaSourceRow;

/// 「管线 + 后端落点」的一次性解析结果。两者要么都有（可以开表单），要么就是
/// 后端没配好——把它们收成一个值，调用方的重试路径才不用把三个变量各自搬一遍。
class _ManualDownloadBackend {
  const _ManualDownloadBackend({this.pipeline, this.target, this.error});

  final VideoDownloadPipelineService? pipeline;
  final VideoDownloadBackendTarget? target;

  /// 身份解析抛出的原因（后端配了但连不上时透传给用户）。
  final Object? error;

  bool get usable => pipeline != null && target != null;
}

Future<_ManualDownloadBackend> _resolveBackend(AppModel appModel) async {
  final VideoDownloadPipelineService? pipeline =
      appModel.downloadCenter.full.videoDownloadPipelineService;
  if (pipeline == null) return const _ManualDownloadBackend();
  try {
    return _ManualDownloadBackend(
      pipeline: pipeline,
      target: await appModel.downloadCenter.full
          .currentVideoDownloadBackendTarget(),
    );
  } on Exception catch (error) {
    return _ManualDownloadBackend(pipeline: pipeline, error: error);
  }
}

/// 手动添加下载任务的唯一入口（下载页页头「添加任务」+ 各库页拖入 `.torrent`）。
///
/// 前置条件（后端可达 + 身份可解析）在开框前解析好：解析失败给一条可读提示，
/// 不让用户填完表单才发现后端没配。
///
/// [torrentPaths] 非空 = 拖入种子文件：每个种子各开一次对话框预填（对话框结构上
/// 是单任务的，标题/内容类型/目标来源要逐个确认），用户取消其中一个即停止后续
/// ——取消是「别再问了」，不是「跳过这个」。[initialDiscoveryKind] 按落点表面预填
/// 内容类型（null = 视频，与对话框自身约定一致），用户仍可在框里改。
///
/// [initialMagnet] 非空 = 别处拿到了一条磁链要交给下载管线（视频源扩展给的种子，
/// 反馈 xAeextyOV1）：开框即预填磁链与 [initialTitle]，与用户自己粘贴同一条提交
/// 路径（P2P 说明、本机 / 互联 host 落点、目标来源都照常由用户确认）。
Future<void> showManualDownloadTaskDialog({
  required BuildContext context,
  required AppModel appModel,
  InterconnectDownloadClient? remoteClient,
  List<String> torrentPaths = const <String>[],
  DiscoveryMediaKind? initialDiscoveryKind,
  String? initialMagnet,
  String? initialTitle,
  int? initialCollectionId,
  String? initialOwnerWorkKey,
}) async {
  // 互联 host 代下载（设计 §3.3）：有已配对 host 宣告 downloads 能力时，本机没配
  // 下载后端也能打开对话框，把磁链交给 host。探测失败按「没有远端」处理。
  // 传入的 client 归调用方；自建的在整个对话框流程结束后关掉。
  final InterconnectDownloadClient remote =
      remoteClient ??
      InterconnectDownloadClient(repo: SyncRepository(appModel.database));
  try {
    await _showManualDownloadTaskDialogWith(
      context: context,
      appModel: appModel,
      remote: remote,
      torrentPaths: torrentPaths,
      initialDiscoveryKind: initialDiscoveryKind,
      initialMagnet: initialMagnet,
      initialTitle: initialTitle,
      initialCollectionId: initialCollectionId,
      initialOwnerWorkKey: initialOwnerWorkKey,
    );
  } finally {
    if (remoteClient == null) remote.close();
  }
}

Future<void> _showManualDownloadTaskDialogWith({
  required BuildContext context,
  required AppModel appModel,
  required InterconnectDownloadClient remote,
  required List<String> torrentPaths,
  required DiscoveryMediaKind? initialDiscoveryKind,
  required String? initialMagnet,
  required String? initialTitle,
  required int? initialCollectionId,
  required String? initialOwnerWorkKey,
}) async {
  // 「下载执行设备」偏好指向的 host 优先（并作为对话框的默认落点）；没设 / 连不上
  // 时退回「第一台宣告能力的 host」——对话框里有下拉，用户看得见投给了谁。
  final DownloadExecutionResolution execution = await resolveDownloadExecution(
    appModel,
    client: remote,
  );
  HostDownloadTarget? remoteTarget = execution is DownloadExecutionRemote
      ? execution.target
      : null;
  if (remoteTarget == null) {
    try {
      remoteTarget = await remote.probe();
    } catch (_) {
      remoteTarget = null;
    }
  }
  final bool preferRemote = execution is DownloadExecutionRemote;
  if (!context.mounted) return;
  // 偏好指向的 host 因凭据 / 证书 / 版本这类用户能解决的原因不可用：对话框照开
  // （可能退到别的 host 或本机），但先把原因说出来，免得用户以为投给了点名的设备。
  if (execution is DownloadExecutionUnreachable &&
      interconnectHostFailureWorthTelling(execution.failure)) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      FushiSnackBar(
        content: Text(downloadExecutionUnreachableMessage(execution)),
      ),
    );
  }
  _ManualDownloadBackend resolved = await _resolveBackend(appModel);
  // 远端只收磁链（`_canSubmit` 的远端分支拒绝 `.torrent`）：带种子进来时不走
  // 「仅远端」捷径，否则开出来的框一个都提交不了；照常引导配本机后端。
  if (!resolved.usable && remoteTarget != null && torrentPaths.isEmpty) {
    final List<MediaSourceRow> sources = await appModel.downloadCenter
        .getManagedVideoDownloadSources();
    if (!context.mounted) return;
    await adaptiveModalSheet<bool>(
      context: context,
      builder: (BuildContext _) => ManualDownloadTaskDialog(
        pipeline: null,
        target: null,
        sources: sources,
        defaultSourceId: appModel.prefsRepo.videoDownloadTargetSourceId,
        remoteClient: remote,
        remoteTarget: remoteTarget,
        initialUseRemote: preferRemote,
        initialDiscoveryKind: initialDiscoveryKind,
        initialMagnet: initialMagnet,
        initialTitle: initialTitle,
        initialCollectionId: initialCollectionId,
        initialOwnerWorkKey: initialOwnerWorkKey,
      ),
    );
    return;
  }
  if (!resolved.usable) {
    if (!context.mounted) return;
    // 后端没配好：**直接弹引导**，配完当场重试一次，而不是甩一句提示把用户
    // 想做的事丢掉。用户取消引导 = 明确放弃，不再补提示。
    final bool configured = await promptDownloadBackendSetup(
      context: context,
      appModel: appModel,
    );
    if (!configured || !context.mounted) return;
    resolved = await _resolveBackend(appModel);
    if (!context.mounted) return;
    if (!resolved.usable) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        FushiSnackBar(
          content: Text(
            resolved.error?.toString() ?? t.download_backend_not_configured,
          ),
        ),
      );
      return;
    }
  }
  final VideoDownloadPipelineService pipeline = resolved.pipeline!;
  final VideoDownloadBackendTarget target = resolved.target!;
  final List<MediaSourceRow> sources = await appModel.downloadCenter
      .getManagedVideoDownloadSources();
  if (!context.mounted) return;
  // 宽屏居中 M3E 面板（圆角 28、图标 hero 头部），窄屏底部 sheet。
  Future<bool?> open(String? torrentPath) => adaptiveModalSheet<bool>(
    context: context,
    builder: (BuildContext _) => ManualDownloadTaskDialog(
      pipeline: pipeline,
      target: target,
      sources: sources,
      defaultSourceId: appModel.prefsRepo.videoDownloadTargetSourceId,
      remoteClient: remote,
      remoteTarget: remoteTarget,
      initialUseRemote: preferRemote,
      initialTorrentPath: torrentPath,
      initialDiscoveryKind: initialDiscoveryKind,
      initialMagnet: torrentPath == null ? initialMagnet : null,
      initialTitle: initialTitle,
      initialCollectionId: initialCollectionId,
      initialOwnerWorkKey: initialOwnerWorkKey,
    ),
  );
  if (torrentPaths.isEmpty) {
    await open(null);
    return;
  }
  for (final String torrentPath in torrentPaths) {
    final bool? submitted = await open(torrentPath);
    if (submitted != true || !context.mounted) return;
  }
}

/// 粘贴磁力 / 选或拖入 .torrent 文件 → [VideoDownloadPipelineService.enqueueManual]。
///
/// 内容类型决定入库路径：视频走完整视频流程（需要目标受管来源），小说/漫画/
/// 有声书/游戏在下载完成后整包交发现导入执行器按域入库。
///
/// 关闭结果：提交成功 pop `true`；取消 / 关闭 pop `null`。调用方按它决定要不要
/// 继续排队开下一个种子（见 [showManualDownloadTaskDialog]）。
class ManualDownloadTaskDialog extends StatefulWidget {
  const ManualDownloadTaskDialog({
    required this.pipeline,
    required this.target,
    required this.sources,
    required this.defaultSourceId,
    this.remoteClient,
    this.remoteTarget,
    this.initialUseRemote = false,
    this.initialTorrentPath,
    this.initialDiscoveryKind,
    this.initialMagnet,
    this.initialTitle,
    this.initialCollectionId,
    this.initialOwnerWorkKey,
    super.key,
  });

  /// 外部交来的磁链（视频源扩展给的种子）：开框即填进磁力框，与用户粘贴同一条
  /// 校验 / 提交路径。与 [initialTorrentPath] 互斥（后者优先）。
  final String? initialMagnet;

  /// 预填标题（覆盖磁链 `dn` 的自动预填；用户仍可改）。
  final String? initialTitle;

  /// 已知归属的合集 id / 作品键（供隐私锁按归属识别手动任务，#6293）。
  final int? initialCollectionId;
  final String? initialOwnerWorkKey;

  /// 拖入 / 外部指定的种子文件：开框后立刻读取并预填，与点「选 .torrent 文件」
  /// 选中同一个文件的结果完全一致。读不到或不是合法 metainfo 给同一条
  /// `download_task_add_invalid` 提示，框保持打开让用户改选。
  final String? initialTorrentPath;

  /// 初始内容类型（null = 视频）。拖入种子时按落点表面预填。
  final DiscoveryMediaKind? initialDiscoveryKind;

  /// 本机下载管线；null = 本机没配后端（只能投给远端 host）。
  final VideoDownloadPipelineService? pipeline;
  final VideoDownloadBackendTarget? target;

  /// 互联代下载：有 host 时对话框多一个「下载到」选择。
  final InterconnectDownloadClient? remoteClient;
  final HostDownloadTarget? remoteTarget;

  /// 「下载到」默认选 [remoteTarget]（用户在下载设置里把执行设备指到了它）。
  /// 本机没有管线时无论此值如何都只能选远端。
  final bool initialUseRemote;
  final List<MediaSourceRow> sources;
  final int? defaultSourceId;

  @override
  State<ManualDownloadTaskDialog> createState() =>
      _ManualDownloadTaskDialogState();
}

/// 添加任务的来源形态（分段控件）。磁力 · 链接粘贴文本；种子文件走拖放区 /
/// 文件选择。只是输入方式的切换，提交参数仍由「手里是磁力还是 metainfo」决定。
enum _ManualTaskSource { magnet, torrent }

/// 选择行的一个选项。
class _ChoiceOption<T> {
  const _ChoiceOption(this.value, this.label, {this.icon});

  final T value;
  final String label;
  final IconData? icon;
}

class _ManualDownloadTaskDialogState extends State<ManualDownloadTaskDialog> {
  final TextEditingController _magnetController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();

  InspectedTorrentMetainfo? _metainfo;
  String? _metainfoFileName;

  /// 多文件种子的勾选状态（只下载选中的文件）；单文件种子 / 磁力为 null。
  /// 磁力在拿到元数据前没有文件清单，选文件只能在 `.torrent` 上做。
  TorrentFileSelection? _fileSelection;
  final TextEditingController _fileFilterController = TextEditingController();
  final FocusNode _fileFilterFocus = FocusNode();

  /// null = 视频（默认）；其余按域入库。
  DiscoveryMediaKind? _discoveryKind;
  VideoMetadataMediaKind _mediaKind = VideoMetadataMediaKind.movie;
  int? _sourceId;
  VideoDownloadSubtitlePolicy _subtitlePolicy =
      VideoDownloadSubtitlePolicy.none;
  bool _submitting = false;

  /// 正在读 / 解析种子文件（拖放区下画波浪进度、提交禁用）。
  bool _readingTorrent = false;

  /// 内联错误（无效种子 / 提交失败）；有新输入时清掉。
  String? _error;

  /// 打开时剪贴板里识别到的磁力链接（输入框为空时给一枚「使用」chip）。
  String? _clipboardMagnet;

  _ManualTaskSource _source = _ManualTaskSource.magnet;

  /// 标题平时是识别结果里的一行字，点「改标题」才换成输入框；没识别出标题时
  /// 输入框直接在（[_titleFieldVisible]）。
  bool _editingTitle = false;
  final FocusNode _titleFocus = FocusNode();

  /// 标题框最近一次被自动预填的值：用户改过就不再覆盖。
  String _autoFilledTitle = '';

  /// true = 投给 [ManualDownloadTaskDialog.remoteTarget]。
  bool _useRemote = false;

  @override
  void initState() {
    super.initState();
    _sourceId =
        widget.defaultSourceId ??
        (widget.sources.isEmpty ? null : widget.sources.first.id);
    _useRemote =
        widget.remoteTarget != null &&
        (widget.initialUseRemote || widget.pipeline == null);
    _discoveryKind = widget.initialDiscoveryKind;
    final String? torrentPath = widget.initialTorrentPath;
    final String initialMagnet = widget.initialMagnet?.trim() ?? '';
    if (torrentPath != null) {
      _source = _ManualTaskSource.torrent;
      unawaited(_loadTorrentFile(torrentPath));
    } else if (initialMagnet.isNotEmpty) {
      // 外部交来的磁链：直接落进磁力框（不读剪贴板——框里已经有内容了）。
      _magnetController.text = initialMagnet;
      _prefillTitle(
        widget.initialTitle ?? parseMagnetDisplayName(initialMagnet),
      );
    } else {
      unawaited(_detectClipboardMagnet());
    }
  }

  @override
  void dispose() {
    _magnetController.dispose();
    _titleController.dispose();
    _fileFilterController.dispose();
    _fileFilterFocus.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  String? get _magnetHash => parseMagnetInfoHash(_magnetController.text);

  bool get _hasPayload => _metainfo != null || _magnetHash != null;

  /// 没识别出标题就得让用户填；识别出来的平时只显示。
  bool get _titleFieldVisible => _editingTitle || _autoFilledTitle.isEmpty;

  bool get _isVideo => _discoveryKind == null;

  bool get _canSubmit =>
      !_submitting &&
      !_readingTorrent &&
      _hasPayload &&
      _titleController.text.trim().isNotEmpty &&
      (_useRemote
          // 远端只收磁链（.torrent 文件不过线）；非视频域要 host 宣告能按域入库
          // （app 当 host 收全部四个域，无头 fushi_server 只收视频）。
          ? _metainfo == null &&
                _magnetHash != null &&
                widget.remoteTarget?.supportsKind(_discoveryKind?.name) == true
          : widget.pipeline != null &&
                (!_isVideo || _sourceId != null) &&
                // 一个文件都没勾 = 没有可下载的东西。
                _fileSelection?.noneSelected != true);

  /// 剪贴板里有磁力链接就记下来，给一枚「使用剪贴板中的磁力链接」chip——不自动
  /// 填进去：剪贴板内容是用户别处复制的，静默改写输入框会让人以为是自己粘的。
  Future<void> _detectClipboardMagnet() async {
    final ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on PlatformException {
      // 平台拒绝读剪贴板（权限 / 无文本）：没有可提示的内容，按「没识别到」处理。
      return;
    } on MissingPluginException {
      return;
    }
    final String text = data?.text?.trim() ?? '';
    if (!mounted || text.isEmpty || parseMagnetInfoHash(text) == null) return;
    if (_magnetController.text.trim().isNotEmpty) return;
    setState(() => _clipboardMagnet = text);
  }

  Future<void> _pasteFromClipboard() async {
    final ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
    final String text = data?.text?.trim() ?? '';
    if (!mounted || text.isEmpty) return;
    _useMagnetText(text);
  }

  void _useMagnetText(String text) {
    _magnetController.text = text;
    _magnetController.selection = TextSelection.collapsed(offset: text.length);
    _onMagnetChanged(text);
  }

  void _prefillTitle(String? candidate) {
    final String value = candidate?.trim() ?? '';
    if (value.isEmpty) return;
    final String current = _titleController.text.trim();
    if (current.isNotEmpty && current != _autoFilledTitle) return;
    _titleController.text = value;
    _autoFilledTitle = value;
  }

  void _onMagnetChanged(String value) {
    setState(() {
      _error = null;
      _clipboardMagnet = null;
      if (value.trim().isNotEmpty) {
        // 磁力与 .torrent 文件互斥：以最后编辑的一方为准。
        _metainfo = null;
        _metainfoFileName = null;
        _fileSelection = null;
      }
      if (parseMagnetInfoHash(value) == null) {
        // 清空 / 改坏了链接：识别结果作废，用户自己改过的标题留着。
        if (_titleController.text == _autoFilledTitle) _titleController.clear();
        _autoFilledTitle = '';
        _editingTitle = false;
        return;
      }
      _prefillTitle(parseMagnetDisplayName(value));
    });
  }

  Future<void> _pickTorrentFile() async {
    final FilePickerResult? picked = await pickFilesByExtensions(
      context: context,
      allowedExtensions: <String>['torrent'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final PlatformFile file = picked.files.first;
    Uint8List? bytes = file.bytes;
    if (bytes == null && file.path != null) {
      setState(() => _readingTorrent = true);
      bytes = await _readTorrentBytes(file.path!);
    }
    if (!mounted) return;
    _applyTorrentBytes(bytes, file.name);
  }

  /// 拖入 / 预填路径的种子：读文件 → 与选择器同一套解析与落字段。
  Future<void> _loadTorrentFile(String path) async {
    setState(() => _readingTorrent = true);
    final Uint8List? bytes = await _readTorrentBytes(path);
    if (!mounted) return;
    _applyTorrentBytes(bytes, p.basename(path));
  }

  Future<Uint8List?> _readTorrentBytes(String path) async {
    try {
      return await File(path).readAsBytes();
    } on Object {
      return null;
    }
  }

  /// 种子字节 → metainfo → 填字段（清磁力框、预填标题）。选择器、拖入、初始
  /// 路径三条入口的唯一汇合点：无效种子的提示、标题预填规则只写一遍。
  void _applyTorrentBytes(Uint8List? bytes, String fileName) {
    InspectedTorrentMetainfo? metainfo;
    if (bytes != null && bytes.isNotEmpty) {
      try {
        metainfo = inspectTorrentMetainfo(bytes);
      } on TorrentMetainfoException {
        metainfo = null;
      }
    }
    final InspectedTorrentMetainfo? parsed = metainfo;
    setState(() {
      _readingTorrent = false;
      if (parsed == null) {
        // 内联 error 提示（与选择器同一句），保留已有的种子 / 输入不动。
        _error = t.download_task_add_invalid;
        return;
      }
      _error = null;
      _source = _ManualTaskSource.torrent;
      _metainfo = parsed;
      _metainfoFileName = fileName;
      // 换种子 = 换文件清单：勾选与筛选词都从「全选、不筛」重新开始。
      _fileSelection = parsed.files.length > 1
          ? TorrentFileSelection(parsed.files)
          : null;
      _fileFilterController.clear();
      _magnetController.clear();
      // 远端只收磁链：手里有本机后端时自动切回本机，否则用户得自己发现
      // 「提交按钮为什么灰着」。没有本机后端时保持远端，让 _canSubmit 挡住。
      if (_useRemote && widget.pipeline != null) _useRemote = false;
      _prefillTitle(parsed.suggestedName ?? fileName);
    });
  }

  /// 拖文件进本对话框：只认 `.torrent`（第一个），其余忽略——磁力是文本、不会经
  /// 文件拖放通道进来；视频/字幕等在这里没有语义。
  void _handleDialogDrop(List<String> paths, Offset _) {
    if (_submitting) return;
    final DroppedFiles files = classifyDroppedFiles(paths);
    if (files.torrents.isEmpty) return;
    unawaited(_loadTorrentFile(files.torrents.first));
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    // 手动添加的只有磁力 / 种子：同样先过 P2P 说明。
    if (!await confirmP2pDownloadNotice(context) || !mounted) return;
    if (_useRemote) return _submitRemote();
    final VideoDownloadPipelineService? pipeline = widget.pipeline;
    final VideoDownloadBackendTarget? target = widget.target;
    if (pipeline == null || target == null) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await pipeline.enqueueManual(
        VideoDownloadManualEnqueueRequest(
          title: _titleController.text.trim(),
          backendTarget: target,
          magnetUri: _metainfo == null ? _magnetController.text.trim() : null,
          metainfo: _metainfo,
          // 全选 = null（整颗 torrent）；否则只下勾选的文件。
          selectedFileIndexes: _metainfo == null
              ? null
              : _fileSelection?.submission,
          discoveryKind: _discoveryKind,
          mediaKind: _mediaKind,
          collectionId: widget.initialCollectionId,
          ownerWorkKey: widget.initialOwnerWorkKey,
          targetSourceId: _isVideo ? _sourceId : null,
          subtitlePolicy: _subtitlePolicy,
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        FushiSnackBar(content: Text(t.download_task_add_submitted)),
      );
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = t.download_task_action_failed(error: '$error'));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitRemote() async {
    final InterconnectDownloadClient? client = widget.remoteClient;
    final HostDownloadTarget? target = widget.remoteTarget;
    if (client == null || target == null) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await client.addMagnet(
        target,
        magnetUri: _magnetController.text.trim(),
        title: _titleController.text.trim(),
        mediaKind: _mediaKind.name,
        discoveryKind: _discoveryKind?.name,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        FushiSnackBar(content: Text(t.download_task_add_submitted)),
      );
    } on Object catch (error) {
      if (mounted) {
        setState(() => _error = t.download_task_action_failed(error: '$error'));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 模态框开着时页级 drop target 被 `isCurrent` 守卫挡住，拖种子进框必须由框
    // 自己接（与四个导入对话框同一范式）。
    return FushiFileDropTarget(
      enabled: !_submitting,
      debugLabel: 'manual-download-dialog',
      onDrop: _handleDialogDrop,
      child: _buildSheet(context),
    );
  }

  /// 选择行：左边是什么、右边是当前值，点开在行上弹菜单。
  Widget _choiceRow<T>({
    required String id,
    required String title,
    required List<_ChoiceOption<T>> options,
    required T selected,
    required ValueChanged<T> onChanged,
    String? hint,
  }) {
    _ChoiceOption<T>? current;
    for (final _ChoiceOption<T> option in options) {
      if (option.value == selected) current = option;
    }
    final FushiRoleColors roles = FushiRoleColors.of(context);
    return Builder(
      builder: (BuildContext rowContext) {
        Future<void> openMenu() async {
          final _ChoiceOption<T>? picked =
              await showFushiMenu<_ChoiceOption<T>>(
                context: rowContext,
                positionBuilder: fushiMenuAnchorPosition(rowContext),
                items: <PopupMenuEntry<_ChoiceOption<T>>>[
                  for (final _ChoiceOption<T> option in options)
                    FushiPopupMenuItem<_ChoiceOption<T>>(
                      key: ValueKey<String>(
                        'manual-task-option-${option.label}',
                      ),
                      value: option,
                      icon: option.icon,
                      label: option.label,
                      selected: option.value == selected,
                    ),
                ],
              );
          if (picked != null && mounted) onChanged(picked.value);
        }

        final VoidCallback? onOpenMenu = _submitting
            ? null
            : () => unawaited(openMenu());
        return FushiMenuPressHold(
          onOpen: onOpenMenu,
          child: FushiAppleRow(
            key: ValueKey<String>(id),
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            onTap: onOpenMenu,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(title, style: context.fushiType.bodyLarge),
                        if (hint != null)
                          Text(
                            hint,
                            style: context.fushiType.bodySmall.copyWith(
                              color: roles.secondaryLabel,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            current?.label ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: context.fushiType.bodyLargeEmphasized,
                          ),
                        ),
                        FushiIcon(
                          FushiIcons.dropDown,
                          size: 20,
                          color: roles.secondaryLabel,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSourceSwitch() => FushiSegmentedStrip<_ManualTaskSource>(
    key: const ValueKey<String>('manual-task-source-kind'),
    segments: <ButtonSegment<_ManualTaskSource>>[
      ButtonSegment<_ManualTaskSource>(
        value: _ManualTaskSource.magnet,
        label: Text(t.download_task_add_source_magnet),
        icon: const FushiIcon(FushiIcons.link),
      ),
      ButtonSegment<_ManualTaskSource>(
        value: _ManualTaskSource.torrent,
        label: Text(t.download_task_add_source_torrent),
        icon: const FushiIcon(FushiIcons.file),
      ),
    ],
    selected: _source,
    onChanged: (_ManualTaskSource value) {
      if (_submitting) return;
      setState(() => _source = value);
    },
  );

  Widget _buildMagnetInput(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? clipboard = _clipboardMagnet;
    return Column(
      key: const ValueKey<String>('manual-task-magnet-pane'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiTextFieldControl(
          key: const ValueKey<String>('manual-task-magnet'),
          controller: _magnetController,
          decoration: InputDecoration(
            hintText: t.anime_download_generic_hint,
            suffixIcon: _magnetController.text.isEmpty
                ? FushiIconButton(
                    key: const ValueKey<String>('manual-task-paste'),
                    tooltip: t.paste,
                    icon: FushiIcons.copy,
                    onTap: _submitting
                        ? null
                        : () => unawaited(_pasteFromClipboard()),
                  )
                : FushiIconButton(
                    key: const ValueKey<String>('manual-task-magnet-clear'),
                    tooltip: t.clear,
                    icon: FushiIcons.close,
                    onTap: _submitting ? null : () => _useMagnetText(''),
                  ),
          ),
          maxLines: 1,
          keyboardType: TextInputType.url,
          onChanged: _onMagnetChanged,
        ),
        if (clipboard != null &&
            _magnetController.text.trim().isEmpty) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FushiActionChip(
              key: const ValueKey<String>('manual-task-clipboard-magnet'),
              icon: FushiIcons.link,
              label: t.download_task_add_clipboard_use,
              onPressed: () => _useMagnetText(clipboard),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTorrentDropZone(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    return FushiCard(
      key: const ValueKey<String>('manual-task-drop-zone'),
      variant: FushiCardVariant.outlined,
      onTap: _submitting ? null : () => unawaited(_pickTorrentFile()),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: Column(
        children: <Widget>[
          const FushiListLeadingIcon(
            FushiIcons.importFile,
            shape: FushiLeadingShape.cookie,
            tone: FushiCardTone.primary,
            size: 56,
          ),
          const SizedBox(height: 12),
          Text(
            t.download_task_add_drop_hint,
            textAlign: TextAlign.center,
            style: type.bodyMedium.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          FushiFilledButton.tonalIcon(
            key: const ValueKey<String>('manual-task-pick-torrent'),
            onPressed: _submitting ? null : () => unawaited(_pickTorrentFile()),
            icon: const FushiIcon(FushiIcons.folderOpen, size: 18),
            label: Text(t.download_task_add_pick_torrent),
          ),
          if (_readingTorrent) ...<Widget>[
            const SizedBox(height: 16),
            const FushiLinearProgressIndicator(),
          ],
        ],
      ),
    );
  }

  /// 识别出的内容：标题 +「改标题」、文件数与大小（只有种子文件说得出）；多文件种子
  /// 再接文件勾选区（[_buildFileSelection]，提交时只下载勾选的文件）。
  ///
  /// 磁力链接在拿到元数据前只有名字，没有大小、文件数与封面，就只写名字。
  Widget _buildIdentified(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final FushiTypography type = context.fushiType;
    final InspectedTorrentMetainfo? info = _metainfo;
    final int total =
        info?.files.fold<int>(
          0,
          (int sum, InspectedTorrentFile file) => sum + file.length,
        ) ??
        0;
    final TorrentFileSelection? selection = _fileSelection;
    final TextStyle detail = type.bodySmall.tabular.copyWith(
      color: roles.secondaryLabel,
    );
    final bool editing = _titleFieldVisible;
    return Column(
      key: const ValueKey<String>('manual-task-preview'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            FushiListLeadingIcon(
              info == null ? FushiIcons.link : FushiIcons.file,
              shape: FushiLeadingShape.square,
              tone: FushiCardTone.primary,
              size: 48,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (editing)
                    FushiTextFieldControl(
                      key: const ValueKey<String>('manual-task-title'),
                      controller: _titleController,
                      focusNode: _titleFocus,
                      decoration: InputDecoration(
                        labelText: t.download_task_add_title_label,
                        isDense: true,
                      ),
                      maxLines: 1,
                      onChanged: (_) => setState(() {}),
                    )
                  else
                    Text(
                      _titleController.text,
                      key: const ValueKey<String>('manual-task-title-text'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: type.titleSmallEmphasized,
                    ),
                  if (info != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      '${t.download_task_add_file_count(n: info.files.length)}'
                      ' · ${FushiByteFormat.bytes(total)}',
                      style: detail,
                    ),
                    Text(
                      _metainfoFileName ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: detail,
                    ),
                  ],
                ],
              ),
            ),
            if (!editing) ...<Widget>[
              const SizedBox(width: 8),
              FushiTextButton(
                key: const ValueKey<String>('manual-task-edit-title'),
                onPressed: _submitting
                    ? null
                    : () {
                        setState(() => _editingTitle = true);
                        _titleFocus.requestFocus();
                      },
                child: Text(t.download_task_add_edit_title),
              ),
            ],
          ],
        ),
        if (selection != null) ...<Widget>[
          const SizedBox(height: 12),
          _buildFileSelection(context, selection),
        ],
      ],
    );
  }

  /// 多文件种子的文件勾选区（qBittorrent 式）：按文件名筛选、逐个勾选、对**当前
  /// 筛选结果**全选 / 全不选，顶部汇总已选数量与大小。列表是懒加载的
  /// [ListView.builder]（有声书合集动辄几百个文件），高度封顶，整张表单仍可滚。
  Widget _buildFileSelection(
    BuildContext context,
    TorrentFileSelection selection,
  ) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<InspectedTorrentFile> visible = selection.filter(
      _fileFilterController.text,
    );
    final bool enabled = !_submitting;
    return Column(
      key: const ValueKey<String>('manual-task-file-selection'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          t.download_file_selection_summary(
            selected: selection.selectedCount,
            total: selection.files.length,
            size: FushiByteFormat.bytes(selection.selectedBytes),
          ),
          key: const ValueKey<String>('manual-task-files-summary'),
          style: type.labelLarge.tabular.copyWith(color: cs.onSurfaceVariant),
        ),
        SizedBox(height: tokens.spacing.gap),
        FushiSearchField(
          fieldKey: const ValueKey<String>('manual-task-file-filter'),
          controller: _fileFilterController,
          focusNode: _fileFilterFocus,
          hintText: t.download_file_selection_search_hint,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {},
          onClear: () => setState(_fileFilterController.clear),
        ),
        SizedBox(height: tokens.spacing.gap / 2),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            FushiTextButton(
              key: const ValueKey<String>('manual-task-files-select-all'),
              onPressed: enabled && visible.isNotEmpty
                  ? () => setState(
                      () => selection.setAll(visible, selected: true),
                    )
                  : null,
              child: Text(t.download_file_selection_select_all),
            ),
            FushiTextButton(
              key: const ValueKey<String>('manual-task-files-select-none'),
              onPressed: enabled && visible.isNotEmpty
                  ? () => setState(
                      () => selection.setAll(visible, selected: false),
                    )
                  : null,
              child: Text(t.download_file_selection_select_none),
            ),
          ],
        ),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              t.download_file_selection_no_match,
              key: const ValueKey<String>('manual-task-files-no-match'),
              textAlign: TextAlign.center,
              style: type.bodyMedium.copyWith(color: cs.onSurfaceVariant),
            ),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: FushiEntranceScope(
              replayKey: _metainfo,
              child: ListView.builder(
                key: const ValueKey<String>('manual-task-file-list'),
                shrinkWrap: true,
                itemCount: visible.length,
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int i) =>
                      _buildFileRow(context, selection, visible[i], enabled),
                ),
              ),
            ),
          ),
        if (selection.noneSelected) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          FushiInlineNotice(
            key: const ValueKey<String>('manual-task-files-none-selected'),
            severity: FushiNoticeSeverity.warning,
            icon: FushiIcons.warning,
            message: t.download_file_selection_none_selected,
          ),
        ],
      ],
    );
  }

  Widget _buildFileRow(
    BuildContext context,
    TorrentFileSelection selection,
    InspectedTorrentFile file,
    bool enabled,
  ) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final bool checked = selection.isSelected(file.index);
    // metainfo 的相对路径恒以 `/` 分段（inspectTorrentMetainfo 按 path 列表拼）。
    final String folder = p.posix.dirname(file.path);
    void toggle() =>
        setState(() => selection.setSelected(file.index, selected: !checked));
    return FushiListItem(
      key: ValueKey<String>('manual-task-file-${file.index}'),
      density: FushiListDensity.compact,
      leading: FushiCheckbox(
        key: ValueKey<String>('manual-task-file-check-${file.index}'),
        value: checked,
        onChanged: enabled ? (_) => toggle() : null,
      ),
      title: Text(
        p.basename(file.path),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: folder == '.' || folder.isEmpty
          ? null
          : Text(folder, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Text(
        FushiByteFormat.bytes(file.length),
        style: type.labelMedium.tabular.copyWith(color: cs.onSurfaceVariant),
      ),
      onTap: enabled ? toggle : null,
    );
  }

  Widget _buildError(BuildContext context, String message) {
    return FushiInlineNotice(
      key: const ValueKey<String>('manual-task-error'),
      severity: FushiNoticeSeverity.error,
      icon: FushiIcons.error,
      message: message,
    );
  }

  List<Widget> _buildOptionRows() {
    return <Widget>[
      _choiceRow<DiscoveryMediaKind?>(
        id: 'manual-task-content-kind',
        title: t.download_task_add_content_kind,
        options: <_ChoiceOption<DiscoveryMediaKind?>>[
          _ChoiceOption<DiscoveryMediaKind?>(
            null,
            t.anime_download_kind_video,
            icon: FushiIcons.video,
          ),
          _ChoiceOption<DiscoveryMediaKind?>(
            DiscoveryMediaKind.novel,
            t.discovery_kind_novel,
            icon: FushiIcons.books,
          ),
          _ChoiceOption<DiscoveryMediaKind?>(
            DiscoveryMediaKind.manga,
            t.discovery_kind_manga,
            icon: FushiIcons.manga,
          ),
          _ChoiceOption<DiscoveryMediaKind?>(
            DiscoveryMediaKind.audiobook,
            t.discovery_kind_audiobook,
            icon: FushiIcons.audiobook,
          ),
          _ChoiceOption<DiscoveryMediaKind?>(
            DiscoveryMediaKind.game,
            t.games,
            icon: FushiIcons.games,
          ),
        ],
        selected: _discoveryKind,
        onChanged: (DiscoveryMediaKind? value) =>
            setState(() => _discoveryKind = value),
      ),
      if (_isVideo) ...<Widget>[
        _choiceRow<VideoMetadataMediaKind>(
          id: 'manual-task-media-kind',
          title: t.media_tracking_kind,
          options: <_ChoiceOption<VideoMetadataMediaKind>>[
            _ChoiceOption<VideoMetadataMediaKind>(
              VideoMetadataMediaKind.movie,
              t.collection_relation_movie,
            ),
            _ChoiceOption<VideoMetadataMediaKind>(
              VideoMetadataMediaKind.tv,
              t.series,
            ),
          ],
          selected: _mediaKind,
          onChanged: (VideoMetadataMediaKind value) =>
              setState(() => _mediaKind = value),
        ),
        _choiceRow<VideoDownloadSubtitlePolicy>(
          id: 'manual-task-subtitle-policy',
          title: t.anime_download_include_subs,
          options: <_ChoiceOption<VideoDownloadSubtitlePolicy>>[
            _ChoiceOption<VideoDownloadSubtitlePolicy>(
              VideoDownloadSubtitlePolicy.none,
              t.anime_download_no_subs,
            ),
            _ChoiceOption<VideoDownloadSubtitlePolicy>(
              VideoDownloadSubtitlePolicy.bestEffort,
              t.anime_download_include_subs,
            ),
          ],
          selected: _subtitlePolicy,
          onChanged: (VideoDownloadSubtitlePolicy value) =>
              setState(() => _subtitlePolicy = value),
        ),
        if (widget.sources.isNotEmpty)
          _choiceRow<int?>(
            id: 'manual-task-source',
            title: t.download_task_add_target,
            hint: t.download_task_add_target_hint,
            options: <_ChoiceOption<int?>>[
              for (final MediaSourceRow source in widget.sources)
                _ChoiceOption<int?>(source.id, source.label),
            ],
            selected: _sourceId,
            onChanged: (int? value) => setState(() => _sourceId = value),
          ),
      ],
      if (widget.remoteTarget != null)
        _choiceRow<bool>(
          id: 'manual-task-download-target',
          title: t.download_task_add_device,
          options: <_ChoiceOption<bool>>[
            if (widget.pipeline != null)
              _ChoiceOption<bool>(
                false,
                t.download_target_local,
                icon: FushiIcons.devices,
              ),
            _ChoiceOption<bool>(
              true,
              t.download_target_remote(device: widget.remoteTarget!.label),
              icon: FushiIcons.hub,
            ),
          ],
          selected: _useRemote,
          onChanged: (bool value) => setState(() => _useRemote = value),
        ),
    ];
  }

  Widget _buildSheet(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiMotionScheme motion = context.fushiMotion;
    final Widget sourceInput = _source == _ManualTaskSource.magnet
        ? _buildMagnetInput(context)
        : _buildTorrentDropZone(context);
    final String? error = _error;
    // 窄屏是底部 sheet：一颗全宽按钮，关闭靠下拉 / 点外面；宽屏弹窗右下角两颗。
    final bool compact = MediaQuery.sizeOf(context).width < 600;
    final Widget submit = FushiFilledButton.icon(
      key: const ValueKey<String>('manual-task-submit'),
      onPressed: _canSubmit ? () => unawaited(_submit()) : null,
      icon: const FushiIcon(FushiIcons.download, size: 20),
      label: Text(t.download_task_add_start),
    );
    return FushiModalSheetFrame(
      title: t.download_task_add,
      scrollable: true,
      bodyPadding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildSourceSwitch(),
          SizedBox(height: tokens.spacing.gap + 4),
          // 两种输入形态之间：尺寸弹簧 + 交叉淡入（透明度走 effects 弹簧）。
          // 零时长的 AnimatedSize 会在 performLayout 中同步通知布局变化；
          // 减弱动态效果 / 墨水屏直接替换输入，正常模式保留尺寸与淡入动画。
          if (!motion.enabled)
            sourceInput
          else
            FushiAnimatedSize(
              duration: motion.spatialDefault.duration,
              curve: motion.spatialDefault.curve,
              alignment: Alignment.topCenter,
              child: AnimatedSwitcher(
                duration: motion.effectsDefault.duration,
                switchInCurve: motion.effectsDefault.curve,
                switchOutCurve: motion.effectsDefault.curve,
                child: sourceInput,
              ),
            ),
          if (error != null) ...<Widget>[
            SizedBox(height: tokens.spacing.gap),
            _buildError(context, error),
          ],
          if (_hasPayload) ...<Widget>[
            SizedBox(height: tokens.spacing.gap + 8),
            _buildIdentified(context),
          ],
          SizedBox(height: tokens.spacing.gap),
          for (final Widget row in _buildOptionRows()) ...<Widget>[
            const FushiDividerControl(height: 1),
            row,
          ],
          if (_isVideo && widget.sources.isEmpty) ...<Widget>[
            SizedBox(height: tokens.spacing.gap),
            _buildError(context, t.download_no_managed_video_source),
          ],
        ],
      ),
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (_submitting) ...<Widget>[
            const FushiLinearProgressIndicator(),
            SizedBox(height: tokens.spacing.gap),
          ],
          if (compact)
            submit
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                FushiFilledButton.tonal(
                  key: const ValueKey<String>('manual-task-cancel'),
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(),
                  child: Text(t.dialog_cancel),
                ),
                SizedBox(width: tokens.spacing.gap + 2),
                submit,
              ],
            ),
        ],
      ),
    );
  }
}
