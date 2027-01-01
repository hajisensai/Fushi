import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_handlebar_picker.dart';
import 'package:fushi/src/anki/mining_media_quality_labels.dart'
    show
        miningAudioFormatLabel,
        miningAudioFormatSelectable,
        miningAudioFormatSubtitle,
        miningAudioQualityTierDetail,
        miningAudioQualityTierNames,
        miningClipFormatLabel,
        miningImageQualityTierDetail,
        miningImageQualityTierNames,
        sentenceAudioEncoderProbeListenable;
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart'
    show kMiningHeadPadMs, kMiningPadMaxMs, kMiningTailPadMs;
import 'package:fushi/src/mining/gal_mining_settings.dart'
    show
        GalMiningAudioMode,
        kGalMiningAudioSecondsDefault,
        kGalMiningAudioSecondsMax,
        kGalMiningAudioSecondsMin;
import 'package:fushi/src/mining/gal_mining_settings_text.dart'
    show galMiningAudioModeLabel;
import 'package:fushi/src/mining/sentence_audio_source_text.dart'
    show sentenceAudioSourceLabel, sentenceAudioSourceSettingChoices;
import 'package:fushi/src/mining/untimed_sentence_audio.dart'
    show
        UntimedSentenceAudioMode,
        kUntimedSentenceAudioWindowDefaultMs,
        kUntimedSentenceAudioWindowMaxMs,
        kUntimedSentenceAudioWindowMinMs,
        kUntimedSentenceAudioWindowStepMs;
import 'package:fushi/src/mining/video_online_mining_mode.dart'
    show VideoOnlineMiningMode;
import 'package:fushi/src/models/app_model.dart'
    show dictionaryRepositoryProvider;
import 'package:fushi/src/models/dictionary_repository.dart'
    show DictionaryRepository;
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/sync/mine_to_server_gate.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_anki/fushi_anki.dart' show AnkiRepository;
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show
        MiningAnimatedFormat,
        MiningClipFormat,
        MiningStillFormat,
        VideoMiningImageMode;
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:fushi_engine/mining/sentence_audio_source.dart'
    show SentenceAudioSourcePick;
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show AsyncValueX, WidgetRef;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/anki/sync_client/anki_sync_host.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/ankidroid_app_cli.dart';
import 'package:fushi/src/anki/card_type_note_type.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi_anki/fushi_anki.dart' show CardType;
import 'package:fushi/src/anki/ankimobile_mined_ledger.dart'
    show ankiMobileLedgerIsDuplicateSource;
import 'package:fushi/src/pages/implementations/anki_settings_page.dart';
import 'package:fushi/src/mining/popup_mining_scheme_summary.dart'
    show resolvePopupMiningSchemeDecks;
import 'package:fushi/src/models/popup_header_buttons.dart'
    show PopupHeaderButtonsConfig;
import 'package:fushi/src/settings/popup_header_buttons_cli.dart';
import 'package:fushi/src/settings/popup_header_buttons_list.dart';
import 'package:fushi/src/settings/settings_schema_models.dart'
    show buildMiningTtsFallbackSection, buildSentenceTtsSection;
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show buildMineToServerItems;
import 'package:fushi/src/srs/srs_providers.dart'
    show
        SrsMiningChoices,
        ensureSrsMiningTargetReadable,
        miningDestinationProvider,
        srsMiningChoicesProvider;
import 'package:fushi_engine/mining/mining_destination.dart';

SettingsDestination buildCardCreationDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.cardCreation,
    title: t.settings_destination_card_creation,
    summary: t.settings_card_creation_summary,
    icon: FushiIcons.ankiCard,
    body: (_) => const AnkiSettingsBody(),
    bodyBeforeSections: true,
    // 层级：正文是「卡片去向」的目标切换条（+ Fushi 复习分组），紧接着的无标题分组
    // 补上「交给互联服务端」——同是「卡片落到哪里」的选择，所以挨着目标切换条、
    // 共用正文那个「卡片去向」标题；然后是
    // 当前目标的配置（「Anki」分组与「发送与待发卡片」），再是两种目标都生效的
    // 「卡片内容」「制卡提示」「默认标签」「卡片媒体」，最后是只在找不到单词音频时
    // 才用上的「发音兜底」。
    sections: <SettingsSection>[
      // 「交给互联服务端」与目标切换条同属卡片去向；项自己的 visible 管配对状态。
      SettingsSection(
        id: 'card_creation.section.destination',
        items: <SettingsItem>[
          ...buildMineToServerItems(),
          // 复习自己的自动重排（与 Anki 的开关互相独立），紧跟正文里的「Fushi 复习」分组。
          SettingsSwitchItem(
            id: 'card_creation.srs.auto_reposition',
            title: t.srs_auto_reposition_title,
            subtitle: t.srs_auto_reposition_hint,
            defaultValue: false,
            visible: _toReview,
            value: (SettingsContext c) => c.prefs.srsAutoReposition,
            onChanged: (SettingsContext c, bool value) =>
                c.prefs.setSrsAutoReposition(value: value),
          ),
        ],
      ),
      // 「Anki」分组：全部 Anki 专属设置，只在目标为 Anki 时出现（目标切换在正文顶部
      // 的分段条里；发往 Fushi 复习时非空的待发队列在「Fushi 复习」分组末尾）。
      _ankiSection(),
      _ankiDeliverySection(),
      SettingsSection(
        id: 'card_creation.content',
        title: t.card_creation_section_content,
        items: <SettingsItem>[
          // 卡型是 schema 声明项（设置页 / 搜索 / fushi_cli config / 伴屏都从它派生），
          // 不走正文行逃生口。
          cardCreationCardTypeItem(),
          _rowsItem(
            'card_creation.content.rows',
            (_) => const <AnkiSectionRow>[
              AnkiSectionRow.allowDuplicates,
              AnkiSectionRow.overwriteScope,
              AnkiSectionRow.compactGlossaries,
              // 制卡位置写进 MiscInfo（反馈 MhQHXQI-sB），是卡片内容，不再属于「默认标签」。
              AnkiSectionRow.tagCharPosition,
            ],
            cliHint:
                '在命令行用 `config set card_creation.anki.cli.allow_duplicates` / `overwrite_scope` / `compact_glossaries` / `tag_char_position`',
          ),
        ],
      ),
      // 拍板台 b1JDe8McbS：查词弹窗词条头按钮的顺序 / 显隐，与额外的制卡按钮（各绑一套
      // 制卡方案）。两种制卡目标都生效（方案随单次请求走），所以不放在「Anki」分组里。
      SettingsSection(
        id: 'card_creation.popup_buttons',
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'card_creation.popup_buttons.open',
            title: t.popup_header_buttons_title,
            subtitle: t.popup_header_buttons_hint,
            icon: FushiIcons.ankiCard,
            showIcon: true,
            child: _buildPopupHeaderButtonsPage,
          ),
        ],
      ),
      _rowsSection(
        id: 'card_creation.notices',
        cliHint:
            '在命令行用 `config set card_creation.anki.cli.notice_success` / `notice_duplicate`',
        title: t.card_creation_section_notices,
        rows: const <AnkiSectionRow>[
          AnkiSectionRow.noticeSuccess,
          AnkiSectionRow.noticeDuplicate,
        ],
      ),
      SettingsSection(
        id: 'card_creation.tags',
        title: t.anki_tag_default_section,
        items: <SettingsItem>[
          _rowsItem(
            'card_creation.tags.rows',
            (_) => const <AnkiSectionRow>[
              AnkiSectionRow.globalTags,
              AnkiSectionRow.tags,
              AnkiSectionRow.tagIncludeFushi,
              AnkiSectionRow.tagIncludeCategory,
              AnkiSectionRow.tagBookName,
              AnkiSectionRow.tagNestTitleUnderCategory,
              AnkiSectionRow.tagSpeechSubtitle,
              AnkiSectionRow.speechSubtitleTag,
            ],
            cliHint:
                '在命令行用 `config set card_creation.anki.cli.global_tags` / `tags` / `tag_include_hibiki` / `tag_include_category` / `tag_nest_title_under_category` / `tag_book_name` / `tag_speech_subtitle` / `speech_subtitle_tag`',
          ),
          SettingsSwitchItem(
            id: 'card_creation.anki.include_work_tags',
            title: t.anki_include_work_tags,
            defaultValue: false,
            value: (SettingsContext c) =>
                c.ref.watch(ankiViewModelProvider).settings.includeWorkTags,
            onChanged: (SettingsContext c, bool value) => c.ref
                .read(ankiViewModelProvider.notifier)
                .updateIncludeWorkTags(value),
          ),
        ],
      ),
      // 两种目标都生效：截图 / 动图 / 音频片段参数（SRS 制卡走同一条采集链路）。
      SettingsSection(
        id: 'card_creation.configuration',
        title: t.settings_card_creation_section_media,
        items: <SettingsItem>[
          SettingsNavigationItem(
            id: 'card_creation.media.open',
            title: t.settings_anki_media,
            subtitle: '${t.mining_image_quality} · ${t.mining_audio_quality}',
            // 整页是 schema（[_buildCardMediaPage]），没有手写正文。
            child: _buildCardMediaPage,
          ),
        ],
      ),
      // 制卡找不到单词音频时的 TTS 兜底：用途只有制卡，所以放在制卡页而不是语音合成页。
      buildMiningTtsFallbackSection(),
      buildSentenceTtsSection(),
    ],
    bodySearchEntries: <SettingsBodySearchEntry>[
      // 挖词目标（Anki / Fushi 复习，二选一）：只在复习模块开着时存在。目标为
      // Fushi 复习时，下面只作用于 Anki 发送链路的条目（_ankiOnly）不进索引。
      // 「Fushi 复习」分组首行：复习模块开着时是目标单选行，关着时是「开启 Fushi
      // 复习」入口——两种形态都在这个 reveal target 上。
      SettingsBodySearchEntry(
        id: 'card_creation.anki.srs_mining_target',
        title: t.srs_mining_target_title,
        subtitle: t.srs_mining_target_hint,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.srs.card_look',
        visible: _toReview,
        title: t.srs_card_appearance_title,
        subtitle: t.srs_mining_target_srs,
        hasRevealTarget: true,
      ),
      // 目标为 Fushi 复习时替代 Anki 牌组 / 笔记类型的两行。
      SettingsBodySearchEntry(
        id: 'card_creation.srs.deck',
        visible: _toReview,
        title: t.anki_deck,
        subtitle: t.srs_mining_target_srs,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.srs.note_type',
        visible: _toReview,
        title: t.anki_note_type,
        subtitle: t.srs_mining_target_srs,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.srs.background_mining',
        visible: _toReview,
        title: t.srs_mining_background_title,
        subtitle: t.srs_mining_background_hint,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.batch_mining',
        visible: _ankiOnly(),
        title: t.anki_batch_mining_title,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.queue_undelivered_mines',
        visible: _ankiOnly(),
        title: t.anki_queue_undelivered_mines_title,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.pending_mine_landing',
        visible: _ankiOnly(),
        title: t.anki_pending_mine_landing_title,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.pending_mines',
        visible: _ankiOnly(),
        title: t.anki_pending_mines_title,
        hasRevealTarget: true,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.duplicate_scope',
        title: t.anki_duplicate_scope,
        hasRevealTarget: true,
        visible: _ankiOnly(
          (SettingsContext c) =>
              c.ref.watch(ankiViewModelProvider).isConfigured,
        ),
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.reposition',
        title: t.anki_reposition_title,
        hasRevealTarget: true,
        // 两种目标都有：Anki 目标在「Anki」分组（要 Anki 已配置），Fushi 复习目标在
        // 「Fushi 复习」分组（复习层自己读写新卡位置）。
        visible: _repositionVisible,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.reposition_auto',
        title: t.anki_reposition_auto_title,
        hasRevealTarget: true,
        // 只有 Anki 目标有：Fushi 复习用自己的开关（card_creation.srs.auto_reposition）。
        visible: _ankiOnly(
          (SettingsContext c) =>
              c.ref.watch(ankiViewModelProvider).isConfigured,
        ),
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.app',
        visible: _ankiOnly(_ankiAppChoiceVisible),
        hasRevealTarget: true,
        title: t.anki_app_title,
        subtitle: t.anki_app_hint,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.profile',
        visible: _ankiOnly(),
        hasRevealTarget: true,
        title: t.profile_label,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.fetch',
        visible: _ankiOnly(),
        hasRevealTarget: true,
        title: t.anki_fetch,
        subtitle: t.anki_refresh_hint,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.create_lapis',
        visible: _ankiOnly(),
        hasRevealTarget: true,
        title: t.anki_create_lapis,
        subtitle: t.anki_create_lapis_hint,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.deck',
        visible: _ankiOnly(_ankiDecksLoaded),
        hasRevealTarget: true,
        title: t.anki_deck,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.note_type',
        visible: _ankiOnly(_ankiDecksLoaded),
        hasRevealTarget: true,
        title: t.anki_note_type,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.allow_duplicates',
        // 「卡片内容」分组：两种目标都生效、不看 Anki 连没连上。
        hasRevealTarget: true,
        title: t.anki_allow_duplicates,
        subtitle: t.anki_allow_duplicates_hint,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.backup_import',
        visible: (SettingsContext c) =>
            hostPlatform.isIOS &&
            !_toReview(c) &&
            c.ref.watch(ankiViewModelProvider).isConfigured &&
            ankiMobileLedgerIsDuplicateSource(
              useAnkiConnectOnMobile: c.ref
                  .watch(ankiViewModelProvider)
                  .settings
                  .useAnkiConnectOnMobile,
              mineToServer: mineToServerForwards(
                c.appModel.moduleVisibility,
                c.prefs,
              ),
            ),
        hasRevealTarget: true,
        title: t.anki_backup_import,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.overwrite_scope',
        // 复习覆写同样按它决定 ✓ 能不能改更早的卡（全部 = 按查重找到的复习笔记）。
        hasRevealTarget: true,
        title: t.anki_overwrite_scope,
        subtitle: t.anki_overwrite_scope_hint,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.compact_glossaries',
        // 「卡片内容」分组：两种目标都生效、不看 Anki 连没连上。
        hasRevealTarget: true,
        title: t.anki_compact_glossaries,
        subtitle: t.anki_compact_glossaries_hint,
      ),
      // 「制卡提示」分组：两种目标都生效。
      SettingsBodySearchEntry(
        id: 'card_creation.notice.success',
        hasRevealTarget: true,
        title: t.card_creation_notice_success,
        subtitle: t.card_creation_notice_success_hint,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.notice.duplicate',
        hasRevealTarget: true,
        title: t.card_creation_notice_duplicate,
        subtitle: t.card_creation_notice_duplicate_hint,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.global_tags',
        hasRevealTarget: true,
        title: t.anki_tags_global,
        subtitle: t.anki_tag_default_section,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.tags',
        hasRevealTarget: true,
        title: t.anki_tags,
        subtitle: t.anki_tag_default_section,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.tag_include_hibiki',
        hasRevealTarget: true,
        title: t.anki_tag_include_fushi,
        subtitle: t.anki_tag_default_section,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.tag_include_category',
        hasRevealTarget: true,
        title: t.anki_tag_include_category,
        subtitle: t.anki_tag_default_section,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.tag_nest_title_under_category',
        hasRevealTarget: true,
        title: t.anki_tag_nest_title_under_category,
        subtitle: t.anki_tag_default_section,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.tag_speech_subtitle',
        hasRevealTarget: true,
        title: t.anki_tag_speech_subtitle,
        subtitle: t.anki_tag_default_section,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.speech_subtitle_tag',
        hasRevealTarget: true,
        title: t.anki_speech_subtitle_tag_name,
        subtitle: t.anki_tag_default_section,
      ),
      SettingsBodySearchEntry(
        id: 'card_creation.anki.tag_book_name',
        hasRevealTarget: true,
        title: t.auto_add_book_name_to_tags,
        subtitle: t.anki_tag_default_section,
      ),
      // id 沿用旧名（reveal / 操作目录锚点），行已搬进「卡片内容」分组。
      SettingsBodySearchEntry(
        id: 'card_creation.anki.tag_char_position',
        hasRevealTarget: true,
        title: t.anki_char_position_misc_info,
        subtitle: t.card_creation_section_content,
      ),
    ],
  );
}

/// 「查词弹窗按钮」子页：一整块可拖动排序的按钮列表（含额外制卡按钮的增删改）。
SettingsDestination _buildPopupHeaderButtonsPage() => SettingsDestination(
  id: SettingsDestinationId.cardCreation,
  title: t.popup_header_buttons_title,
  icon: FushiIcons.ankiCard,
  sections: <SettingsSection>[
    SettingsSection(
      id: 'card_creation.popup_buttons.section',
      items: <SettingsItem>[
        SettingsSwitchItem(
          id: 'card_creation.popup_buttons.scheme_details',
          title: t.popup_mining_scheme_details,
          subtitle: t.popup_mining_scheme_details_hint,
          icon: FushiIcons.ankiCard,
          value: (SettingsContext c) => c.prefs.popupMiningSchemeDetails,
          onChanged: (SettingsContext c, bool value) async {
            await c.prefs.setPopupMiningSchemeDetails(value);
            c.refresh();
          },
          defaultValue: true,
        ),
        // 常驻按钮多到词头行放不下时的去处。
        SettingsSegmentedItem<bool>(
          id: 'card_creation.popup_buttons.overflow',
          title: t.popup_header_overflow,
          icon: FushiIcons.ankiCard,
          options: <SettingsSegmentOption<bool>>[
            SettingsSegmentOption<bool>(
              value: false,
              label: t.popup_header_overflow_more,
            ),
            SettingsSegmentOption<bool>(
              value: true,
              label: t.popup_header_overflow_wrap,
            ),
          ],
          selected: (SettingsContext c) => c.prefs.popupHeaderOverflowWrap,
          onChanged: (SettingsContext c, bool value) async {
            await c.prefs.setPopupHeaderOverflowWrap(value);
            c.refresh();
          },
          defaultValue: false,
        ),
        SettingsCustomItem(
          id: 'card_creation.popup_buttons.list',
          searchTitle: t.popup_header_buttons_title,
          subtitle: t.popup_header_buttons_hint,
          cliList: popupHeaderButtonsCliList,
          builder: (SettingsContext c) => PopupHeaderButtonsList(
            prefs: c.prefs,
            onChanged: c.refresh,
            loadSchemeTarget: () => _loadPopupMiningSchemeTarget(c.ref),
            loadSchemeDecks: (PopupHeaderButtonsConfig config) =>
                resolvePopupMiningSchemeDecks(
                  config: config,
                  repository: c.ref.read(ankiRepositoryProvider),
                  pairedHost:
                      c.ref.read(miningDestinationProvider)
                          is PairedHostDestination,
                ),
          ),
        ),
      ],
    ),
  ],
);

/// Anki 子面板页：正文是 [AnkiSettingsBody] 的手写面板（逃生口，剩余迁移见 BUG-5664）。
SettingsDestination _buildAnkiPanel(AnkiSettingsPanel panel, String title) {
  return SettingsDestination(
    id: SettingsDestinationId.cardCreation,
    title: title,
    icon: FushiIcons.ankiCard,
    sections: const <SettingsSection>[],
    body: (_) => AnkiSettingsBody(panel: panel),
    bodySearchEntries: <SettingsBodySearchEntry>[
      if (panel == AnkiSettingsPanel.lapis) ...[
        SettingsBodySearchEntry(
          id: 'card_creation.anki.lapis_font_scale',
          title: t.anki_lapis_font_scale,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.lapis_visual_editor',
          title: t.anki_lapis_visual_editor,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.lapis_apply',
          title: t.anki_lapis_apply,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.lapis_backup',
          title: t.anki_lapis_backup,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.lapis_restore',
          title: t.anki_lapis_restore,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.lapis_restore_factory',
          title: t.anki_lapis_restore_factory,
          hasRevealTarget: true,
        ),
      ],
      if (panel == AnkiSettingsPanel.maintenance) ...[
        SettingsBodySearchEntry(
          id: 'card_creation.anki.dedup_auto',
          title: t.anki_dedup_auto,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.dedup_auto_delete',
          title: t.anki_dedup_auto_delete,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.dedup_scan',
          title: t.anki_dedup_scan,
          hasRevealTarget: true,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.dedup_run',
          title: t.anki_dedup_run,
          hasRevealTarget: true,
        ),
      ],
      if (panel == AnkiSettingsPanel.connection) ...[
        // 只有带了 fushi-anki-sync 的安装包才有这一节（目前是桌面端）。
        SettingsBodySearchEntry(
          id: 'card_creation.anki.sync_client',
          title: t.anki_sync_client_use_title,
          subtitle: t.anki_sync_client_section_title,
          hasRevealTarget: true,
          visible: (_) => sharedAnkiSyncSession != null,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.connect_port_auto_fix',
          title: t.anki_connect_port_auto_fix,
          hasRevealTarget: true,
          visible: (_) =>
              hostPlatform.isWindows ||
              hostPlatform.isMacOS ||
              hostPlatform.isLinux,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.connect_addon_install',
          title: t.anki_connect_addon_install,
          hasRevealTarget: true,
          visible: (_) => hostPlatform.isWindows,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.desktop_auto_launch',
          title: t.anki_desktop_auto_launch,
          subtitle: t.anki_desktop_auto_launch_hint,
          hasRevealTarget: true,
          visible: (_) =>
              hostPlatform.isWindows ||
              hostPlatform.isMacOS ||
              hostPlatform.isLinux,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.desktop_executable',
          title: t.anki_desktop_executable,
          hasRevealTarget: true,
          visible: (_) =>
              hostPlatform.isWindows ||
              hostPlatform.isMacOS ||
              hostPlatform.isLinux,
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.desktop_launch',
          title: t.anki_desktop_launch,
          hasRevealTarget: true,
          visible: (_) =>
              hostPlatform.isWindows ||
              hostPlatform.isMacOS ||
              hostPlatform.isLinux,
        ),
      ],
      if (panel == AnkiSettingsPanel.connection) ...[
        SettingsBodySearchEntry(
          id: 'card_creation.anki.connect_host',
          hasRevealTarget: true,
          title: t.anki_connect_host,
          subtitle: 'AnkiConnect',
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.connect_port',
          hasRevealTarget: true,
          title: t.anki_connect_port,
          subtitle: 'AnkiConnect',
        ),
        SettingsBodySearchEntry(
          id: 'card_creation.anki.connect_api_key',
          hasRevealTarget: true,
          title: t.anki_connect_api_key,
          subtitle: 'AnkiConnect',
        ),
      ],
      if (panel == AnkiSettingsPanel.fields) ...[
        SettingsBodySearchEntry(
          id: 'card_creation.anki.field_mappings',
          hasRevealTarget: true,
          title: t.anki_field_mappings,
        ),
      ],
      if (panel == AnkiSettingsPanel.connection &&
          (hostPlatform.isAndroid || hostPlatform.isIOS))
        SettingsBodySearchEntry(
          id: 'card_creation.anki.connect_mobile',
          title: t.anki_connect_use_on_mobile,
          subtitle: t.anki_connect_use_on_mobile_hint,
          hasRevealTarget: true,
        ),
    ],
  );
}

/// 制卡此刻发往 Fushi 复习：只作用于 Anki 发送链路的项不显示、不进搜索索引。
/// 与正文 [AnkiSettingsBody] 的 [miningDestinationProvider] 同一来源
/// （[AppModel.miningDestination]），但直接读 [SettingsContext.appModel]（宿主 watch 着它，
/// 目标一改就重建；搜索索引在没有平台服务装配的宿主里也能求值）。
bool _toReview(SettingsContext c) =>
    cardCreationHidesAnkiOnlyItems(c.appModel.miningDestination);

/// 设置 › 制卡里只作用于 Anki 发送链路的项是否隐藏：只在卡真落进**本机**复习时
/// （[MiningDestination.landsInLocalReview]）。转发给已配对设备时本机 Anki 仍是开关关闭后的
/// 落点、也是配置类方法的委派对象，Anki 专属项照常显示。
bool cardCreationHidesAnkiOnlyItems(MiningDestination destination) =>
    destination.landsInLocalReview;

/// 只作用于 Anki 的项：目标为 Fushi 复习时隐藏，否则再看 [inner]（默认恒可见）。
SettingsVisibility _ankiOnly([SettingsVisibility? inner]) =>
    (SettingsContext c) => !_toReview(c) && (inner?.call(c) ?? true);

/// 「按词频重排新卡」：目标为 Fushi 复习时恒在（「Fushi 复习」分组），否则跟着
/// 「Anki」分组里的条件（Anki 已配置）。
bool _repositionVisible(SettingsContext c) =>
    _toReview(c) ||
    _ankiOnly(
      (SettingsContext c) => c.ref.watch(ankiViewModelProvider).isConfigured,
    )(c);

/// Anki 牌组 / 笔记类型已从 Anki 拉到（或已选好）：牌组 / 笔记类型两行可选。还没
/// 加载到任何东西时只给「点刷新加载」提示。
bool _ankiDecksLoaded(SettingsContext c) {
  final AnkiUiState s = c.ref.watch(ankiViewModelProvider);
  return s.isConfigured || s.settings.availableDecks.isNotEmpty;
}

/// 「Anki」分组中段：档案、刷新、牌组与笔记类型。
/// 「Anki 应用」行：只在 Android 走 AnkiDroid（没切到 AnkiConnect）、且这台设备上确有
/// 得选时出现——装了两份以上，或用户指定的那份此刻不可用（见
/// [AnkiDroidApps.offersChoice]）。只装一份的绝大多数用户看不到它。
bool _ankiAppChoiceVisible(SettingsContext c) {
  if (!hostPlatform.isAndroid) return false;
  if (c.ref.watch(ankiViewModelProvider).settings.useAnkiConnectOnMobile) {
    return false;
  }
  return c.ref.watch(ankiDroidAppsSnapshotProvider).offersChoice;
}

List<AnkiSectionRow> _ankiDeckRows(SettingsContext c) {
  if (_toReview(c)) return const <AnkiSectionRow>[];
  final AnkiUiState s = c.ref.watch(ankiViewModelProvider);
  final bool loaded = _ankiDecksLoaded(c);
  return <AnkiSectionRow>[
    if (_ankiAppChoiceVisible(c)) AnkiSectionRow.app,
    AnkiSectionRow.profile,
    AnkiSectionRow.fetch,
    AnkiSectionRow.createLapis,
    if (s.errorMessage != null || !loaded) AnkiSectionRow.notice,
    if (loaded) ...<AnkiSectionRow>[
      AnkiSectionRow.deck,
      AnkiSectionRow.noteType,
    ],
  ];
}

/// 「Anki」分组末段：Anki 已配置后才有意义的项（重排、查重范围、备份查重）。
List<AnkiSectionRow> _ankiConfiguredRows(SettingsContext c) {
  if (_toReview(c)) return const <AnkiSectionRow>[];
  final AnkiUiState s = c.ref.watch(ankiViewModelProvider);
  if (!s.isConfigured) return const <AnkiSectionRow>[];
  return <AnkiSectionRow>[
    AnkiSectionRow.reposition,
    AnkiSectionRow.autoReposition,
    AnkiSectionRow.duplicateScope,
    if (hostPlatform.isIOS &&
        ankiMobileLedgerIsDuplicateSource(
          useAnkiConnectOnMobile: s.settings.useAnkiConnectOnMobile,
          mineToServer: mineToServerForwards(
            c.appModel.moduleVisibility,
            c.prefs,
          ),
        ))
      AnkiSectionRow.backupImport,
  ];
}

/// 「Anki」分组里此刻出现的自绘行（顺序即显示顺序；子页入口行穿插其间）。
@visibleForTesting
List<AnkiSectionRow> ankiSectionRowsFor(SettingsContext c) => <AnkiSectionRow>[
  ..._ankiDeckRows(c),
  ..._ankiConfiguredRows(c),
];

/// 「发送与待发卡片」分组里此刻出现的行。待发队列不受「Anki 已配置」门控——恰恰
/// 是连不上 Anki 的时候卡会攒在这里；目标为 Fushi 复习时它在「Fushi 复习」分组末尾。
///
/// 「待发卡片」行：批量制卡与「连不上时暂存」都关着（默认）时新卡不会进队列，空队列
/// 不入列。由这里决定、行自己不缩成零尺寸——否则分段分组把看不见的空行当组尾，
/// 真正的末行没有组尾圆角（#ZWr6B6u_RM）。
@visibleForTesting
List<AnkiSectionRow> ankiDeliveryRowsFor(SettingsContext c) {
  if (_toReview(c)) return const <AnkiSectionRow>[];
  final AnkiUiState s = c.ref.watch(ankiViewModelProvider);
  final bool queueing =
      s.settings.batchMiningEnabled || s.settings.queueUndeliveredMinesEnabled;
  return <AnkiSectionRow>[
    AnkiSectionRow.batchMining,
    AnkiSectionRow.queueUndelivered,
    AnkiSectionRow.pendingLanding,
    if (queueing || pendingMineCountOf(c.ref) > 0) AnkiSectionRow.pendingMines,
  ];
}

/// 「卡型」行看的笔记类型（制卡此刻落进的那个，见 [cardTypeNoteTypeFor]）。
CardTypeNoteType _cardTypeNoteType(SettingsContext c) => cardTypeNoteTypeFor(
  toLocalReview: c.appModel.miningDestination.landsInLocalReview,
  srsChoices: c.ref.watch(srsMiningChoicesProvider).valueOrNull,
  settings: c.ref.watch(ankiViewModelProvider).settings,
);

SettingsSegmentOption<String> _cardTypeOption(CardType? type) =>
    SettingsSegmentOption<String>(
      value: cardTypeSettingToken(type),
      label: type == null
          ? t.anki_card_type_note_type_default
          : cardTypeLabel(type),
    );

/// 设置 › 制卡 ›「卡片内容」的「卡型」行（`AnkiSettings.cardType`，组合叶子
/// `mining.card_type`），两种制卡目标都生效。**只在这里声明一次**：设置页、设置搜索、
/// `fushi_cli config`、伴屏都从这个 schema 项派生。
///
/// * 值是 token：[kCardTypeFollowNoteTypeToken]（照笔记类型 = null，出厂）或 `CardType.wire`。
/// * 此刻可选的值跟着制卡落进的笔记类型走（[cardTypeSettingChoices]）：它没有开关的卡型不列；
///   已存而它做不出来的卡型照样列出，副标题换成「不生效」的说明（[cardTypeUnsupportedNoteType]）。
SettingsSegmentedItem<String> cardCreationCardTypeItem() =>
    SettingsSegmentedItem<String>(
      id: 'card_creation.anki.card_type',
      title: t.anki_card_type,
      subtitle: t.anki_card_type_hint,
      subtitleBuilder: (SettingsContext c) {
        final String? unsupportedIn = cardTypeUnsupportedNoteType(
          _cardTypeNoteType(c),
          c.ref.watch(ankiViewModelProvider).settings.cardType,
        );
        return unsupportedIn == null
            ? null
            : t.anki_card_type_unsupported(noteType: unsupportedIn);
      },
      dropdown: true,
      defaultValue: kCardTypeFollowNoteTypeToken,
      options: <SettingsSegmentOption<String>>[
        _cardTypeOption(null),
        for (final CardType type in CardType.values) _cardTypeOption(type),
      ],
      optionsBuilder: (SettingsContext c) => <SettingsSegmentOption<String>>[
        for (final CardType? type in cardTypeSettingChoices(
          _cardTypeNoteType(c),
          c.ref.watch(ankiViewModelProvider).settings.cardType,
        ))
          _cardTypeOption(type),
      ],
      selected: (SettingsContext c) => cardTypeSettingToken(
        c.ref.watch(ankiViewModelProvider).settings.cardType,
      ),
      onChanged: (SettingsContext c, String token) => c.ref
          .read(ankiViewModelProvider.notifier)
          .updateCardType(CardType.tryParse(token)),
    );

/// 一组 [AnkiSectionRow] 渲染成分组里的独立行（每行一个 [AnkiSettingsBody]）。
///
/// 控制通道入口至多给一个：[cliAction] = 能在 CLI 上执行的动作；[cliHint] = 只指路
/// （[SettingsCliAction.unsupported]，行内操作在别的 CLI 命令 / 设置键上）。
SettingsCustomItem _rowsItem(
  String id,
  List<AnkiSectionRow> Function(SettingsContext c) rows, {
  SettingsCliAction? cliAction,
  String? cliHint,
}) {
  assert(cliAction == null || cliHint == null, '$id：cliAction 与 cliHint 只给一个');
  return SettingsCustomItem.rows(
    id: id,
    cliAction:
        cliAction ??
        (cliHint == null ? null : SettingsCliAction.unsupported(cliHint)),
    visible: (SettingsContext c) => rows(c).isNotEmpty,
    rowsBuilder: (SettingsContext c) => <Widget>[
      for (final AnkiSectionRow row in rows(c))
        AnkiSettingsBody(
          key: ValueKey<String>('anki-row-${row.name}'),
          row: row,
        ),
    ],
  );
}

/// 两种目标都生效的固定行分组（卡片内容 / 制卡提示 / 默认标签）。
SettingsSection _rowsSection({
  required String id,
  required String title,
  required List<AnkiSectionRow> rows,
  required String cliHint,
}) => SettingsSection(
  id: id,
  title: title,
  items: <SettingsItem>[_rowsItem('$id.rows', (_) => rows, cliHint: cliHint)],
);

/// 「Anki」分组（目标为 Fushi 复习时整组不显示）：制卡去向 → 连接 → 牌组 / 笔记类型
/// → 字段映射 / Lapis → 重排与查重 → 媒体维护。
SettingsSection _ankiSection() => SettingsSection(
  id: 'card_creation.anki',
  title: t.srs_mining_target_anki,
  visible: (SettingsContext c) => !_toReview(c),
  presentation: SettingsSectionPresentation.alwaysExpanded,
  items: <SettingsItem>[
    SettingsNavigationItem(
      id: 'card_creation.connection.open',
      title: 'AnkiConnect',
      icon: FushiIcons.link,
      showIcon: true,
      visible: _ankiOnly(),
      subtitleBuilder: (SettingsContext c) {
        final settings = c.ref.watch(ankiViewModelProvider).settings;
        return '${settings.ankiConnectHost}:${settings.ankiConnectPort}';
      },
      child: () => _buildAnkiPanel(AnkiSettingsPanel.connection, 'AnkiConnect'),
    ),
    // 组内「Anki 应用」行（AnkiDroid 包选择）的控制通道入口；其余行见
    // `card_creation.anki.cli.*`。
    _rowsItem(
      'card_creation.anki.rows',
      _ankiDeckRows,
      cliAction: ankiDroidAppCliAction,
    ),
    SettingsNavigationItem(
      id: 'card_creation.fields.open',
      title: t.anki_field_mappings,
      icon: FushiIcons.swap,
      showIcon: true,
      visible: _ankiOnly(
        (SettingsContext c) => c.ref.watch(ankiViewModelProvider).isConfigured,
      ),
      subtitleBuilder: (SettingsContext c) =>
          c.ref.watch(ankiViewModelProvider).settings.selectedNoteTypeName,
      child: () =>
          _buildAnkiPanel(AnkiSettingsPanel.fields, t.anki_field_mappings),
    ),
    SettingsNavigationItem(
      id: 'card_creation.lapis.open',
      title: t.anki_lapis_section,
      icon: FushiIcons.appearance,
      showIcon: true,
      visible: _ankiOnly(
        (SettingsContext c) =>
            c.ref.read(ankiViewModelProvider.notifier).supportsNoteTypeEditing,
      ),
      subtitle: t.anki_lapis_visual_editor_hint,
      child: () =>
          _buildAnkiPanel(AnkiSettingsPanel.lapis, t.anki_lapis_section),
    ),
    _rowsItem(
      'card_creation.anki.configured_rows',
      _ankiConfiguredRows,
      cliHint:
          '在命令行用 `config run card_creation.anki.cli.reposition` / `reposition_preview` / `reposition_undo`，`config set card_creation.anki.cli.reposition_auto` / `duplicate_scope`',
    ),
    SettingsNavigationItem(
      id: 'card_creation.maintenance.open',
      title: t.anki_dedup_section,
      subtitle: t.anki_dedup_run_hint,
      icon: FushiIcons.deleteSweep,
      showIcon: true,
      visible: _ankiOnly(
        (SettingsContext c) =>
            c.ref.watch(ankiViewModelProvider).mediaMaintenanceAvailable ??
            c.ref.read(ankiViewModelProvider.notifier).supportsMediaMaintenance,
      ),
      child: () =>
          _buildAnkiPanel(AnkiSettingsPanel.maintenance, t.anki_dedup_section),
    ),
  ],
);

/// 「发送与待发卡片」分组：批量制卡、连不上时暂存、接收其他设备的卡、待发队列。
SettingsSection _ankiDeliverySection() => SettingsSection(
  id: 'card_creation.anki.delivery',
  title: t.anki_delivery_section,
  visible: (SettingsContext c) => !_toReview(c),
  items: <SettingsItem>[
    _rowsItem(
      'card_creation.anki.delivery_rows',
      ankiDeliveryRowsFor,
      cliHint:
          '在命令行用 `config set card_creation.anki.cli.batch_mining` 等；待发队列用 `fushi_cli anki pending` / `anki send` / `anki retry` / `anki discard`',
    ),
  ],
);

/// 按当前「卡落进哪」读制卡方案编辑器的落点。卡落进 Fushi 复习而复习库在换代途中时出与制卡失败同一条提示、
/// 返回 null（不开编辑器，BUG-6357），见 [ensureSrsMiningTargetReadable]。
Future<PopupMiningSchemeTarget?> _loadPopupMiningSchemeTarget(
  WidgetRef ref,
) async {
  if (!await ensureSrsMiningTargetReadable(ref)) return null;
  final DictionaryRepository dictionaries = ref.read(
    dictionaryRepositoryProvider,
  );
  final AnkiHandlebarSource handlebars = AnkiHandlebarSource(
    dictionaryNames: <String>[
      for (final Dictionary d in dictionaries.termDictionaries) d.name,
    ],
    frequencyDictionaryNames: <String>[
      for (final Dictionary d in dictionaries.freqDictionaries) d.name,
    ],
  );
  if (ref.read(miningDestinationProvider).landsInLocalReview) {
    final SrsMiningChoices? choices = await ref.read(
      srsMiningChoicesProvider.future,
    );
    if (choices != null) {
      return PopupMiningSchemeTarget.fromSrs(choices, handlebars: handlebars);
    }
  }
  return PopupMiningSchemeTarget.fromAnki(
    ref.read(ankiViewModelProvider).settings,
    handlebars: handlebars,
  );
}

// ── 「卡片媒体」子页 ────────────────────────────────────────────────────────

/// 设置 › 制卡 › 「卡片媒体」子页（拍板项 design-card-media-panel-to-schema）：截图 /
/// 动图 / 句子音频 / 视频片段 / galgame 制卡的全部参数，**只在这里声明一次**——设置页
/// 渲染、设置搜索、`fushi_cli config`、伴屏都从这棵 schema 派生，没有手写面板、没有
/// 手工搜索登记、没有 ctl 正文页条目（「字段映射」页视频模板行旁的封面模式 / 片段格式
/// 两行渲染的也是这里的声明，见 [cardMediaVideoImageModeItem]）。
///
/// - 行 id 沿用原手写行的 reveal id（`card_creation.anki.*`，搜索 / 操作目录锚点不变）；
///   原 ctl 正文页的键（`card_creation.anki.cli.*`）经 `kSettingsIndexKeyAliases` 解析
///   到这里，旧脚本照用。
/// - 行序 = 手写面板的原始行序（句子音频格式紧跟音频质量、无字幕两行紧跟首尾余量）。
/// - 运行时探测：本机 ffmpeg 有没有 MP3 编码器（LAME）经分组的
///   [SettingsSection.liveListenable] 订阅，探明后重建本组；条件显示一律走行的 `visible`
///   （galgame 六行只在 Windows；无字幕窗口滑条只在选了截取方式时）。
SettingsDestination _buildCardMediaPage() => SettingsDestination(
  id: SettingsDestinationId.cardCreation,
  title: t.settings_anki_media,
  icon: FushiIcons.ankiCard,
  sections: <SettingsSection>[
    SettingsSection(
      id: 'card_creation.media',
      // 页面开着时探一次本机 ffmpeg 有没有 LAME，探明后重建本组（MP3 置灰与否）。
      liveListenable: (_) => sentenceAudioEncoderProbeListenable(),
      items: <SettingsItem>[
        ..._qualityItems(),
        ..._sentenceAudioItems(),
        ..._videoItems(),
        ..._galItems(),
      ],
    ),
  ],
);

// ── 清晰度 / 音质 ───────────────────────────────────────────────────────────

/// TODO-1650 图片 / GIF 清晰度与音频质量两条档位滑条（档位下标即滑条值，按档吸附）。
/// 副标题首行给出当前档的具体参数（反馈 28v5dFPrr0），所以随档位变。默认档从旧
/// `compress_mining_media` 推导（[PreferencesRepository.miningImageQuality]），不是常量，
/// 不声明 `defaultValue`。
List<SettingsItem> _qualityItems() => <SettingsItem>[
  _tierSlider(
    id: 'card_creation.anki.mining_image_quality',
    title: t.mining_image_quality,
    hint: t.mining_image_quality_hint,
    icon: FushiIcons.image,
    tierNames: miningImageQualityTierNames(),
    tierDetail: miningImageQualityTierDetail,
    read: (SettingsContext c) => c.prefs.miningImageQuality,
    write: (SettingsContext c, int tier) => c.prefs.setMiningImageQuality(tier),
  ),
  _tierSlider(
    id: 'card_creation.anki.mining_audio_quality',
    title: t.mining_audio_quality,
    hint: t.mining_audio_quality_hint,
    icon: FushiIcons.audio,
    tierNames: miningAudioQualityTierNames(),
    tierDetail: miningAudioQualityTierDetail,
    read: (SettingsContext c) => c.prefs.miningAudioQuality,
    write: (SettingsContext c, int tier) => c.prefs.setMiningAudioQuality(tier),
  ),
];

SettingsSliderItem _tierSlider({
  required String id,
  required String title,
  required String hint,
  required IconData icon,
  required List<String> tierNames,
  required String Function(int tier) tierDetail,
  required int Function(SettingsContext c) read,
  required void Function(SettingsContext c, int tier) write,
}) {
  final int maxTier = tierNames.length - 1;
  int tierOf(SettingsContext c) => read(c).clamp(0, maxTier);
  return SettingsSliderItem(
    id: id,
    title: title,
    subtitle: hint,
    subtitleBuilder: (SettingsContext c) => '${tierDetail(tierOf(c))}\n$hint',
    icon: icon,
    min: 0,
    max: maxTier.toDouble(),
    divisions: maxTier,
    step: 1,
    titleReadout: true,
    label: (double v) => tierNames[v.round().clamp(0, maxTier)],
    value: (SettingsContext c) => tierOf(c).toDouble(),
    onChanged: (SettingsContext c, double v) => write(c, v.round()),
  );
}

// ── 句子音频 ────────────────────────────────────────────────────────────────

List<SettingsItem> _sentenceAudioItems() => <SettingsItem>[
  // 拍板 KVaud-OVEf：句子音频格式。本进程 ffmpeg 探明没有 LAME 时整行置灰、显示生效的
  // AAC（[miningAudioFormatSelectable]）；探测由分组的 liveListenable 发起。
  SettingsSegmentedItem<SentenceAudioFormat>(
    id: 'card_creation.anki.mining_audio_format',
    title: t.mining_audio_format,
    subtitle: t.mining_audio_format_hint,
    subtitleBuilder: (SettingsContext _) => miningAudioFormatSubtitle(),
    icon: FushiIcons.audio,
    defaultValue: SentenceAudioFormat.aac,
    options: <SettingsSegmentOption<SentenceAudioFormat>>[
      for (final SentenceAudioFormat format in SentenceAudioFormat.values)
        SettingsSegmentOption<SentenceAudioFormat>(
          value: format,
          label: miningAudioFormatLabel(format),
        ),
    ],
    enabled: (SettingsContext _) => miningAudioFormatSelectable(),
    selected: (SettingsContext c) => miningAudioFormatSelectable()
        ? c.prefs.miningAudioFormatChoice
        : c.prefs.miningAudioFormat,
    onChanged: (SettingsContext c, SentenceAudioFormat v) =>
        c.prefs.setMiningAudioFormat(v),
  ),
  // 制卡句子音频头 / 尾余量（对齐 asbplayer 的 audio padding），0..[kMiningPadMaxMs]
  // 毫秒、步进 50。实际裁剪时还会夹在相邻 cue 边界内（padSentenceRange）。
  _padSlider(
    id: 'card_creation.anki.mining_audio_head_pad',
    title: t.mining_audio_head_pad,
    subtitle: t.mining_audio_head_pad_hint,
    icon: FushiIcons.skipPrevious,
    defaultMs: kMiningHeadPadMs,
    read: (SettingsContext c) => c.prefs.miningAudioHeadPadMs,
    write: (SettingsContext c, int ms) => c.prefs.setMiningAudioHeadPadMs(ms),
  ),
  _padSlider(
    id: 'card_creation.anki.mining_audio_tail_pad',
    title: t.mining_audio_tail_pad,
    subtitle: t.mining_audio_tail_pad_hint,
    icon: FushiIcons.skipNext,
    defaultMs: kMiningTailPadMs,
    read: (SettingsContext c) => c.prefs.miningAudioTailPadMs,
    write: (SettingsContext c, int ms) => c.prefs.setMiningAudioTailPadMs(ms),
  ),
  // 拍板台 lmJyeqpCaO：无字幕轨视频画面 OCR 制卡时的句子音频（默认不截取）。
  SettingsSegmentedItem<UntimedSentenceAudioMode>(
    id: 'card_creation.anki.mining_untimed_audio',
    title: t.mining_untimed_audio,
    subtitle: t.mining_untimed_audio_hint,
    icon: FushiIcons.subtitlesOff,
    defaultValue: UntimedSentenceAudioMode.off,
    options: <SettingsSegmentOption<UntimedSentenceAudioMode>>[
      SettingsSegmentOption<UntimedSentenceAudioMode>(
        value: UntimedSentenceAudioMode.off,
        label: t.mining_untimed_audio_off,
      ),
      SettingsSegmentOption<UntimedSentenceAudioMode>(
        value: UntimedSentenceAudioMode.fixedWindow,
        label: t.mining_untimed_audio_fixed,
      ),
      SettingsSegmentOption<UntimedSentenceAudioMode>(
        value: UntimedSentenceAudioMode.voiceDetection,
        label: t.mining_untimed_audio_voice,
      ),
    ],
    selected: (SettingsContext c) => c.prefs.miningUntimedAudioMode,
    onChanged: (SettingsContext c, UntimedSentenceAudioMode v) =>
        c.prefs.setMiningUntimedAudioMode(v),
  ),
  // 上一项的滑条：固定窗口时是「窗口长度」，人声检测时是「最长」上限（2–15 秒）；
  // 不截取时不显示。
  SettingsSliderItem(
    id: 'card_creation.anki.mining_untimed_audio_window',
    title: t.mining_untimed_audio_window,
    titleBuilder: (SettingsContext c) => _untimedVoice(c)
        ? t.mining_untimed_audio_max
        : t.mining_untimed_audio_window,
    subtitle: t.mining_untimed_audio_window_hint,
    subtitleBuilder: (SettingsContext c) => _untimedVoice(c)
        ? t.mining_untimed_audio_voice_hint
        : t.mining_untimed_audio_window_hint,
    icon: FushiIcons.timer,
    visible: (SettingsContext c) =>
        c.prefs.miningUntimedAudioMode != UntimedSentenceAudioMode.off,
    min: kUntimedSentenceAudioWindowMinMs.toDouble(),
    max: kUntimedSentenceAudioWindowMaxMs.toDouble(),
    divisions:
        (kUntimedSentenceAudioWindowMaxMs - kUntimedSentenceAudioWindowMinMs) ~/
        kUntimedSentenceAudioWindowStepMs,
    step: kUntimedSentenceAudioWindowStepMs.toDouble(),
    titleReadout: true,
    defaultValue: kUntimedSentenceAudioWindowDefaultMs.toDouble(),
    label: (double v) =>
        t.mining_untimed_audio_seconds(seconds: v.round() ~/ 1000),
    value: (SettingsContext c) => c.prefs.miningUntimedAudioWindowMs.toDouble(),
    onChanged: (SettingsContext c, double v) =>
        c.prefs.setMiningUntimedAudioWindowMs(v.round()),
  ),
  // 有声书倍速制卡：句子音频跟随播放倍速（变速不变调）。只有小说有声书链读它，
  // 但与其余句子音频设置同区——用户找「卡片音频长什么样」只会来这里找。
  SettingsSwitchItem(
    id: 'card_creation.anki.mining_audio_follow_playback_speed',
    title: t.mining_audio_follow_playback_speed,
    subtitle: t.mining_audio_follow_playback_speed_hint,
    icon: FushiIcons.speed,
    defaultValue: true,
    value: (SettingsContext c) => c.prefs.miningAudioFollowPlaybackSpeed,
    onChanged: (SettingsContext c, bool v) {
      if (c.prefs.miningAudioFollowPlaybackSpeed != v) {
        c.prefs.toggleMiningAudioFollowPlaybackSpeed();
      }
    },
  ),
  SettingsSegmentedItem<int>(
    id: 'card_creation.anki.mining_target_lufs',
    title: t.mining_target_lufs,
    subtitle: t.mining_target_lufs_hint,
    icon: FushiIcons.volumeUp,
    defaultValue: 0,
    options: <SettingsSegmentOption<int>>[
      SettingsSegmentOption<int>(value: 0, label: t.mining_target_lufs_off),
      for (final int level in const <int>[-23, -19, -16])
        SettingsSegmentOption<int>(value: level, label: '$level LUFS'),
    ],
    selected: (SettingsContext c) => c.prefs.miningTargetLufs,
    onChanged: (SettingsContext c, int value) =>
        c.prefs.setMiningTargetLufs(value),
  ),
  // 反馈 d7mXlstcv9：句子音频跟随播放音量（歌曲 ReplayGain + 音量、有声书音量）。
  SettingsSwitchItem(
    id: 'card_creation.anki.mining_audio_follow_playback_volume',
    enabled: (SettingsContext c) => c.prefs.miningTargetLufs == 0,
    title: t.mining_audio_follow_playback_volume,
    subtitle: t.mining_audio_follow_playback_volume_hint,
    icon: FushiIcons.volumeUp,
    defaultValue: true,
    value: (SettingsContext c) => c.prefs.miningAudioFollowPlaybackVolume,
    onChanged: (SettingsContext c, bool v) {
      if (c.prefs.miningAudioFollowPlaybackVolume != v) {
        c.prefs.toggleMiningAudioFollowPlaybackVolume();
      }
    },
  ),
];

bool _untimedVoice(SettingsContext c) =>
    c.prefs.miningUntimedAudioMode == UntimedSentenceAudioMode.voiceDetection;

SettingsSliderItem _padSlider({
  required String id,
  required String title,
  required String subtitle,
  required IconData icon,
  required int defaultMs,
  required int Function(SettingsContext c) read,
  required void Function(SettingsContext c, int ms) write,
}) {
  const int step = 50;
  return SettingsSliderItem(
    id: id,
    title: title,
    subtitle: subtitle,
    icon: icon,
    min: 0,
    max: kMiningPadMaxMs.toDouble(),
    divisions: kMiningPadMaxMs ~/ step,
    step: step.toDouble(),
    titleReadout: true,
    defaultValue: defaultMs.toDouble(),
    label: (double v) => t.mining_audio_pad_readout(ms: v.round()),
    value: (SettingsContext c) => read(c).clamp(0, kMiningPadMaxMs).toDouble(),
    onChanged: (SettingsContext c, double v) =>
        write(c, (v / step).round() * step),
  );
}

// ── 视频制卡 ────────────────────────────────────────────────────────────────

List<SettingsItem> _videoItems() => <SettingsItem>[
  // 反馈 pNF2ZL7Kfc：视频卡句子音频从哪里取（当前播放音轨 / 中置声道 / 指定音轨）。
  // 某个视频没有所选来源时制卡回退当前播放音轨并 OSD 提示。
  SettingsSegmentedItem<SentenceAudioSourcePick>(
    id: 'card_creation.anki.video_mining_audio_source',
    title: t.video_mining_audio_source,
    subtitle: t.video_mining_audio_source_hint,
    icon: FushiIcons.audio,
    dropdown: true,
    defaultValue: SentenceAudioSourcePick.fromWireName(null),
    options: <SettingsSegmentOption<SentenceAudioSourcePick>>[
      for (final SentenceAudioSourcePick pick
          in sentenceAudioSourceSettingChoices())
        SettingsSegmentOption<SentenceAudioSourcePick>(
          value: pick,
          label: sentenceAudioSourceLabel(pick),
        ),
    ],
    selected: (SettingsContext c) => c.prefs.videoMiningAudioSource,
    onChanged: (SettingsContext c, SentenceAudioSourcePick v) =>
        c.prefs.setVideoMiningAudioSource(v),
  ),
  cardMediaVideoImageModeItem(),
  // 非 videoClip 模式下片段格式 / 动图格式不参与制卡，但仍渲染：设置行按 item-id 被
  // 覆盖守卫枚举，按模式从树上抽掉会让焦点驱动的守卫在切换那一刻账目对不上。
  cardMediaVideoClipFormatItem(),
  _animatedFormatChoice(
    id: 'card_creation.anki.video_mining_animated_format',
    title: t.video_mining_animated_format,
    read: (SettingsContext c) => c.prefs.videoMiningAnimatedFormat,
    write: (SettingsContext c, MiningAnimatedFormat v) =>
        c.prefs.setVideoMiningAnimatedFormat(v),
  ),
  // 反馈 ZxyIMK-C5V：动图在 Anki 里默认无限循环；打开后与视频片段一样只播一遍。
  // 视频 cue 动图与 galgame 窗口动图共用，所以不分平台、不随格式隐藏。
  SettingsSwitchItem(
    id: 'card_creation.anki.mining_animated_play_once',
    title: t.mining_animated_play_once,
    subtitle: t.mining_animated_play_once_hint,
    icon: FushiIcons.repeatOne,
    defaultValue: false,
    value: (SettingsContext c) => c.prefs.miningAnimatedPlayOnce,
    onChanged: (SettingsContext c, bool v) =>
        c.prefs.setMiningAnimatedPlayOnce(v),
  ),
  _stillFormatChoice(
    id: 'card_creation.anki.video_mining_still_format',
    title: t.video_mining_still_format,
    subtitle: t.video_mining_still_format_hint,
    read: (SettingsContext c) => c.prefs.videoMiningStillFormat,
    write: (SettingsContext c, MiningStillFormat v) =>
        c.prefs.setVideoMiningStillFormat(v),
  ),
  SettingsSwitchItem(
    id: 'card_creation.anki.video_mining_screenshot_subtitles',
    title: t.video_mining_screenshot_subtitles,
    subtitle: t.video_mining_screenshot_subtitles_hint,
    icon: FushiIcons.image,
    defaultValue: false,
    value: (SettingsContext c) => c.prefs.videoMiningScreenshotSubtitles,
    onChanged: (SettingsContext c, bool v) =>
        c.prefs.setVideoMiningScreenshotSubtitles(v),
  ),
  // 在线视频（媒体服务器 / 在线源扩展等网络流）点制卡后卡往哪去：后台写入（默认）/
  // 看完再制卡。副标题随选中项说明取舍。本地视频恒后台写入，不受影响。
  SettingsSegmentedItem<VideoOnlineMiningMode>(
    id: 'card_creation.anki.video_online_mining_mode',
    title: t.video_online_mining_mode,
    subtitleBuilder: (SettingsContext c) =>
        switch (c.prefs.videoOnlineMiningMode) {
          VideoOnlineMiningMode.background =>
            t.video_online_mining_mode_background_hint,
          VideoOnlineMiningMode.deferred =>
            t.video_online_mining_mode_deferred_hint,
        },
    icon: FushiIcons.cloudDownload,
    dropdown: true,
    defaultValue: VideoOnlineMiningMode.fromWireName(null),
    options: <SettingsSegmentOption<VideoOnlineMiningMode>>[
      SettingsSegmentOption<VideoOnlineMiningMode>(
        value: VideoOnlineMiningMode.background,
        label: t.video_online_mining_mode_background,
      ),
      SettingsSegmentOption<VideoOnlineMiningMode>(
        value: VideoOnlineMiningMode.deferred,
        label: t.video_online_mining_mode_deferred,
      ),
    ],
    selected: (SettingsContext c) => c.prefs.videoOnlineMiningMode,
    onChanged: (SettingsContext c, VideoOnlineMiningMode v) =>
        c.prefs.setVideoOnlineMiningMode(v),
  ),
];

/// 视频制卡封面模式：videoClip（默认）将同一时间段的画面与例句声音封装为一个片段；
/// gif = 字幕区间动图；currentFrame = 制卡那一刻的当前解码帧；subtitleStart = 当前
/// 字幕 cue 起始时间点的帧。选片段时副标题补一句片段的说明。
///
/// 「卡片媒体」页声明它；「字段映射」页（`AnkiSettingsBody` 的 fields 面板）在视频模板
/// 行旁渲染同一份声明（改模式要重探笔记类型能不能播片段），不另写一份。
SettingsSegmentedItem<VideoMiningImageMode> cardMediaVideoImageModeItem() =>
    SettingsSegmentedItem<VideoMiningImageMode>(
      id: 'card_creation.anki.video_mining_image_mode',
      title: t.video_mining_image_mode,
      subtitleBuilder: (SettingsContext c) =>
          c.prefs.videoMiningImageMode.isVideoClip
          ? t.video_mining_image_mode_video_clip_inline_hint
          : null,
      icon: FushiIcons.image,
      dropdown: true,
      defaultValue: VideoMiningImageMode.fromWireName(null),
      options: <SettingsSegmentOption<VideoMiningImageMode>>[
        SettingsSegmentOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.gif,
          label: t.video_mining_image_mode_gif,
        ),
        SettingsSegmentOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.videoClip,
          label: t.video_mining_image_mode_video_clip,
        ),
        SettingsSegmentOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.currentFrame,
          label: t.video_mining_image_mode_current_frame,
        ),
        SettingsSegmentOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.subtitleStart,
          label: t.video_mining_image_mode_subtitle_start,
        ),
      ],
      selected: (SettingsContext c) => c.prefs.videoMiningImageMode,
      onChanged: (SettingsContext c, VideoMiningImageMode v) =>
          c.prefs.setVideoMiningImageMode(v),
    );

/// 视频制卡的音画同步片段格式。[visible] 只给「字段映射」页用（那里只在选了片段时
/// 出现）；「卡片媒体」页常显。
SettingsSegmentedItem<MiningClipFormat> cardMediaVideoClipFormatItem({
  SettingsVisibility? visible,
}) => _clipFormatChoice(
  id: 'card_creation.anki.video_mining_clip_format',
  title: t.video_mining_clip_format,
  visible: visible,
  read: (SettingsContext c) => c.prefs.videoMiningClipFormat,
  write: (SettingsContext c, MiningClipFormat v) =>
      c.prefs.setVideoMiningClipFormat(v),
);

// ── galgame 制卡（只在 Windows）─────────────────────────────────────────────

bool _galSupported(SettingsContext _) => hostPlatform.isWindows;

List<SettingsItem> _galItems() => <SettingsItem>[
  // galgame 场景卡封面模式，与视频那项分开存：galgame 一句台词内画面基本静止。没有
  // 「字幕区间」，所以只给 gif / 静态截图 / 视频片段三档；视频片段来自 hook 会话的
  // 窗口录制 + 台词时间戳。
  SettingsSegmentedItem<VideoMiningImageMode>(
    id: 'card_creation.anki.gal_mining_image_mode',
    title: t.gal_mining_image_mode,
    icon: FushiIcons.image,
    visible: _galSupported,
    dropdown: true,
    defaultValue: VideoMiningImageMode.gif,
    options: <SettingsSegmentOption<VideoMiningImageMode>>[
      SettingsSegmentOption<VideoMiningImageMode>(
        value: VideoMiningImageMode.gif,
        label: t.video_mining_image_mode_gif,
      ),
      SettingsSegmentOption<VideoMiningImageMode>(
        value: VideoMiningImageMode.currentFrame,
        label: t.gal_mining_image_mode_screenshot,
      ),
      SettingsSegmentOption<VideoMiningImageMode>(
        value: VideoMiningImageMode.videoClip,
        label: t.gal_mining_image_mode_video_clip,
      ),
    ],
    // 历史值可能是 subtitleStart（与视频项共用枚举）：按 isStill 归到静态截图，
    // 不让选择落在一个没渲染的选项上。
    selected: (SettingsContext c) =>
        _galImageModeChoice(c.prefs.galMiningImageMode),
    onChanged: (SettingsContext c, VideoMiningImageMode v) =>
        c.prefs.setGalMiningImageMode(v),
  ),
  _clipFormatChoice(
    id: 'card_creation.anki.gal_mining_clip_format',
    title: t.gal_mining_clip_format,
    visible: _galSupported,
    read: (SettingsContext c) => c.prefs.galMiningClipFormat,
    write: (SettingsContext c, MiningClipFormat v) =>
        c.prefs.setGalMiningClipFormat(v),
  ),
  _animatedFormatChoice(
    id: 'card_creation.anki.gal_mining_animated_format',
    title: t.gal_mining_animated_format,
    visible: _galSupported,
    read: (SettingsContext c) => c.prefs.galMiningAnimatedFormat,
    write: (SettingsContext c, MiningAnimatedFormat v) =>
        c.prefs.setGalMiningAnimatedFormat(v),
  ),
  SettingsSwitchItem(
    id: 'card_creation.anki.gal_mining_animated_original',
    title: t.gal_mining_animated_original,
    subtitle: t.gal_mining_animated_original_hint,
    icon: FushiIcons.image,
    visible: _galSupported,
    defaultValue: false,
    value: (SettingsContext c) => c.prefs.galMiningAnimatedOriginal,
    onChanged: (SettingsContext c, bool v) =>
        c.prefs.setGalMiningAnimatedOriginal(v),
  ),
  _stillFormatChoice(
    id: 'card_creation.anki.gal_mining_still_format',
    title: t.gal_mining_still_format,
    visible: _galSupported,
    read: (SettingsContext c) => c.prefs.galMiningStillFormat,
    write: (SettingsContext c, MiningStillFormat v) =>
        c.prefs.setGalMiningStillFormat(v),
  ),
  // 反馈 II3jOBIhT5：无配音游戏截到的只有 BGM，可限长 / 定长 / 不截（全局默认；单游戏
  // 在游戏详情页「本游戏制卡设置」覆盖）。秒数行常显（理由同上面按模式不抽行的守卫
  // 约定），说明里写清只对两档生效。
  SettingsSegmentedItem<GalMiningAudioMode>(
    id: 'card_creation.anki.gal_mining_audio_mode',
    title: t.gal_mining_audio_mode,
    subtitle: t.gal_mining_audio_mode_hint,
    icon: FushiIcons.audio,
    visible: _galSupported,
    dropdown: true,
    defaultValue: GalMiningAudioMode.auto,
    options: <SettingsSegmentOption<GalMiningAudioMode>>[
      for (final GalMiningAudioMode mode in GalMiningAudioMode.values)
        SettingsSegmentOption<GalMiningAudioMode>(
          value: mode,
          label: galMiningAudioModeLabel(mode),
        ),
    ],
    selected: (SettingsContext c) => c.prefs.galMiningAudioMode,
    onChanged: (SettingsContext c, GalMiningAudioMode v) =>
        c.prefs.setGalMiningAudioMode(v),
  ),
  SettingsSliderItem(
    id: 'card_creation.anki.gal_mining_audio_seconds',
    title: t.gal_mining_audio_seconds,
    subtitle: t.gal_mining_audio_seconds_hint,
    icon: FushiIcons.timer,
    visible: _galSupported,
    min: kGalMiningAudioSecondsMin.toDouble(),
    max: kGalMiningAudioSecondsMax.toDouble(),
    divisions: kGalMiningAudioSecondsMax - kGalMiningAudioSecondsMin,
    step: 1,
    titleReadout: true,
    defaultValue: kGalMiningAudioSecondsDefault.toDouble(),
    label: (double v) => t.gal_mining_audio_seconds_readout(seconds: v.round()),
    value: (SettingsContext c) => c.prefs.galMiningAudioSeconds.toDouble(),
    onChanged: (SettingsContext c, double v) =>
        c.prefs.setGalMiningAudioSeconds(v.round()),
  ),
];

VideoMiningImageMode _galImageModeChoice(VideoMiningImageMode current) =>
    current.isVideoClip
    ? VideoMiningImageMode.videoClip
    : current.isStill
    ? VideoMiningImageMode.currentFrame
    : VideoMiningImageMode.gif;

// ── 三条格式轴（视频 / galgame 各存一份，共用一套选项文案）────────────────────

/// 音画同步片段容器 + 编码（只在封面模式为 videoClip 时生效）。默认值不是常量：偏好层
/// 按「老用户是不是显式选过 MP4 片段」推导（`PreferencesRepository.videoMiningClipFormat`），
/// 所以不声明 `defaultValue`。
SettingsSegmentedItem<MiningClipFormat> _clipFormatChoice({
  required String id,
  required String title,
  required MiningClipFormat Function(SettingsContext c) read,
  required void Function(SettingsContext c, MiningClipFormat v) write,
  SettingsVisibility? visible,
}) => SettingsSegmentedItem<MiningClipFormat>(
  id: id,
  title: title,
  subtitle: t.mining_clip_format_hint,
  icon: FushiIcons.video,
  visible: visible,
  dropdown: true,
  options: <SettingsSegmentOption<MiningClipFormat>>[
    for (final MiningClipFormat format in MiningClipFormat.values)
      SettingsSegmentOption<MiningClipFormat>(
        value: format,
        label: miningClipFormatLabel(format),
      ),
  ],
  selected: read,
  onChanged: write,
);

/// 动图编码格式，与封面模式正交（模式决定用不用动图，格式决定动图怎么编码）。
SettingsSegmentedItem<MiningAnimatedFormat> _animatedFormatChoice({
  required String id,
  required String title,
  required MiningAnimatedFormat Function(SettingsContext c) read,
  required void Function(SettingsContext c, MiningAnimatedFormat v) write,
  SettingsVisibility? visible,
}) => SettingsSegmentedItem<MiningAnimatedFormat>(
  id: id,
  title: title,
  icon: FushiIcons.playCircle,
  visible: visible,
  dropdown: true,
  defaultValue: MiningAnimatedFormat.fromWireName(null),
  options: <SettingsSegmentOption<MiningAnimatedFormat>>[
    SettingsSegmentOption<MiningAnimatedFormat>(
      value: MiningAnimatedFormat.avif,
      label: t.mining_animated_format_avif,
    ),
    SettingsSegmentOption<MiningAnimatedFormat>(
      value: MiningAnimatedFormat.webp,
      label: t.mining_animated_format_webp,
    ),
    SettingsSegmentOption<MiningAnimatedFormat>(
      value: MiningAnimatedFormat.gif,
      label: t.mining_animated_format_gif,
    ),
  ],
  selected: read,
  onChanged: write,
);

/// 静图（截图）编码格式。常显（不按封面模式隐藏）：动图抽取失败会降级成静帧，所以即使
/// 选着动图，本项也仍然决定那张降级图的格式。
SettingsSegmentedItem<MiningStillFormat> _stillFormatChoice({
  required String id,
  required String title,
  required MiningStillFormat Function(SettingsContext c) read,
  required void Function(SettingsContext c, MiningStillFormat v) write,
  String? subtitle,
  SettingsVisibility? visible,
}) => SettingsSegmentedItem<MiningStillFormat>(
  id: id,
  title: title,
  subtitle: subtitle,
  icon: FushiIcons.image,
  visible: visible,
  dropdown: true,
  defaultValue: MiningStillFormat.fromWireName(null),
  options: <SettingsSegmentOption<MiningStillFormat>>[
    SettingsSegmentOption<MiningStillFormat>(
      value: MiningStillFormat.jpg,
      label: t.mining_still_format_jpg,
    ),
    SettingsSegmentOption<MiningStillFormat>(
      value: MiningStillFormat.png,
      label: t.mining_still_format_png,
    ),
  ],
  selected: read,
  onChanged: write,
);

/// `card_creation.popup_buttons.list` 的控制通道声明。
final SettingsCliList popupHeaderButtonsCliList = SettingsCliList(
  fields: const <SettingsCliParam>[
    SettingsCliParam('label', help: '制卡按钮上显示的短名（add 必填）', required: false),
    SettingsCliParam('deck', help: '写进哪个卡组；空 = 跟随设置', required: false),
    SettingsCliParam('note_type', help: '用哪个笔记类型；空 = 跟随设置', required: false),
    SettingsCliParam(
      'field_templates',
      help: '{"字段名": "模板"} JSON；不列的字段继承字段映射，值为空串 = 留空',
      required: false,
    ),
    SettingsCliParam('omit_audio', help: 'true = 不要句子音频', required: false),
    SettingsCliParam('omit_image', help: 'true = 不要卡图', required: false),
    SettingsCliParam(
      'open_advanced',
      help: 'true = 点按先打开高级制卡，确认后才制卡',
      required: false,
    ),
    SettingsCliParam(
      'tier',
      help: 'pinned = 常驻词头行 / more = 收进「⋯」/ hidden = 隐藏',
      required: false,
    ),
    SettingsCliParam(
      'hidden',
      help: 'true = 隐藏（等于 tier=hidden），false = 放回「⋯」',
      required: false,
    ),
    SettingsCliParam(
      'position',
      help: '移到第几位（0 = 最前，只用于 set）',
      required: false,
    ),
  ],
  list: (SettingsContext c) async => listPopupHeaderButtonsForCli(c.prefs),
  add: (SettingsContext c, Map<String, String> fields) =>
      addPopupMiningSchemeForCli(c.prefs, fields),
  update: (SettingsContext c, String id, Map<String, String> fields) =>
      updatePopupHeaderButtonForCli(c.prefs, id, fields),
  remove: (SettingsContext c, String id) =>
      removePopupMiningSchemeForCli(c.prefs, id),
);

/// `card_creation.anki.rows` 上的控制通道动作。
final SettingsCliAction ankiDroidAppCliAction = SettingsCliAction(
  params: const <SettingsCliParam>[
    SettingsCliParam(
      'app',
      help: 'AnkiDroid 包名（如 com.ichi2.anki）或 auto；不给 = 只列出已装的与当前选择',
      required: false,
    ),
  ],
  run: (SettingsContext c, Map<String, String> args) => ankiDroidAppForCli(
    isAndroid: hostPlatform.isAndroid,
    useAnkiConnect: c.ref
        .read(ankiViewModelProvider)
        .settings
        .useAnkiConnectOnMobile,
    listApps: AnkiRepository.listApps,
    choose: (String? packageName) => selectAnkiDroidApp(c.ref, packageName),
    app: args['app'],
  ),
);
