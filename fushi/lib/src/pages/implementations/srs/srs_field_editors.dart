/// 笔记编辑页的按类型字段编辑器（对齐 Anki 桌面版 / AnkiDroid 的笔记编辑器）：
///
/// - 富文本（例句、词条……）：所见即所得，加粗 / 斜体 / 下划线 / 颜色 / 高亮 / 注音（ruby）；
/// - 结构化 HTML（Yomitan 释义）：卡片 CSS 渲染预览；「编辑文字」把预览换成原生排出的版面，
///   直接在排版里改字（标签骨架不动，见 srs_html_layout.dart）；也可改源码。原 HTML 不经序列化；
/// - 振假名 `漢字[かな]`：上方注音显示，点词改读音；
/// - 图片：缩略图 + 选择 / 替换 / 粘贴 / 删除，新图进 SRS 媒体库（不再塞 base64）；
/// - 音频 `[sound:]`：播放 + 选择文件 / 录音 / 用 TTS 生成 / 删除；
/// - 卡型开关字段：开关。
///
/// 各类内容共用同一种底框（[SrsFieldWell]），正在编辑的字段底框与字段名换强调色。
///
/// 每个字段都能切到 HTML 源码（按钮或 Ctrl+Shift+X，同 Anki）。类型判据见
/// [srsEditorFieldKindOf]；技术选型说明见 srs_rich_text_controller.dart 文件头。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show FushiFieldRole;
import 'package:fushi_engine/foundation/engine_paths.dart' show appScratchPath;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart'
    show pickSystemFilePath;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/audio_recorder_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_label.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_well.dart';
import 'package:fushi/src/pages/implementations/srs/srs_html_layout_editor.dart';
import 'package:fushi/src/pages/implementations/srs/srs_rich_text_controller.dart';
import 'package:fushi/src/srs/srs_field_markup.dart';
import 'package:fushi_engine/srs/srs_card_tts.dart' show srsTtsSpeechText;
import 'package:fushi/src/srs/srs_fushi_card_fields.dart';
import 'package:fushi/src/srs/srs_rich_format.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isGlassDesign;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/clipboard_image.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiDividerControl;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/system_tts.dart'
    show resolveSystemTtsLanguageTag;
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_model.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/app_paths.dart';

export 'package:fushi/src/pages/implementations/srs/srs_field_model.dart';

/// 选到 / 粘到 / 录到的一份媒体。
typedef SrsPickedMedia = ({String name, Uint8List bytes});

/// 字段编辑器取媒体的入口（测试覆写）。
class SrsFieldMediaSource {
  const SrsFieldMediaSource({
    required this.pickImage,
    required this.pickAudio,
    required this.pasteImage,
    this.recordAudio,
    this.synthesizeSpeech,
  });

  final Future<SrsPickedMedia?> Function(BuildContext context) pickImage;
  final Future<SrsPickedMedia?> Function(BuildContext context) pickAudio;

  /// 剪贴板里的图片；没有返回 null。
  final Future<SrsPickedMedia?> Function() pasteImage;

  /// 录一段音；null = 不提供录音。
  final Future<SrsPickedMedia?> Function(BuildContext context)? recordAudio;

  /// 用 TTS 把 [text] 合成一段音频（[use]：念词语还是例句，声音分开选）；null = 不提供。
  /// 合成失败时自己提示原因并返回 null。
  final Future<SrsPickedMedia?> Function(String text, TtsVoiceUse use)?
  synthesizeSpeech;
}

/// 选一个文件当场读进内存（随即存进媒体库，原路径不长期引用）：走统一入口的
/// 「当场消费」选择器，不开 iOS 媒体资料库。
Future<SrsPickedMedia?> _pickFile(
  BuildContext context,
  Set<String> extensions,
) async {
  final String? path = await pickSystemFilePath(
    context: context,
    allowedExtensions: extensions,
  );
  if (path == null) return null;
  return (name: p.basename(path), bytes: await File(path).readAsBytes());
}

const Set<String> _kAudioExtensions = <String>{
  'mp3',
  'm4a',
  'aac',
  'ogg',
  'oga',
  'opus',
  'wav',
  'flac',
  'webm',
};

const Set<String> _kImageExtensions = <String>{
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'bmp',
  'avif',
};

Future<SrsPickedMedia?> _pasteClipboardImage() async {
  final ClipboardImageData? data = await readClipboardImage();
  if (data == null) return null;
  final Uint8List? bytes = data.bytes;
  if (bytes != null) {
    final bool jpeg = bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
    return (name: jpeg ? 'clipboard.jpg' : 'clipboard.png', bytes: bytes);
  }
  for (final String path in data.paths) {
    if (!_kImageExtensions.contains(SrsMediaStore.extensionOf(path))) continue;
    final File file = File(path);
    if (await file.exists()) {
      return (name: p.basename(path), bytes: await file.readAsBytes());
    }
  }
  return null;
}

Future<SrsPickedMedia?> _recordAudio(BuildContext context) async {
  final String path = p.join(
    appScratchPath(AppStorageArea.srsRecordTemp),
    '${DateTime.now().millisecondsSinceEpoch}',
    'recording.m4a',
  );
  await Directory(p.dirname(path)).create(recursive: true);
  if (!context.mounted) return null;
  File? saved;
  await showAppDialog<void>(
    context: context,
    builder: (_) =>
        AudioRecorderDialogPage(filePath: path, onSave: (File f) => saved = f),
  );
  final File? file = saved;
  if (file == null || !await file.exists()) return null;
  return (name: 'recording.m4a', bytes: await file.readAsBytes());
}

/// 用户主动点「用 TTS 生成」：声音按 [explicitTtsVoiceOf]（例句用例句声音，词语用「制卡
/// 发音兜底」声音，按语言指定的优先），倍速用兜底倍速。
Future<SrsPickedMedia?> _synthesizeSpeech(
  AppModel appModel,
  String text,
  TtsVoiceUse use,
) async {
  final PreferencesRepository prefs = appModel.prefsRepo;
  // 念哪种语言：编辑器不知道词条出自哪本词典，只看文字本身与已装词典声明的词头语言
  // （判据见 [resolveSystemTtsLanguageTag]）。选声音与系统语音合成用同一个结论。
  final String? languageTag = resolveSystemTtsLanguageTag(
    text: text,
    installedDictionaryLanguages: appModel.installedDictionarySourceLanguages,
  );
  final MiningTtsFallbackVoice choice = explicitTtsVoiceOf(
    prefs,
    use: use,
    contentLanguage: languageTag,
  );
  try {
    final File? file = await synthesizeMiningTtsFallback(
      text: text,
      choice: choice,
      audioFormat: prefs.miningAudioFormat,
      languageTag: languageTag,
      outputDir: await AppPaths.areaDirectory(AppStorageArea.srsTtsTemp),
      systemTts: (String text, String outputPath, String? languageTag) =>
          TtsChannel.instance.ttsToFile(
            text,
            outputPath,
            languageTag: languageTag,
          ),
      voices: () => miningTtsVoiceSourceOf(TtsServices.of(prefs)),
      tempo: ttsFallbackSpeedOf(prefs),
    );
    if (file == null) return null;
    // 产物按缓存键命名；进媒体库后再按内容哈希命名。
    return (name: p.basename(file.path), bytes: await file.readAsBytes());
  } on WordAudioUnavailable catch (e, stack) {
    reportWordAudioUnavailable(e, stack, manual: true);
    return null;
  }
}

/// 生产实现：系统文件选择器 / app 剪贴板通道 / 现有录音对话框 / TTS。
final Provider<SrsFieldMediaSource> srsFieldMediaSourceProvider =
    Provider<SrsFieldMediaSource>(
      (Ref ref) => SrsFieldMediaSource(
        pickImage: (BuildContext context) =>
            _pickFile(context, _kImageExtensions),
        pickAudio: (BuildContext context) =>
            _pickFile(context, _kAudioExtensions),
        pasteImage: _pasteClipboardImage,
        recordAudio: _recordAudio,
        synthesizeSpeech: (String text, TtsVoiceUse use) =>
            _synthesizeSpeech(ref.read(appProvider), text, use),
      ),
    );

/// 字段里图片的来源：媒体库文件名 → 文件；`data:image/<光栅格式>;base64` → 内存
/// （旧笔记里塞的 base64 照常显示）。SVG、远程 URL 与解析失败一律 null（显示占位）。
/// 与复习页原生卡面同一判据。
ImageProvider<Object>? srsFieldImageProvider(String src, SrsMediaStore? store) {
  if (src.startsWith('data:')) {
    if (!src.startsWith('data:image/') || src.startsWith('data:image/svg')) {
      return null;
    }
    try {
      return MemoryImage(UriData.parse(src).contentAsBytes());
    } on FormatException {
      return null;
    }
  }
  if (src.contains('://')) return null;
  final File? file = store?.resolve(src);
  return file == null ? null : FileImage(file);
}

/// 文字颜色色板（ARGB）。
const List<int> kSrsFieldColorPalette = <int>[
  0xFFE53935,
  0xFFFB8C00,
  0xFFF9A825,
  0xFF43A047,
  0xFF00897B,
  0xFF1E88E5,
  0xFF8E24AA,
  0xFF757575,
];

/// 一个字段的编辑器。
class SrsFieldEditor extends ConsumerStatefulWidget {
  const SrsFieldEditor({
    super.key,
    required this.name,
    required this.model,
    this.toggle = false,
    this.css = '',
    this.fushiCard = false,
    this.footer,
    this.help,
    this.headerActions = const <Widget>[],
    this.speechSources = const <SrsFieldModel>[],
  });

  /// 字段名（标题；也参与类型判据）。
  final String name;

  /// 标题用的人话名字与说明（ⓘ）；null = 标题直接显示 [name]。
  final SrsFieldHelp? help;

  /// 标题行尾部额外的按钮（如「AI 改写」），在源码开关之前。
  final List<Widget> headerActions;
  final SrsFieldModel model;

  /// 这是卡型开关字段（非空 = 开）。
  final bool toggle;

  /// 笔记类型的 CSS（结构化预览用）。
  final String css;

  /// 内置「Fushi 卡片」类型（结构化预览吃外观设置）。
  final bool fushiCard;

  /// 字段下方的附加内容（同步冲突候选）。
  final Widget? footer;

  /// 音频字段「用 TTS 生成」念的文字字段（按优先级取第一个有字的，见
  /// [srsSpeechSourcesOf]）；空 = 不提供 TTS。
  final List<SrsFieldModel> speechSources;

  @override
  ConsumerState<SrsFieldEditor> createState() => _SrsFieldEditorState();
}

class _SrsFieldEditorState extends ConsumerState<SrsFieldEditor>
    with StateResourceScope<SrsFieldEditor> {
  late SrsFieldKind _kind;
  late int _generation;
  bool _source = false;
  bool _palette = false;

  /// 高亮色板展开（与文字颜色色板互斥）。
  bool _highlightPalette = false;

  /// 结构化字段正在「在排版里改字」（预览位置换成 [SrsHtmlLayoutEditor]）；null = 没在改。
  /// 有没有段落拿着焦点跟着这一次编辑走：收起时编辑器直接卸掉、不会再报失焦，下次打开
  /// 从没有焦点算起。
  ({bool focused})? _layout;
  bool _busy = false;
  SrsRichTextController? _rich;
  final TextEditingController _sourceCtl = TextEditingController();
  final FocusNode _richFocus = FocusNode(debugLabel: 'srs-field-rich');
  final FocusNode _sourceFocus = FocusNode(debugLabel: 'srs-field-source');
  double _previewHeight = 96;

  SrsFieldModel get _model => widget.model;

  /// 正在编辑这个字段的文字：底框与字段名换强调色。
  bool get _editing =>
      _source ? _sourceFocus.hasFocus : _layout?.focused ?? _richFocus.hasFocus;

  @override
  void initState() {
    super.initState();
    _generation = _model.generation;
    _setup();
    listenTo(_model, _onModel, slot: #model);
    _richFocus.addListener(_onFocus);
    _sourceFocus.addListener(_onFocus);
    _listenSpeechSources();
  }

  /// 挂 / 换语音来源字段的监听：同槽位先撤上一批（撤销闭包捕获当时的列表）。
  void _listenSpeechSources() {
    final List<SrsFieldModel> sources = List<SrsFieldModel>.of(
      widget.speechSources,
    );
    onTeardown(() {
      for (final SrsFieldModel m in sources) {
        m.removeListener(_onSpeechSource);
      }
    }, slot: #speechSources);
    for (final SrsFieldModel m in sources) {
      m.addListener(_onSpeechSource);
    }
  }

  @override
  void didUpdateWidget(SrsFieldEditor old) {
    super.didUpdateWidget(old);
    if (old.model != widget.model) {
      listenTo(widget.model, _onModel, slot: #model);
      _generation = widget.model.generation;
      _source = false;
      _setup();
    }
    if (!listEquals(old.speechSources, widget.speechSources)) {
      _listenSpeechSources();
    }
  }

  @override
  void dispose() {
    _rich?.dispose();
    _sourceCtl.dispose();
    _richFocus.dispose();
    _sourceFocus.dispose();
    super.dispose();
  }

  void _toggleLayout() =>
      setState(() => _layout = _layout == null ? (focused: false) : null);

  /// 按当前值判类型，重建富文本控制器。
  void _setup() {
    _layout = null;
    _kind = srsEditorFieldKindOf(
      widget.name,
      _model.value,
      toggle: widget.toggle,
    );
    final SrsRichTextController? old = _rich;
    _rich = _kind == SrsFieldKind.rich
        ? (SrsRichTextController.tryParse(_model.value)?..addListener(_onRich))
        : null;
    if (old != null) {
      old.removeListener(_onRich);
      // 旧控制器还挂在本帧的 TextField 上：等它换下来再释放。
      // 孤儿 / 提前 dispose 时帧后回调不会跑：撤销清单兜底释放，先到先得。
      final ScopedRelease disposeOld = onTeardown(old.dispose);
      schedulePostFrame((_) => disposeOld.release());
    }
  }

  void _onRich() => _model.edit(_rich!.html);

  void _onModel() {
    if (!mounted) return;
    if (_model.generation != _generation) {
      setState(() {
        _generation = _model.generation;
        _source = false;
        _palette = false;
        _highlightPalette = false;
        _setup();
      });
      return;
    }
    // 富文本自己的输入已经在 TextField 里画出来了，不用整块重建。
    if (_kind != SrsFieldKind.rich || _source) setState(() {});
  }

  /// 朗读来源字段改了字：只有音频字段要据此显示 / 隐藏「用 TTS 生成」。
  void _onSpeechSource() {
    if (mounted && _kind == SrsFieldKind.audio) setState(() {});
  }

  /// 「用 TTS 生成」要念的字：第一个有字的朗读来源；null = 没有可念的。
  String? _speechText() {
    for (final SrsFieldModel m in widget.speechSources) {
      final String text = srsTtsSpeechText(m.value);
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  void _onFocus() {
    if (!mounted) return;
    setState(() {
      if (!_richFocus.hasFocus) {
        _palette = false;
        _highlightPalette = false;
      }
    });
  }

  void _toggleSource() {
    setState(() {
      if (_source) {
        _source = false;
        _setup();
        if (_rich != null) _focusLater(_richFocus);
      } else {
        _layout = null;
        _sourceCtl.text = _model.value;
        _source = true;
        _palette = false;
        _highlightPalette = false;
        _focusLater(_sourceFocus);
      }
    });
  }

  void _focusLater(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) node.requestFocus();
    });
  }

  Future<SrsMediaStore> _mediaStore() async {
    final SrsMediaStore? store = await ref.read(srsMediaStoreProvider.future);
    if (store == null) {
      throw const SrsUnavailableException('srs media store unavailable');
    }
    return store;
  }

  /// 取一份媒体存进媒体库，交给 [apply] 写回字段。
  Future<void> _addMedia(
    String what,
    Future<SrsPickedMedia?> Function() pick,
    String Function(String value, String name) apply, {
    String? emptyMessage,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final SrsPickedMedia? media = await pick();
      if (media == null) {
        if (emptyMessage != null) FushiToast.show(msg: emptyMessage);
        return;
      }
      final String name = await (await _mediaStore()).store(
        media.name,
        media.bytes,
      );
      _model.edit(apply(_model.value, name));
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsFieldEditor.$what', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _playSound(String name) async {
    try {
      final File? file = (await _mediaStore()).resolve(name);
      if (file == null || !await file.exists()) {
        FushiToast.show(
          msg: t.srs_note_audio_missing,
          severity: ToastSeverity.error,
        );
        return;
      }
      await ref.read(srsSoundPlayerProvider)(file.path);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsFieldEditor.play', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    }
  }

  Future<void> _editReading(int index, SrsFuriganaPair pair) async {
    final String? reading = await showFushiTextInputDialog(
      context: context,
      title: t.srs_note_furigana_reading(base: pair.base),
      initialValue: pair.reading,
      allowEmpty: true,
    );
    if (reading == null || !mounted) return;
    _model.edit(srsSetFuriganaReading(_model.value, index, reading));
  }

  /// 富文本里加 / 改 / 去注音：[range] 为 null 时取当前选区（选区整个落在一组注音里 = 改这组），
  /// 没选字给提示。读音留空 = 去掉注音。
  Future<void> _editRuby(SrsRichTextController rich, {TextRange? range}) async {
    final TextSelection sel = rich.selection;
    final TextRange? target =
        range ??
        rich.activeRubyRange ??
        (sel.isValid && !sel.isCollapsed
            ? TextRange(start: sel.start, end: sel.end)
            : null);
    if (target == null) {
      FushiToast.show(msg: t.srs_note_format_ruby_select_hint);
      return;
    }
    final String base = rich.text.substring(target.start, target.end);
    if (base.contains('\n')) {
      FushiToast.show(msg: t.srs_note_format_ruby_single_line);
      return;
    }
    final String current = rich.styles[target.start].ruby?.reading ?? '';
    final String? reading = await showFushiTextInputDialog(
      context: context,
      title: t.srs_note_furigana_reading(base: base),
      initialValue: current,
      allowEmpty: true,
    );
    if (reading == null || !mounted || _rich != rich) return;
    rich.setRuby(target, reading);
    _focusLater(_richFocus);
  }

  /// 输入框上方的注音效果：读音标在基字上方，点一组改读音。
  Widget _rubyPreview(BuildContext context, SrsRichTextController rich) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextStyle style = context.fushiType.titleMedium.copyWith(height: 1.4);
    final TextStyle rubyStyle = context.fushiType.labelSmall.copyWith(
      color: scheme.primary,
      height: 1.25,
    );
    final String text = rich.text;
    final List<SrsRichFormat> styles = rich.styles;
    TextStyle styleOf(SrsRichFormat s) => style.copyWith(
      fontWeight: s.bold ? FontWeight.w700 : null,
      fontStyle: s.italic ? FontStyle.italic : null,
      decoration: s.underline ? TextDecoration.underline : null,
      color: s.color == null ? null : Color(s.color!),
      backgroundColor: s.highlight == null ? null : Color(s.highlight!),
    );
    final List<InlineSpan> spans = <InlineSpan>[];
    int i = 0;
    int k = 0;
    for (final ({TextRange range, String reading}) g in rich.rubyGroups) {
      for (int j = i; j < g.range.start; j++) {
        spans.add(TextSpan(text: text[j], style: styleOf(styles[j])));
      }
      final int index = k++;
      final TextRange range = g.range;
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.bottom,
          child: FushiPressScale(
            child: InkWell(
              key: ValueKey<String>('srs-ruby-${widget.name}-$index'),
              borderRadius: tokens.radii.chipRadius,
              onTap: () => unawaited(_editRuby(rich, range: range)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.bottomCenter,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(g.reading, style: rubyStyle, maxLines: 1),
                      Text.rich(
                        TextSpan(
                          children: <InlineSpan>[
                            for (int j = range.start; j < range.end; j++)
                              TextSpan(
                                text: text[j],
                                style: styleOf(styles[j]),
                              ),
                          ],
                        ),
                        maxLines: 1,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      i = range.end;
    }
    for (int j = i; j < text.length; j++) {
      spans.add(TextSpan(text: text[j], style: styleOf(styles[j])));
    }
    return _previewStrip(
      Text.rich(TextSpan(children: spans), style: style),
      key: ValueKey<String>('srs-ruby-preview-${widget.name}'),
    );
  }

  /// 底框里、输入框上方的注音效果条：与输入框同在一张纸面上，用细线隔开。
  Widget _previewStrip(Widget child, {Key? key}) => Column(
    key: key,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Padding(padding: srsFieldContentPadding(context), child: child),
      const FushiDividerControl(height: 1),
    ],
  );

  /// 光标四周留白：上边露出字段名，下边让出聚焦时展开的格式工具条——键盘弹出后
  /// 正在编辑的行、字段名和工具条都在键盘上方。
  EdgeInsets _scrollPadding(BuildContext context, {required bool toolbar}) =>
      EdgeInsets.fromLTRB(
        20,
        MediaQuery.paddingOf(context).top + 56,
        20,
        toolbar ? 72 : 28,
      );

  // ------------------------------------------------------------ build

  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    final SrsRichTextController? rich = _source ? null : _rich;
    void toggle(SrsRichAttr a) => rich?.toggle(a);
    return <ShortcutActivator, VoidCallback>{
      if (_kind != SrsFieldKind.toggle) ...<ShortcutActivator, VoidCallback>{
        const SingleActivator(
          LogicalKeyboardKey.keyX,
          control: true,
          shift: true,
        ): _toggleSource,
        const SingleActivator(LogicalKeyboardKey.keyX, meta: true, shift: true):
            _toggleSource,
      },
      if (rich != null) ...<ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
            toggle(SrsRichAttr.bold),
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true): () =>
            toggle(SrsRichAttr.bold),
        const SingleActivator(LogicalKeyboardKey.keyI, control: true): () =>
            toggle(SrsRichAttr.italic),
        const SingleActivator(LogicalKeyboardKey.keyI, meta: true): () =>
            toggle(SrsRichAttr.italic),
        const SingleActivator(LogicalKeyboardKey.keyU, control: true): () =>
            toggle(SrsRichAttr.underline),
        const SingleActivator(LogicalKeyboardKey.keyU, meta: true): () =>
            toggle(SrsRichAttr.underline),
      },
    };
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Duration motion = fushiMotionDuration(context, FushiMotion.short);
    final Widget body = _source ? _buildSource(context) : _buildBody(context);
    return CallbackShortcuts(
      bindings: _shortcuts,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacing.gap * 0.75,
        children: <Widget>[
          _buildHeader(context),
          FushiAnimatedSize(
            duration: motion,
            curve: FushiMotion.standard,
            alignment: Alignment.topCenter,
            // 编辑态的聚焦环画在底框外圈：高度补间期间不能把它裁掉。
            clipBehavior: _editing ? Clip.none : Clip.hardEdge,
            child: AnimatedSwitcher(
              duration: motion,
              switchInCurve: FushiMotion.enter,
              switchOutCurve: FushiMotion.exit,
              layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
                alignment: Alignment.topCenter,
                children: <Widget>[...previous, ?current],
              ),
              child: KeyedSubtree(
                key: ValueKey<String>('${_kind.name}-$_source-$_generation'),
                child: body,
              ),
            ),
          ),
          ?widget.footer,
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final SrsFieldHelp help =
        widget.help ??
        SrsFieldHelp(rawName: widget.name, displayName: widget.name);
    if (_kind == SrsFieldKind.toggle) {
      return SrsFieldLabel(
        help: help,
        style: srsFieldTitleStyle(context),
        trailing: <Widget>[
          FushiSwitch(
            key: ValueKey<String>('srs-field-toggle-${widget.name}'),
            value: _model.value.trim().isNotEmpty,
            onChanged: (bool on) => _model.edit(on ? 'x' : ''),
          ),
        ],
      );
    }
    return SrsFieldLabel(
      help: help,
      style: srsFieldTitleStyle(context, editing: _editing),
      trailing: <Widget>[
        if (_busy)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: SizedBox.square(
              dimension: 16,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ...widget.headerActions,
        FushiIconButton(
          key: ValueKey<String>('srs-field-source-${widget.name}'),
          icon: FushiIcons.code,
          size: 20,
          selected: _source,
          tooltip: _source
              ? t.srs_note_field_source_hide
              : t.srs_note_field_source_show,
          onTap: _toggleSource,
        ),
      ],
    );
  }

  Widget _buildSource(BuildContext context) {
    final Widget field = FushiTextField(
      key: ValueKey<String>('srs-field-source-input-${widget.name}'),
      controller: _sourceCtl,
      focusNode: _sourceFocus,
      variant: FushiTextFieldVariant.embedded,
      contentPadding: srsFieldContentPadding(context),
      scrollPadding: _scrollPadding(context, toolbar: false),
      minLines: 2,
      maxLines: 12,
      keyboardType: TextInputType.multiline,
      style: context.fushiType.bodyMedium.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: const <String>['Consolas', 'Menlo', 'monospace'],
      ),
      onChanged: _model.edit,
    );
    // 振假名的「源码」就是 Anki 写法：边改边在上面看注音。
    final bool furigana =
        _kind == SrsFieldKind.furigana && _model.value.trim().isNotEmpty;
    return SrsFieldWell(
      key: ValueKey<String>('srs-field-well-${widget.name}'),
      editing: _editing,
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (furigana) _previewStrip(_furiganaText(context, tap: false)),
          KeyedSubtree(key: const ValueKey<String>('field'), child: field),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) => switch (_kind) {
    SrsFieldKind.rich => _buildRich(context),
    SrsFieldKind.structured => _buildStructured(context),
    SrsFieldKind.furigana => _buildFurigana(context),
    SrsFieldKind.image => _buildImages(context),
    SrsFieldKind.audio => _buildAudio(context),
    SrsFieldKind.toggle => const SizedBox.shrink(),
  };

  // ------------------------------------------------------------ 富文本

  Widget _buildRich(BuildContext context) {
    final SrsRichTextController? rich = _rich;
    if (rich == null) return _buildStructured(context);
    final bool showToolbar =
        _richFocus.hasFocus || _palette || _highlightPalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SrsFieldWell(
          key: ValueKey<String>('srs-field-well-${widget.name}'),
          editing: _editing,
          padding: EdgeInsets.zero,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // 注音的真正效果画在输入框上方（输入框里只给带注音的字加点状下划线）。
              ListenableBuilder(
                listenable: rich,
                builder: (BuildContext context, _) => FushiAnimatedSize(
                  duration: fushiMotionDuration(context, FushiMotion.short),
                  curve: FushiMotion.standard,
                  alignment: Alignment.topLeft,
                  child: rich.hasRuby
                      ? _rubyPreview(context, rich)
                      : const SizedBox(width: double.infinity),
                ),
              ),
              FushiTextField(
                key: ValueKey<String>('srs-field-input-${widget.name}'),
                controller: rich,
                focusNode: _richFocus,
                variant: FushiTextFieldVariant.embedded,
                scrollPadding: _scrollPadding(context, toolbar: true),
                contentPadding: srsFieldContentPadding(context),
                style: srsFieldInputStyle(context),
                minLines: 1,
                maxLines: 8,
                keyboardType: TextInputType.multiline,
              ),
            ],
          ),
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          alignment: Alignment.topLeft,
          child: showToolbar
              ? TextFieldTapRegion(child: _toolbar(context, rich))
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  Widget _toolbar(BuildContext context, SrsRichTextController rich) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return ListenableBuilder(
      listenable: rich,
      builder: (BuildContext context, _) {
        final TextStyle base = context.fushiType.titleMedium;
        final int? color = rich.activeColor;
        final int? highlight = rich.activeHighlight;
        return Padding(
          padding: EdgeInsets.only(top: tokens.spacing.gap / 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacing.gap / 2,
            children: <Widget>[
              Wrap(
                spacing: tokens.spacing.gap / 2,
                runSpacing: tokens.spacing.gap / 2,
                children: <Widget>[
                  _SrsFormatToggle(
                    key: ValueKey<String>('srs-format-bold-${widget.name}'),
                    tooltip: t.srs_note_format_bold,
                    selected: rich.isActive(SrsRichAttr.bold),
                    onTap: () => rich.toggle(SrsRichAttr.bold),
                    child: const FushiIcon(FushiIcons.bold, size: 20),
                  ),
                  _SrsFormatToggle(
                    key: ValueKey<String>('srs-format-italic-${widget.name}'),
                    tooltip: t.srs_note_format_italic,
                    selected: rich.isActive(SrsRichAttr.italic),
                    onTap: () => rich.toggle(SrsRichAttr.italic),
                    child: Text(
                      'I',
                      style: base.copyWith(fontStyle: FontStyle.italic),
                    ),
                  ),
                  _SrsFormatToggle(
                    key: ValueKey<String>(
                      'srs-format-underline-${widget.name}',
                    ),
                    tooltip: t.srs_note_format_underline,
                    selected: rich.isActive(SrsRichAttr.underline),
                    onTap: () => rich.toggle(SrsRichAttr.underline),
                    child: Text(
                      'U',
                      style: base.copyWith(
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                  _SrsFormatToggle(
                    key: ValueKey<String>('srs-format-color-${widget.name}'),
                    tooltip: t.srs_note_format_color,
                    selected: _palette,
                    onTap: () => setState(() {
                      _palette = !_palette;
                      _highlightPalette = false;
                    }),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text('A', style: base.copyWith(height: 1)),
                        Container(
                          width: 16,
                          height: 3,
                          margin: const EdgeInsets.only(top: 2),
                          decoration: BoxDecoration(
                            borderRadius: tokens.radii.chipRadius,
                            color: color == null
                                ? Theme.of(context).colorScheme.onSurface
                                : Color(color),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _SrsFormatToggle(
                    key: ValueKey<String>(
                      'srs-format-highlight-${widget.name}',
                    ),
                    tooltip: t.srs_note_format_highlight,
                    selected: _highlightPalette || highlight != null,
                    onTap: () => setState(() {
                      _highlightPalette = !_highlightPalette;
                      _palette = false;
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: Color(highlight ?? kSrsHighlightDefault),
                        borderRadius: tokens.radii.chipRadius,
                      ),
                      child: Text(
                        'H',
                        style: base.copyWith(
                          height: 1.1,
                          color: const Color(0xFF000000),
                        ),
                      ),
                    ),
                  ),
                  _SrsFormatToggle(
                    key: ValueKey<String>('srs-format-ruby-${widget.name}'),
                    tooltip: t.srs_note_format_ruby,
                    selected: rich.activeRubyReading != null,
                    onTap: () => unawaited(_editRuby(rich)),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          'あ',
                          // 注音键的图标本身就是「小字注在大字上」：注音字取正文 0.6 倍。
                          style: base.copyWith(
                            fontSize: (base.fontSize ?? 14) * 0.6,
                            height: 1,
                          ),
                        ),
                        Text('字', style: base.copyWith(height: 1)),
                      ],
                    ),
                  ),
                ],
              ),
              FushiAnimatedSize(
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                alignment: Alignment.topLeft,
                child: _palette
                    ? _paletteRow(context, rich, color)
                    : _highlightPalette
                    ? _highlightRow(context, rich, highlight)
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _paletteRow(
    BuildContext context,
    SrsRichTextController rich,
    int? current,
  ) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    Widget swatch(int? argb, String tooltip) {
      final bool selected = current == argb;
      return FushiTooltip(
        message: tooltip,
        child: FushiPressScale(
          child: GestureDetector(
            key: ValueKey<String>(
              'srs-format-swatch-${argb == null ? 'none' : srsCssColor(argb)}',
            ),
            onTap: () => rich.setColor(argb),
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: argb == null
                    ? FushiDesignTokens.of(context).surfaces.page
                    : Color(argb),
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.primary : scheme.outlineVariant,
                  width: selected ? 3 : 1,
                ),
              ),
              child: argb == null
                  ? FushiIcon(
                      FushiIcons.block,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    )
                  : null,
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        swatch(null, t.srs_note_format_color_default),
        for (final int c in kSrsFieldColorPalette) swatch(c, srsCssColor(c)),
      ],
    );
  }

  Widget _highlightRow(
    BuildContext context,
    SrsRichTextController rich,
    int? current,
  ) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    Widget swatch(int? argb) {
      final bool selected = current == argb;
      final String label = argb == null
          ? t.srs_note_format_highlight_none
          : srsCssColor(argb);
      return FushiTooltip(
        message: label,
        child: FushiPressScale(
          child: GestureDetector(
            key: ValueKey<String>(
              'srs-format-highlight-swatch-${argb == null ? 'none' : srsCssColor(argb)}',
            ),
            onTap: () => rich.setHighlight(argb),
            child: AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: argb == null
                    ? FushiDesignTokens.of(context).surfaces.page
                    : Color(argb),
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.primary : scheme.outlineVariant,
                  width: selected ? 3 : 1,
                ),
              ),
              child: argb == null
                  ? FushiIcon(
                      FushiIcons.block,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    )
                  : null,
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        swatch(null),
        for (final int c in kSrsHighlightPalette) swatch(c),
      ],
    );
  }

  // ------------------------------------------------------------ 结构化

  Widget _buildStructured(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final SrsCardFaceBuilder builder = ref.watch(srsCardFaceBuilderProvider);
    final String language = ref.read(appProvider).defaultContentLanguage;
    final double height = _previewHeight.clamp(56.0, 360.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap / 2,
      children: <Widget>[
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          clipBehavior: _editing ? Clip.none : Clip.hardEdge,
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              alignment: Alignment.topCenter,
              children: <Widget>[...previous, ?current],
            ),
            child: _layout != null
                ? SrsHtmlLayoutEditor(
                    key: ValueKey<String>(
                      'srs-field-layout-editor-${widget.name}',
                    ),
                    fieldName: widget.name,
                    html: _model.value,
                    onChanged: _model.edit,
                    onFocusChange: (bool focused) {
                      // 收起的那份还在淡出时也可能报：只认正开着的这次编辑。
                      final ({bool focused})? layout = _layout;
                      if (mounted &&
                          layout != null &&
                          focused != layout.focused) {
                        setState(() => _layout = (focused: focused));
                      }
                    },
                    scrollPadding: _scrollPadding(context, toolbar: false),
                  )
                : SrsFieldWell(
                    key: ValueKey<String>('srs-field-preview-${widget.name}'),
                    height: height,
                    padding: EdgeInsets.zero,
                    child: builder(
                      context,
                      SrsCardFace(
                        cardId: 'note-editor#${widget.name}',
                        showingAnswer: true,
                        bodyHtml: _model.value,
                        css: widget.css,
                        languageCode: language.isEmpty ? null : language,
                        onBridgeKey: (_) {},
                        bridgeKeys: const <String>[],
                        layout: SrsCardLayout.narrow,
                        fushiCard: widget.fushiCard,
                        // 编辑器里的预览不自动播放（进编辑页就自动播视频的根因）。
                        autoplayMedia: false,
                        onContentHeight: (double h) {
                          if (mounted && (h - _previewHeight).abs() >= 1) {
                            setState(() => _previewHeight = h);
                          }
                        },
                      ),
                    ),
                  ),
          ),
        ),
        // 提示 + 两颗按钮：窄栏（编辑页左栏常不足 600dp）放不下一行时按钮换到下一行，
        // 不让三者硬挤一行溢出。
        Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text(
              t.srs_note_field_structured_wysiwyg_hint,
              style: context.fushiType.bodySmall.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            FushiTextButton.icon(
              key: ValueKey<String>('srs-field-parts-${widget.name}'),
              onPressed: _model.value.trim().isEmpty ? null : _toggleLayout,
              icon: FushiIcon(
                _layout != null ? FushiIcons.check : FushiIcons.edit,
                size: 18,
              ),
              label: Text(
                _layout == null
                    ? t.srs_note_field_edit_text
                    : t.srs_note_field_edit_text_done,
              ),
            ),
            FushiTextButton.icon(
              onPressed: _toggleSource,
              icon: const FushiIcon(FushiIcons.code, size: 18),
              label: Text(t.srs_note_field_source_show),
            ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 振假名

  Widget _furiganaText(BuildContext context, {required bool tap}) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String value = _model.value;
    final List<SrsInline> segments = srsParseInline(value);
    final List<SrsFuriganaPair> pairs = srsFuriganaPairs(value);
    final List<SrsInline> rubies = segments
        .where((SrsInline s) => s.ruby != null)
        .toList();
    // 显示里的第 k 个注音段 ↔ 原文第 k 组 `基字[读音]`：对不上（混了 <ruby> 标签等）
    // 就不按词改，点了进源码。
    bool mappable = rubies.length == pairs.length;
    for (int i = 0; mappable && i < pairs.length; i++) {
      if (srsDecodeEntities(pairs[i].base) != rubies[i].text) mappable = false;
    }
    final TextStyle style = context.fushiType.titleLarge.copyWith(height: 1.4);
    final TextStyle rubyStyle = context.fushiType.labelSmall.copyWith(
      color: scheme.primary,
      height: 1.25,
    );
    TextStyle styleOf(SrsInline s) => style.copyWith(
      fontWeight: s.bold ? FontWeight.w700 : null,
      fontStyle: s.italic ? FontStyle.italic : null,
      decoration: s.underline ? TextDecoration.underline : null,
    );
    int k = 0;
    final List<InlineSpan> spans = <InlineSpan>[];
    for (final SrsInline s in segments) {
      if (s.ruby == null) {
        spans.add(TextSpan(text: s.text, style: styleOf(s)));
        continue;
      }
      final int index = k++;
      final Widget ruby = FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.bottomCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(s.ruby!, style: rubyStyle, maxLines: 1),
            Text(s.text, style: styleOf(s), maxLines: 1),
          ],
        ),
      );
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.bottom,
          child: !tap
              ? ruby
              : FushiPressScale(
                  child: InkWell(
                    key: ValueKey<String>('srs-furigana-${widget.name}-$index'),
                    borderRadius: FushiDesignTokens.of(
                      context,
                    ).radii.chipRadius,
                    onTap: mappable
                        ? () => unawaited(_editReading(index, pairs[index]))
                        : _toggleSource,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1),
                      child: ruby,
                    ),
                  ),
                ),
        ),
      );
    }
    return Text.rich(TextSpan(children: spans), style: style);
  }

  Widget _buildFurigana(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (_model.value.trim().isEmpty) return _buildSource(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap / 2,
      children: <Widget>[
        SrsFieldWell(
          key: ValueKey<String>('srs-field-well-${widget.name}'),
          child: _furiganaText(context, tap: true),
        ),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                t.srs_note_furigana_hint,
                style: context.fushiType.bodySmall.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            FushiTextButton.icon(
              key: ValueKey<String>('srs-furigana-edit-${widget.name}'),
              onPressed: _toggleSource,
              icon: const FushiIcon(FushiIcons.edit, size: 18),
              label: Text(t.srs_note_furigana_edit_text),
            ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 图片

  Widget _buildImages(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsFieldMediaSource source = ref.watch(srsFieldMediaSourceProvider);
    final SrsMediaStore? store = ref.watch(srsMediaStoreProvider).valueOrNull;
    final List<String> images = srsImageSources(_model.value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        if (images.isNotEmpty)
          SrsFieldWell(
            key: ValueKey<String>('srs-field-well-${widget.name}'),
            padding: EdgeInsets.all(tokens.spacing.gap),
            child: Wrap(
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: <Widget>[
                for (int i = 0; i < images.length; i++)
                  _SrsImageTile(
                    key: ValueKey<String>('srs-image-${widget.name}-$i'),
                    provider: srsFieldImageProvider(images[i], store),
                    onReplace: () => _addMedia(
                      'replaceImage',
                      () => source.pickImage(context),
                      (String v, String name) => srsReplaceImage(v, i, name),
                    ),
                    onRemove: () =>
                        _model.edit(srsReplaceImage(_model.value, i, null)),
                  ),
              ],
            ),
          ),
        Wrap(
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            FushiOutlinedButton.icon(
              key: ValueKey<String>('srs-image-pick-${widget.name}'),
              onPressed: _busy
                  ? null
                  : () => unawaited(
                      _addMedia(
                        'pickImage',
                        () => source.pickImage(context),
                        srsAppendImage,
                      ),
                    ),
              icon: const FushiIcon(FushiIcons.image, size: 18),
              label: Text(t.srs_note_image_pick),
            ),
            FushiOutlinedButton.icon(
              key: ValueKey<String>('srs-image-paste-${widget.name}'),
              onPressed: _busy
                  ? null
                  : () => unawaited(
                      _addMedia(
                        'pasteImage',
                        source.pasteImage,
                        srsAppendImage,
                        emptyMessage: t.srs_note_image_paste_empty,
                      ),
                    ),
              icon: const FushiIcon(FushiIcons.paste, size: 18),
              label: Text(t.srs_note_image_paste),
            ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 音频

  Widget _buildAudio(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final SrsFieldMediaSource source = ref.watch(srsFieldMediaSourceProvider);
    final List<String> sounds = srsSoundNames(_model.value);
    final Future<SrsPickedMedia?> Function(BuildContext)? record =
        source.recordAudio;
    final Future<SrsPickedMedia?> Function(String, TtsVoiceUse)? synthesize =
        source.synthesizeSpeech;
    final String? speechText = synthesize == null ? null : _speechText();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap / 2,
      children: <Widget>[
        for (int i = 0; i < sounds.length; i++)
          SrsFieldWell(
            key: ValueKey<String>('srs-sound-${widget.name}-$i'),
            padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap / 2),
            child: Row(
              children: <Widget>[
                FushiIconButton(
                  key: ValueKey<String>('srs-sound-play-${widget.name}-$i'),
                  icon: FushiIcons.playCircle,
                  tooltip: t.play,
                  enabledColor: scheme.primary,
                  onTap: () => _playSound(sounds[i]),
                ),
                Expanded(
                  child: Text(
                    sounds[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.fushiType.bodyMedium,
                  ),
                ),
                FushiIconButton(
                  icon: FushiIcons.delete,
                  tooltip: t.srs_note_audio_remove,
                  onTap: () =>
                      _model.edit(srsReplaceSound(_model.value, i, null)),
                ),
              ],
            ),
          ),
        Wrap(
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            FushiOutlinedButton.icon(
              key: ValueKey<String>('srs-sound-pick-${widget.name}'),
              onPressed: _busy
                  ? null
                  : () => unawaited(
                      _addMedia(
                        'pickAudio',
                        () => source.pickAudio(context),
                        srsAppendSound,
                      ),
                    ),
              icon: const FushiIcon(FushiIcons.audio, size: 18),
              label: Text(t.srs_note_audio_pick),
            ),
            if (record != null)
              FushiOutlinedButton.icon(
                key: ValueKey<String>('srs-sound-record-${widget.name}'),
                onPressed: _busy
                    ? null
                    : () => unawaited(
                        _addMedia(
                          'recordAudio',
                          () => record(context),
                          srsAppendSound,
                        ),
                      ),
                icon: const FushiIcon(FushiIcons.mic, size: 18),
                label: Text(t.srs_note_audio_record),
              ),
            if (synthesize != null && speechText != null)
              FushiOutlinedButton.icon(
                key: ValueKey<String>('srs-sound-tts-${widget.name}'),
                onPressed: _busy
                    ? null
                    : () => unawaited(
                        _addMedia(
                          'synthesizeSpeech',
                          () => synthesize(
                            speechText,
                            FushiFieldRole.ofFieldName(widget.name) ==
                                    FushiFieldRole.sentenceAudio
                                ? TtsVoiceUse.sentence
                                : TtsVoiceUse.word,
                          ),
                          srsAppendSound,
                        ),
                      ),
                icon: const FushiIcon(FushiIcons.voice, size: 18),
                label: Text(t.srs_note_audio_tts),
              ),
          ],
        ),
      ],
    );
  }
}

/// 格式按钮（开关态）：选中时 secondaryContainer 底，按压缩放。
class _SrsFormatToggle extends StatelessWidget {
  const _SrsFormatToggle({
    super.key,
    required this.tooltip,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color fg = selected
        ? scheme.onSecondaryContainer
        : scheme.onSurfaceVariant;
    return FushiTooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        toggled: selected,
        label: tooltip,
        child: FushiPressScale(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: onTap,
              canRequestFocus: false,
              borderRadius: tokens.radii.controlRadius,
              child: AnimatedContainer(
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                width: 44,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected
                      ? scheme.secondaryContainer
                      // M3E 分组卡底最高到 surfaceContainerHigh，再高一级才看得见键面。
                      : isGlassDesign(context)
                      ? tokens.surfaces.search
                      : tokens.surfaces.overlay,
                  borderRadius: tokens.radii.controlRadius,
                ),
                child: IconTheme.merge(
                  data: IconThemeData(color: fg),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(color: fg),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一张图片的缩略图 + 替换 / 删除。
class _SrsImageTile extends StatelessWidget {
  const _SrsImageTile({
    super.key,
    required this.provider,
    required this.onReplace,
    required this.onRemove,
  });

  final ImageProvider<Object>? provider;
  final Future<void> Function() onReplace;
  final VoidCallback onRemove;

  static const double _size = 120;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ImageProvider<Object>? image = provider;
    final Widget broken = ColoredBox(
      color: tokens.surfaces.overlay,
      child: Center(
        child: FushiIcon(
          FushiIcons.brokenImage,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    return SizedBox(
      width: _size,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiPressScale(
            child: GestureDetector(
              onTap: image == null
                  ? null
                  : () => unawaited(
                      showAppDialog<void>(
                        context: context,
                        builder: (BuildContext context) => GestureDetector(
                          onTap: () => Navigator.of(context).pop(),
                          child: InteractiveViewer(child: Image(image: image)),
                        ),
                      ),
                    ),
              child: ClipRRect(
                // 底框圆角减去四周的留白，内外两层角同心。
                borderRadius: tokens.radii.chipRadius,
                child: SizedBox.square(
                  dimension: _size,
                  child: image == null
                      ? broken
                      : Image(
                          image: image,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => broken,
                        ),
                ),
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              FushiIconButton(
                icon: FushiIcons.swap,
                size: 20,
                tooltip: t.srs_note_image_replace,
                onTap: onReplace,
              ),
              FushiIconButton(
                icon: FushiIcons.delete,
                size: 20,
                tooltip: t.srs_note_image_remove,
                onTap: onRemove,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
