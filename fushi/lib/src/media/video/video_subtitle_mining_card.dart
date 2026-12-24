import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/subtitle_transcript_text.dart';
import 'package:fushi/src/media/video/video_subtitle_browser_model.dart';
import 'package:fushi/src/media/video/video_subtitle_jump_panel.dart'
    show formatCueTimestamp;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

/// 例句里某个字起、现有词典最长匹配到的词。
@immutable
class SubtitleBrowserWordMatch {
  const SubtitleBrowserWordMatch({
    required this.start,
    required this.count,
    required this.expression,
    required this.reading,
    required this.result,
  });

  /// 命中的那一段在这一行里从第几个字开始、几个字。
  final int start;
  final int count;
  final String expression;
  final String reading;
  final DictionarySearchResult result;
}

typedef SubtitleBrowserWordLookup =
    Future<SubtitleBrowserWordMatch?> Function(String text, int grapheme);

/// 词条预览。画好（字段能取了）时调 `onReady`。
typedef SubtitleBrowserPreviewBuilder =
    Widget Function(
      BuildContext context,
      SubtitleBrowserWordMatch match,
      VoidCallback onReady,
    );

/// 全屏字幕浏览器长按一行弹出的制卡卡片（拍板设计图 4-0）：例句范围、例句里的词都能
/// 再改，点「制卡」才写卡。外观全走公共按钮与设计 token，三套设计系统共用一份布局。
class VideoSubtitleMiningCard extends StatefulWidget {
  const VideoSubtitleMiningCard({
    required this.initialRange,
    required this.lookup,
    required this.previewBuilder,
    required this.onRangeChanged,
    required this.onMine,
    required this.onClose,
    this.fontFamily,
    this.textScale = 1,
    super.key,
  });

  final SubtitleBrowserMineRange initialRange;
  final SubtitleBrowserWordLookup lookup;
  final SubtitleBrowserPreviewBuilder previewBuilder;

  /// 起止句改了（列表跟着标出范围）。
  final ValueChanged<SubtitleBrowserMineRange> onRangeChanged;

  /// 写卡；返回 true = 已收下（卡片收起），false = 没写成（卡片留着，可再试）。
  final Future<bool> Function(
    SubtitleBrowserMineRange range,
    SubtitleBrowserWordMatch match,
  )
  onMine;
  final VoidCallback onClose;
  final String? fontFamily;

  /// 例句字号相对主题正文字号的倍数（播放页的界面缩放）。
  final double textScale;

  @override
  State<VideoSubtitleMiningCard> createState() =>
      _VideoSubtitleMiningCardState();
}

class _VideoSubtitleMiningCardState extends State<VideoSubtitleMiningCard> {
  late SubtitleBrowserMineRange _range = widget.initialRange;
  SubtitleBrowserWordMatch? _match;
  bool _looking = true;
  bool _ready = false;
  bool _mining = false;

  /// 连点几个词时只认最后一次查词的结果。
  int _lookupTicket = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_lookupWord());
  }

  Future<void> _lookupWord() async {
    final int ticket = ++_lookupTicket;
    final SubtitleBrowserWord word = _range.word;
    final SubtitleBrowserWordMatch? match = await widget.lookup(
      _range.wordCue.text,
      word.grapheme,
    );
    if (!mounted || ticket != _lookupTicket) return;
    setState(() {
      _looking = false;
      _match = match;
    });
  }

  void _apply(SubtitleBrowserMineRange next) {
    if (identical(next, _range)) return;
    final bool wordChanged = next.word != _range.word;
    final bool boundsChanged =
        next.first != _range.first || next.last != _range.last;
    setState(() {
      _range = next;
      if (wordChanged) {
        _looking = true;
        _ready = false;
        _match = null;
      }
    });
    if (boundsChanged) widget.onRangeChanged(next);
    if (wordChanged) unawaited(_lookupWord());
  }

  Future<void> _mine() async {
    final SubtitleBrowserWordMatch? match = _match;
    if (match == null || !_ready || _mining) return;
    setState(() => _mining = true);
    final bool accepted = await widget.onMine(_range, match);
    if (!mounted) return;
    setState(() => _mining = false);
    if (accepted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TextStyle label = tokens.type.metadata;
    final SubtitleBrowserWordMatch? match = _match;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            children: <Widget>[
              Text(
                t.video_subtitle_browser_mine_title(count: _range.length),
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 10),
              for (int i = _range.first; i <= _range.last; i++)
                for (int l = 0; l < _range.sentences[i].cues.length; l++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: _buildLine(cs, i, l),
                  ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  Text(t.video_subtitle_browser_mine_word, style: label),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      match?.expression ??
                          (_looking ? '…' : t.favorites_batch_mine_no_entry),
                      key: const ValueKey<String>(
                        'video-subtitle-mining-card-word',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: match == null ? cs.onSurfaceVariant : cs.primary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      t.video_subtitle_browser_mine_word_hint,
                      style: label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              _buildStepper(
                name: 'first',
                label: t.video_subtitle_browser_mine_from(
                  time: formatCueTimestamp(_range.startMs),
                ),
                move: _range.moveFirst,
                canMove: _range.canMoveFirst,
              ),
              _buildStepper(
                name: 'last',
                label: t.video_subtitle_browser_mine_to(
                  time: formatCueTimestamp(_range.endMs),
                ),
                move: _range.moveLast,
                canMove: _range.canMoveLast,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FushiTag(
                    icon: FushiIcons.volumeUp,
                    text: t.video_subtitle_browser_mine_audio(
                      seconds: ((_range.endMs - _range.startMs) / 1000)
                          .toStringAsFixed(1),
                    ),
                    backgroundColor: cs.secondaryContainer,
                    foregroundColor: cs.onSecondaryContainer,
                  ),
                  FushiTag(
                    icon: FushiIcons.image,
                    text: t.video_subtitle_browser_mine_frame,
                    backgroundColor: cs.secondaryContainer,
                    foregroundColor: cs.onSecondaryContainer,
                  ),
                ],
              ),
              if (match != null) ...<Widget>[
                const SizedBox(height: 10),
                SizedBox(
                  // 词条预览同时是取卡片字段的来源，必须真画在屏幕上。
                  height: 180,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(tokens.radii.control),
                    child: widget.previewBuilder(context, match, () {
                      if (mounted && identical(match, _match) && !_ready) {
                        setState(() => _ready = true);
                      }
                    }),
                  ),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              FushiPressScale(
                child: FushiTextButton(
                  key: const ValueKey<String>(
                    'video-subtitle-mining-card-cancel',
                  ),
                  onPressed: widget.onClose,
                  child: Text(t.dialog_cancel),
                ),
              ),
              const SizedBox(width: 8),
              FushiPressScale(
                child: FushiFilledButton(
                  key: const ValueKey<String>(
                    'video-subtitle-mining-card-mine',
                  ),
                  onPressed: match != null && _ready && !_mining
                      ? () => unawaited(_mine())
                      : null,
                  child: Text(t.video_subtitle_browser_mine),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 例句的一行；点里面的词就换成那个词。
  Widget _buildLine(ColorScheme cs, int sentence, int line) {
    final AudioCue cue = _range.sentences[sentence].cues[line];
    final SubtitleBrowserWord word = _range.word;
    final SubtitleBrowserWordMatch? match = _match;
    return SubtitleTranscriptText(
      key: ValueKey<String>('video-subtitle-mining-card-line-$sentence-$line'),
      text: cue.text,
      style: subtitleTranscriptTextStyle(
        color: cs.onSurface,
        fontSize:
            (Theme.of(context).textTheme.bodyLarge?.fontSize ?? 16) *
            widget.textScale,
        selected: false,
        fontFamily: widget.fontFamily,
      ),
      lookupHighlight:
          match != null && word.sentence == sentence && word.line == line
          ? (start: match.start, count: match.count)
          : null,
      onLookup: (int grapheme, Rect _) => _apply(
        _range.withWord((sentence: sentence, line: line, grapheme: grapheme)),
      ),
    );
  }

  Widget _buildStepper({
    required String name,
    required String label,
    required SubtitleBrowserMineRange Function(int delta) move,
    required bool Function(int delta) canMove,
  }) {
    Widget button(int delta, IconData icon, String tooltip) =>
        FushiIconButtonControl(
          key: ValueKey<String>(
            'video-subtitle-mining-card-$name-${delta < 0 ? 'prev' : 'next'}',
          ),
          tooltip: tooltip,
          paddedTapTarget: true,
          onPressed: canMove(delta) ? () => _apply(move(delta)) : null,
          icon: FushiIcon(icon, size: 20),
        );
    return Row(
      children: <Widget>[
        Expanded(
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              alignment: Alignment.centerLeft,
              children: <Widget>[...previous, ?current],
            ),
            child: Text(
              label,
              key: ValueKey<String>(label),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ),
        button(
          -1,
          FushiIcons.chevronLeft,
          t.video_subtitle_browser_mine_prev_line,
        ),
        button(
          1,
          FushiIcons.chevronRight,
          t.video_subtitle_browser_mine_next_line,
        ),
      ],
    );
  }
}
