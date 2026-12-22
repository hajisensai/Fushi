import 'package:material_ui/material_ui.dart' show BuildContext;

import 'package:fushi/src/asr_host/asr_host.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/creator/mining_tts_fallback_picker.dart';
import 'package:fushi/src/media/audiobook/asr_models_settings_section.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/local/gpt_sovits_local_engine.dart';
import 'package:fushi_engine/tts/local/irodori_local_engine.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi/src/media/audiobook/tts/gpt_sovits_local_page.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_local_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_text_rules_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi/src/media/manga/manga_ocr_models_storage_section.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_settings.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema_manga_ocr.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/fushi_localisations.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart'
    show contentLanguageLabelOf;
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiChoiceOption, showFushiChoiceDialog;
import 'package:fushi/src/utils/misc/playback_speed.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 「本机模型」一级设置分类：在这台设备上跑的模型（OCR、语音识别、语音合成）与它们
/// 的模型文件。云端大模型提供商是独立的「AI」分类，不在这里——它按 AI 模块门控，
/// 而这里各栏是设备级资源，不属任何模块。
///
/// 外层每类只有一行摘要，默认值够用的用户不必点进去；想单独配的进子页。持久化键与
/// 搜索锚点 id 一律沿用。
///
/// **必须零参、返回纯字面量树**（schema 按 locale 缓存，见 `settings_schema.dart`）。
SettingsDestination buildModelsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.models,
    title: t.settings_destination_models,
    summary: t.settings_destination_models_summary,
    icon: FushiIcons.modelTraining,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'models.section.kinds',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'models.ocr',
            title: 'OCR',
            subtitle: t.models_ocr_summary,
            icon: FushiIcons.ocr,
            child: () => buildOcrSettingsPage(SettingsDestinationId.models),
          ),
          SettingsNavigationItem(
            // 搜索锚点沿用存储页时代的 id（深链 / 搜索历史仍指向它）。
            id: 'listening.asr_models',
            title: t.asr_models_section,
            subtitle: t.asr_models_section_summary,
            icon: FushiIcons.voice,
            visible: (_) => isAsrSupported,
            child: _buildAsrModelsDestination,
          ),
          // 视频日语字幕（分段方式 / MOSS）：语音转录子页是模型管理正文独占的页，
          // 不挂 schema 分组，所以单独一行。
          videoSubtitleModelsNavigationItem(),
          SettingsNavigationItem(
            id: 'models.tts',
            title: t.models_tts_title,
            subtitle: t.models_tts_summary,
            icon: FushiIcons.volumeUp,
            child: _buildTtsDestination,
          ),
        ],
      ),
      SettingsSection(
        id: 'models.section.files',
        title: t.models_section_files,
        visible: (_) => _isMangaOcrLocalSupported,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'storage.ocr_models',
            title: t.manga_ocr_local_model,
            subtitle: t.settings_models_ocr_models_hint,
            icon: FushiIcons.ocr,
            visible: (_) => _isMangaOcrLocalSupported,
            child: _buildMangaOcrModelsDestination,
          ),
        ],
      ),
    ],
  );
}

/// ASR 模型的选择与下载（全局资源，不受听书模块门控）。
SettingsDestination _buildAsrModelsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.models,
    visible: (_) => isAsrSupported,
    title: t.asr_models_section,
    icon: FushiIcons.voice,
    sections: const <SettingsSection>[],
    body: (SettingsContext _) =>
        AsrModelsSettingsSection(service: createAsrTranscriptionService()),
  );
}

/// 本机能不能跑本地 ONNX OCR（ORT native 可用性，BUG-1780）。
bool get _isMangaOcrLocalSupported =>
    createMangaOcrService().isSupportedPlatform;

/// 每个本机 OCR 模型的下载 / 删除（OCR 子页里只管「用哪个」）。
SettingsDestination _buildMangaOcrModelsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.models,
    visible: (_) => _isMangaOcrLocalSupported,
    title: t.manga_ocr_local_model,
    icon: FushiIcons.ocr,
    sections: const <SettingsSection>[],
    body: (SettingsContext _) => MangaOcrModelsStorageSection(
      serviceFor: (model) => createMangaOcrService(localModel: model),
    ),
  );
}

/// 本机能不能一键部署 GPT-SoVITS（官方免安装整合包只有 Windows）。
bool _isLocalTtsSupported(SettingsContext _) =>
    GptSovitsLocalEngine.platformSupported;

/// 本机 GPT-SoVITS 的一句话状态（运行期状态只能走 subtitleBuilder）。只读已建好的
/// [TtsServices]：全局资源行求值时不为了一行副标题去碰偏好仓（搜索扁平化也会求值
/// 副标题）；还没建过就回落静态说明。
String? _localTtsStatus(SettingsContext _) {
  final GptSovitsLocalEngine? engine = TtsServices.existing?.localGptSovits;
  if (engine == null) return null;
  if (!engine.isInstalled) return t.audiobook_tts_local_status_not_installed;
  if (engine.server.isRunning) {
    return t.audiobook_tts_local_server_running(endpoint: engine.endpoint);
  }
  return t.audiobook_tts_local_status_installed;
}

/// 「本机 GPT-SoVITS」入口（语音合成子页）。在那边新建了
/// 声音就直接带到朗读声音页去选参考音频、试听。
SettingsActionItem _localGptSovitsItem({
  required String id,
  required String title,
}) => SettingsActionItem(
  id: id,
  title: title,
  subtitle: t.audiobook_tts_local_add_hint,
  subtitleBuilder: _localTtsStatus,
  icon: FushiIcons.download,
  visible: _isLocalTtsSupported,
  cli: const SettingsCliAction.unsupported(
    '本机 GPT-SoVITS 用 fushi_cli models download / link / rm gpt-sovits 部署，'
    'models start / stop gpt-sovits 起停服务，voice add gpt_sovits 建声音',
  ),
  onTap: (SettingsContext settingsContext) async {
    final TtsServices tts = TtsServices.of(settingsContext.appModel.prefsRepo);
    final BuildContext context = settingsContext.context;
    final String? created = await openGptSovitsLocalPage(context, tts);
    if (created != null && context.mounted) {
      await openTtsVoiceSettingsPage(context, tts, openPresetId: created);
    }
    settingsContext.refresh();
  },
);

/// 本机能不能一键部署官方 Irodori-TTS-Server（桌面三端，uv 有发行包的架构）。
bool _isLocalIrodoriSupported(SettingsContext _) =>
    IrodoriLocalEngine.platformSupported;

/// 本机 Irodori-TTS 的一句话状态（同 [_localTtsStatus]，只读已建好的服务对象）。
String? _localIrodoriStatus(SettingsContext _) {
  final IrodoriLocalEngine? engine = TtsServices.existing?.localIrodori;
  if (engine == null) return null;
  if (!engine.isInstalled) return t.audiobook_tts_local_status_not_installed;
  if (engine.server.isRunning) {
    return t.audiobook_tts_local_server_running(endpoint: engine.endpoint);
  }
  return t.audiobook_tts_local_status_installed;
}

/// 「本机 Irodori-TTS」入口（语音合成子页）。
SettingsActionItem _localIrodoriItem({
  required String id,
  required String title,
}) => SettingsActionItem(
  id: id,
  title: title,
  subtitle: t.audiobook_tts_irodori_local_add_hint,
  subtitleBuilder: _localIrodoriStatus,
  icon: FushiIcons.download,
  visible: _isLocalIrodoriSupported,
  cli: const SettingsCliAction.unsupported(
    '本机 Irodori-TTS 用 fushi_cli models download / rm irodori 部署，'
    'models start / stop irodori 起停服务，voice add irodori_server 建声音',
  ),
  onTap: (SettingsContext settingsContext) async {
    final TtsServices tts = TtsServices.of(settingsContext.appModel.prefsRepo);
    final BuildContext context = settingsContext.context;
    final String? created = await openIrodoriLocalPage(context, tts);
    if (created != null && context.mounted) {
      await openTtsVoiceSettingsPage(context, tts, openPresetId: created);
    }
    settingsContext.refresh();
  },
);

/// 语音合成：朗读声音（GPT-SoVITS / 在线 / 系统，含本机一键部署）。制卡发音兜底
/// 只服务制卡，见 [buildMiningTtsFallbackSection]（挂在「制卡」页）。
SettingsDestination _buildTtsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.models,
    title: t.models_tts_title,
    icon: FushiIcons.volumeUp,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'models.section.tts_voices',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          // 与「阅读 › 有声书」里的同一个入口（那里受听书模块门控，这里不受）。
          SettingsActionItem(
            id: 'models.tts_voices',
            title: t.audiobook_tts_voice_settings,
            subtitle: t.audiobook_tts_voice_settings_hint,
            icon: FushiIcons.voice,
            cli: const SettingsCliAction.unsupported(
              '朗读声音的增删改与设默认用 fushi_cli voice ls/add/set/use/rm',
            ),
            onTap: (SettingsContext settingsContext) async {
              await openTtsVoiceSettingsPage(
                settingsContext.context,
                TtsServices.of(settingsContext.appModel.prefsRepo),
              );
              settingsContext.refresh();
            },
          ),
          _localGptSovitsItem(
            id: 'models.tts_local_gpt_sovits',
            title: t.audiobook_tts_local_title,
          ),
          _localIrodoriItem(
            id: 'models.tts_local_irodori',
            title: t.audiobook_tts_irodori_local_title,
          ),
        ],
      ),
      // 文本处理：与「制作有声书」页同一份规则（TtsServices.textRules），两边都是
      // 它的视图。
      SettingsSection(
        id: 'models.section.tts_text_rules',
        title: t.tts_text_rules_section,
        footer: t.tts_text_rules_section_footer,
        items: <SettingsItem>[
          for (final TtsTextRuleKind kind in TtsTextRuleKind.values)
            _ttsTextRulesItem(kind),
        ],
      ),
    ],
  );
}

/// 「文本处理」里一类规则的入口。副标题只读已建好的 [TtsServices]（同
/// [_localTtsStatus] 的纪律）；还没建过就显示静态说明，点开后建好。
SettingsActionItem _ttsTextRulesItem(TtsTextRuleKind kind) =>
    SettingsActionItem(
      id: switch (kind) {
        TtsTextRuleKind.pronunciation => 'models.tts_pronunciation',
        TtsTextRuleKind.preSynthesis => 'models.tts_pre_synthesis',
        TtsTextRuleKind.postRecognition => 'models.tts_post_recognition',
      },
      title: ttsTextRuleKindTitle(kind),
      subtitle: ttsTextRuleKindHint(kind),
      icon: ttsTextRuleKindIcon(kind),
      subtitleBuilder: (SettingsContext _) {
        final TtsTextRulesStore? store = TtsServices.existing?.textRules;
        return store == null
            ? null
            : ttsTextRulesSummary(kind, store.load(kind));
      },
      cli: const SettingsCliAction.unsupported('TTS 文本处理规则只在 app 里编辑'),
      onTap: (SettingsContext settingsContext) async {
        await openTtsTextRulesPage(
          settingsContext.context,
          TtsServices.of(settingsContext.appModel.prefsRepo).textRules,
          kind,
        );
        settingsContext.refresh();
      },
    );

/// 「发音兜底」分组：单词音频在本地与在线来源都找不到时，用哪个声音、多快的倍速
/// 合成。用途只有制卡，所以挂在「制卡」页；项留在本文件，因为它们依赖这里的 TTS
/// 服务与私有 helper。分组 id 沿用，搜索锚点不变。
SettingsSection buildMiningTtsFallbackSection() => SettingsSection(
  id: 'models.section.tts',
  title: t.models_tts_card_fallback_section,
  footer: t.models_tts_usage,
  items: <SettingsItem>[
    _miningTtsFallbackVoiceItem(),
    _languageVoicesItem(),
    _ttsFallbackSpeedItem(),
  ],
);

/// 「例句声音」分组：制卡时给没有原声的例句生成音频、朗读卡上例句用的声音，与词语的声音分开
/// 记。取用顺序与失败处理写在脚注里。
SettingsSection buildSentenceTtsSection() => SettingsSection(
  id: 'models.section.tts_sentence',
  title: t.models_tts_sentence_section,
  footer: t.models_tts_sentence_usage,
  items: <SettingsItem>[
    _sentenceVoiceItem(),
    _languageVoicesItem(use: TtsVoiceUse.sentence),
  ],
);

/// TTS 兜底发音的倍速：查词 ♪ / 自动发音与制卡单词音频一律生效（倍速是 TTS 声音
/// 本身的属性，不受有声书「句子音频跟随播放倍速」开关影响）。0.25×–3.0×，0.05× 一档。
SettingsSliderItem _ttsFallbackSpeedItem() => SettingsSliderItem(
  id: 'models.tts_fallback_speed',
  title: t.models_tts_fallback_speed,
  subtitle: t.models_tts_fallback_speed_hint,
  icon: FushiIcons.speed,
  min: kTtsFallbackSpeedMin,
  max: kTtsFallbackSpeedMax,
  divisions: kPlaybackSpeedDivisions,
  step: kPlaybackSpeedStep,
  defaultValue: 1.0,
  titleReadout: true,
  commitOnRelease: true,
  label: (double v) => '${v.toStringAsFixed(2)}x',
  value: (SettingsContext c) => ttsFallbackSpeedOf(c.appModel.prefsRepo),
  onChanged: (SettingsContext c, double v) async {
    await setTtsFallbackSpeed(c.appModel.prefsRepo, snapPlaybackSpeed(v));
    c.refresh();
  },
);

/// 「制卡发音兜底」的声音选择（单词音频；例句另选，见 [buildSentenceTtsSection]）。
/// 偏好设备本地（可能指向本机声音预设），按配置记、切配置自动换（只在本机），见
/// [kMiningTtsFallbackVoicePref] 与 `ProfileRepository.perProfileDeviceLocalPrefs`。
SettingsActionItem _miningTtsFallbackVoiceItem() => SettingsActionItem(
  id: 'models.tts_fallback_voice',
  title: t.models_tts_fallback_voice,
  subtitle: t.models_tts_fallback_voice_hint,
  icon: FushiIcons.volumeUp,
  // 选的是什么存在偏好里（[SettingsContext.prefs]，与本页其它行同一入口），没设过按
  // 查词语言取查词的出厂值（英语 = 系统语音）——全新安装里用户第一次打开这页就该看到
  // 生效值，不能等 [TtsServices] 建好（查词走系统语音兜底时并不会建它，BUG-6179）。
  // 只有「朗读声音预设」要从 [TtsServices] 的预设库取名字：服务还没建时这一种回落
  // 静态说明，点开选择器会建好它，返回后即显示。
  subtitleBuilder: (SettingsContext c) {
    final PreferencesRepository prefs = c.prefs;
    final TtsServices? tts = TtsServices.existing;
    if (tts == null &&
        ttsFallbackVoiceOverrideOf(prefs, contentLanguage: null)?.kind ==
            MiningTtsFallbackKind.preset) {
      return null;
    }
    return ttsFallbackVoiceSettingSummary(
      prefs: prefs,
      lookupLanguage: prefs.lookupLanguage,
      presets: tts?.store.loadPresets() ?? const <TtsVoicePreset>[],
      descriptorOf: (String id) => tts?.registry[id],
      systemEngineName: systemTtsEngineName(),
    );
  },
  cli: SettingsCliAction(
    params: const <SettingsCliParam>[
      SettingsCliParam(
        'value',
        help:
            'system（系统语音，默认）| none（不使用 TTS 兜底）| 朗读声音预设 id'
            '（fushi_cli voice ls 查）；不给 = 只读当前值',
        required: false,
      ),
    ],
    run: (SettingsContext c, Map<String, String> args) async {
      final String? raw = args['value']?.trim();
      if (raw != null && raw.isNotEmpty) {
        await setMiningTtsFallbackVoice(
          c.prefs,
          _cliFallbackVoice(c.prefs, raw),
        );
      }
      return <String, Object?>{
        'value': miningTtsFallbackVoiceOf(c.prefs, contentLanguage: null).wire,
      };
    },
  ),
  onTap: (SettingsContext settingsContext) async {
    final PrefStore prefs = settingsContext.appModel.prefsRepo;
    final MiningTtsFallbackVoice? picked =
        await showMiningTtsFallbackVoicePicker(
          settingsContext.context,
          TtsServices.of(prefs),
          current: miningTtsFallbackVoiceOf(prefs, contentLanguage: null),
        );
    if (picked != null) await setMiningTtsFallbackVoice(prefs, picked);
    settingsContext.refresh();
  },
);

SettingsActionItem _sentenceVoiceItem() => SettingsActionItem(
  id: 'models.tts_sentence_voice',
  title: t.models_tts_sentence_voice,
  subtitle: t.models_tts_sentence_voice_hint,
  icon: FushiIcons.volumeUp,
  // 预设名要从 [TtsServices] 取：服务还没建时回落静态说明（同「兜底声音」一行）。
  subtitleBuilder: (SettingsContext c) {
    final MiningTtsFallbackVoice voice = miningSentenceTtsVoiceOf(
      c.prefs,
      contentLanguage: null,
    );
    final TtsServices? tts = TtsServices.existing;
    if (tts == null && voice.kind == MiningTtsFallbackKind.preset) return null;
    return miningTtsFallbackSummary(
      use: TtsVoiceUse.sentence,
      choice: voice,
      presets: tts?.store.loadPresets() ?? const <TtsVoicePreset>[],
      descriptorOf: (String id) => tts?.registry[id],
      systemEngineName: systemTtsEngineName(),
    );
  },
  cli: SettingsCliAction(
    params: const <SettingsCliParam>[
      SettingsCliParam(
        'value',
        help:
            'none（不自动生成例句音频，默认）| system（系统语音）| 朗读声音预设 id'
            '（fushi_cli voice ls 查）；不给 = 只读当前值',
        required: false,
      ),
    ],
    run: (SettingsContext c, Map<String, String> args) async {
      final String? raw = args['value']?.trim();
      if (raw != null && raw.isNotEmpty) {
        await setMiningTtsFallbackVoice(
          c.prefs,
          _cliFallbackVoice(c.prefs, raw),
          use: TtsVoiceUse.sentence,
        );
      }
      return <String, Object?>{
        'value': miningSentenceTtsVoiceOf(c.prefs, contentLanguage: null).wire,
      };
    },
  ),
  onTap: (SettingsContext c) async {
    final PreferencesRepository prefs = c.prefs;
    final MiningTtsFallbackVoice? picked =
        await showMiningTtsFallbackVoicePicker(
          c.context,
          TtsServices.of(prefs),
          use: TtsVoiceUse.sentence,
          current: miningSentenceTtsVoiceOf(prefs, contentLanguage: null),
        );
    if (picked != null) {
      await setMiningTtsFallbackVoice(prefs, picked, use: TtsVoiceUse.sentence);
    }
    c.refresh();
  },
);

/// 只接受本机已有预设的 ID。CLI 应答只用声音 wire，不能序列化含密钥的预设。
MiningTtsFallbackVoice _cliFallbackVoice(PrefStore prefs, String raw) {
  if (raw == MiningTtsFallbackVoice.systemWire) {
    return const MiningTtsFallbackVoice.system();
  }
  if (raw == MiningTtsFallbackVoice.noneWire) {
    return const MiningTtsFallbackVoice.none();
  }
  final String id = raw.startsWith(MiningTtsFallbackVoice.presetPrefix)
      ? raw.substring(MiningTtsFallbackVoice.presetPrefix.length)
      : raw;
  if (id.isEmpty ||
      !TtsPresetStore(
        prefs,
      ).loadPresets().any((TtsVoicePreset p) => p.id == id)) {
    throw ArgumentError('没有这个本机朗读声音预设');
  }
  return MiningTtsFallbackVoice.preset(id);
}

/// 按内容语言指定声音；[use] 决定改的是词语还是例句那一份。
SettingsActionItem _languageVoicesItem({
  TtsVoiceUse use = TtsVoiceUse.word,
}) => SettingsActionItem(
  id: switch (use) {
    TtsVoiceUse.word => 'models.tts_fallback_languages',
    TtsVoiceUse.sentence => 'models.tts_sentence_languages',
  },
  title: _languageVoicesTitle(use),
  subtitle: t.models_tts_fallback_languages_hint,
  cli: SettingsCliAction(
    params: const <SettingsCliParam>[
      SettingsCliParam('language', help: '内容语言标签，如 en-US、ja；同一主语言共用声音'),
      SettingsCliParam(
        'value',
        required: false,
        help:
            'system | none | 本机朗读声音预设 ID（可加 preset: 前缀）| inherit（清除该语言设置）；省略只读',
      ),
    ],
    run: (SettingsContext c, Map<String, String> args) async {
      final String? language = ttsFallbackLanguageKey(args['language']);
      if (language == null) throw ArgumentError('请指定有效的内容语言');
      final PreferencesRepository prefs = c.prefs;
      final String? raw = args['value']?.trim();
      if (raw != null) {
        await setTtsLanguageVoice(
          prefs,
          language,
          raw == 'inherit' ? null : _cliFallbackVoice(prefs, raw),
          use: use,
        );
      }
      return <String, Object?>{
        'language': language,
        'value':
            ttsLanguageVoices(prefs, use: use)[language]?.wire ?? 'inherit',
        if (use == TtsVoiceUse.word)
          'lookup': effectiveLookupTtsFallbackVoice(
            prefs,
            lookupLanguage: language,
          ).wire,
        'mining': _miningVoiceOf(prefs, use, contentLanguage: language).wire,
      };
    },
  ),
  icon: FushiIcons.voice,
  onTap: (SettingsContext c) async {
    final PreferencesRepository prefs = c.prefs;
    final TtsServices services = TtsServices.of(prefs);
    final Map<String, MiningTtsFallbackVoice> choices = ttsLanguageVoices(
      prefs,
      use: use,
    );
    final String? current = ttsFallbackLanguageKey(prefs.lookupLanguage);
    final Set<String> tags = <String>{
      ?current,
      ...choices.keys,
      'ja',
      'en',
      'zh',
      'ko',
      for (final String locale in FushiLocalisations.localeNames.keys)
        ?ttsFallbackLanguageKey(locale),
    };
    final List<TtsVoicePreset> presets = services.store.loadPresets();
    final String? tag = await showFushiChoiceDialog<String>(
      context: c.context,
      title: _languageVoicesTitle(use),
      icon: FushiIcons.voice,
      selected: current ?? '',
      options: <FushiChoiceOption<String>>[
        for (final String key in tags)
          FushiChoiceOption<String>(
            value: key,
            label: contentLanguageLabelOf(key),
            subtitle: choices[key] == null
                ? t.models_tts_fallback_inherit
                : miningTtsFallbackSummary(
                    use: use,
                    choice: choices[key]!,
                    presets: presets,
                    descriptorOf: (String id) => services.registry[id],
                    systemEngineName: systemTtsEngineName(),
                  ),
          ),
      ],
    );
    if (tag == null || !c.context.mounted) return;
    final MiningTtsFallbackVoice? picked =
        await showMiningTtsFallbackVoicePicker(
          c.context,
          services,
          use: use,
          languageLabel: contentLanguageLabelOf(tag),
          inheritsGeneral: !choices.containsKey(tag),
          current:
              choices[tag] ?? _miningVoiceOf(prefs, use, contentLanguage: null),
          onInherit: () => setTtsLanguageVoice(prefs, tag, null, use: use),
        );
    if (picked != null) {
      await setTtsLanguageVoice(prefs, tag, picked, use: use);
    }
    c.refresh();
  },
);

String _languageVoicesTitle(TtsVoiceUse use) => switch (use) {
  TtsVoiceUse.word => t.models_tts_fallback_languages,
  TtsVoiceUse.sentence => t.models_tts_sentence_languages,
};

/// 制卡时 [use] 那一份实际生效的声音。
MiningTtsFallbackVoice _miningVoiceOf(
  PrefStore prefs,
  TtsVoiceUse use, {
  required String? contentLanguage,
}) => switch (use) {
  TtsVoiceUse.word => miningTtsFallbackVoiceOf(
    prefs,
    contentLanguage: contentLanguage,
  ),
  TtsVoiceUse.sentence => miningSentenceTtsVoiceOf(
    prefs,
    contentLanguage: contentLanguage,
  ),
};
