/// Anki 卡组新卡按词频重排的 UI：配置弹窗（卡组 / 词频来源 / 词典多选 /
/// 复合方式 / 方向）→ 带进度的计划 → 预览 → 执行 → 结果；外加撤销上次重排。
///
/// 所有写回都先经过预览确认；预览里能看到每张卡的 rank，换词典后顺序怎么变
/// 用户执行前就看得见。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/src/anki/anki_deck_reposition.dart';
import 'package:fushi/src/anki/anki_deck_reposition_runner.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 打开重排配置弹窗。[loadedFrequencyDictionaries] = 引擎当前装载的词频词典名
/// （隐藏的不在里面）。
///
/// [decks] / [initialDeckId]：可选的牌组清单与初选项。不给时用 Anki 拉到的牌组
/// （`availableDecks` / `selectedDeckId`）；挖词目标 = Fushi 复习时由调用方传复习的
/// 牌组（重排只按牌组**名字**取卡，id 只是下拉项的键）。
Future<void> showAnkiDeckRepositionDialog(
  BuildContext context, {
  required AnkiViewModel viewModel,
  required List<String> loadedFrequencyDictionaries,
  List<AnkiDeck>? decks,
  int? initialDeckId,
}) {
  return showAppDialog<void>(
    context: context,
    builder: (BuildContext ctx) => _RepositionDialog(
      viewModel: viewModel,
      loadedDictionaries: loadedFrequencyDictionaries,
      decks: decks,
      initialDeckId: initialDeckId,
    ),
  );
}

class _RepositionDialog extends StatefulWidget {
  const _RepositionDialog({
    required this.viewModel,
    required this.loadedDictionaries,
    this.decks,
    this.initialDeckId,
  });

  final AnkiViewModel viewModel;
  final List<String> loadedDictionaries;
  final List<AnkiDeck>? decks;
  final int? initialDeckId;

  @override
  State<_RepositionDialog> createState() => _RepositionDialogState();
}

class _RepositionDialogState extends State<_RepositionDialog> {
  late AnkiSettings _settings;
  late int? _deckId;
  late AnkiRepositionSource _source;
  late Set<String> _dictionaries;
  late FrequencyAggregate _aggregate;
  late bool _rareFirst;
  bool _busy = false;
  AnkiRepositionSnapshot? _snapshot;

  AnkiDeckRepositionRunner get _runner => widget.viewModel.deckRepositionRunner;

  bool get _srsTarget => widget.viewModel.repositionTargetsSrs;

  @override
  void initState() {
    super.initState();
    _settings = widget.viewModel.settings;
    final List<AnkiDeck> decks = _decks;
    final int? initial = widget.decks == null
        ? _settings.selectedDeckId
        : widget.initialDeckId;
    _deckId = decks.any((AnkiDeck d) => d.id == initial)
        ? initial
        : (decks.isEmpty ? null : decks.first.id);
    _source = _settings.repositionSource;
    // 只保留还装着的词典；一本都不剩就回到「全部」。
    _dictionaries = _settings.repositionDictionaries
        .where(widget.loadedDictionaries.contains)
        .toSet();
    _aggregate = FrequencyAggregate.fromName(_settings.repositionAggregate);
    _rareFirst = _settings.repositionRareFirst;
    unawaited(_refreshSnapshot());
  }

  List<AnkiDeck> get _decks => widget.decks ?? _settings.availableDecks;

  String? get _deckName => _decks
      .where((AnkiDeck d) => d.id == _deckId)
      .map((AnkiDeck d) => d.name)
      .firstOrNull;

  Future<void> _refreshSnapshot() async {
    final String? deck = _deckName;
    if (deck == null) return;
    AnkiRepositionSnapshot? s;
    try {
      s = await _runner.latestSnapshot(deck);
    } catch (_) {
      s = null;
    }
    if (mounted) setState(() => _snapshot = s);
  }

  AnkiRepositionRankOptions get _options => AnkiRepositionRankOptions(
    source: _source,
    dictionaries: _dictionaries,
    aggregate: _aggregate,
    rareFirst: _rareFirst,
  );

  Future<void> _persistOptions() => widget.viewModel.setRepositionOptions(
    source: _source,
    dictionaries: _dictionaries.toList()..sort(),
    aggregate: _aggregate.name,
    rareFirst: _rareFirst,
  );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle? hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final List<AnkiDeck> decks = _decks;
    final bool dictsMode = _source == AnkiRepositionSource.dictionaries;
    final bool canRun =
        !_busy &&
        _deckName != null &&
        (!dictsMode || widget.loadedDictionaries.isNotEmpty);

    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(icon: FushiIcons.sort),
      title: Text(t.anki_reposition_title),
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(t.anki_reposition_hint, style: hintStyle),
            const SizedBox(height: 12),
            FushiDropdownButtonFormField<int>(
              key: const Key('anki_reposition_deck'),
              value: _deckId,
              decoration: InputDecoration(
                labelText: t.anki_deck,
                helperText: t.anki_reposition_include_subdecks_hint,
                helperMaxLines: 2,
              ),
              items: <DropdownMenuItem<int>>[
                for (final AnkiDeck d in decks)
                  DropdownMenuItem<int>(
                    value: d.id,
                    child: Text(d.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (int? id) {
                      setState(() => _deckId = id);
                      unawaited(_refreshSnapshot());
                    },
            ),
            const SizedBox(height: 16),
            Text(
              t.anki_reposition_source,
              style: context.fushiType.titleSmallEmphasized,
            ),
            const SizedBox(height: 6),
            FushiSegmentedButton<AnkiRepositionSource>(
              key: const Key('anki_reposition_source'),
              segments: <ButtonSegment<AnkiRepositionSource>>[
                ButtonSegment<AnkiRepositionSource>(
                  value: AnkiRepositionSource.dictionaries,
                  label: Text(t.anki_reposition_source_dictionaries),
                  icon: const FushiIcon(FushiIcons.dictionary),
                ),
                ButtonSegment<AnkiRepositionSource>(
                  value: AnkiRepositionSource.field,
                  label: Text(t.anki_reposition_source_field),
                  icon: const FushiIcon(FushiIcons.textFields),
                ),
              ],
              selected: <AnkiRepositionSource>{_source},
              onSelectionChanged: _busy
                  ? null
                  : (Set<AnkiRepositionSource> s) =>
                        setState(() => _source = s.first),
            ),
            const SizedBox(height: 8),
            if (dictsMode) ..._buildDictionaryControls(theme, hintStyle),
            if (!dictsMode)
              Text(t.anki_reposition_source_field_hint, style: hintStyle),
            AdaptiveSettingsSwitchRow(
              key: const Key('anki_reposition_rare_first'),
              title: t.anki_reposition_rare_first,
              value: _rareFirst,
              horizontalPadding: 0,
              onChanged: _busy
                  ? null
                  : (bool v) => setState(() => _rareFirst = v),
            ),
            Text(
              _srsTarget
                  ? t.anki_reposition_srs_order_hint
                  : t.anki_reposition_gather_order_hint,
              style: hintStyle,
            ),
            if (_snapshot != null) ...<Widget>[
              const FushiDividerControl(height: 24),
              AdaptiveSettingsRow(
                key: const Key('anki_reposition_undo'),
                icon: FushiIcons.undo,
                showIcon: true,
                horizontalPadding: 0,
                title: t.anki_reposition_undo,
                subtitle: t.anki_reposition_undo_hint(
                  time: _snapshot!.createdAt
                      .toLocal()
                      .toString()
                      .split('.')
                      .first,
                ),
                subtitleMaxLines: 3,
                onTap: _busy ? null : _undo,
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(t.dialog_cancel),
        ),
        FushiFilledButton(
          key: const Key('anki_reposition_preview'),
          onPressed: canRun ? _previewAndApply : null,
          child: Text(t.anki_reposition_preview),
        ),
      ],
    );
  }

  List<Widget> _buildDictionaryControls(ThemeData theme, TextStyle? hintStyle) {
    final List<String> loaded = widget.loadedDictionaries;
    if (loaded.isEmpty) {
      return <Widget>[
        Text(
          t.anki_reposition_dicts_none,
          style: hintStyle?.copyWith(color: theme.colorScheme.error),
        ),
        Text(t.anki_reposition_dicts_hint, style: hintStyle),
      ];
    }
    return <Widget>[
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: <Widget>[
          for (final String name in loaded)
            FushiFilterChip(
              key: Key('anki_reposition_dict_$name'),
              label: Text(name),
              selected: _dictionaries.contains(name),
              onSelected: _busy
                  ? null
                  : (bool on) => setState(() {
                      if (on) {
                        _dictionaries.add(name);
                      } else {
                        _dictionaries.remove(name);
                      }
                    }),
            ),
        ],
      ),
      const SizedBox(height: 4),
      Text(t.anki_reposition_dicts_hint, style: hintStyle),
      if (loaded.length > 1 &&
          (_dictionaries.isEmpty || _dictionaries.length > 1)) ...<Widget>[
        const SizedBox(height: 8),
        FushiDropdownButtonFormField<FrequencyAggregate>(
          key: const Key('anki_reposition_aggregate'),
          value: _aggregate,
          decoration: InputDecoration(labelText: t.anki_reposition_aggregate),
          items: <DropdownMenuItem<FrequencyAggregate>>[
            DropdownMenuItem<FrequencyAggregate>(
              value: FrequencyAggregate.harmonic,
              child: Text(t.anki_reposition_aggregate_harmonic),
            ),
            DropdownMenuItem<FrequencyAggregate>(
              value: FrequencyAggregate.min,
              child: Text(t.anki_reposition_aggregate_min),
            ),
          ],
          onChanged: _busy
              ? null
              : (FrequencyAggregate? v) {
                  if (v != null) setState(() => _aggregate = v);
                },
        ),
      ],
    ];
  }

  Future<void> _previewAndApply() async {
    final String? deck = _deckName;
    if (_busy || deck == null) return;
    // Saving options is part of the operation: prevent a second preview before
    // the write completes, and let the same error/finally path recover failures.
    setState(() => _busy = true);
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    try {
      await _persistOptions();
      if (!mounted) return;
      final AnkiRepositionPlan? plan =
          await runAnkiRepositionWithProgress<AnkiRepositionPlan?>(
            context,
            srsTarget: _srsTarget,
            (
              AnkiRepositionOnProgress onProgress,
              bool Function() shouldCancel,
            ) => _runner.plan(
              deckName: deck,
              settings: _settings,
              options: _options,
              onProgress: onProgress,
              shouldCancel: shouldCancel,
            ),
          );
      if (!mounted) return;
      if (plan == null) {
        messenger?.showSnackBar(
          FushiSnackBar(content: Text(t.anki_reposition_cancelled)),
        );
        return;
      }
      if (plan.total == 0) {
        messenger?.showSnackBar(
          FushiSnackBar(content: Text(t.anki_reposition_empty)),
        );
        return;
      }
      final bool confirmed = await showAnkiRepositionPreviewDialog(
        context,
        plan,
        srsTarget: _srsTarget,
      );
      if (!confirmed || !mounted) return;
      final AnkiRepositionOutcome? outcome =
          await runAnkiRepositionWithProgress<AnkiRepositionOutcome>(
            context,
            srsTarget: _srsTarget,
            (AnkiRepositionOnProgress onProgress, bool Function() _) =>
                _runner.apply(plan, onProgress: onProgress),
            cancellable: false,
          );
      if (!mounted || outcome == null) return;
      messenger?.showSnackBar(
        FushiSnackBar(
          content: Text(
            outcome.failures.isNotEmpty
                ? t.anki_reposition_partial(
                    failed: outcome.failures.length,
                    error: outcome.failures.values.first,
                  )
                : outcome.skipped > 0
                // 预览期间用户去 Anki 学过几张：那些卡已不是新卡，位置没写。
                ? t.anki_reposition_done_skipped(
                    count: outcome.written,
                    skipped: outcome.skipped,
                  )
                : t.anki_reposition_done(count: outcome.written),
          ),
        ),
      );
      await _refreshSnapshot();
    } on AnkiRepositionCancelled {
      if (!mounted) return;
      messenger?.showSnackBar(
        FushiSnackBar(content: Text(t.anki_reposition_cancelled)),
      );
    } on AnkiRepositionUnsupportedException {
      if (!mounted) return;
      messenger?.showSnackBar(
        FushiSnackBar(content: Text(t.anki_reposition_ankiconnect_unsupported)),
      );
    } catch (e) {
      if (!mounted) return;
      messenger?.showSnackBar(
        FushiSnackBar(content: Text(t.anki_reposition_failed(error: '$e'))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo() async {
    final AnkiRepositionSnapshot? snapshot = _snapshot;
    if (snapshot == null) return;
    setState(() => _busy = true);
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    try {
      final AnkiRepositionUndoOutcome? outcome =
          await runAnkiRepositionWithProgress<AnkiRepositionUndoOutcome>(
            context,
            srsTarget: _srsTarget,
            (AnkiRepositionOnProgress onProgress, bool Function() _) {
              onProgress(
                const AnkiRepositionProgress(stage: AnkiRepositionStage.write),
              );
              return _runner.undo(snapshot);
            },
            cancellable: false,
          );
      if (!mounted || outcome == null) return;
      messenger?.showSnackBar(
        FushiSnackBar(
          content: Text(
            outcome.failures.isEmpty
                ? t.anki_reposition_undo_done(
                    count: outcome.restored,
                    skipped: outcome.skipped,
                  )
                : t.anki_reposition_partial(
                    failed: outcome.failures.length,
                    error: outcome.failures.values.first,
                  ),
          ),
        ),
      );
      await _refreshSnapshot();
    } on AnkiRepositionUnsupportedException {
      messenger?.showSnackBar(
        FushiSnackBar(content: Text(t.anki_reposition_ankiconnect_unsupported)),
      );
    } catch (e) {
      messenger?.showSnackBar(
        FushiSnackBar(content: Text(t.anki_reposition_failed(error: '$e'))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// 带模态进度对话框跑一段重排任务；用户取消时返回 null（任务方通过
/// `shouldCancel` 看到取消并抛 [AnkiRepositionCancelled]，这里吞成 null）。
/// 其它异常原样上抛，上抛前保证进度弹窗已关。
Future<T?> runAnkiRepositionWithProgress<T>(
  BuildContext context,
  Future<T> Function(
    AnkiRepositionOnProgress onProgress,
    bool Function() shouldCancel,
  )
  task, {
  bool cancellable = true,
  bool srsTarget = false,
}) async {
  final ValueNotifier<AnkiRepositionProgress?> progress =
      ValueNotifier<AnkiRepositionProgress?>(null);
  final ValueNotifier<bool> cancelRequested = ValueNotifier<bool>(false);
  BuildContext? dialogContext;
  bool dialogClosed = false;
  unawaited(
    showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) {
        dialogContext = ctx;
        return PopScope(
          canPop: false,
          child: FushiAlertDialog(
            icon: const FushiDialogHeroIcon(icon: FushiIcons.sort),
            title: Text(t.anki_reposition_progress_title),
            content: SizedBox(
              width: 360,
              child: _RepositionProgressBody(
                progress: progress,
                srsTarget: srsTarget,
              ),
            ),
            actions: <Widget>[
              if (cancellable)
                ValueListenableBuilder<bool>(
                  valueListenable: cancelRequested,
                  builder: (BuildContext _, bool requested, Widget? __) =>
                      FushiTextButton(
                        onPressed: requested
                            ? null
                            : () => cancelRequested.value = true,
                        child: Text(t.dialog_cancel),
                      ),
                )
              else
                // 不可中止时也必须留一枚出口：本框是 `barrierDismissible: false` +
                // `PopScope(canPop: false)` + actions 全空，写回/撤销都是逐张卡打
                // AnkiConnect 的分钟级串行任务，桌面 Anki 一睡眠就没有尽头。iOS 既
                // 没有系统返回键、对话框路由也没有侧滑返回，用户只能杀进程。这颗
                // 按钮只把 UI 与任务解绑（任务继续在 Anki 端跑完），不谎称能中止。
                FushiTextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(t.dialog_background_close),
                ),
            ],
          ),
        );
      },
    ).then((void _) => dialogClosed = true),
  );
  try {
    return await task(
      (AnkiRepositionProgress p) => progress.value = p,
      () => cancelRequested.value,
    );
  } on AnkiRepositionCancelled {
    return null;
  } finally {
    // 弹窗路由同步入栈但 builder 下一帧才跑：任务瞬间结束时 dialogContext 可能
    // 还是 null，等一帧再关，绝不留下关不掉的遮罩。
    if (dialogContext == null && !dialogClosed) {
      await Future<void>.delayed(Duration.zero);
    }
    final BuildContext? ctx = dialogContext;
    if (!dialogClosed && ctx != null && ctx.mounted) {
      Navigator.of(ctx).pop();
    }
    progress.dispose();
    cancelRequested.dispose();
  }
}

class _RepositionProgressBody extends StatelessWidget {
  const _RepositionProgressBody({
    required this.progress,
    required this.srsTarget,
  });

  final ValueNotifier<AnkiRepositionProgress?> progress;
  final bool srsTarget;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AnkiRepositionProgress?>(
      valueListenable: progress,
      builder: (BuildContext context, AnkiRepositionProgress? p, Widget? _) {
        final bool determinate =
            p != null && p.stage == AnkiRepositionStage.rank && p.total > 0;
        final String label = ankiRepositionProgressLabel(
          p,
          srsTarget: srsTarget,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            FushiLinearProgressIndicator(
              value: determinate ? p.done / p.total : null,
            ),
            const SizedBox(height: 12),
            Text(label, style: context.fushiType.titleSmallEmphasized.tabular),
          ],
        );
      },
    );
  }
}

/// 进度弹窗的阶段文案。[srsTarget] = 重排的是 Fushi 复习的牌组（没有 Anki 参与）。
String ankiRepositionProgressLabel(
  AnkiRepositionProgress? p, {
  required bool srsTarget,
}) => switch (p?.stage) {
  null || AnkiRepositionStage.fetch =>
    srsTarget
        ? t.anki_reposition_progress_fetch_srs
        : t.anki_reposition_progress_fetch,
  AnkiRepositionStage.rank => t.anki_reposition_progress_rank(
    done: p!.done,
    total: p.total,
  ),
  AnkiRepositionStage.write => t.anki_reposition_progress_write,
};

/// 预览：汇总 + 前若干条（位置 / 表达式 / rank）。返回 true = 用户点了执行。
///
/// [srsTarget] 为 false（重排的是 Anki 牌组）且有卡要写时，显示同步风险提示
/// （反馈 aA3fKlAm45）：整组重排会刷新这些卡的修改时间，Anki 同步按修改时间裁决
/// 卡片冲突；别的设备上学过但还没同步过来的卡，下次同步会被这里的「新卡」状态
/// 覆盖。自动重排已经只写本机新制的卡，手动整组重排是用户主动确认的，所以在确认
/// 前把这个风险说清楚。Fushi 复习的牌组不经 Anki 同步，不显示。
Future<bool> showAnkiRepositionPreviewDialog(
  BuildContext context,
  AnkiRepositionPlan plan, {
  required bool srsTarget,
  int maxRows = 40,
}) async {
  final bool? confirmed = await showAppDialog<bool>(
    context: context,
    builder: (BuildContext ctx) {
      final ThemeData theme = Theme.of(ctx);
      final TextStyle? mono = theme.textTheme.bodySmall?.copyWith(
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        color: theme.colorScheme.onSurfaceVariant,
      );
      final List<AnkiRepositionCard> rows = plan.ordered.take(maxRows).toList();
      return FushiAlertDialog(
        icon: const FushiDialogHeroIcon(
          icon: FushiIcons.sort,
          tone: FushiHeroTone.primary,
        ),
        title: Text(t.anki_reposition_preview),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                t.anki_reposition_summary(
                  total: plan.total,
                  ranked: plan.ranked,
                  unranked: plan.unranked,
                  changed: plan.changed,
                ),
              ),
              if (plan.changed == 0) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  t.anki_reposition_unchanged,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (!srsTarget && plan.changed > 0) ...<Widget>[
                const SizedBox(height: 12),
                FushiInlineNotice(
                  key: const Key('anki_reposition_sync_warning'),
                  severity: FushiNoticeSeverity.warning,
                  message: t.anki_reposition_sync_warning,
                ),
              ],
              const SizedBox(height: 12),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: rows.length,
                  // 分段卡片：首尾大圆角、行间 2px，一张卡一段。
                  itemBuilder: (BuildContext _, int i) {
                    final AnkiRepositionCard c = rows[i];
                    return FushiGroupedListItem(
                      index: i,
                      count: rows.length,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          children: <Widget>[
                            // 显示队列里的第几张，不是写进去的位置值：Fushi 复习
                            // 的位置是带间隙的排序键（百万级），塞不进这一列，
                            // 对用户也没有意义。Anki 连续编号时两者相同。
                            SizedBox(
                              width: 48,
                              child: Text('${i + 1}', style: mono),
                            ),
                            Expanded(
                              child: Text(
                                c.expression.isEmpty
                                    ? '#${c.card.noteId}'
                                    : c.expression,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              c.rank?.toString() ??
                                  t.anki_reposition_no_frequency,
                              style: mono,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(t.dialog_cancel),
          ),
          FushiFilledButton(
            key: const Key('anki_reposition_apply'),
            onPressed: plan.changed == 0
                ? null
                : () => Navigator.of(ctx).pop(true),
            child: Text(t.anki_reposition_apply),
          ),
        ],
      );
    },
  );
  return confirmed ?? false;
}
