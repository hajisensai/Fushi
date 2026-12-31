import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/bilingual_cue_split.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_engine/media/video/subtitle/bilingual_line_layout.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show subtitleLanguageNativeName;
import 'package:material_ui/material_ui.dart' show ButtonSegment;

/// 字幕面板的「双语字幕拆成主副」行（拍板 3g6YdW5W91-rest 第 3 项）：只在当前主字幕是
/// 每句两行、两种文字时由调用方放出来，说明写出认出的上下行，用户照着选。
///
/// 分段外观与切换动效由 [AdaptiveSettingsSegmentedRow] 分设计系统给。
class VideoBilingualSplitRow extends StatelessWidget {
  const VideoBilingualSplitRow({
    super.key,
    required this.layout,
    required this.mode,
    required this.onChanged,
  });

  final BilingualLineLayout layout;
  final VideoBilingualSplitMode mode;
  final ValueChanged<VideoBilingualSplitMode> onChanged;

  static String _scriptLabel(SubtitleLineScript script) => switch (script) {
    SubtitleLineScript.japanese => t.video_subtitle_split_script_japanese,
    SubtitleLineScript.chinese => t.video_subtitle_split_script_chinese,
    SubtitleLineScript.korean => t.video_subtitle_split_script_korean,
    // 印地语 / 天城文按母语名展示（与字幕语言标签同口径）。
    SubtitleLineScript.devanagari => subtitleLanguageNativeName('hi'),
    // 只按字母认，说不准是英语还是别的语言。
    SubtitleLineScript.latin ||
    SubtitleLineScript.neutral => t.video_subtitle_split_script_latin,
  };

  @override
  Widget build(BuildContext context) =>
      AdaptiveSettingsSegmentedRow<VideoBilingualSplitMode>(
        title: t.video_subtitle_split_title,
        subtitle: t.video_subtitle_split_layout(
          top: _scriptLabel(layout.top),
          bottom: _scriptLabel(layout.bottom),
        ),
        segments: <ButtonSegment<VideoBilingualSplitMode>>[
          ButtonSegment<VideoBilingualSplitMode>(
            value: VideoBilingualSplitMode.none,
            label: Text(t.video_subtitle_split_off),
          ),
          ButtonSegment<VideoBilingualSplitMode>(
            value: VideoBilingualSplitMode.topPrimary,
            label: Text(t.video_subtitle_split_top_primary),
          ),
          ButtonSegment<VideoBilingualSplitMode>(
            value: VideoBilingualSplitMode.bottomPrimary,
            label: Text(t.video_subtitle_split_bottom_primary),
          ),
        ],
        selected: mode,
        onChanged: onChanged,
      );
}
