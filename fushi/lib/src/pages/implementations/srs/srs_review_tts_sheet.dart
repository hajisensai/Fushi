/// 复习页 ⋯「复习选项 › 朗读」（拍板台 YmWT1x57XV，维护者选 A + B）：
///
/// - 识别模板里的 Anki `{{tts}}` 标签（渲染成朗读键）；
/// - 选中文字时可以朗读；
/// - 自动播放也念朗读键；
/// - 朗读声音（与查词 / 制卡的 TTS 兜底声音同一项）；
/// - 例句声音（与制卡的例句声音同一项，没选时例句沿用朗读声音）。
///
/// 「没有音频的字段显示朗读键」是牌组选项（牌组设置 › 音频，[SrsFieldKeys.deckTtsFill]），不在这里。
///
/// 改了立即生效（按 profile 的偏好 `srs_review_tts`，srs_review_tts.dart）：复习页监听渲染选项，
/// 当前卡原地重渲。合成的音频怎么缓存见 srs_card_tts_audio.dart。
///
/// 当前值、写回与朗读声音的选择器由打开它的「复习选项」注入（不 import AppModel / provider / 声音
/// 选择器：本文件不进 AppModel 的 import 环，test/build/import_cycle_guard_test.dart）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_review_tts.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 打开「朗读」面板。[initial] 是当前设置，[onChanged] 写回偏好；朗读声音那一行的摘要与选择器由
/// [voiceSummary] / [pickVoice] 给（「复习选项」接到 TTS 兜底声音的选择器上）。
Future<void> showSrsReviewTtsSheet(
  BuildContext context, {
  required SrsReviewTts initial,
  required ValueChanged<SrsReviewTts> onChanged,
  required String Function() voiceSummary,
  required Future<void> Function(BuildContext context) pickVoice,
  required String Function() sentenceVoiceSummary,
  required Future<void> Function(BuildContext context) pickSentenceVoice,
  required Future<int> Function() cacheBytes,
  required Future<void> Function() clearCache,
}) => adaptiveModalSheet<void>(
  context: context,
  builder: (BuildContext context) => SrsReviewTtsSheet(
    initial: initial,
    onChanged: onChanged,
    voiceSummary: voiceSummary,
    pickVoice: pickVoice,
    sentenceVoiceSummary: sentenceVoiceSummary,
    pickSentenceVoice: pickSentenceVoice,
    cacheBytes: cacheBytes,
    clearCache: clearCache,
  ),
);

/// 「朗读」面板正文。
class SrsReviewTtsSheet extends StatefulWidget {
  const SrsReviewTtsSheet({
    super.key,
    required this.initial,
    required this.onChanged,
    required this.voiceSummary,
    required this.pickVoice,
    required this.sentenceVoiceSummary,
    required this.pickSentenceVoice,
    required this.cacheBytes,
    required this.clearCache,
  });

  final SrsReviewTts initial;
  final ValueChanged<SrsReviewTts> onChanged;

  /// 朗读声音的当前选择（设置行副标题）。
  final String Function() voiceSummary;

  /// 弹出声音选择器并写回（取消时什么也不做）。
  final Future<void> Function(BuildContext context) pickVoice;

  /// 例句声音的当前选择与选择器，同上。
  final String Function() sentenceVoiceSummary;
  final Future<void> Function(BuildContext context) pickSentenceVoice;

  /// 朗读缓存（srs_card_tts_audio.dart `srsTtsCacheBytes`）占多少字节。
  final Future<int> Function() cacheBytes;

  /// 删掉全部朗读缓存（`srsTtsClearCache`）。
  final Future<void> Function() clearCache;

  @override
  State<SrsReviewTtsSheet> createState() => _SrsReviewTtsSheetState();
}

class _SrsReviewTtsSheetState extends State<SrsReviewTtsSheet> {
  late SrsReviewTts _tts = widget.initial;

  /// 朗读缓存大小；还在算 / 正在清时为 null（副标题显示占位）。
  int? _cacheBytes;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCacheBytes());
  }

  Future<void> _loadCacheBytes() async {
    final int bytes = await widget.cacheBytes();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  Future<void> _clearCache() async {
    if (_clearing) return;
    setState(() {
      _clearing = true;
      _cacheBytes = null;
    });
    try {
      await widget.clearCache();
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
    await _loadCacheBytes();
  }

  void _set(SrsReviewTts value) {
    setState(() => _tts = value);
    widget.onChanged(value);
  }

  Future<void> _pickVoice(
    Future<void> Function(BuildContext context) pick,
  ) async {
    await pick(context);
    // 声音偏好不经 provider：选完自己刷新摘要。
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final SrsReviewTts tts = _tts;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    int step = 0;
    Widget stagger(Widget child) =>
        FushiStaggeredEntrance(index: step++, child: child);
    return FushiModalSheetFrame(
      title: t.srs_review_tts_title,
      leadingIcon: FushiIcons.volumeUp,
      scrollable: true,
      body: FushiEntranceScope(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            stagger(
              AdaptiveSettingsSwitchRow(
                key: const ValueKey<String>('srs-review-tts-template-tags'),
                title: t.srs_review_tts_template_tags,
                subtitle: t.srs_review_tts_template_tags_hint,
                subtitleMaxLines: 3,
                value: tts.templateTags,
                onChanged: (bool v) => _set(tts.copyWith(templateTags: v)),
              ),
            ),
            stagger(
              AdaptiveSettingsSwitchRow(
                key: const ValueKey<String>('srs-review-tts-selection'),
                title: t.srs_review_tts_selection,
                subtitle: t.srs_review_tts_selection_hint,
                subtitleMaxLines: 3,
                value: tts.speakSelection,
                onChanged: (bool v) => _set(tts.copyWith(speakSelection: v)),
              ),
            ),
            stagger(
              AdaptiveSettingsSwitchRow(
                key: const ValueKey<String>('srs-review-tts-autoplay'),
                title: t.srs_review_tts_autoplay,
                subtitle: t.srs_review_tts_autoplay_hint,
                subtitleMaxLines: 3,
                value: tts.autoplay,
                onChanged: (bool v) => _set(tts.copyWith(autoplay: v)),
              ),
            ),
            stagger(
              AdaptiveSettingsNavigationRow(
                key: const ValueKey<String>('srs-review-tts-voice'),
                title: t.srs_review_tts_voice,
                subtitle: widget.voiceSummary(),
                icon: FushiIcons.voice,
                showIcon: true,
                onTap: () => _pickVoice(widget.pickVoice),
              ),
            ),
            stagger(
              AdaptiveSettingsNavigationRow(
                key: const ValueKey<String>('srs-review-tts-sentence-voice'),
                title: t.models_tts_sentence_voice,
                subtitle: widget.sentenceVoiceSummary(),
                icon: FushiIcons.voice,
                showIcon: true,
                onTap: () => _pickVoice(widget.pickSentenceVoice),
              ),
            ),
            stagger(
              AdaptiveSettingsRow(
                key: const ValueKey<String>('srs-review-tts-clear-cache'),
                title: t.srs_review_tts_clear_cache,
                subtitle: _cacheBytes == null
                    ? '…'
                    : FushiByteFormat.bytes(_cacheBytes),
                animateSubtitle: true,
                icon: FushiIcons.deleteSweep,
                showIcon: true,
                onTap: _clearing || _cacheBytes == 0 ? null : _clearCache,
              ),
            ),
            stagger(
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.page,
                  tokens.spacing.gap,
                  tokens.spacing.page,
                  0,
                ),
                child: Text(
                  '${t.srs_review_tts_fill_deck_note}\n${t.srs_review_tts_cache_note}',
                  key: const ValueKey<String>('srs-review-tts-cache-note'),
                  style: context.fushiType.bodySmall.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
