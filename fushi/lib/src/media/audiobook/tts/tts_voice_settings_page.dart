/// 「朗读声音」设置页：声音预设的增删改、选当前声音、试听、缓存管理。
///
/// 形态与 AI 提供商设置同构（本仓「用户自配服务列表」标准件）：列表一行一个声音，
/// 行首单选一键设为使用中、行尾删除；窄屏点行推进编辑页，宽屏（与制作台同一副
/// 双栏骨架，见 [TtsVoiceListLayout]）选中即在右侧编辑。草稿态 + 600ms 防抖落盘 +
/// 离开页面冲刷未落盘的编辑。
/// 参数表来自引擎描述符（[TtsProviderDescriptor.params]），本页不再抄一份校验判据。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/tts/local/gpt_sovits_local_engine.dart';
import 'package:fushi_engine/tts/local/gpt_sovits_local_server.dart';
import 'package:fushi_engine/tts/local/irodori_local_engine.dart';
import 'package:fushi_engine/tts/local/local_service_process.dart';
import 'package:fushi_engine/tts/local/local_service_support.dart';
import 'package:fushi_engine/tts/local/voicevox_local_engine.dart';
import 'package:fushi_engine/tts/providers/azure_tts_provider.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/gpt_sovits_tts_provider.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart';
import 'package:fushi_engine/tts/providers/voicepeak_tts_provider.dart';
import 'package:fushi_engine/tts/providers/voicevox_tts_provider.dart';
import 'package:fushi_engine/tts/tts_audio_probe.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_groups.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_preview.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_removal.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/audiobook/tts/system_tts_provider.dart';
import 'package:fushi/src/media/audiobook/tts/tts_preset_defaults.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_two_pane_layout.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_group_picker.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_list_layout.dart';
import 'package:fushi/src/media/audiobook/tts/voicevox_local_page.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

import 'package:fushi/src/media/audiobook/tts/gpt_sovits_local_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_catalog.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_picker.dart';
import 'package:fushi/src/utils/components/fushi_choice_search.dart'
    show kFushiChoiceSearchMinOptions;
import 'package:fushi/src/media/audiobook/tts/irodori_local_page.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/engine_listenable.dart';

const Duration _kSaveDebounce = Duration(milliseconds: 600);

/// 「已删除 · 撤销」停留多久：过了就不能再撤销。
const Duration kTtsVoiceDeleteUndoVisible = Duration(seconds: 10);

/// 声音参数旁边存显示名的键后缀（`voice` → `voice_name`）。
const String _kVoiceNameSuffix = '_name';

/// 声音选择列表里「手填 id」那一项的值（真实声音 id 不会以 NUL 开头）。
const String _kCustomVoiceOption = '\u0000custom';

/// 参考音频能选的扩展名（GPT-SoVITS 经 librosa / ffmpeg 读，常见格式都认）。
const Set<String> _kReferenceAudioExtensions = <String>{
  'wav',
  'mp3',
  'flac',
  'ogg',
  'm4a',
};

/// 把 [TtsProviderDescriptor.paramsForPickedOption] 的结果并进预设参数 [params]：
/// 值为 null 的键删掉，其余覆盖写入。
void ttsApplyPickedOptionParams(
  Map<String, String> params,
  Map<String, String?> picked,
) {
  for (final MapEntry<String, String?> e in picked.entries) {
    final String? value = e.value;
    if (value == null) {
      params.remove(e.key);
    } else {
      params[e.key] = value;
    }
  }
}

/// 选中的声音 id 对应的选项：列表里有就用那项（带显示名 / 语言）；手填、列表里
/// 没有的 id（[TtsParamSpec.allowsCustomValue]）只有 id 本身。
TtsVoice ttsVoiceForPickedId(List<TtsVoice> listed, String id) =>
    listed.firstWhere(
      (TtsVoice v) => v.id == id,
      orElse: () => TtsVoice(id: id, displayName: id, locale: ''),
    );

/// 服务地址是不是本机回环地址：是的话服务端看得到本机文件，参考音频可以直接
/// 在本机选；局域网 / 远端服务只能填服务端那台机器上的路径。
bool ttsEndpointIsLoopback(String endpoint) {
  final Uri? uri = Uri.tryParse(endpoint.trim());
  if (uri == null) return false;
  final String host = uri.host.toLowerCase();
  return host == 'localhost' ||
      host == '::1' ||
      host == '[::1]' ||
      host.startsWith('127.');
}

/// 列表试听和正式选用同一份参数快照。只有选用才交给编辑器保存。
TtsVoicePreset ttsPickedVoicePreset({
  required TtsVoicePreset preset,
  required TtsProviderDescriptor descriptor,
  required String key,
  required String current,
  required TtsVoice? option,
}) {
  final Map<String, String> params = <String, String>{...preset.params};
  if (option == null) {
    params
      ..remove(key)
      ..remove('$key$_kVoiceNameSuffix');
  } else {
    params[key] = option.id;
    params['$key$_kVoiceNameSuffix'] = option.displayName;
  }
  ttsApplyPickedOptionParams(
    params,
    descriptor.paramsForPickedOption(key, option),
  );
  // 系统语音的声音属于特定引擎，切换引擎时不能带上旧声音。
  if (preset.providerId == SystemTtsDescriptor.providerId &&
      key == SystemTtsDescriptor.engineKey &&
      (option?.id ?? '') != current) {
    params
      ..remove(SystemTtsDescriptor.voiceKey)
      ..remove('${SystemTtsDescriptor.voiceKey}$_kVoiceNameSuffix');
  }
  return preset.copyWith(params: params);
}

/// 参考音频的文件名常常就是它的台词（GPT-SoVITS 训练集的惯例，例如
/// `こんにちは、今日もいい天気.wav`）。文件名里有假名或汉字时拿它预填参考文本；
/// `ref.wav` 这类无意义的名字返回 null。
String? ttsPromptTextFromFileName(String path) {
  // 路径可能来自别的平台（Windows 盘符路径同步到 Android / Linux 等），两种分隔符都切，
  // 不能只靠 p.basename 按当前平台切分。
  final String fileName = path.split(RegExp(r'[\\/]')).last;
  String stem = p.basenameWithoutExtension(fileName).trim();
  // 常见的情感 / 序号前缀：`【開心】…`、`[happy]…`、`001_…`。
  stem = stem.replaceFirst(RegExp(r'^(【[^】]*】|\[[^\]]*\]|\d+[_\-\s])+'), '');
  stem = stem.trim();
  if (stem.isEmpty) return null;
  final bool hasCjk = RegExp(r'[぀-ヿ㐀-鿿ｦ-ﾟ]').hasMatch(stem);
  return hasCjk ? stem : null;
}

/// 「选择文件」复制进来的参考音频所在目录名（app 数据目录下）。
final String kTtsReferenceAudioDirName =
    AppStorageArea.ttsReferenceAudio.relativePath;

/// [openPresetId]：打开后直接定位并编辑这份声音（刚在「本机 GPT-SoVITS」页新建的）。
Future<void> openTtsVoiceSettingsPage(
  BuildContext context,
  TtsServices tts, {
  String? openPresetId,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  await tts.seedBuiltinVoiceIfUnset();
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) =>
          TtsVoiceSettingsPage(services: tts, openPresetId: openPresetId),
    ),
  );
}

class TtsVoiceSettingsPage extends StatefulWidget {
  const TtsVoiceSettingsPage({
    required this.services,
    this.openPresetId,
    super.key,
  });

  final TtsServices services;
  final String? openPresetId;

  @override
  State<TtsVoiceSettingsPage> createState() => _TtsVoiceSettingsPageState();
}

class _TtsVoiceSettingsPageState extends State<TtsVoiceSettingsPage>
    with StateResourceScope<TtsVoiceSettingsPage> {
  late List<TtsVoicePreset> _presets = widget.services.store.loadPresets();
  late String? _activeId = widget.services.store.activePreset()?.id;

  /// 宽屏右侧正在编辑的声音（null / 已删除时退回使用中的声音，见
  /// [resolveTtsVoiceSelection]）。
  String? _selectedId;
  Timer? _saveDebounce;

  /// 还没落盘的编辑（id → 改后的样子）。落盘只按 id 换这几份，不拿整份清单去盖。
  final Map<String, TtsVoicePreset> _unsaved = <String, TtsVoicePreset>{};
  int? _cacheBytes;

  /// 编辑页随本 State 重建（草稿只活在这里）。
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  TtsPresetStore get _store => widget.services.store;
  TtsProviderRegistry get _registry => widget.services.registry;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshCacheSize());
    ownSubscription(_store.changes.listen((_) => _reloadPresets()));
    final String? open = widget.openPresetId;
    if (open != null) _focusPreset(open);
  }

  /// 选中 [id]；窄屏再推进它的编辑页（宽屏右侧窗格已经显示它）。
  void _focusPreset(String id) {
    _selectedId = id;
    schedulePostFrame((_) {
      if (!mounted) return;
      if (!ttsUsesWideLayout(MediaQuery.sizeOf(context).width)) {
        unawaited(_openEditor(id));
      }
    });
  }

  /// 本机部署页（GPT-SoVITS / [irodori] 时 Irodori-TTS / 给了 [voicevox] 时该
  /// VOICEVOX 兼容引擎）新建了声音：重读清单、定位到它。
  Future<void> _openLocalDeploy({
    required bool wide,
    bool irodori = false,
    VoicevoxLocalEngine? voicevox,
  }) async {
    // 那边直接读写预设仓：先把防抖中的编辑落盘，回来重读时才不丢。
    await _flushPendingSave();
    if (!mounted) return;
    _adopt(
      await openTtsLocalDeployPage(
        context,
        widget.services,
        irodori: irodori,
        voicevox: voicevox,
      ),
      wide: wide,
    );
  }

  /// 防抖中的清单编辑立刻落盘（之后要有别处直接读写预设仓）。
  Future<void> _flushPendingSave() async {
    _saveDebounce?.cancel();
    final List<TtsVoicePreset> edited = _unsaved.values.toList();
    _unsaved.clear();
    await _store.updatePresets(edited);
  }

  /// 预设仓变了（自己落盘、删除、撤销、CLI）：重读清单，还没落盘的编辑叠在上面。
  void _reloadPresets() => setState(() {
    _presets = <TtsVoicePreset>[
      for (final TtsVoicePreset p in _store.loadPresets()) _unsaved[p.id] ?? p,
    ];
    _activeId = _store.activePreset()?.id;
  });

  /// 别处（添加流程 / 本机部署页）新建了声音 [created]：重读清单、定位到它；窄屏
  /// 推进它的编辑页（双栏下右侧已经显示它）。
  void _adopt(String? created, {required bool wide}) {
    if (created == null || !mounted) return;
    _selectedId = created;
    _reloadPresets();
    if (!wide) unawaited(_openEditor(created));
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _revision.value++;
  }

  @override
  void dispose() {
    unawaited(_flushPendingSave());
    super.dispose();
  }

  Future<void> _refreshCacheSize() async {
    final TtsAudioCache cache = await widget.services.cache();
    final int bytes = await cache.sizeBytes();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  void _update(TtsVoicePreset next) {
    setState(() {
      final int at = _presets.indexWhere((TtsVoicePreset p) => p.id == next.id);
      if (at >= 0) _presets[at] = next;
    });
    _unsaved[next.id] = next;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(_kSaveDebounce, () => unawaited(_flushPendingSave()));
  }

  Future<void> _setActive(String id) async {
    setState(() => _activeId = id);
    await _store.setActivePresetId(id, selected: true);
  }

  /// 说清后果并确认。[context] 是发起删除的那一页（列表或推进的编辑页）。
  Future<bool> _confirmDelete(BuildContext context, Set<String> ids) async {
    final String message = await widget.services.voiceDeleteMessage(ids);
    if (!context.mounted) return false;
    return confirmTtsVoicesDelete(
      context,
      names: <String>[
        for (final TtsVoicePreset p in _presets)
          if (ids.contains(p.id)) ttsVoiceDisplayName(p),
      ],
      message: message,
    );
  }

  /// 删除（已确认过）并弹「已删除 · 撤销」。
  Future<void> _delete(Set<String> ids) async {
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    final TtsServices services = widget.services;
    // 先把没落盘的编辑存进去：撤销时放回来的是改过的样子。
    await _flushPendingSave();
    final TtsVoiceRemoval removal = await services.removeVoices(ids);
    if (messenger == null || !messenger.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        FushiSnackBar(
          key: const ValueKey<String>('tts-voice-deleted-snack'),
          content: Text(
            t.audiobook_tts_voice_deleted_count(n: removal.removed.length),
          ),
          duration: kTtsVoiceDeleteUndoVisible,
          persist: false,
          action: SnackBarAction(
            key: const ValueKey<String>('tts-voice-deleted-undo'),
            label: t.undo,
            onPressed: () => unawaited(removal.restore(services.store)),
          ),
        ),
      );
  }

  /// 换成改过分组的清单并立刻落盘（只存分组真变了的那几份）。
  Future<void> _saveGroups(List<TtsVoicePreset> next) async {
    final Map<String, String> before = <String, String>{
      for (final TtsVoicePreset p in _presets) p.id: p.group,
    };
    for (final TtsVoicePreset p in next) {
      if (before[p.id] != p.group) _unsaved[p.id] = p;
    }
    setState(() => _presets = next);
    await _flushPendingSave();
  }

  /// 选 / 新建一个分组，把 [ids] 这些声音归过去。返回 false = 取消。
  Future<bool> _moveToGroup(BuildContext context, Set<String> ids) async {
    final Set<String> groups = <String>{
      for (final TtsVoicePreset p in _presets)
        if (ids.contains(p.id)) p.group,
    };
    final String? picked = await showTtsVoiceGroupPicker(
      context,
      groups: ttsVoiceGroups(_presets),
      current: groups.length == 1 ? groups.single : null,
    );
    if (picked == null || !mounted) return false;
    await _saveGroups(assignTtsVoiceGroup(_presets, ids, picked));
    return true;
  }

  Future<void> _groupByName() async {
    final List<TtsVoicePreset>? next = await showTtsVoiceGroupByNameDialog(
      context,
      _presets,
    );
    if (next == null || !mounted) return;
    await _saveGroups(next);
  }

  /// 「添加声音」：流程与制作侧声音选择弹窗共用（[runTtsVoiceAddFlow]）。
  Future<void> _add({required bool wide}) async {
    // 添加流程直接读写预设仓：先把防抖中的编辑落盘，回来重读时才不丢。
    await _flushPendingSave();
    if (!mounted) return;
    _adopt(await runTtsVoiceAddFlow(context, widget.services), wide: wide);
  }

  Future<void> _clearCache() async {
    final TtsAudioCache cache = await widget.services.cache();
    await cache.clear();
    FushiToast.show(msg: t.audiobook_tts_cache_cleared);
    await _refreshCacheSize();
  }

  Future<void> _openEditor(String id) => Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (BuildContext pageContext) => ValueListenableBuilder<int>(
        valueListenable: _revision,
        builder: (BuildContext pageContext, int _, Widget? __) {
          final TtsVoicePreset? preset = _presets
              .where((TtsVoicePreset p) => p.id == id)
              .firstOrNull;
          // 已删除：只兜退场动画那几帧。
          if (preset == null) return const SizedBox.shrink();
          return _editor(
            preset,
            embedded: false,
            onDelete: () async {
              if (!await _confirmDelete(pageContext, <String>{preset.id})) {
                return;
              }
              if (pageContext.mounted) Navigator.of(pageContext).pop();
              unawaited(_delete(<String>{preset.id}));
            },
          );
        },
      ),
    ),
  );

  /// 编辑内容：窄屏是推进的整页，宽屏（[embedded]）是右侧窗格里的滚动视图。
  Widget _editor(
    TtsVoicePreset preset, {
    required bool embedded,
    required Future<void> Function() onDelete,
  }) => _TtsVoiceEditorPage(
    key: ValueKey<String>('tts-voice-editor-${preset.id}'),
    preset: preset,
    descriptor: _registry[preset.providerId],
    active: preset.id == _activeId,
    services: widget.services,
    embedded: embedded,
    onChanged: _update,
    onUse: () => unawaited(_setActive(preset.id)),
    onDelete: () => unawaited(onDelete()),
    onPickGroup: (BuildContext context) =>
        unawaited(_moveToGroup(context, <String>{preset.id})),
    // 经列表页打开：那边新建的声音要并进本页的 `_presets`，否则下一次防抖落盘会用
    // 旧清单把它覆盖掉。
    onOpenLocalDeploy: () => unawaited(
      _openLocalDeploy(
        wide: embedded,
        irodori: preset.providerId == IrodoriServerTtsDescriptor.providerId,
        voicevox: widget.services.voicevoxLocalFor(preset.providerId),
      ),
    ),
  );

  TtsVoiceListEntry _entry(TtsVoicePreset preset) {
    final TtsProviderDescriptor? descriptor = _registry[preset.providerId];
    final bool usable =
        descriptor != null &&
        descriptor.isAvailable &&
        descriptor.validate(preset).isEmpty;
    return TtsVoiceListEntry(
      id: preset.id,
      title: ttsVoiceDisplayName(preset),
      subtitle: descriptor == null
          ? ttsProviderLabel(preset.providerId)
          : '${ttsCategoryLabel(descriptor.category)} · '
                '${ttsProviderLabel(preset.providerId)}',
      icon: ttsCategoryIcon(
        descriptor?.category ?? TtsProviderCategory.external,
      ),
      incomplete: !usable,
      searchTerms: ttsVoiceSearchTerms(preset),
      group: preset.group,
    );
  }

  @override
  Widget build(BuildContext context) {
    return SettingsKitScaffold(
      title: t.audiobook_tts_voice_settings,
      leadingIcon: FushiIcons.voice,
      leadingTone: SettingsIconTone.purple,
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) => TtsVoiceListLayout(
            voices: <TtsVoiceListEntry>[
              for (final TtsVoicePreset preset in _presets) _entry(preset),
            ],
            activeId: _activeId,
            selectedId: _selectedId,
            scrollController: controller,
            onSelect: (String id) => setState(() => _selectedId = id),
            onOpen: (String id) {
              _selectedId = id;
              unawaited(_openEditor(id));
            },
            onUse: (String id) => unawaited(_setActive(id)),
            onDelete: (Set<String> ids) async {
              if (!await _confirmDelete(context, ids) || !mounted) return false;
              unawaited(_delete(ids));
              return true;
            },
            onMoveToGroup: (Set<String> ids) => _moveToGroup(context, ids),
            suggestedGroups: suggestTtsVoiceGroups(_presets).keys.toList(),
            onGroupByName: () => unawaited(_groupByName()),
            onAdd: (bool wide) => unawaited(_add(wide: wide)),
            detailBuilder: (BuildContext context, String id) {
              final TtsVoicePreset preset = _presets.firstWhere(
                (TtsVoicePreset p) => p.id == id,
              );
              return _editor(
                preset,
                embedded: true,
                onDelete: () async {
                  if (await _confirmDelete(context, <String>{preset.id})) {
                    await _delete(<String>{preset.id});
                  }
                },
              );
            },
            cacheSubtitle: _cacheBytes == null
                ? null
                : t.audiobook_tts_cache_size(size: _formatBytes(_cacheBytes!)),
            onClearCache: (_cacheBytes ?? 0) > 0
                ? () => unawaited(_clearCache())
                : null,
          ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _TtsVoiceEditorPage extends StatefulWidget {
  const _TtsVoiceEditorPage({
    required this.preset,
    required this.descriptor,
    required this.active,
    required this.services,
    required this.onChanged,
    required this.onUse,
    required this.onDelete,
    required this.onPickGroup,
    required this.onOpenLocalDeploy,
    this.embedded = false,
    super.key,
  });

  final TtsVoicePreset preset;
  final TtsProviderDescriptor? descriptor;
  final bool active;
  final TtsServices services;

  /// true = 宽屏右侧窗格（不带页面壳，自带滚动视图与标题）；false = 推进的整页。
  final bool embedded;
  final ValueChanged<TtsVoicePreset> onChanged;
  final VoidCallback onUse;
  final VoidCallback onDelete;

  /// 点「分组」行：选 / 新建分组并落盘（清单在列表页手里）。
  final void Function(BuildContext context) onPickGroup;
  final VoidCallback onOpenLocalDeploy;

  @override
  State<_TtsVoiceEditorPage> createState() => _TtsVoiceEditorPageState();
}

class _TtsVoiceEditorPageState extends State<_TtsVoiceEditorPage>
    with StateResourceScope<_TtsVoiceEditorPage> {
  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  late final TextEditingController _testText = TextEditingController(
    text: _autoTestText,
  );

  /// 当前自动给出的试听文本（跟随所选语言 / 声音，见 [ttsSampleTextFor]）。
  /// 输入框还是它时换语言 / 声音就跟着换；用户改过文字就不再覆盖。
  late String _autoTestText = ttsSampleTextFor(ttsPresetLanguage(_preset));

  void _followTestLanguage(String? languageTag) {
    final String next = ttsSampleTextFor(languageTag);
    if (_testText.text == _autoTestText && next != _autoTestText) {
      _testText.text = next;
    }
    _autoTestText = next;
  }

  bool _testing = false;
  bool _fetchingVoices = false;
  ({bool ok, String message})? _testResult;
  final TtsVoicePreview _preview = TtsVoicePreview();

  TtsVoicePreset get _preset => widget.preset;

  GptSovitsLocalEngine get _local => widget.services.localGptSovits;
  IrodoriLocalEngine get _localIrodori => widget.services.localIrodori;

  /// VOICEPEAK 找可执行文件的结果（null = 还没找过 / 不是 VOICEPEAK）。
  ({bool found, String message})? _voicepeakDetect;
  bool _voicepeakDetecting = false;

  @override
  void initState() {
    super.initState();
    _local.addListener(_onLocalEngine);
    onTeardown(() => _local.removeListener(_onLocalEngine));
    _localIrodori.addListener(_onLocalEngine);
    onTeardown(() => _localIrodori.removeListener(_onLocalEngine));
    listenTo(EngineListenable(widget.services.localVoicevox), _onLocalEngine);
    listenTo(
      EngineListenable(widget.services.localAivisSpeech),
      _onLocalEngine,
    );
    _maybeAutoDetectVoicepeak(_preset);
  }

  void _onLocalEngine() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _preview.dispose();
    for (final TextEditingController c in _controllers.values) {
      c.dispose();
    }
    _testText.dispose();
    super.dispose();
  }

  TextEditingController _controllerFor(TtsParamSpec spec) =>
      _controllers.putIfAbsent(
        spec.key,
        () => TextEditingController(
          text: _preset.param(spec.key, fallback: spec.defaultValue),
        ),
      );

  /// 同一大类里可切换的引擎（只有一个时不显示「服务类型」行）。
  List<TtsProviderDescriptor> get _siblings {
    final TtsProviderCategory? category = widget.descriptor?.category;
    if (category == null) return const <TtsProviderDescriptor>[];
    return <TtsProviderDescriptor>[
      for (final TtsProviderDescriptor d in widget.services.registry.available)
        if (d.category == category) d,
    ];
  }

  Future<void> _pickServiceType() async {
    final TtsProviderDescriptor? picked =
        await showFushiChoiceDialog<TtsProviderDescriptor>(
          context: context,
          title: t.audiobook_tts_service_type,
          selected: widget.descriptor,
          options: <FushiChoiceOption<TtsProviderDescriptor>>[
            for (final TtsProviderDescriptor d in _siblings)
              FushiChoiceOption<TtsProviderDescriptor>(
                value: d,
                label: ttsProviderLabel(d.id),
                subtitle: ttsProviderHint(d.id),
              ),
          ],
        );
    if (picked == null || !mounted || picked.id == _preset.providerId) return;
    // 换引擎 = 参数表整个换掉：旧引擎的地址 / 声音 / 密钥对新引擎没有意义。
    for (final TextEditingController c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    _referenceDurations.clear();
    final bool defaultName =
        _preset.name.isEmpty ||
        _preset.name == ttsProviderLabel(_preset.providerId);
    final TtsVoicePreset next = TtsVoicePreset(
      id: _preset.id,
      providerId: picked.id,
      name: defaultName ? ttsProviderLabel(picked.id) : _preset.name,
      params: ttsDefaultParams(picked),
    );
    widget.onChanged(next);
    setState(() {
      _testResult = null;
      _voicepeakDetect = null;
    });
    _maybeAutoDetectVoicepeak(next);
  }

  /// VOICEPEAK 声音的程序路径不存在时自动找一次已装的（默认目录、Windows 注册表
  /// 卸载项、macOS 的 Applications），找到就填进去。
  void _maybeAutoDetectVoicepeak(TtsVoicePreset preset) {
    if (preset.providerId != VoicepeakTtsDescriptor.providerId) return;
    final String current = preset
        .param(
          VoicepeakTtsDescriptor.executableKey,
          fallback: voicepeakDefaultExecutable(),
        )
        .trim();
    if (current.isNotEmpty && File(current).existsSync()) return;
    unawaited(_detectVoicepeak(preset));
  }

  Future<void> _detectVoicepeak([TtsVoicePreset? base]) async {
    if (_voicepeakDetecting) return;
    setState(() => _voicepeakDetecting = true);
    final String? found = await detectVoicepeakExecutable();
    if (!mounted) return;
    setState(() {
      _voicepeakDetecting = false;
      _voicepeakDetect = found == null
          ? (found: false, message: t.audiobook_tts_voicepeak_not_found)
          : (
              found: true,
              message: t.audiobook_tts_voicepeak_found(path: found),
            );
    });
    if (found == null) return;
    final TtsVoicePreset preset = base ?? _preset;
    if (preset.providerId != VoicepeakTtsDescriptor.providerId) return;
    _controllers[VoicepeakTtsDescriptor.executableKey]?.text = found;
    widget.onChanged(
      preset.copyWith(
        params: <String, String>{
          ...preset.params,
          VoicepeakTtsDescriptor.executableKey: found,
        },
      ),
    );
  }

  /// 手动选 VOICEPEAK 的可执行文件（Windows 限 .exe；macOS / Linux 的可执行文件
  /// 没有扩展名，不限）。
  Future<void> _pickExecutable(TtsParamSpec spec) async {
    final String? picked = await pickSystemFilePath(
      context: context,
      allowedExtensions: Platform.isWindows ? const <String>{'exe'} : null,
    );
    if (picked == null || !mounted) return;
    _controllerFor(spec).text = picked;
    _setParam(spec, picked);
    setState(() => _voicepeakDetect = null);
  }

  /// VOICEPEAK 的「查找已安装的 VOICEPEAK」行：找不到时给购买 / 安装指引。
  Widget? _voicepeakRow() {
    if (_preset.providerId != VoicepeakTtsDescriptor.providerId) return null;
    final ({bool found, String message})? detect = _voicepeakDetect;
    return KeyedSubtree(
      key: const ValueKey<String>('tts-voice-voicepeak-detect'),
      child: AdaptiveSettingsRow(
        icon: FushiIcons.search,
        showIcon: true,
        title: t.audiobook_tts_voicepeak_detect,
        subtitle: detect?.message,
        subtitleMaxLines: 5,
        onTap: _voicepeakDetecting ? null : () => unawaited(_detectVoicepeak()),
        trailing: _voicepeakDetecting
            ? const SizedBox.square(
                dimension: 18,
                child: FushiCircularProgressIndicator(strokeWidth: 2),
              )
            : null,
      ),
    );
  }

  void _setParam(TtsParamSpec spec, String value) {
    final bool secret = spec.kind == TtsParamKind.secret;
    _onParamsChanged(
      spec,
      value,
      _preset.copyWith(
        params: secret
            ? null
            : <String, String>{..._preset.params, spec.key: value},
        secrets: secret
            ? <String, String>{..._preset.secrets, spec.key: value}
            : null,
      ),
    );
  }

  /// 参数 [spec] 改成 [value]、整份预设变成 [next] 之后的收尾。
  void _onParamsChanged(TtsParamSpec spec, String value, TtsVoicePreset next) {
    widget.onChanged(next);
    if (_preset.providerId == GptSovitsTtsDescriptor.providerId &&
        spec.key == GptSovitsTtsDescriptor.textLangKey) {
      _followTestLanguage(ttsLanguageCodeToTag(value));
    }
    // 配置变了，上一次试听结论作废。
    if (_testResult != null) setState(() => _testResult = null);
  }

  Future<void> _test() async {
    final String text = _testText.text.trim();
    if (widget.descriptor == null || text.isEmpty) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });
    await _preview.play(
      id: _preset.id,
      preset: _preset,
      services: widget.services,
      text: text,
      onPlaying: () {
        if (!mounted) return;
        setState(() {
          _testing = false;
          _testResult = (ok: true, message: t.audiobook_tts_voice_test_playing);
        });
      },
      onError: (String message) {
        if (mounted) {
          setState(() {
            _testing = false;
            _testResult = (ok: false, message: message);
          });
        }
      },
    );
  }

  Future<void> _pickVoice(TtsParamSpec spec) async {
    final TtsProviderDescriptor? descriptor = widget.descriptor;
    if (descriptor == null) return;
    setState(() => _fetchingVoices = true);
    final TtsProvider provider = descriptor.create(
      _preset,
      widget.services.host,
    );
    List<TtsVoice> voices = const <TtsVoice>[];
    try {
      voices = await provider.listParamOptions(spec.key);
    } on TtsFailure catch (failure) {
      if (mounted) {
        setState(
          () => _testResult = (ok: false, message: ttsFailureText(failure)),
        );
      }
      return;
    } finally {
      await provider.dispose();
      if (mounted) setState(() => _fetchingVoices = false);
    }
    if (!mounted) return;
    // 能手填 id 的参数（Fish Audio / ElevenLabs）列表为空也照样弹：还能手填。
    if (voices.isEmpty && !spec.allowsCustomValue) {
      setState(
        () => _testResult = (
          ok: false,
          message: t.audiobook_tts_voice_list_empty,
        ),
      );
      return;
    }
    final String current = _preset.param(spec.key, fallback: spec.defaultValue);
    final Map<String, TtsVoice> byId = <String, TtsVoice>{
      for (final TtsVoice v in voices) v.id: v,
    };
    TtsVoicePreset candidate(String id) => ttsPickedVoicePreset(
      preset: _preset,
      descriptor: descriptor,
      key: spec.key,
      current: current,
      option: id.isEmpty ? null : ttsVoiceForPickedId(voices, id),
    );
    String sampleFor(String id, TtsVoicePreset voice) {
      final String locale = byId[id]?.locale ?? '';
      return _testText.text != _autoTestText && _testText.text.trim().isNotEmpty
          ? _testText.text
          : ttsSampleTextFor(
              locale.isNotEmpty ? locale : ttsPresetLanguage(voice),
            );
    }

    _preview.stop();
    setState(() {
      _testing = false;
      _testResult = null;
    });
    // 两三个选项（系统语音的引擎等）一眼看完，用普通单选；多了才要挑选器。
    final Future<String?> picking = voices.length < kFushiChoiceSearchMinOptions
        ? _pickFromShortList(
            spec: spec,
            voices: voices,
            current: current,
            candidate: candidate,
            sampleFor: sampleFor,
          )
        : _pickFromCatalog(
            spec: spec,
            voices: voices,
            current: current,
            candidate: candidate,
            sampleFor: sampleFor,
          );
    final String? picked = await picking.whenComplete(() {
      if (mounted) _preview.stop();
    });
    if (picked == null || !mounted) return;
    String pickedId = picked;
    if (picked == _kCustomVoiceOption) {
      final String? entered = await showFushiTextInputDialog(
        context: context,
        title: t.audiobook_tts_voice_enter_id,
        message: t.audiobook_tts_voice_enter_id_hint,
        initialValue: current,
        labelText: ttsParamLabel(spec.key),
      );
      if (entered == null || entered.isEmpty || !mounted) return;
      pickedId = entered;
    }
    final String locale = byId[pickedId]?.locale ?? '';
    if (locale.isNotEmpty) _followTestLanguage(locale);
    widget.onChanged(candidate(pickedId));
  }

  Future<String?> _pickFromShortList({
    required TtsParamSpec spec,
    required List<TtsVoice> voices,
    required String current,
    required TtsVoicePreset Function(String id) candidate,
    required String Function(String id, TtsVoicePreset voice) sampleFor,
  }) => showFushiChoiceDialog<String>(
    context: context,
    title: ttsParamLabel(spec.key),
    message: ttsParamHint(_preset.providerId, spec.key),
    selected: current,
    trailingBuilder: (String id) => id == _kCustomVoiceOption
        ? null
        : _preview.button(
            id: id,
            services: widget.services,
            preset: () => candidate(id),
            sample: (TtsVoicePreset voice) => sampleFor(id, voice),
          ),
    options: <FushiChoiceOption<String>>[
      // 非必填的声音类参数（系统语音的引擎 / 声音）可以不选：空 = 引擎默认行为。
      if (!spec.required)
        FushiChoiceOption<String>(
          value: '',
          label: ttsParamEmptyLabel(spec.key),
        ),
      for (final TtsVoice v in voices)
        FushiChoiceOption<String>(
          value: v.id,
          label: v.displayName == v.id ? v.id : '${v.displayName} · ${v.id}',
          subtitle: <String>[
            if (v.locale.isNotEmpty) v.locale,
            if (v.gender != null) v.gender!,
          ].join(' · '),
        ),
      if (spec.allowsCustomValue)
        FushiChoiceOption<String>(
          value: _kCustomVoiceOption,
          label: t.audiobook_tts_voice_enter_id,
          subtitle: t.audiobook_tts_voice_enter_id_hint,
        ),
    ],
  );

  Future<String?> _pickFromCatalog({
    required TtsParamSpec spec,
    required List<TtsVoice> voices,
    required String current,
    required TtsVoicePreset Function(String id) candidate,
    required String Function(String id, TtsVoicePreset voice) sampleFor,
  }) {
    final String uiTag = LocaleSettings.currentLocale.languageTag;
    return showTtsVoicePicker(
      context: context,
      title: ttsParamLabel(spec.key),
      message: ttsParamHint(_preset.providerId, spec.key),
      catalog: TtsVoiceCatalog(
        voices,
        uiTag: uiTag,
        // Azure 按字符计费，高清声音更贵：不替用户默认选它。
        preferHighDefinition:
            _preset.providerId != AzureTtsDescriptor.providerId,
      ),
      current: current,
      defaultVoiceFor: EdgeTtsDescriptor.defaultVoiceForLanguage,
      commonLanguages: <String>['ja', 'en', uiTag.split('-').first],
      preview: (
        active: _preview.active,
        play: (String id) {
          final TtsVoicePreset voice = candidate(id);
          unawaited(
            _preview.play(
              id: id,
              preset: voice,
              services: widget.services,
              text: sampleFor(id, voice).trim(),
              onError: (String message) => FushiToast.show(msg: message),
            ),
          );
        },
        stop: _preview.stop,
      ),
      extraActions: <({String value, String label})>[
        if (!spec.required) (value: '', label: ttsParamEmptyLabel(spec.key)),
        if (spec.allowsCustomValue)
          (value: _kCustomVoiceOption, label: t.audiobook_tts_voice_enter_id),
      ],
    );
  }

  /// 参考音频时长缓存（路径 → 毫秒，null = 读不出）。
  final Map<String, int?> _referenceDurations = <String, int?>{};

  /// GPT-SoVITS 只接受 3–10 秒的参考音频（超出直接 400）。路径在本机能读到时
  /// （服务跑在同一台电脑上）当场量时长提示，而不是等到朗读时才失败。
  String? _localReferenceProblem(TtsParamSpec spec) {
    if (_preset.providerId != GptSovitsTtsDescriptor.providerId ||
        spec.key != GptSovitsTtsDescriptor.refAudioKey) {
      return null;
    }
    final String path = _controllerFor(spec).text.trim();
    if (path.isEmpty) return null;
    final int? ms = _referenceDurations.putIfAbsent(path, () {
      try {
        final File file = File(path);
        if (!file.existsSync()) return null;
        final Uint8List bytes = file.readAsBytesSync();
        final TtsAudioFormat? format = sniffTtsAudioFormat(bytes);
        return format == null ? null : probeTtsAudioDurationMs(bytes, format);
      } on FileSystemException {
        return null;
      }
    });
    if (ms == null || (ms >= 3000 && ms <= 10000)) return null;
    return t.audiobook_tts_param_ref_audio_length(
      seconds: (ms / 1000).toStringAsFixed(1),
    );
  }

  /// 本机服务：选一个本机音频文件，复制进 app 数据目录（原文件挪走 / 删掉也不
  /// 影响朗读）再填进参考音频路径；参考文本还空着时按文件名预填。
  Future<void> _pickReferenceAudio(TtsParamSpec spec) async {
    final String? picked = await pickSystemFilePath(
      context: context,
      allowedExtensions: _kReferenceAudioExtensions,
    );
    if (picked == null || !mounted) return;
    final String stored;
    try {
      final Directory support = await enginePaths.supportRootDirectory();
      final Directory dir = Directory(
        AppStorageArea.ttsReferenceAudio.pathUnder(support.path),
      );
      await dir.create(recursive: true);
      // 同名不同文件互不覆盖：时间戳前缀。原名保留，方便用户认。
      final String target = p.join(
        dir.path,
        '${DateTime.now().millisecondsSinceEpoch}_${p.basename(picked)}',
      );
      stored = (await File(picked).copy(target)).path;
    } on FileSystemException {
      if (mounted) {
        setState(
          () => _testResult = (
            ok: false,
            message: t.audiobook_tts_param_ref_audio_copy_failed,
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    _controllerFor(spec).text = stored;
    final Map<String, String> params = <String, String>{
      ..._preset.params,
      spec.key: stored,
    };
    final String? prompt = ttsPromptTextFromFileName(picked);
    const String promptKey = GptSovitsTtsDescriptor.promptTextKey;
    if (prompt != null && _preset.param(promptKey).trim().isEmpty) {
      params[promptKey] = prompt;
      _controllers[promptKey]?.text = prompt;
    }
    widget.onChanged(_preset.copyWith(params: params));
    setState(() => _testResult = null);
  }

  Future<void> _pickChoice(TtsParamSpec spec) async {
    final String current = _preset.param(spec.key, fallback: spec.defaultValue);
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: ttsParamLabel(spec.key),
      message: ttsParamHint(_preset.providerId, spec.key),
      selected: current,
      options: <FushiChoiceOption<String>>[
        for (final String c in spec.choices)
          FushiChoiceOption<String>(
            value: c,
            label: ttsChoiceLabel(_preset.providerId, spec.key, c),
            subtitle: ttsChoiceLabel(_preset.providerId, spec.key, c) == c
                ? null
                : c,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    final TtsProviderDescriptor? descriptor = widget.descriptor;
    if (descriptor == null) return;
    final TtsVoicePreset next = descriptor.presetForPickedChoice(
      _preset,
      spec.key,
      picked,
    );
    // 一个选项可能连带改了别的参数（自定义 HTTP 的服务模板）：输入框按新值重建。
    for (final TtsParamSpec other in descriptor.params) {
      if (next.param(other.key) != _preset.param(other.key)) {
        _controllers.remove(other.key)?.dispose();
      }
    }
    _onParamsChanged(spec, picked, next);
  }

  void _regenerate() {
    widget.onChanged(_preset.copyWith(revision: _preset.revision + 1));
    FushiToast.show(msg: t.audiobook_tts_voice_regenerated);
  }

  @override
  Widget build(BuildContext context) {
    final TtsProviderDescriptor? descriptor = widget.descriptor;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double inset = settingsDetailHorizontalInset(context);
    final double rowInset = tokens.spacing.rowHorizontal;
    final List<String> problems =
        descriptor?.validate(_preset) ?? const <String>[];
    // 输入框行交给分组排成表单行，其余组合行按行内边距排（[SettingsGroupField.row]）。
    Widget field(Widget child) => SettingsGroupField.row(
      child,
      padding: EdgeInsets.fromLTRB(rowInset, 12, rowInset, 10),
    );

    List<Widget> children(BuildContext context) => <Widget>[
      if (descriptor != null &&
          (descriptor.capabilities.online || ttsUsesOnlineTemplate(_preset)))
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: FushiInlineNotice(
            key: const ValueKey<String>('tts-voice-online-notice'),
            severity: FushiNoticeSeverity.info,
            message: <String>[
              t.audiobook_tts_online_notice,
              ?ttsUnofficialNotice(descriptor.id),
            ].join('\n'),
          ),
        ),
      AdaptiveSettingsSection(
        children: <Widget>[
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('tts-voice-use'),
            title: t.audiobook_tts_voice_use,
            subtitle: problems.isEmpty
                ? t.audiobook_tts_voice_ready
                : t.audiobook_tts_voice_incomplete_status,
            value: widget.active,
            onChanged: widget.active ? null : (_) => widget.onUse(),
          ),
        ],
      ),
      AdaptiveSettingsSection(
        title: descriptor == null
            ? ttsProviderLabel(_preset.providerId)
            : ttsCategoryLabel(descriptor.category),
        children: <Widget>[
          if (_siblings.length > 1)
            KeyedSubtree(
              key: const ValueKey<String>('tts-voice-service-type'),
              child: AdaptiveSettingsRow(
                title: t.audiobook_tts_service_type,
                subtitle: ttsProviderHint(_preset.providerId),
                onTap: () => unawaited(_pickServiceType()),
                trailing: Text(
                  ttsProviderLabel(_preset.providerId),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: fushiNeutralSecondaryForeground(context),
                  ),
                ),
              ),
            ),
          field(
            _textField(
              key: const ValueKey<String>('tts-voice-name'),
              label: t.audiobook_tts_voice_name,
              controller: _controllers.putIfAbsent(
                '__name',
                () => TextEditingController(text: _preset.name),
              ),
              onChanged: (String v) =>
                  widget.onChanged(_preset.copyWith(name: v)),
            ),
          ),
          AdaptiveSettingsRow(
            key: const ValueKey<String>('tts-voice-group'),
            title: t.audiobook_tts_voice_group,
            onTap: () => widget.onPickGroup(context),
            trailing: Text(
              _preset.group.isEmpty
                  ? t.audiobook_tts_voice_group_none
                  : _preset.group,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: fushiNeutralSecondaryForeground(context),
              ),
            ),
          ),
          if (descriptor != null)
            for (final TtsParamSpec spec in descriptor.params)
              if (descriptor.paramApplies(_preset, spec.key))
                _paramRow(spec, problems.contains(spec.key), field),
          if (_localServiceRow() case final Widget row) row,
          if (_voicepeakRow() case final Widget row) row,
          if (descriptor != null &&
              descriptor.category != TtsProviderCategory.system)
            _concurrencyRow(descriptor),
        ],
      ),
      if (descriptor != null)
        AdaptiveSettingsSection(
          children: <Widget>[
            field(
              _textField(
                key: const ValueKey<String>('tts-voice-test-text'),
                label: t.audiobook_tts_voice_test_text,
                controller: _testText,
                onChanged: (_) {},
              ),
            ),
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-voice-test'),
              icon: FushiIcons.play,
              showIcon: true,
              title: t.audiobook_tts_voice_test,
              onTap: problems.isEmpty && !_testing
                  ? () => unawaited(_test())
                  : null,
              trailing: _testing
                  ? const SizedBox.square(
                      dimension: 18,
                      child: FushiCircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            ),
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-voice-regenerate'),
              icon: FushiIcons.refresh,
              showIcon: true,
              title: t.audiobook_tts_voice_regenerate,
              subtitle: t.audiobook_tts_voice_regenerate_hint,
              onTap: _regenerate,
            ),
          ],
        ),
      if (_testResult case final ({bool ok, String message}) result)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: FushiInlineNotice(
            key: const ValueKey<String>('tts-voice-test-result'),
            severity: result.ok
                ? FushiNoticeSeverity.success
                : FushiNoticeSeverity.error,
            message: result.message,
          ),
        ),
      Center(
        child: FushiTextButton.icon(
          key: const ValueKey<String>('tts-voice-delete'),
          destructive: true,
          onPressed: widget.onDelete,
          icon: const FushiIcon(FushiIcons.delete),
          label: Text(t.audiobook_tts_voice_delete),
        ),
      ),
    ];

    final String title = _preset.name.isEmpty
        ? ttsProviderLabel(_preset.providerId)
        : _preset.name;
    if (widget.embedded) {
      return ListView(
        key: ValueKey<String>('tts-voice-editor-list-${_preset.id}'),
        primary: false,
        padding: EdgeInsets.fromLTRB(
          inset,
          tokens.spacing.gap,
          inset,
          tokens.spacing.page + bottomSafeInsetOf(context),
        ),
        children: <Widget>[
          Padding(
            padding: EdgeInsets.fromLTRB(0, 4, 0, tokens.spacing.gap),
            child: Text(
              title,
              key: const ValueKey<String>('tts-voice-editor-title'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
          ...children(context),
        ],
      );
    }
    return SettingsKitScaffold(
      title: title,
      leadingIcon: FushiIcons.voice,
      leadingTone: SettingsIconTone.purple,
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) => ListView(
            controller: controller,
            key: ValueKey<String>('tts-voice-editor-list-${_preset.id}'),
            padding: EdgeInsets.fromLTRB(
              inset,
              tokens.spacing.gap + MediaQuery.paddingOf(context).top,
              inset,
              tokens.spacing.page + bottomSafeInsetOf(context),
            ),
            children: children(context),
          ),
    );
  }

  /// GPT-SoVITS 声音指向本机时：已部署就显示本机服务状态，没部署就给一键部署入口。
  /// 局域网 / 远端地址、不支持一键部署的平台不显示。
  Widget? _localServiceRow() {
    if (_preset.providerId == IrodoriServerTtsDescriptor.providerId) {
      return _localIrodoriRow();
    }
    if (widget.services.voicevoxLocalFor(_preset.providerId)
        case final VoicevoxLocalEngine engine) {
      return _localVoicevoxRow(engine);
    }
    if (_preset.providerId != GptSovitsTtsDescriptor.providerId ||
        !_local.isSupported) {
      return null;
    }
    final String endpoint = _preset.param(
      GptSovitsTtsDescriptor.endpointKey,
      fallback: 'http://127.0.0.1:9880',
    );
    if (!ttsEndpointIsLoopback(endpoint)) return null;
    final bool installed = _local.isInstalled;
    final bool managed = gptSovitsEndpointIsManaged(
      endpoint,
      _local.settings.port,
    );
    if (installed && !managed) return null;
    final String subtitle = !installed
        ? t.audiobook_tts_local_editor_not_installed
        : switch (_local.server.phase) {
            GptSovitsServerPhase.running =>
              t.audiobook_tts_local_server_running(endpoint: _local.endpoint),
            GptSovitsServerPhase.starting =>
              t.audiobook_tts_local_server_starting,
            _ => t.audiobook_tts_local_server_stopped,
          };
    return KeyedSubtree(
      key: const ValueKey<String>('tts-voice-local-service'),
      child: AdaptiveSettingsRow(
        icon: installed ? FushiIcons.server : FushiIcons.download,
        showIcon: true,
        title: t.audiobook_tts_local_title,
        subtitle: subtitle,
        subtitleMaxLines: 3,
        onTap: widget.onOpenLocalDeploy,
      ),
    );
  }

  /// VOICEVOX / AivisSpeech 声音指向本机时的同一行：已部署显示服务状态，没部署给
  /// 一键部署入口。
  Widget? _localVoicevoxRow(VoicevoxLocalEngine engine) {
    if (!engine.isSupported) return null;
    final String endpoint = _preset.param(
      VoicevoxCompatibleTtsDescriptor.endpointKey,
      fallback: 'http://127.0.0.1:${engine.manifest.defaultPort}',
    );
    if (!ttsEndpointIsLoopback(endpoint)) return null;
    final bool installed = engine.isInstalled;
    final bool managed = localServiceEndpointIsManaged(
      endpoint,
      engine.settings.port,
    );
    if (installed && !managed) return null;
    final String name = voicevoxLocalEngineName(engine);
    final String subtitle = !installed
        ? t.audiobook_tts_voicevox_local_editor_not_installed(engine: name)
        : switch (engine.server.phase) {
            LocalServicePhase.running => t.audiobook_tts_local_server_running(
              endpoint: engine.endpoint,
            ),
            LocalServicePhase.starting => t.audiobook_tts_local_server_starting,
            _ => t.audiobook_tts_local_server_stopped,
          };
    return KeyedSubtree(
      key: const ValueKey<String>('tts-voice-local-voicevox'),
      child: AdaptiveSettingsRow(
        icon: installed ? FushiIcons.server : FushiIcons.download,
        showIcon: true,
        title: t.audiobook_tts_voicevox_local_title(engine: name),
        subtitle: subtitle,
        subtitleMaxLines: 3,
        onTap: widget.onOpenLocalDeploy,
      ),
    );
  }

  /// Irodori-TTS（官方服务）声音指向本机时的同一行：已部署显示服务状态，没部署给
  /// 一键部署入口。
  Widget? _localIrodoriRow() {
    if (!_localIrodori.isSupported) return null;
    final String endpoint = _preset.param(
      IrodoriServerTtsDescriptor.endpointKey,
      fallback: IrodoriServerTtsDescriptor.defaultEndpoint,
    );
    if (!ttsEndpointIsLoopback(endpoint)) return null;
    final bool installed = _localIrodori.isInstalled;
    final bool managed = localServiceEndpointIsManaged(
      endpoint,
      _localIrodori.settings.port,
    );
    if (installed && !managed) return null;
    final String subtitle = !installed
        ? t.audiobook_tts_irodori_local_editor_not_installed
        : switch (_localIrodori.server.phase) {
            LocalServicePhase.running => t.audiobook_tts_local_server_running(
              endpoint: _localIrodori.endpoint,
            ),
            LocalServicePhase.starting => t.audiobook_tts_local_server_starting,
            _ => t.audiobook_tts_local_server_stopped,
          };
    return KeyedSubtree(
      key: const ValueKey<String>('tts-voice-local-irodori'),
      child: AdaptiveSettingsRow(
        icon: installed ? FushiIcons.server : FushiIcons.download,
        showIcon: true,
        title: t.audiobook_tts_irodori_local_title,
        subtitle: subtitle,
        subtitleMaxLines: 3,
        onTap: widget.onOpenLocalDeploy,
      ),
    );
  }

  /// 并发请求数：默认用引擎的值，用户可按自己的服务端 / 显卡能力调高。
  Widget _concurrencyRow(TtsProviderDescriptor descriptor) {
    final int fallback = descriptor.capabilities.maxConcurrency;
    final bool custom = _preset.param(kTtsConcurrencyParam).trim().isNotEmpty;
    final int effective = ttsEffectiveConcurrency(descriptor, _preset);
    return KeyedSubtree(
      key: const ValueKey<String>('tts-voice-concurrency'),
      child: AdaptiveSettingsRow(
        title: t.audiobook_tts_concurrency,
        subtitle: t.audiobook_tts_concurrency_hint,
        subtitleMaxLines: 3,
        onTap: () => unawaited(_pickConcurrency(fallback)),
        trailing: Text(
          custom
              ? '$effective'
              : t.audiobook_tts_concurrency_default(n: fallback),
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: fushiNeutralSecondaryForeground(context),
          ),
        ),
      ),
    );
  }

  Future<void> _pickConcurrency(int fallback) async {
    final String current = _preset.param(kTtsConcurrencyParam).trim();
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.audiobook_tts_concurrency,
      message: t.audiobook_tts_concurrency_hint,
      selected: current,
      options: <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(
          value: '',
          label: t.audiobook_tts_concurrency_default(n: fallback),
        ),
        for (int n = 1; n <= kTtsMaxConcurrency; n++)
          FushiChoiceOption<String>(value: '$n', label: '$n'),
      ],
    );
    if (picked == null || !mounted) return;
    final Map<String, String> params = <String, String>{..._preset.params};
    if (picked.isEmpty) {
      params.remove(kTtsConcurrencyParam);
    } else {
      params[kTtsConcurrencyParam] = picked;
    }
    widget.onChanged(_preset.copyWith(params: params));
  }

  Widget _paramRow(
    TtsParamSpec spec,
    bool invalid,
    Widget Function(Widget child) field,
  ) {
    final String label = ttsParamLabel(spec.key);
    switch (spec.kind) {
      case TtsParamKind.choice:
        // 本机托管的服务说了算的参数：显示实际生效的值，不让改（改了也不起作用）。
        final String? managed = widget.descriptor?.managedParamValue(
          _preset,
          spec.key,
        );
        return KeyedSubtree(
          key: ValueKey<String>('tts-voice-param-${spec.key}'),
          child: AdaptiveSettingsRow(
            title: label,
            // 选择类参数没有输入框可挂说明：说明放副标题（声音类的副标题是当前值，
            // 说明在选择对话框里）。
            subtitle: managed == null
                ? ttsParamHint(_preset.providerId, spec.key)
                : t.audiobook_tts_param_irodori_model_version_managed,
            subtitleMaxLines: 3,
            onTap: managed == null ? () => unawaited(_pickChoice(spec)) : null,
            trailing: Text(
              ttsChoiceLabel(
                _preset.providerId,
                spec.key,
                managed ?? _preset.param(spec.key, fallback: spec.defaultValue),
              ),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: fushiNeutralSecondaryForeground(context),
              ),
            ),
          ),
        );
      case TtsParamKind.voice:
        final String id = _preset.param(spec.key, fallback: spec.defaultValue);
        final String name = _preset.param('${spec.key}$_kVoiceNameSuffix');
        return KeyedSubtree(
          key: ValueKey<String>('tts-voice-param-${spec.key}'),
          child: AdaptiveSettingsRow(
            title: label,
            subtitle: id.isEmpty
                ? (spec.required
                      ? t.audiobook_tts_voice_pick
                      : ttsParamEmptyLabel(spec.key))
                : (name.isEmpty || name == id ? id : '$name · $id'),
            subtitleMaxLines: 2,
            onTap: _fetchingVoices ? null : () => unawaited(_pickVoice(spec)),
            trailing: _fetchingVoices
                ? const SizedBox.square(
                    dimension: 18,
                    child: FushiCircularProgressIndicator(strokeWidth: 2),
                  )
                : FushiIcon(
                    FushiIcons.chevronRight,
                    size: 20,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
          ),
        );
      case TtsParamKind.url:
      case TtsParamKind.text:
      case TtsParamKind.secret:
      case TtsParamKind.multiline:
        return field(
          _textField(
            key: ValueKey<String>('tts-voice-param-${spec.key}'),
            label: label,
            controller: _controllerFor(spec),
            hintText: _canPickReferenceAudio(spec)
                ? t.audiobook_tts_param_ref_audio_local_hint
                : ttsParamHint(_preset.providerId, spec.key),
            errorText: invalid && _controllerFor(spec).text.isNotEmpty
                ? t.audiobook_tts_param_invalid
                : _localReferenceProblem(spec),
            obscureText: spec.kind == TtsParamKind.secret,
            multiline: spec.kind == TtsParamKind.multiline,
            keyboardType: switch (spec.kind) {
              TtsParamKind.url => TextInputType.url,
              TtsParamKind.multiline => TextInputType.multiline,
              _ => null,
            },
            suffixIcon: _canPickReferenceAudio(spec)
                ? FushiIconButton(
                    key: const ValueKey<String>('tts-voice-ref-audio-pick'),
                    icon: FushiIcons.folderOpen,
                    tooltip: t.audiobook_tts_param_ref_audio_pick,
                    onTap: () => unawaited(_pickReferenceAudio(spec)),
                  )
                : _isVoicepeakExecutable(spec)
                ? FushiIconButton(
                    key: const ValueKey<String>('tts-voice-executable-pick'),
                    icon: FushiIcons.folderOpen,
                    tooltip: t.audiobook_tts_param_executable_pick,
                    onTap: () => unawaited(_pickExecutable(spec)),
                  )
                : null,

            onChanged: (String v) => _setParam(spec, v.trim()),
          ),
        );
    }
  }

  bool _isVoicepeakExecutable(TtsParamSpec spec) =>
      _preset.providerId == VoicepeakTtsDescriptor.providerId &&
      spec.key == VoicepeakTtsDescriptor.executableKey;

  /// 参考音频行带「选择文件」：只在 GPT-SoVITS 服务就是本机时才有意义。
  bool _canPickReferenceAudio(TtsParamSpec spec) =>
      _preset.providerId == GptSovitsTtsDescriptor.providerId &&
      spec.key == GptSovitsTtsDescriptor.refAudioKey &&
      ttsEndpointIsLoopback(
        _preset.param(
          GptSovitsTtsDescriptor.endpointKey,
          fallback: 'http://127.0.0.1:9880',
        ),
      );

  Widget _textField({
    required Key key,
    required String label,
    required TextEditingController controller,
    required ValueChanged<String> onChanged,
    String? hintText,
    String? errorText,
    bool obscureText = false,
    bool multiline = false,
    TextInputType? keyboardType,
    Widget? suffixIcon,
  }) => FushiTextFormFieldControl(
    key: key,
    controller: controller,
    obscureText: obscureText,
    // 多行（请求模板 / 请求头）：至少 3 行，随内容长到 10 行后滚动。
    minLines: multiline ? 3 : null,
    maxLines: multiline ? 10 : 1,
    enableSuggestions: !obscureText,
    autocorrect: !obscureText,
    keyboardType: keyboardType,
    decoration: InputDecoration(
      labelText: label,
      helperText: hintText,
      helperMaxLines: 3,
      errorText: errorText,
      errorMaxLines: 3,
      suffixIcon: suffixIcon,
      border: const OutlineInputBorder(),
    ),
    onChanged: onChanged,
  );
}

// ── 「添加声音」流程的唯一实现 ──
// 朗读声音页的「添加声音」与制作侧（有声书制作台、漫画有声）各声音选择弹窗末尾的
// 「添加声音」都走这里，加完回填并选中新声音。放在本文件而不是单独成文件：它要打开
// 本机部署页（它们读 AppModel、在 lib/ 最大 import 环里），本页又要调它，单独成文件
// 只会多一个环内节点（import_cycle_guard_test，BUG-5593 合并时）。

/// 「添加声音」里「本机一键部署 GPT-SoVITS」那一项的值（其余项是
/// [TtsProviderCategory] / [VoicevoxLocalEngine]）。
const String _kAddLocalGptSovits = 'local_gpt_sovits';

/// 「添加声音」里「本机一键部署 Irodori-TTS」那一项的值。
const String _kAddLocalIrodori = 'local_irodori';

/// 声音选择弹窗末尾「添加声音」那一项的值（不会与预设 id 撞：预设 id 不含 NUL）。
const String kTtsVoicePickAddValue = '\u0000add_voice';

/// 声音大类的图标（声音列表行、「添加声音」选项共用）。
IconData ttsCategoryIcon(TtsProviderCategory c) => switch (c) {
  TtsProviderCategory.external => FushiIcons.devices,
  TtsProviderCategory.online => FushiIcons.cloud,
  TtsProviderCategory.system => FushiIcons.voice,
};

/// 打开本机部署页（GPT-SoVITS / [irodori] 时 Irodori-TTS / 给了 [voicevox] 时该
/// VOICEVOX 兼容引擎）；那边新建了声音时返回其 id（已落盘）。
Future<String?> openTtsLocalDeployPage(
  BuildContext context,
  TtsServices services, {
  bool irodori = false,
  VoicevoxLocalEngine? voicevox,
}) {
  if (voicevox != null) {
    return openVoicevoxLocalPage(context, services, voicevox);
  }
  return irodori
      ? openIrodoriLocalPage(context, services)
      : openGptSovitsLocalPage(context, services);
}

/// 按引擎默认参数新建一份声音并落盘（追加到清单末尾；原先没有使用中的声音时设为
/// 使用中），返回其 id。
Future<String> addTtsPresetFor(
  TtsPresetStore store,
  TtsProviderDescriptor descriptor,
) async {
  final TtsVoicePreset preset = TtsVoicePreset(
    id: newTtsPresetId(),
    providerId: descriptor.id,
    name: ttsProviderLabel(descriptor.id),
    params: ttsDefaultParams(descriptor),
  );
  final String? active = store.activePreset()?.id;
  await store.savePresets(<TtsVoicePreset>[...store.loadPresets(), preset]);
  if (active == null) await store.setFallbackPresetId(preset.id);
  return preset.id;
}

/// 「添加声音」：只按大类选（外部服务 / 在线服务 / 系统语音），另加本机一键部署；
/// 具体是哪个引擎在编辑页的「服务类型」里选，默认取该类第一个。新声音落盘后返回
/// 其 id；取消返回 null。
///
/// 直接读写预设仓：调用方手里若有防抖中的清单编辑，调用前先落盘、回来后重读。
Future<String?> runTtsVoiceAddFlow(
  BuildContext context,
  TtsServices services,
) async {
  // 与进朗读声音页同一前提：从没存过清单时先放进内置声音，免得新声音把它挤掉。
  await services.seedBuiltinVoiceIfUnset();
  if (!context.mounted) return null;
  final TtsProviderRegistry registry = services.registry;
  final List<TtsProviderCategory> categories = <TtsProviderCategory>[
    for (final TtsProviderCategory c in TtsProviderCategory.values)
      if (registry.available.any((TtsProviderDescriptor d) => d.category == c))
        c,
  ];
  final Object? choice = await showFushiChoiceDialog<Object>(
    context: context,
    title: t.audiobook_tts_voice_add_title,
    icon: FushiIcons.voice,
    options: <FushiChoiceOption<Object>>[
      // 自己没有服务的用户最该走的一条：放最前。
      if (services.localGptSovits.isSupported)
        FushiChoiceOption<Object>(
          value: _kAddLocalGptSovits,
          label: t.audiobook_tts_local_add,
          subtitle: t.audiobook_tts_local_add_hint,
          icon: FushiIcons.download,
        ),
      if (services.localIrodori.isSupported)
        FushiChoiceOption<Object>(
          value: _kAddLocalIrodori,
          label: t.audiobook_tts_irodori_local_add,
          subtitle: t.audiobook_tts_irodori_local_add_hint,
          icon: FushiIcons.download,
        ),
      for (final VoicevoxLocalEngine engine in <VoicevoxLocalEngine>[
        services.localVoicevox,
        services.localAivisSpeech,
      ])
        if (engine.isSupported)
          FushiChoiceOption<Object>(
            value: engine,
            label: t.audiobook_tts_voicevox_local_add(
              engine: voicevoxLocalEngineName(engine),
            ),
            subtitle: voicevoxLocalAddHint(engine),
            icon: FushiIcons.download,
          ),
      for (final TtsProviderCategory c in categories)
        FushiChoiceOption<Object>(
          value: c,
          label: ttsCategoryLabel(c),
          subtitle: ttsCategoryHint(c),
          icon: ttsCategoryIcon(c),
        ),
    ],
  );
  if (choice == null || !context.mounted) return null;
  if (choice == _kAddLocalGptSovits) {
    return openTtsLocalDeployPage(context, services);
  }
  if (choice == _kAddLocalIrodori) {
    return openTtsLocalDeployPage(context, services, irodori: true);
  }
  if (choice is VoicevoxLocalEngine) {
    return openTtsLocalDeployPage(context, services, voicevox: choice);
  }
  final TtsProviderCategory picked = choice as TtsProviderCategory;
  return addTtsPresetFor(
    services.store,
    registry.available.firstWhere(
      (TtsProviderDescriptor d) => d.category == picked,
    ),
  );
}

/// 声音选择弹窗里的「添加声音」：走 [runTtsVoiceAddFlow]；新声音还用不了（按大类
/// 新建的多半要填服务地址 / 密钥）时直接打开朗读声音页定位到它。返回新声音 id；
/// 取消返回 null。调用方回来后重读自己的声音清单（用户可能在声音页里又删掉它）。
Future<String?> addTtsVoiceFromPicker(
  BuildContext context,
  TtsServices services,
) async {
  final String? id = await runTtsVoiceAddFlow(context, services);
  if (id == null || !context.mounted) return id;
  final TtsVoicePreset? preset = services.store
      .loadPresets()
      .where((TtsVoicePreset p) => p.id == id)
      .firstOrNull;
  final TtsProviderDescriptor? descriptor = preset == null
      ? null
      : services.registry[preset.providerId];
  final bool usable =
      preset != null &&
      descriptor != null &&
      descriptor.isAvailable &&
      descriptor.validate(preset).isEmpty;
  if (!usable) {
    await openTtsVoiceSettingsPage(context, services, openPresetId: id);
  }
  return id;
}

/// 选声音的单选弹窗：[options] 之后固定接一项「添加声音」，选它就跑 [onAdd]
/// 并把新声音当作选中项返回（只有一个声音时也能从这里加第二个）。返回 null = 取消。
/// [workTitles] 是当前作品的系列名 / 书名，同名的声音分组排最前。
Future<String?> showTtsVoicePickDialog({
  required BuildContext context,
  required String title,
  required List<FushiChoiceOption<String>> options,
  required Future<String?> Function() onAdd,
  TtsPreviewSource? previewSource,
  String? selected,
  String? message,
  Iterable<String?> workTitles = const <String?>[],
}) async {
  final TtsVoicePreview preview = TtsVoicePreview();
  final String? picked = await showFushiChoiceDialog<String>(
    context: context,
    title: title,
    icon: FushiIcons.voice,
    trailingBuilder: previewSource == null
        ? null
        : ttsPresetPreviewBuilder(preview, previewSource),
    message: message,
    selected: selected,
    search: ttsVoiceChoiceSearch(),
    groups: ttsVoiceChoiceGroups(workTitles),
    options: <FushiChoiceOption<String>>[
      ...options,
      FushiChoiceOption<String>(
        value: kTtsVoicePickAddValue,
        label: t.audiobook_tts_voice_add,
        icon: FushiIcons.add,
        pinned: true,
      ),
    ],
  ).whenComplete(preview.dispose);
  if (picked != kTtsVoicePickAddValue) return picked;
  if (!context.mounted) return null;
  return onAdd();
}
