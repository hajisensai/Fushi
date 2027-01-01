import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isGlassDesign;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveDialogAction, adaptiveModalSheet, adaptiveSegmentedButton;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiModalSheetFrame;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics, fushiAppleUsesMacMetrics;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassDatePicker, GlassSurfaceStyle;
import 'package:material_ui/material_ui.dart';

/// 日期 / 时间选择的设计系统分派入口（页面层不写裸 `showDatePicker` /
/// `showTimePicker`，analyzer 规则 `fushi_no_raw_design_controls`）。
///
/// - MD3（M3E）：原样调 SDK 的 [showDatePicker] / [showTimePicker]，参数一一透传，
///   外观与行为与直接调用一字不差。
/// - Apple（Cupertino，判据 [isGlassDesign]）：日期用 liquid_glass_widgets 的
///   日历 [GlassDatePicker]，时间用 cupertino_ui 的 [CupertinoDatePicker] 滚轮，
///   都放进 Apple sheet——iOS 档（窄屏）是底部 sheet，
///   顶部导航栏左「取消」右「完成」（[FushiAppleSheetHeader]）；macOS 档（宽屏，
///   [fushiAppleUsesMacMetrics]）是窗口正中的浮动 sheet，标题在上、「取消 /
///   完成」按钮靠右在下（macOS sheet 惯例）。点遮罩 / Esc / 取消返回 null。
Future<DateTime?> showFushiDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  String? helpText,
}) {
  if (!isGlassDesign(context)) {
    return showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
      helpText: helpText,
    );
  }
  final DateTime min = DateUtils.dateOnly(firstDate);
  final DateTime max = DateTime(
    lastDate.year,
    lastDate.month,
    lastDate.day,
    23,
    59,
    59,
  );
  DateTime initial = DateUtils.dateOnly(initialDate);
  if (initial.isBefore(min)) initial = min;
  if (initial.isAfter(max)) initial = DateUtils.dateOnly(max);
  return adaptiveModalSheet<DateTime>(
    context: context,
    showDragHandle: false,
    builder: (BuildContext sheetContext) => _FushiApplePickerSheet(
      title: helpText,
      mode: CupertinoDatePickerMode.date,
      initial: initial,
      minimum: min,
      maximum: max,
      onDone: (DateTime value) =>
          Navigator.of(sheetContext).pop(DateUtils.dateOnly(value)),
    ),
  );
}

/// 日期区间选择（见 [showFushiDatePicker] 的分派说明）。Apple 下是一张日历配
/// 「开始 / 结束」分段：两端各自保留选过的日子，选反了交给「完成」时对调。
Future<DateTimeRange?> showFushiDateRangePicker({
  required BuildContext context,
  required DateTimeRange initialDateRange,
  required DateTime firstDate,
  required DateTime lastDate,
  DateTime? currentDate,
  String? helpText,
}) {
  if (!isGlassDesign(context)) {
    return showDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: lastDate,
      currentDate: currentDate,
      initialDateRange: initialDateRange,
      helpText: helpText,
    );
  }
  return adaptiveModalSheet<DateTimeRange>(
    context: context,
    showDragHandle: false,
    builder: (BuildContext sheetContext) => _FushiAppleRangeSheet(
      title: helpText,
      initial: initialDateRange,
      minimum: DateUtils.dateOnly(firstDate),
      maximum: DateUtils.dateOnly(lastDate),
    ),
  );
}

/// 时间选择（见 [showFushiDatePicker] 的分派说明）。Apple 下 12 / 24 小时制跟随
/// [MediaQuery.alwaysUse24HourFormatOf]（与 SDK 时间选择器同一来源）。
Future<TimeOfDay?> showFushiTimePicker({
  required BuildContext context,
  required TimeOfDay initialTime,
  String? helpText,
}) {
  if (!isGlassDesign(context)) {
    return showTimePicker(
      context: context,
      initialTime: initialTime,
      helpText: helpText,
    );
  }
  final DateTime anchor = DateTime(2000, 1, 1);
  return adaptiveModalSheet<TimeOfDay>(
    context: context,
    showDragHandle: false,
    builder: (BuildContext sheetContext) => _FushiApplePickerSheet(
      title: helpText,
      mode: CupertinoDatePickerMode.time,
      initial: DateTime(
        anchor.year,
        anchor.month,
        anchor.day,
        initialTime.hour,
        initialTime.minute,
      ),
      onDone: (DateTime value) =>
          Navigator.of(sheetContext).pop(TimeOfDay.fromDateTime(value)),
    ),
  );
}

/// Apple 日期 / 时间 sheet 的内容：滚轮 + 「取消 / 完成」。滚轮的值只在本地
/// 暂存，按「完成」才经 [onDone] 交出去（iOS 惯例：滚动不即时生效）。
class _FushiApplePickerSheet extends StatefulWidget {
  const _FushiApplePickerSheet({
    required this.mode,
    required this.initial,
    required this.onDone,
    this.title,
    this.minimum,
    this.maximum,
  });

  final CupertinoDatePickerMode mode;
  final DateTime initial;
  final DateTime? minimum;
  final DateTime? maximum;
  final String? title;
  final ValueChanged<DateTime> onDone;

  @override
  State<_FushiApplePickerSheet> createState() => _FushiApplePickerSheetState();
}

class _FushiApplePickerSheetState extends State<_FushiApplePickerSheet> {
  late DateTime _value = widget.initial;

  @override
  Widget build(BuildContext context) {
    final Widget picker = widget.mode == CupertinoDatePickerMode.date
        ? _FushiAppleCalendar(
            initial: widget.initial,
            minimum: widget.minimum,
            maximum: widget.maximum,
            onChanged: (DateTime value) => _value = value,
          )
        : _wheel(context);
    return _FushiApplePickerFrame(
      title: widget.title,
      onDone: () => widget.onDone(_value),
      child: picker,
    );
  }

  Widget _wheel(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool mac = fushiAppleUsesMacMetrics(context);
    final double scale = FushiAppleMetrics.of(context).scale;
    final Brightness brightness = Theme.of(context).colorScheme.brightness;
    return CupertinoTheme(
      data: CupertinoThemeData(
        brightness: brightness,
        primaryColor: apple.accent,
        textTheme: CupertinoTextThemeData(
          dateTimePickerTextStyle: TextStyle(
            fontSize: (mac ? 15 : 21) * scale,
            letterSpacing: 0,
            color: apple.label,
          ),
        ),
      ),
      child: SizedBox(
        key: const ValueKey<String>('fushi-apple-date-picker'),
        height: (mac ? 168 : 216) * scale,
        child: CupertinoDatePicker(
          mode: widget.mode,
          initialDateTime: widget.initial,
          minimumDate: widget.minimum,
          maximumDate: widget.maximum,
          use24hFormat: MediaQuery.alwaysUse24HourFormatOf(context),
          itemExtent: (mac ? 24 : 32) * scale,
          onDateTimeChanged: (DateTime value) => _value = value,
        ),
      ),
    );
  }
}

/// 日历：库的 [GlassDatePicker]（月历 + 点标题切年月滚轮）。已经在 sheet 面板里，
/// 用实色面不再叠一层玻璃；月份 / 星期名与每周首日跟随系统本地化。
class _FushiAppleCalendar extends StatelessWidget {
  const _FushiAppleCalendar({
    required this.initial,
    required this.onChanged,
    this.minimum,
    this.maximum,
    super.key,
  });

  final DateTime initial;
  final DateTime? minimum;
  final DateTime? maximum;
  final ValueChanged<DateTime> onChanged;

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final MaterialLocalizations l10n = MaterialLocalizations.of(context);
    final CupertinoLocalizations cupertino = CupertinoLocalizations.of(context);
    // MaterialLocalizations 以周日为 0；库的星期名从周日排起，首日 7 = 周日。
    final int first = l10n.firstDayOfWeekIndex;
    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: GlassDatePicker(
          key: const ValueKey<String>('fushi-apple-date-picker'),
          initialDateTime: initial,
          minimumDate: minimum,
          maximumDate: maximum,
          tintColor: apple.accent,
          firstDayOfWeek: first == 0 ? 7 : first,
          monthNames: <String>[
            for (int month = 1; month <= 12; month++)
              cupertino.datePickerStandaloneMonth(month),
          ],
          weekdayNames: l10n.narrowWeekdays,
          previousMonthLabel: l10n.previousMonthTooltip,
          nextMonthLabel: l10n.nextMonthTooltip,
          surfaceStyle: GlassSurfaceStyle.solid,
          onDateTimeChanged: onChanged,
        ),
      ),
    );
  }
}

class _FushiAppleRangeSheet extends StatefulWidget {
  const _FushiAppleRangeSheet({
    required this.initial,
    required this.minimum,
    required this.maximum,
    this.title,
  });

  final DateTimeRange initial;
  final DateTime minimum;
  final DateTime maximum;
  final String? title;

  @override
  State<_FushiAppleRangeSheet> createState() => _FushiAppleRangeSheetState();
}

class _FushiAppleRangeSheetState extends State<_FushiAppleRangeSheet> {
  late DateTime _start = DateUtils.dateOnly(widget.initial.start);
  late DateTime _end = DateUtils.dateOnly(widget.initial.end);
  bool _editingEnd = false;

  void _done() {
    final bool swapped = _end.isBefore(_start);
    Navigator.of(context).pop(
      DateTimeRange(
        start: swapped ? _end : _start,
        end: swapped ? _start : _end,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final MaterialLocalizations l10n = MaterialLocalizations.of(context);
    ButtonSegment<bool> segment(bool end, String name, DateTime day) =>
        ButtonSegment<bool>(
          value: end,
          label: Text('$name ${l10n.formatShortDate(day)}'),
        );
    return _FushiApplePickerFrame(
      title: widget.title,
      onDone: _done,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: <Widget>[
          adaptiveSegmentedButton<bool>(
            context: context,
            segments: <ButtonSegment<bool>>[
              segment(false, t.stat_range_start, _start),
              segment(true, t.stat_range_end, _end),
            ],
            selected: <bool>{_editingEnd},
            onSelectionChanged: (Set<bool> value) =>
                setState(() => _editingEnd = value.first),
          ),
          _FushiAppleCalendar(
            // 换一端 = 换一张日历，从那一端的日子开始。
            key: ValueKey<bool>(_editingEnd),
            initial: _editingEnd ? _end : _start,
            minimum: widget.minimum,
            maximum: widget.maximum,
            onChanged: (DateTime value) => setState(() {
              final DateTime day = DateUtils.dateOnly(value);
              if (_editingEnd) {
                _end = day;
              } else {
                _start = day;
              }
            }),
          ),
        ],
      ),
    );
  }
}

/// 选择器 sheet 的外框：iOS 档顶部「取消 / 标题 / 完成」，macOS 档标题在上、
/// 按钮靠右在下。
class _FushiApplePickerFrame extends StatelessWidget {
  const _FushiApplePickerFrame({
    required this.onDone,
    required this.child,
    this.title,
  });

  final String? title;
  final VoidCallback onDone;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool mac = fushiAppleUsesMacMetrics(context);
    final double scale = FushiAppleMetrics.of(context).scale;
    final Widget cancel = adaptiveDialogAction(
      context: context,
      onPressed: () => Navigator.of(context).pop(),
      child: Text(t.dialog_cancel),
    );
    final Widget done = adaptiveDialogAction(
      context: context,
      isDefaultAction: true,
      onPressed: onDone,
      child: Text(t.dialog_done),
    );
    if (mac) {
      return FushiModalSheetFrame(
        title: title,
        body: Padding(
          padding: EdgeInsets.fromLTRB(
            16 * scale,
            title == null ? 16 * scale : 0,
            16 * scale,
            16 * scale,
          ),
          child: child,
        ),
        footer: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8 * scale,
          children: <Widget>[cancel, done],
        ),
      );
    }
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiAppleSheetHeader(title: title, leading: cancel, trailing: done),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: child,
          ),
        ],
      ),
    );
  }
}
