/// 复习页 ⋯「复习选项」：复习界面显示什么（对齐 Anki 偏好「复习」页里管显示的几项）——
/// 底部重播键放哪端、评分按钮显不显示下次间隔、页头显不显示剩余卡数、评分栏只留
/// 「重来 / 良好」，以及（当前卡不是 Fushi 卡片时）卡面跟不跟随设计系统。
/// 改了立即生效（按 profile 的偏好），面板开着就能看到复习页随之变化。
///
/// 这些以前有两项（只留重来 / 良好、卡面跟随设计系统）是顶栏上的独立开关按钮，和
/// 卡面样式入口共用同一个调色板图标，复习时满屏一排看不出谁是谁；收进这一个面板。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/creator/mining_tts_fallback_picker.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_gestures_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_tts_sheet.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_tts_audio.dart'
    show srsTtsCacheBytes, srsTtsClearCache;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_layout.dart';
import 'package:fushi/src/srs/srs_review_tts.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

/// 打开「复习选项」面板。[showDesignSkin]：当前卡不是 Fushi 卡片时为 true，面板里多一行
/// 「卡面跟随设计系统」（它只作用于非 Fushi 卡片；Fushi 卡片本身就按设计系统画）。
Future<void> showSrsReviewLayoutSheet(
  BuildContext context, {
  bool showDesignSkin = false,
}) => adaptiveModalSheet<void>(
  context: context,
  builder: (BuildContext context) =>
      SrsReviewLayoutSheet(showDesignSkin: showDesignSkin),
);

/// 「复习选项」面板正文。
class SrsReviewLayoutSheet extends ConsumerWidget {
  const SrsReviewLayoutSheet({super.key, this.showDesignSkin = false});

  /// 显示「卡面跟随设计系统」一行（当前卡不是 Fushi 卡片时）。
  final bool showDesignSkin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    final SrsReviewReplayButton replay = ref.watch(
      srsReviewReplayButtonProvider,
    );
    final bool intervals = ref.watch(srsReviewShowIntervalsProvider);
    final bool counts = ref.watch(srsReviewShowCountsProvider);
    final bool inlineEdit = ref.watch(srsReviewInlineEditProvider);
    final bool floating = ref.watch(srsReviewChromeFloatingProvider);
    final bool hideHardEasy = ref.watch(srsReviewHideHardEasyProvider);
    final bool hideRatingBar = ref.watch(srsReviewHideRatingBarProvider);
    final bool ratingBarHideable = ref.watch(
      srsReviewRatingBarHideableProvider,
    );
    final double volume = ref.watch(srsReviewVolumeProvider);
    final SrsReviewImageSize imageSize = ref.watch(srsReviewImageSizeProvider);
    // 「左 / 右」按视觉方向标：RTL 下行首在右边。
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    return FushiModalSheetFrame(
      title: t.srs_review_layout_title,
      leadingIcon: FushiIcons.dashboardCustomize,
      scrollable: true,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AdaptiveSettingsSegmentedRow<SrsReviewReplayButton>(
            key: const ValueKey<String>('srs-review-layout-replay'),
            title: t.srs_review_layout_replay_button,
            subtitle: t.srs_review_layout_replay_button_hint,
            selected: replay,
            segments: <ButtonSegment<SrsReviewReplayButton>>[
              ButtonSegment<SrsReviewReplayButton>(
                value: SrsReviewReplayButton.off,
                label: Text(t.srs_review_layout_replay_off),
              ),
              ButtonSegment<SrsReviewReplayButton>(
                value: SrsReviewReplayButton.start,
                label: Text(
                  rtl
                      ? t.srs_review_layout_replay_end
                      : t.srs_review_layout_replay_start,
                ),
              ),
              ButtonSegment<SrsReviewReplayButton>(
                value: SrsReviewReplayButton.end,
                label: Text(
                  rtl
                      ? t.srs_review_layout_replay_start
                      : t.srs_review_layout_replay_end,
                ),
              ),
            ],
            onChanged: (SrsReviewReplayButton v) =>
                prefs.setSrsReviewReplayButton(v),
          ),
          AdaptiveSettingsSliderRow(
            key: const ValueKey<String>('srs-review-layout-volume'),
            title: t.srs_review_layout_volume,
            subtitle: t.srs_review_layout_volume_hint,
            icon: FushiIcons.volumeUp,
            showIcon: true,
            value: volume,
            divisions: 20,
            readout: '${(volume * 100).round()}%',
            onChanged: (double v) => prefs.setSrsReviewVolume(v),
          ),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-review-layout-intervals'),
            title: t.srs_review_layout_show_intervals,
            subtitle: t.srs_review_layout_show_intervals_hint,
            value: intervals,
            onChanged: (bool v) => prefs.setSrsReviewShowIntervals(v),
          ),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-review-layout-counts'),
            title: t.srs_review_layout_show_counts,
            subtitle: t.srs_review_layout_show_counts_hint,
            value: counts,
            onChanged: (bool v) => prefs.setSrsReviewShowCounts(v),
          ),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-review-layout-inline-edit'),
            title: t.srs_review_inline_edit,
            subtitle: t.srs_review_inline_edit_hint,
            subtitleMaxLines: 3,
            value: inlineEdit,
            onChanged: (bool v) => prefs.setSrsReviewInlineEdit(v),
          ),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-review-layout-hide-hard-easy'),
            title: t.srs_review_hide_hard_easy,
            subtitle: t.srs_review_hide_hard_easy_hint,
            value: hideHardEasy,
            onChanged: (bool v) => prefs.setSrsReviewHideHardEasy(v),
          ),
          // 手势评不了「重来 / 良好」时不能打开（藏了就没法评分）；开着之后手势被清掉，
          // 开关留着能关，按钮已经自己回来了。
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-review-layout-hide-rating-bar'),
            title: t.srs_review_hide_rating_bar,
            subtitle: ratingBarHideable
                ? t.srs_review_hide_rating_bar_hint
                : t.srs_review_hide_rating_bar_needs_gestures(
                    gestures: t.srs_review_gestures_title,
                    again: t.srs_rating_again,
                    good: t.srs_rating_good,
                  ),
            value: hideRatingBar,
            onChanged: ratingBarHideable || hideRatingBar
                ? (bool v) => prefs.setSrsReviewHideRatingBar(v)
                : null,
          ),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-review-layout-floating-top-bar'),
            title: t.srs_review_layout_floating_top_bar,
            subtitle: t.srs_review_layout_floating_top_bar_hint,
            value: floating,
            onChanged: (bool v) => prefs.setSrsReviewChromeFloating(v),
          ),
          AdaptiveSettingsNavigationRow(
            key: const ValueKey<String>('srs-review-layout-tts'),
            title: t.srs_review_tts_title,
            subtitle: t.srs_review_tts_hint,
            icon: FushiIcons.volumeUp,
            showIcon: true,
            onTap: () => showSrsReviewTtsSheet(
              context,
              initial: SrsReviewTts.decode(prefs.srsReviewTts),
              onChanged: (SrsReviewTts v) => prefs.setSrsReviewTts(v.encode()),
              voiceSummary: () => _ttsVoiceSummary(prefs),
              pickVoice: (BuildContext context) =>
                  _pickTtsVoice(context, prefs),
              sentenceVoiceSummary: () => _sentenceVoiceSummary(prefs),
              pickSentenceVoice: (BuildContext context) =>
                  _pickTtsVoice(context, prefs, use: TtsVoiceUse.sentence),
              cacheBytes: () async {
                final SrsMediaStore? media = await ref.read(
                  srsMediaStoreProvider.future,
                );
                return media == null ? 0 : srsTtsCacheBytes(media);
              },
              clearCache: () async {
                final SrsMediaStore? media = await ref.read(
                  srsMediaStoreProvider.future,
                );
                if (media != null) await srsTtsClearCache(media);
              },
            ),
          ),
          AdaptiveSettingsNavigationRow(
            key: const ValueKey<String>('srs-review-layout-gestures'),
            title: t.srs_review_gestures_title,
            subtitle: t.srs_review_gestures_hint,
            onTap: () => openSrsReviewGesturesPage(context),
          ),
          AdaptiveSettingsSegmentedRow<SrsReviewImageSize>(
            key: const ValueKey<String>('srs-review-layout-image-size'),
            title: t.srs_review_layout_image_size,
            subtitle: t.srs_review_layout_image_size_hint,
            selected: imageSize,
            segments: <ButtonSegment<SrsReviewImageSize>>[
              ButtonSegment<SrsReviewImageSize>(
                value: SrsReviewImageSize.original,
                label: Text(t.srs_review_layout_image_original),
              ),
              ButtonSegment<SrsReviewImageSize>(
                value: SrsReviewImageSize.fitWidth,
                label: Text(t.srs_review_layout_image_fit_width),
              ),
              ButtonSegment<SrsReviewImageSize>(
                value: SrsReviewImageSize.large,
                label: Text(t.srs_review_layout_image_large),
              ),
            ],
            onChanged: (SrsReviewImageSize v) => prefs.setSrsReviewImageSize(v),
          ),
          if (showDesignSkin) _designSkinRow(ref, prefs),
        ],
      ),
    );
  }

  /// 「卡面跟随设计系统」：写进卡面外观偏好，当前卡面经外观监听原地换主题、立即生效
  /// （与卡面外观页里同一项是同一个偏好）。
  Widget _designSkinRow(WidgetRef ref, PreferencesRepository prefs) {
    final SrsCardAppearance a = ref.watch(srsCardAppearanceProvider);
    return AdaptiveSettingsSwitchRow(
      key: const ValueKey<String>('srs-review-layout-design-skin'),
      title: t.srs_card_appearance_design_skin,
      subtitle: t.srs_card_appearance_design_skin_hint,
      value: a.designSkin,
      onChanged: (bool v) =>
          prefs.setSrsCardAppearance(a.copyWith(designSkin: v)),
    );
  }
}

/// 「朗读」面板里朗读声音一行的摘要：卡面朗读键用 TTS 兜底声音念，那项设成「不使用」时按系统
/// 语音念（srs_card_tts_audio.dart 的 `srsTtsPlanOf`），这里照实显示；另起一行说明是共用的一项。
String _ttsVoiceSummary(PrefStore prefs) {
  final TtsServices services = TtsServices.of(prefs);
  final String summary = miningTtsFallbackSummary(
    choice: explicitTtsVoiceOf(
      prefs,
      use: TtsVoiceUse.word,
      contentLanguage: null,
    ),
    presets: services.store.loadPresets(),
    descriptorOf: (String id) => services.registry[id],
    systemEngineName: systemTtsEngineName(),
  );
  return '$summary\n${t.srs_review_tts_voice_shared}';
}

/// 例句声音一行的摘要；没选时写明不自动生成、朗读沿用上面那项。
String _sentenceVoiceSummary(PrefStore prefs) {
  final TtsServices services = TtsServices.of(prefs);
  return miningTtsFallbackSummary(
    use: TtsVoiceUse.sentence,
    choice: miningSentenceTtsVoiceOf(prefs, contentLanguage: null),
    presets: services.store.loadPresets(),
    descriptorOf: (String id) => services.registry[id],
    systemEngineName: systemTtsEngineName(),
  );
}

/// 选朗读声音（与查词 / 制卡的 TTS 兜底声音、例句声音同一个选择器、同两项偏好）。
Future<void> _pickTtsVoice(
  BuildContext context,
  PrefStore prefs, {
  TtsVoiceUse use = TtsVoiceUse.word,
}) async {
  final MiningTtsFallbackVoice? picked = await showMiningTtsFallbackVoicePicker(
    context,
    TtsServices.of(prefs),
    use: use,
    current: switch (use) {
      TtsVoiceUse.word => miningTtsFallbackVoiceOf(
        prefs,
        contentLanguage: null,
      ),
      TtsVoiceUse.sentence => miningSentenceTtsVoiceOf(
        prefs,
        contentLanguage: null,
      ),
    },
  );
  if (picked != null) await setMiningTtsFallbackVoice(prefs, picked, use: use);
}
