/// 统计中心「补记学习」（反馈 9NDvo0LHas）：四个统计 tab 同一个入口、同一张弹窗。
///
/// 写入与查重都在引擎的 `saveManualStudyEntry`；这里只收表单、把「这个时段已有记录」摆给
/// 用户看，以及写完后给一条带「撤销」的提示。之后仍可在会话列表里删掉那一行（同一入口）。
library;

import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/stats/stat_format.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_date_time_picker.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/stats/manual_study_entry.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:material_ui/material_ui.dart';

/// 「撤销」停留多久；过后仍可从会话列表删除。
const Duration kManualStudyEntryUndoVisible = Duration(seconds: 6);

/// 输入标题时最多列几条库内候选。
const int _kMaxSuggestions = 4;

/// 打开补记弹窗；写入成功后提示「已补记 · 撤销」。
///
/// [mediaKind]：弹窗初始选中的域（域 tab 传自己那一域）。[onChanged]：写入 / 撤销之后重聚合，
/// 调用方自己判 `mounted`。
Future<void> addManualStudyEntry(
  BuildContext context, {
  required FushiDatabase db,
  required MediaVisibility visibility,
  required String mediaKind,
  required Future<void> Function() onChanged,
}) async {
  final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
  final ManualStudyEntrySaved? saved =
      await showAppDialog<ManualStudyEntrySaved>(
        context: context,
        builder: (BuildContext _) => StatManualEntryDialog(
          db: db,
          visibility: visibility,
          initialMediaKind: mediaKind,
        ),
      );
  if (saved == null) return;
  await onChanged();
  if (messenger == null || !messenger.mounted) {
    FushiToast.show(
      msg: t.stat_manual_entry_saved,
      severity: ToastSeverity.success,
    );
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      FushiSnackBar(
        key: const ValueKey<String>('stat-manual-entry-snack'),
        content: Text(t.stat_manual_entry_saved),
        duration: kManualStudyEntryUndoVisible,
        persist: false,
        action: SnackBarAction(
          key: const ValueKey<String>('stat-manual-entry-undo'),
          label: t.undo,
          onPressed: () => unawaited(_undo(db, saved, onChanged)),
        ),
      ),
    );
}

Future<void> _undo(
  FushiDatabase db,
  ManualStudyEntrySaved saved,
  Future<void> Function() onChanged,
) async {
  await undoManualStudyEntry(db, saved);
  FushiToast.show(
    msg: t.stat_manual_entry_undone,
    severity: ToastSeverity.success,
  );
  await onChanged();
}

/// 库里可以补记的作品；上锁且未解锁的不列（[MediaVisibility]）。
Future<List<ManualStudyWork>> _loadLibraryWorks(
  FushiDatabase db,
  MediaVisibility visibility,
) async => <ManualStudyWork>[
  for (final EpubBookMeta b in await db.getEpubBookMetas())
    if (!visibility.hidesBook(b.bookKey))
      ManualStudyWork.library(
        mediaKind: kActivityMediaBook,
        mediaKey: b.bookKey,
        title: b.title,
        format: b.format,
      ),
  // 附着在 epub 上的字幕书按那本书记（`SessionBookInfo.studyMediaKey`），上面已有。
  for (final SrtBookRow b in await db.getAllSrtBooks())
    if (b.bookKey.isEmpty && !visibility.hidesSrtBook(b.uid))
      ManualStudyWork.library(
        mediaKind: kActivityMediaBook,
        mediaKey: b.uid,
        title: b.title,
      ),
  for (final VideoBookRow v in await VideoLibraryProjection.of(db).rows())
    if (!visibility.hidesVideo(v.bookUid))
      ManualStudyWork.library(
        mediaKind: kActivityMediaVideo,
        mediaKey: v.bookUid,
        title: v.title,
      ),
  for (final GalgameRow g in await db.getAllGalgames())
    if (!visibility.hidesGame(g.id))
      ManualStudyWork.library(
        mediaKind: kActivityMediaGame,
        mediaKey: g.id,
        title: g.name,
      ),
];

/// 补记弹窗本体；写入成功后以 [ManualStudyEntrySaved] 关闭。
@visibleForTesting
class StatManualEntryDialog extends StatefulWidget {
  const StatManualEntryDialog({
    required this.db,
    required this.visibility,
    required this.initialMediaKind,
    super.key,
  });

  final FushiDatabase db;
  final MediaVisibility visibility;
  final String initialMediaKind;

  @override
  State<StatManualEntryDialog> createState() => _StatManualEntryDialogState();
}

class _StatManualEntryDialogState extends State<StatManualEntryDialog> {
  final TextEditingController _title = TextEditingController();
  final TextEditingController _date = TextEditingController();
  final TextEditingController _start = TextEditingController();
  final TextEditingController _minutes = TextEditingController(text: '30');
  final TextEditingController _chars = TextEditingController();
  final TextEditingController _pages = TextEditingController();

  late String _mediaKind = widget.initialMediaKind;
  List<ManualStudyWork> _library = const <ManualStudyWork>[];

  /// 从候选里点中的作品；标题再被改动就作废。
  ManualStudyWork? _picked;

  /// 点过一次「补记」之后才显示「没填标题」，不在刚打开时就报错。
  bool _submitted = false;
  bool _saving = false;

  /// 上一次提交没写成的原因（时段重叠 / 被清空压掉）；任何一项改动后作废。
  ManualStudyEntryResult? _blocked;

  bool get _isBook => _mediaKind == kActivityMediaBook;
  bool get _isGame => _mediaKind == kActivityMediaGame;

  /// 视频域只计时、不计字（与播放器的时钟同律）。
  bool get _hasChars => _isBook || _isGame;

  @override
  void initState() {
    super.initState();
    final DateTime start = DateTime.now().subtract(const Duration(minutes: 30));
    _date.text = FushiDatabase.statCalendarDayKeyOf(start);
    _start.text = _timeText(start.hour, start.minute);
    unawaited(_loadLibrary());
  }

  @override
  void dispose() {
    for (final TextEditingController c in <TextEditingController>[
      _title,
      _date,
      _start,
      _minutes,
      _chars,
      _pages,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadLibrary() async {
    final List<ManualStudyWork> works;
    try {
      works = await _loadLibraryWorks(widget.db, widget.visibility);
    } on Exception catch (e, st) {
      // 没有候选仍能手填标题；日志里留下原因。
      ErrorLogService.instance.log('StatManualEntry.library', e, st);
      return;
    }
    if (mounted) setState(() => _library = works);
  }

  static String _timeText(int hour, int minute) =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  DateTime? get _parsedDay {
    final String raw = _date.text.trim();
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) return null;
    final DateTime? parsed = DateTime.tryParse(raw);
    // `2026-02-31` 会溢出成 3 月；回读一致才认。
    return parsed != null && FushiDatabase.statCalendarDayKeyOf(parsed) == raw
        ? parsed
        : null;
  }

  TimeOfDay? get _parsedStart {
    final RegExpMatch? m = RegExp(
      r'^(\d{1,2}):(\d{2})$',
    ).firstMatch(_start.text.trim());
    if (m == null) return null;
    final int hour = int.parse(m.group(1)!);
    final int minute = int.parse(m.group(2)!);
    return hour < 24 && minute < 60
        ? TimeOfDay(hour: hour, minute: minute)
        : null;
  }

  int? get _parsedMinutes {
    final int? v = int.tryParse(_minutes.text.trim());
    return v == null || v < 1 || v > kManualStudyMaxDuration.inMinutes
        ? null
        : v;
  }

  /// 可不填的数量：空 = 0；不合法返回 null。
  static int? _parsedAmount(TextEditingController c) {
    final String raw = c.text.trim();
    if (raw.isEmpty) return 0;
    final int? v = int.tryParse(raw);
    return v == null || v < 0 || v > kManualStudyMaxAmount ? null : v;
  }

  /// 库内候选：当前域里标题含输入文字的（没输入时列最前几条）。
  List<ManualStudyWork> get _suggestions {
    if (_picked != null) return const <ManualStudyWork>[];
    final String needle = _title.text.trim().toLowerCase();
    return <ManualStudyWork>[
      for (final ManualStudyWork w in _library)
        if (w.mediaKind == _mediaKind &&
            (needle.isEmpty || w.title.toLowerCase().contains(needle)))
          w,
    ].take(_kMaxSuggestions).toList();
  }

  /// 这次要记到哪部作品。手打的标题与库里唯一一部同名时就是那一部，否则同一本书会分成
  /// 「库里的」和「手填的」两个条目，重叠检查也查不到。
  ManualStudyWork? get _work {
    if (_picked case final ManualStudyWork picked) return picked;
    final String title = _title.text.trim();
    if (title.isEmpty) return null;
    final List<ManualStudyWork> same = <ManualStudyWork>[
      for (final ManualStudyWork w in _library)
        if (w.mediaKind == _mediaKind && w.title.trim() == title) w,
    ];
    if (same.length == 1) return same.single;
    return _isGame
        ? null
        : ManualStudyWork.titled(mediaKind: _mediaKind, title: title);
  }

  ManualStudyEntry? get _entry {
    final ManualStudyWork? work = _work;
    final DateTime? day = _parsedDay;
    final TimeOfDay? start = _parsedStart;
    final int? minutes = _parsedMinutes;
    final int? chars = _hasChars ? _parsedAmount(_chars) : 0;
    final int? pages = _isBook ? _parsedAmount(_pages) : 0;
    if (work == null ||
        day == null ||
        start == null ||
        minutes == null ||
        chars == null ||
        pages == null) {
      return null;
    }
    final Duration length = Duration(minutes: minutes);
    return ManualStudyEntry(
      work: work,
      start: DateTime(day.year, day.month, day.day, start.hour, start.minute),
      duration: length,
      chars: chars,
      pages: pages,
    );
  }

  bool get _inFuture {
    final DateTime? day = _parsedDay;
    final TimeOfDay? start = _parsedStart;
    final int? minutes = _parsedMinutes;
    if (day == null || start == null || minutes == null) return false;
    return DateTime(
      day.year,
      day.month,
      day.day,
      start.hour,
      start.minute,
    ).add(Duration(minutes: minutes)).isAfter(DateTime.now());
  }

  /// 表单有改动：上一次的重叠提示说的是旧内容，「仍要补记」不能沿用。
  void _edited() => setState(() => _blocked = null);

  void _selectKind(String kind) => setState(() {
    _mediaKind = kind;
    _picked = null;
    _title.clear();
    _submitted = false;
    _blocked = null;
  });

  void _pick(ManualStudyWork work) => setState(() {
    _picked = work;
    _title.text = work.title;
    _blocked = null;
  });

  Future<void> _submit({bool allowOverlap = false}) async {
    final ManualStudyEntry? entry = _entry;
    if (_saving) return;
    if (entry == null || _inFuture) {
      setState(() => _submitted = true);
      return;
    }
    setState(() {
      _submitted = true;
      _saving = true;
    });
    ManualStudyEntryResult? result;
    try {
      result = await saveManualStudyEntry(
        widget.db,
        entry,
        allowOverlap: allowOverlap,
      );
    } on Exception catch (e, st) {
      ErrorLogService.instance.log('StatManualEntry.save', e, st);
      FushiToast.show(
        msg: t.stat_manual_entry_failed,
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _blocked = result;
        });
      }
    }
    if (mounted && result is ManualStudyEntrySaved) {
      Navigator.pop(context, result);
    }
  }

  Future<void> _pickDate() async {
    final DateTime now = DateTime.now();
    final DateTime initial = _parsedDay ?? now;
    final DateTime? picked = await showFushiDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime((initial.isAfter(now) ? now : initial).year - 10),
      lastDate: now,
    );
    if (picked == null || !mounted) return;
    _date.text = FushiDatabase.statCalendarDayKeyOf(picked);
    _edited();
  }

  Future<void> _pickStart() async {
    final TimeOfDay? picked = await showFushiTimePicker(
      context: context,
      initialTime: _parsedStart ?? TimeOfDay.now(),
    );
    if (picked == null || !mounted) return;
    _start.text = _timeText(picked.hour, picked.minute);
    _edited();
  }

  String? get _titleError {
    if (!_submitted || _work != null) return null;
    return _isGame
        ? t.stat_manual_entry_game_missing
        : t.stat_manual_entry_title_missing;
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ManualStudyEntryResult? blocked = _blocked;
    final bool canOverride =
        blocked is ManualStudyEntryOverlaps && !blocked.sameWork;
    final SizedBox gap = SizedBox(height: tokens.spacing.gap);
    return FushiDialogFrame(
      maxWidth: 460,
      maxHeightFactor: 0.86,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.stat_manual_entry_add,
        leadingIcon: FushiIcons.add,
        scrollable: true,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              t.stat_manual_entry_hint,
              style: tokens.type.metadata.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            gap,
            KeyedSubtree(
              key: const ValueKey<String>('stat-manual-entry-kind'),
              child: adaptiveSegmentedButton<String>(
                context: context,
                segments: <ButtonSegment<String>>[
                  ButtonSegment<String>(
                    value: kActivityMediaBook,
                    label: Text(t.home_filter_read),
                  ),
                  ButtonSegment<String>(
                    value: kActivityMediaVideo,
                    label: Text(t.home_filter_watch),
                  ),
                  ButtonSegment<String>(
                    value: kActivityMediaGame,
                    label: Text(t.home_filter_game),
                  ),
                ],
                selected: <String>{_mediaKind},
                onSelectionChanged: (Set<String> next) {
                  if (next.isNotEmpty) _selectKind(next.first);
                },
              ),
            ),
            gap,
            FushiTextField(
              key: const ValueKey<String>('stat-manual-entry-title'),
              controller: _title,
              labelText: t.stat_manual_entry_title,
              hintText: _isGame
                  ? t.stat_manual_entry_title_library
                  : t.stat_manual_entry_title_or_type,
              helperText: _work?.mediaKey != null
                  ? t.stat_manual_entry_in_library
                  : null,
              errorText: _titleError,
              autofocus: true,
              onChanged: (_) {
                _picked = null;
                _edited();
              },
            ),
            _buildSuggestions(context, tokens, colors),
            gap,
            FushiTextField(
              key: const ValueKey<String>('stat-manual-entry-date'),
              controller: _date,
              labelText: t.stat_session_edit_date,
              hintText: 'YYYY-MM-DD',
              errorText: _parsedDay == null
                  ? t.stat_session_edit_date_invalid
                  : null,
              onChanged: (_) => _edited(),
              suffixIcon: FushiIconButtonControl(
                tooltip: t.stat_session_edit_date,
                icon: const FushiIcon(FushiIcons.calendar, size: 18),
                onPressed: _pickDate,
              ),
            ),
            gap,
            FushiTextField(
              key: const ValueKey<String>('stat-manual-entry-start'),
              controller: _start,
              labelText: t.stat_manual_entry_start,
              hintText: 'HH:MM',
              keyboardType: TextInputType.datetime,
              errorText: _parsedStart == null
                  ? t.stat_manual_entry_start_invalid
                  : null,
              onChanged: (_) => _edited(),
              suffixIcon: FushiIconButtonControl(
                tooltip: t.stat_manual_entry_start,
                icon: const FushiIcon(FushiIcons.schedule, size: 18),
                onPressed: _pickStart,
              ),
            ),
            gap,
            FushiTextField(
              key: const ValueKey<String>('stat-manual-entry-minutes'),
              controller: _minutes,
              labelText: t.stat_manual_entry_duration,
              keyboardType: TextInputType.number,
              errorText: _parsedMinutes == null
                  ? t.stat_manual_entry_duration_invalid
                  : _inFuture
                  ? t.stat_manual_entry_future
                  : null,
              onChanged: (_) => _edited(),
              onSubmitted: (_) => unawaited(_submit()),
            ),
            if (_hasChars) ...<Widget>[
              gap,
              _amountField(
                key: 'stat-manual-entry-chars',
                controller: _chars,
                label: t.stat_session_edit_chars,
              ),
            ],
            if (_isBook) ...<Widget>[
              gap,
              _amountField(
                key: 'stat-manual-entry-pages',
                controller: _pages,
                label: t.stat_manual_entry_pages,
              ),
            ],
          ],
        ),
        // 表单比面板高时正文自己滚动，原因与按钮固定在底部，提交后一定看得见。
        footer: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            FushiAnimatedSize(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              alignment: Alignment.topCenter,
              child: blocked == null || blocked is ManualStudyEntrySaved
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: EdgeInsets.only(bottom: tokens.spacing.gap),
                      child: _buildBlocked(blocked),
                    ),
            ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: <Widget>[
                FushiDialogAction(
                  label: t.dialog_cancel,
                  onPressed: () => Navigator.pop(context),
                ),
                FushiDialogAction(
                  key: const ValueKey<String>('stat-manual-entry-save'),
                  label: canOverride
                      ? t.stat_manual_entry_add_anyway
                      : t.dialog_save,
                  kind: FushiDialogActionKind.primary,
                  onPressed:
                      _saving || (_submitted && (_entry == null || _inFuture))
                      ? null
                      : () => unawaited(_submit(allowOverlap: canOverride)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _amountField({
    required String key,
    required TextEditingController controller,
    required String label,
  }) => FushiTextField(
    key: ValueKey<String>(key),
    controller: controller,
    labelText: label,
    hintText: '0',
    keyboardType: TextInputType.number,
    errorText: _parsedAmount(controller) == null
        ? t.stat_manual_entry_amount_invalid
        : null,
    onChanged: (_) => _edited(),
    onSubmitted: (_) => unawaited(_submit()),
  );

  Widget _buildSuggestions(
    BuildContext context,
    FushiDesignTokens tokens,
    ColorScheme colors,
  ) {
    final List<ManualStudyWork> suggestions = _suggestions;
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      alignment: Alignment.topCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final ManualStudyWork w in suggestions)
            FushiListItem(
              key: ValueKey<String>('stat-manual-entry-work-${w.mediaKey}'),
              density: FushiListDensity.compact,
              minHeight: kMinInteractiveDimension,
              title: Text(w.title),
              onTap: () => _pick(w),
            ),
        ],
      ),
    );
  }

  /// 没写成的原因：清空压掉 / 同一部作品已有记录 / 别的作品占着这个时段。
  Widget _buildBlocked(ManualStudyEntryResult blocked) {
    if (blocked is! ManualStudyEntryOverlaps) {
      return FushiInlineNotice(
        key: const ValueKey<String>('stat-manual-entry-suppressed'),
        severity: FushiNoticeSeverity.error,
        message: t.stat_manual_entry_suppressed,
      );
    }
    final List<String> lines = <String>[
      if (blocked.sameWork) t.stat_manual_entry_duplicate,
      for (final StudySession s in blocked.sessions.take(3))
        '${_sessionTitle(s)}${formatStatSessionRange(s.startAt, s.endAt)}',
      if (blocked.sessions.length > 3) '…',
    ];
    return FushiInlineNotice(
      key: ValueKey<String>(
        blocked.sameWork
            ? 'stat-manual-entry-duplicate'
            : 'stat-manual-entry-overlap',
      ),
      severity: blocked.sameWork
          ? FushiNoticeSeverity.error
          : FushiNoticeSeverity.warning,
      title: t.stat_manual_entry_overlap,
      message: lines.join('\n'),
    );
  }

  /// 上锁且未解锁的作品只报时段，不露标题。
  String _sessionTitle(StudySession s) {
    final MediaVisibility v = widget.visibility;
    final bool hidden = s.isGame
        ? v.hidesGame(s.mediaKey)
        : s.isVideo
        ? v.hidesVideo(s.mediaKey)
        : v.hidesBook(s.mediaKey) || v.hidesSrtBook(s.mediaKey);
    return hidden || s.title.isEmpty ? '' : '${s.title} · ';
  }
}
