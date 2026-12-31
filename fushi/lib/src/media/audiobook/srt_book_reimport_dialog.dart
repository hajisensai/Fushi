import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart'
    show CueFileSplitFailed;
import 'package:fushi_engine/media/audiobook/audiobook_subtitle_formats.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_api.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_models.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_subtitle_book.dart'
    show downloadAudiobookshelfSubtitle;
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart'
    show srtBookHasGeneratedBody;
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/utils/own_route_exit.dart';
import 'package:fushi/src/media/import/audiobook_health_summary.dart';
import 'package:fushi/src/media/import/import_progress_card.dart';
import 'package:fushi/src/pages/implementations/audiobookshelf/audiobookshelf_subtitle_dialog.dart'
    show chooseAudiobookshelfServerSubtitleFile, orderedServerSubtitles;
import 'package:fushi/src/pages/implementations/audiobookshelf/audiobookshelf_ui_helpers.dart'
    show audiobookshelfDescribeError;
import 'package:fushi/src/media/import/import_dialog_blocks.dart';
import 'package:fushi/src/media/import/import_dialog_frame.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/media/import/import_flow_mixin.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi_engine/media/audiobook/srt_book_append.dart';
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';
import 'package:fushi/src/media/audiobook/asr_transcribe_sheet.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/audiobook/audiobook_file_order_section.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 字幕书（`srt_books`）的**重新导入**对话框：一次同时管音频与字幕两半。
///
/// 取代原先只有音频一半的 `ReaderSrtAudioPickerDialog`。用户报「有声书没办法重新
/// 导入、导入音频没用、导不了字幕文件」的直接原因就是这里：字幕书的字幕文件在首次
/// 导入之后全仓没有任何入口能换，而 EPUB 有声书那边（[AudiobookImportDialog]）一直
/// 有「选择新字幕」——两侧不对称。
///
/// 字幕除了选文件 / 从服务器取，还能在本机转录生成（拍板台 hbULXanwYA）；音频除了整组换，还能
/// 在后面追加一段（[appendToSrtBook]，只要新增那段的字幕，本机转录也只听新增的文件）。
///
/// 写入一律交给 [reimportSrtBook]（唯一写入路径，追加也落到它），本类只负责选文件与进度展示。
class SrtBookReimportDialog extends StatefulWidget {
  const SrtBookReimportDialog({
    required this.book,
    required this.db,
    required this.repo,
    required this.stopPlayback,
    this.initialTranscriptPath,
    super.key,
  });

  final SrtBook book;
  final FushiDatabase db;
  final SrtBookRepository repo;

  /// 写入之前停掉这本书的播放会话（`AudiobookSession.stopIfPlayingAny`）。不停的话，后台那个
  /// 会话还拿着旧字幕与旧音频，重新打开书会原样接回去——句子与声音整本对不上；Windows 上旧音频
  /// 的句柄也没放开，换不掉。
  final Future<void> Function() stopPlayback;

  /// 阅读器面板先转录好的字幕（对现有音频）。
  final String? initialTranscriptPath;

  @override
  State<SrtBookReimportDialog> createState() => SrtBookReimportDialogState();
}

class SrtBookReimportDialogState extends State<SrtBookReimportDialog>
    with ImportFlowMixin<SrtBookReimportDialog> {
  static const Set<String> _subtitleExtensions = kAudiobookSubtitleExtensions;

  List<String>? _audioPaths;

  /// [_audioPaths] 是接在现有音频后面的，不是整组替换。
  bool _appending = false;
  String? _subtitlePath;

  /// [_subtitlePath] 是本机转录出来的：它只对转录时那组音频有效，换了音频就作废。
  bool _transcribed = false;
  String? _subtitleName;

  /// 正在选文件 / 从服务器取字幕（界面状态）：期间禁用导入、取消与各选择入口。
  /// 「从服务器选」的 `itemDetail` + 下载要等网络，这段时间若能点导入，导入会拿着
  /// 旧字幕跑，下载完成时又把它删掉、把字幕路径改写成新的一份——界面显示的字幕与
  /// 实际导入的不一致，导入还可能读到被删的文件。
  bool _pickerActive = false;

  /// 选择入口与导入按钮是否可用。
  bool get _idle => !importing && !_pickerActive;

  /// 这本书绑在 Audiobookshelf 服务器上时的绑定；只有它在时才出「从服务器选」字幕。
  RemoteAudioBinding? _serverBinding;

  /// 选中的字幕取自服务器时记下的来源（`server:<ino>`），落到绑定上；本机文件为 null。
  String? _subtitleOrigin;

  /// 「从服务器选」取到临时目录的那份字幕。重新导入会把它复制进持久目录，所以换选
  /// 别的字幕或对话框关闭（导入完 / 取消）时就删掉，不在临时目录里越堆越多。
  File? _serverDownload;

  late final Future<void> _serverBindingLoaded;

  /// initState 里异步读绑定的那次查询（完成后「从服务器选」入口才会出现）。测试用
  /// 它等到确定的完成点，而不是按时长等。
  @visibleForTesting
  Future<void> get serverBindingLoaded => _serverBindingLoaded;

  @override
  void initState() {
    super.initState();
    final String? transcript = widget.initialTranscriptPath;
    if (transcript != null) _useTranscript(transcript);
    _serverBindingLoaded = _loadServerBinding();
    unawaited(_serverBindingLoaded);
  }

  @override
  void dispose() {
    _discardServerDownload();
    super.dispose();
  }

  void _discardServerDownload() {
    final File? file = _serverDownload;
    _serverDownload = null;
    if (file != null) unawaited(_deleteTempFile(file));
  }

  Future<void> _loadServerBinding() async {
    final RemoteAudioBinding? binding = await RemoteAudioBindingRepository(
      widget.db,
    ).get(widget.book.uid);
    if (!mounted ||
        binding == null ||
        binding.provider != RemoteAudioBinding.providerAudiobookshelf) {
      return;
    }
    setState(() => _serverBinding = binding);
  }

  bool get _hasChanges =>
      (_audioPaths != null && _audioPaths!.isNotEmpty) || _subtitlePath != null;

  /// 这本书的正文是不是由 cue 生成的（换字幕会连带重建正文，需要提示用户）。
  /// 判据与 [reimportSrtBook] 内部的负向闸门同源（[srtBookHasGeneratedBody]）：EPUB
  /// 有声书的配对行正文是用户自己的 EPUB，绝不重建。
  bool get _bodyIsGenerated => srtBookHasGeneratedBody(
    uid: widget.book.uid,
    bookKey: widget.book.bookKey,
  );

  List<String> get _existingAudio => widget.book.audioPaths ?? const <String>[];

  /// 能追加：现有音频按文件登记在本机（没有音频的书直接选音频；流式播放的书时间轴由服务器定）。
  bool get _canAppend => _existingAudio.isNotEmpty && _serverBinding == null;

  /// 导入会用的音频顺序：追加的接在现有的后面；新选了就是新选的；否则是这本书已存的列表。
  List<String> get _orderPreviewPaths {
    final List<String>? picked = _audioPaths;
    if (picked == null || picked.isEmpty) return _existingAudio;
    return _appending ? <String>[..._existingAudio, ...picked] : picked;
  }

  /// 本机转录听的那几个文件：追加时只听新增的。
  List<String> get _transcribeAudio => _audioPaths ?? _existingAudio;

  String get _currentAudioLabel {
    final List<String>? picked = _audioPaths;
    if (picked != null && picked.isNotEmpty) {
      return _appending
          ? t.srt_book_append_selected(
              existing: _existingAudio.length,
              added: picked.length,
            )
          : t.srt_import_files_selected(n: picked.length);
    }
    final List<String>? existing = widget.book.audioPaths;
    if (existing != null && existing.isNotEmpty) {
      return t.srt_import_files_selected(n: existing.length);
    }
    final String? root = widget.book.audioRoot;
    if (root != null && root.isNotEmpty) return p.basename(root);
    return '';
  }

  String get _currentSubtitleLabel {
    final String? picked = _subtitlePath;
    if (picked != null) return _subtitleName ?? p.basename(picked);
    final String existing = widget.book.srtPath;
    return existing.isEmpty ? '' : p.basename(existing);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 导入进行中禁止返回键 / 点遮罩 / Esc 关闭（HBK-AUDIT-037，见 buildImportPopGuard）。
    return buildImportPopGuard(
      child: ImportDialogFrame(
        tone: ImportTone.coral,
        title: t.srt_book_reimport,
        body: FushiEntranceScope(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              FushiStaggeredEntrance(
                index: 0,
                child: ImportPickTileGrid(
                  groupTitle: t.import_group_files,
                  children: <Widget>[
                    ImportPickTile(
                      tone: ImportTone.coral,
                      title: t.srt_import_pick_audio_files,
                      subtitle: _currentAudioLabel,
                      icon: FushiIcons.audio,
                      enabled: _idle,
                      onTap: _pickAudioFiles,
                      below: _canAppend
                          ? ImportTileActions(
                              colors: ImportPickTile.colorsOf(
                                context,
                                ImportTone.coral,
                              ),
                              actions: <ImportTileAction>[
                                ImportTileAction(
                                  icon: FushiIcons.add,
                                  label: t.srt_book_append_audio,
                                  selected: _appending,
                                  enabled: _idle,
                                  onTap: _pickAppendedAudio,
                                ),
                              ],
                            )
                          : null,
                    ),
                    ImportPickTile(
                      tone: ImportTone.coral,
                      title: t.srt_import_pick_subtitle_files,
                      subtitle: _currentSubtitleLabel,
                      icon: FushiIcons.subtitles,
                      enabled: _idle,
                      onTap: _pickSubtitle,
                      // 除了选文件还有别的来源：带字动作常显（原先只有一枚
                      // tooltip 图标，触屏上看不出能从服务器取）。
                      below: _serverBinding == null && !isAsrSupported
                          ? null
                          : ImportTileActions(
                              note: isAsrSupported && _transcribeAudio.isEmpty
                                  ? t.audiobook_transcribe_needs_audio
                                  : null,
                              colors: ImportPickTile.colorsOf(
                                context,
                                ImportTone.coral,
                              ),
                              actions: <ImportTileAction>[
                                if (isAsrSupported)
                                  ImportTileAction(
                                    icon: FushiIcons.voice,
                                    label: t.import_subtitle_source_transcribe,
                                    selected: _transcribed,
                                    enabled:
                                        _idle && _transcribeAudio.isNotEmpty,
                                    onTap: _transcribeSubtitle,
                                  ),
                                if (_serverBinding != null)
                                  ImportTileAction(
                                    icon: FushiIcons.cloudDownload,
                                    label: t
                                        .srt_book_reimport_subtitle_from_server,
                                    enabled: _idle,
                                    onTap: _pickServerSubtitle,
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
              // 新选的（已按 orderAudiobookFiles 排好）或已存的（原样）——就是导入
              // 会用的那份。
              if (_orderPreviewPaths.length > 1) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                FushiStaggeredEntrance(
                  index: 1,
                  child: AudiobookFileOrderSection(paths: _orderPreviewPaths),
                ),
              ],
              if (_appending) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                FushiStaggeredEntrance(
                  index: 2,
                  child: FushiInlineNotice(
                    message: t.srt_book_append_hint,
                    icon: FushiIcons.info,
                    severity: FushiNoticeSeverity.info,
                  ),
                ),
              ] else if (_subtitlePath != null && _bodyIsGenerated) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                // 换字幕会连带重建正文：与其它导入对话框同一种提示条。
                FushiStaggeredEntrance(
                  index: 2,
                  child: FushiInlineNotice(
                    message: t.srt_book_reimport_subtitle_hint,
                    icon: FushiIcons.info,
                    severity: FushiNoticeSeverity.warning,
                  ),
                ),
              ],
              if (_pickerActive) ...<Widget>[
                SizedBox(height: tokens.spacing.card),
                const FushiLinearProgressIndicator(),
              ],
              if (importing) ...<Widget>[
                SizedBox(height: tokens.spacing.card),
                ImportProgressCard(progress: progress, message: progressMsg),
              ],
            ],
          ),
        ),
        actions: <Widget>[
          FushiSheetAction.cancel(
            child: adaptiveDialogAction(
              context: context,
              onPressed: _idle ? () => Navigator.pop(context) : null,
              child: Text(t.dialog_cancel),
            ),
          ),
          buildImportAction(context, onImport: _doImport, enabled: _idle),
        ],
      ),
    );
  }

  /// 把一次选择 / 取文件包成界面状态：开始时 [_pickerActive] 置真（禁用导入与
  /// 其它入口），结束（成败都）时复位。已有一个在跑或正在导入时不开始。
  Future<void> _runPicker(Future<void> Function() body) async {
    if (!_idle) return;
    setState(() => _pickerActive = true);
    try {
      await body();
    } finally {
      if (mounted) setState(() => _pickerActive = false);
    }
  }

  Future<void> _pickAudioFiles() => _pickAudio(append: false);

  Future<void> _pickAppendedAudio() => _pickAudio(append: true);

  Future<void> _pickAudio({required bool append}) => _runPicker(() async {
    final AppModel appModel = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appProvider);
    final List<String> paths = await pickRealFilePaths(
      context: context,
      appModel: appModel,
      allowedExtensions: AudiobookStorage.audioExtensionsNoDot,
    );
    if (!mounted || paths.isEmpty) return;
    _useAudio(paths, append: append);
  });

  void _useAudio(List<String> paths, {required bool append}) {
    setState(() {
      // 字幕只说了「追加的那段」或「转录过的那组音频」，换成别的音频就不是它的字幕了。
      if (append || _appending || _transcribed) _clearSubtitle();
      _audioPaths = orderAudiobookFiles(paths);
      _appending = append;
    });
  }

  /// 测试不开系统文件选择器：直接当作选好了。
  @visibleForTesting
  void debugUseAudio(List<String> paths, {required bool append}) =>
      _useAudio(paths, append: append);

  @visibleForTesting
  void debugUseSubtitle(String path) => setState(() {
    _clearSubtitle();
    _subtitlePath = path;
    _subtitleName = p.basename(path);
  });

  @visibleForTesting
  Future<void> debugImport() => _doImport();

  void _clearSubtitle() {
    _discardServerDownload();
    _subtitlePath = null;
    _subtitleName = null;
    _subtitleOrigin = null;
    _transcribed = false;
  }

  void _useTranscript(String path) {
    _clearSubtitle();
    _subtitlePath = path;
    _subtitleName = t.audiobook_transcribe_result_name;
    _transcribed = true;
  }

  /// 在本机从音频生成字幕：追加时只听新增的文件，否则是新选的 / 现有的整组。
  Future<void> _transcribeSubtitle() => _runPicker(() async {
    final List<String> audio = _transcribeAudio;
    final String? srtPath = await showAsrTranscribeSheet(
      tone: ImportTone.coral,
      context: context,
      audioPaths: List<String>.of(audio),
      languageHint: asrLanguageHintFromBookLanguage(widget.book.language),
    );
    if (srtPath == null || !mounted) return;
    setState(() => _useTranscript(srtPath));
  });

  Future<void> _pickSubtitle() => _runPicker(() async {
    // 字幕当场被解析成 cue 并复制进持久目录，不以绝对路径长期引用，故用系统文件
    // 选择器（与 [BookImportDialog._pickSubtitle] 同口径，board 1360）。
    final String? path = await pickSystemFilePath(
      context: context,
      allowedExtensions: _subtitleExtensions,
    );
    if (path == null || !mounted) return;
    final String ext = p.extension(path).toLowerCase().replaceFirst('.', '');
    if (!_subtitleExtensions.contains(ext)) {
      FushiToast.show(
        msg: t.import_unsupported_file_format(ext: '.$ext'),
        severity: ToastSeverity.error,
      );
      return;
    }
    setState(() {
      _clearSubtitle();
      _subtitlePath = path;
      _subtitleName = p.basename(path);
    });
  });

  /// 「从服务器选」：列出服务器条目里的字幕（推荐的排第一），取回选中的那份到临时
  /// 目录，与本机选的字幕走同一条 [reimportSrtBook]，绑定上记成服务器来源。
  Future<void> _pickServerSubtitle() => _runPicker(() async {
    final RemoteAudioBinding? binding = _serverBinding;
    if (binding == null) return;
    final AudiobookshelfApi? api = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appProvider).audiobookshelfApiForBinding(binding);
    if (api == null) {
      FushiToast.show(
        msg: t.discovery_audiobookshelf_session_expired,
        severity: ToastSeverity.error,
      );
      return;
    }
    try {
      final String? episodeId = binding.episodeId;
      // 播客请求非展开形状（与条目页同口径：展开的单集清单大、慢服务器会超时）。
      final AudiobookshelfItemDetail detail = await api.itemDetail(
        binding.itemId,
        expanded: episodeId == null,
      );
      final AudiobookshelfEpisode? episode = episodeId == null
          ? null
          : detail.episodes
                .where((AudiobookshelfEpisode e) => e.id == episodeId)
                .firstOrNull;
      final List<AudiobookshelfLibraryFile> files = orderedServerSubtitles(
        detail,
        episode: episode,
      );
      if (!mounted) return;
      if (files.isEmpty) {
        FushiToast.show(
          msg: t.srt_book_reimport_server_no_subtitles,
          severity: ToastSeverity.info,
        );
        return;
      }
      final AudiobookshelfLibraryFile? picked =
          await chooseAudiobookshelfServerSubtitleFile(
            context: context,
            files: files,
          );
      if (picked == null || !mounted) return;
      final File downloaded = await downloadAudiobookshelfSubtitle(
        api: api,
        itemId: binding.itemId,
        file: picked,
      );
      if (!mounted) {
        await _deleteTempFile(downloaded);
        return;
      }
      setState(() {
        _clearSubtitle();
        _serverDownload = downloaded;
        _subtitlePath = downloaded.path;
        _subtitleName = picked.filename;
        _subtitleOrigin = RemoteAudioBinding.subtitleOriginServer(picked.ino);
      });
    } catch (e) {
      if (mounted) {
        FushiToast.show(
          msg: t.srt_book_reimport_server_failed(
            reason: audiobookshelfDescribeError(e),
          ),
          severity: ToastSeverity.error,
        );
      }
    }
  });

  Future<void> _doImport() async {
    if (_pickerActive) return;
    if (!_hasChanges) {
      FushiToast.show(
        msg: t.srt_import_missing_input,
        severity: ToastSeverity.error,
      );
      return;
    }
    final String? subtitlePath = _subtitlePath;
    if (_appending && subtitlePath == null) {
      FushiToast.show(
        msg: t.srt_book_append_needs_subtitle,
        severity: ToastSeverity.error,
      );
      return;
    }
    String? refusal;
    await runImport(
      logTag: 'SrtBookReimportDialog.import',
      debugMessage: (Object e) => 'SrtBookReimportDialog error: $e',
      isCancelled: (Object e) {
        // 不是崩溃而是「这份字幕 / 这组音频没法用」：给具体原因、留在原地让用户换。
        refusal = switch (e) {
          SrtBookReimportEmptyCuesException() => t.srt_book_reimport_no_cues,
          SrtBookAppendException() => _describeAppendRefusal(e),
          _ => null,
        };
        return refusal != null;
      },
      onCancelled: () {
        final String? message = refusal;
        if (mounted && message != null) {
          FushiToast.show(msg: message, severity: ToastSeverity.error);
        }
      },
      action: () async {
        reportProgress(0, '');
        await widget.stopPlayback();
        final SrtBookReimportMessages messages = SrtBookReimportMessages(
          parsing: t.import_step_parsing,
          buildingEpub: t.import_step_building_epub,
          persisting: t.import_step_persisting,
          saving: t.import_step_saving,
          done: t.import_step_done,
          copyingFile: (String name) => t.import_step_copying_file(name: name),
        );
        final SrtBookReimportOutcome outcome =
            _appending && subtitlePath != null
            ? await appendToSrtBook(
                db: widget.db,
                repo: widget.repo,
                uid: widget.book.uid,
                audioPaths: _audioPaths!,
                subtitlePath: subtitlePath,
                onProgress: reportProgress,
                messages: messages,
              )
            : await reimportSrtBook(
                db: widget.db,
                repo: widget.repo,
                uid: widget.book.uid,
                audioPaths: _audioPaths,
                subtitlePath: subtitlePath,
                subtitleOrigin: _subtitleOrigin,
                onProgress: reportProgress,
                messages: messages,
              );
        if (mounted) {
          // BUG-5957：cue 没能分到各音频文件时书照常更新，但提示不能只说成功。
          final CueFileSplitFailed? cuesNotSplit = outcome.cuesNotSplit;
          if (cuesNotSplit != null) {
            FushiToast.show(
              msg:
                  '${t.audiobook_import_success}\n'
                  '${summarizeCuesNotSplit(cuesNotSplit)}',
              toastLength: Toast.LENGTH_LONG,
              severity: ToastSeverity.warning,
            );
          } else {
            FushiToast.show(
              msg: t.audiobook_import_success,
              severity: ToastSeverity.success,
            );
          }
          closeOwnRoute(context, outcome);
        }
      },
    );
  }
}

String _describeAppendRefusal(SrtBookAppendException e) {
  final String names = e.fileNames.join(', ');
  return switch (e.reason) {
    SrtBookAppendRefusal.noLocalAudio => t.srt_book_append_no_audio,
    SrtBookAppendRefusal.audioMissing => t.srt_book_append_audio_missing(
      names: names,
    ),
    SrtBookAppendRefusal.durationUnknown => t.srt_book_append_duration_unknown(
      names: names,
    ),
  };
}

/// 删临时目录里的一份文件。临时目录本身就会被系统清理，删不掉（被占用 / 已不在）
/// 不影响任何功能，所以只吞文件系统错误。
Future<void> _deleteTempFile(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } on FileSystemException {
    // 见上：临时文件，删不掉无妨。
  }
}
