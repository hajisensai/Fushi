/// 有声书包（`.fushi-audiobook`）的导入页：列出对应本机哪本书、会替换什么、缺哪些声音、带了
/// 哪些读法规则，确认后在后台导入；导入完可以在这里直接撤销。离开页面导入照跑。
///
/// 业务在 `audiobook_package_import.dart`（操作 `audiobook.package.import` 同一份）。外观全部
/// 走公共组件，由它们按设计系统分流。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi_engine/tts/package/audiobook_package.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_export.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_import.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/media/package/media_package_page_parts.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show fushiBooksProvider, srtBooksProvider;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show showFushiConfirmDialog;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 失败原因码 → 本地化文案。
String audiobookPackageErrorText(String? code) => switch (code) {
  'package_invalid' || 'not_found' => t.audiobook_package_error_invalid,
  'package_too_new' => t.manga_audio_package_error_too_new,
  'package_corrupt' => t.manga_audio_package_error_corrupt,
  'no_audio' => t.audiobook_package_error_no_audio,
  'not_epub' => t.audiobook_package_error_not_epub,
  'missing_audio' || 'missing_book' => t.audiobook_package_error_missing_files,
  'busy' ||
  'export_running' ||
  'import_running' => t.audiobook_package_error_busy,
  'plan_stale' => t.audiobook_package_error_plan_stale,
  'no_space' => t.audiobook_package_error_no_space,
  'rollback_failed' => t.audiobook_package_error_rollback,
  _ => t.manga_audio_package_error_generic(code: code ?? 'internal'),
};

/// 书架列表重新读库；离开页面后任务才结束也要刷，所以容器先取好再等。
void refreshShelfAfterAudiobookPackage(ProviderContainer container) {
  container
    ..invalidate(fushiBooksProvider(JapaneseLanguage.instance))
    ..invalidate(srtBooksProvider);
}

/// 打开导入页。返回关掉页面时书库里是否多了这次导入的内容。
Future<bool> openAudiobookPackageImportPage(
  BuildContext context, {
  required String path,
}) async {
  final AppModel appModel = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appProvider);
  return await Navigator.of(context).push<bool>(
        adaptivePageRoute<bool>(
          context: context,
          builder: (BuildContext context) =>
              AudiobookPackageImportPage(appModel: appModel, path: path),
        ),
      ) ??
      false;
}

class AudiobookPackageImportPage extends StatefulWidget {
  const AudiobookPackageImportPage({
    required this.appModel,
    required this.path,
    super.key,
  });

  final AppModel appModel;
  final String path;

  static const String keyPrefix = 'audiobook-package-import';

  @override
  State<AudiobookPackageImportPage> createState() =>
      _AudiobookPackageImportPageState();
}

class _AudiobookPackageImportPageState extends State<AudiobookPackageImportPage>
    with StateResourceScope<AudiobookPackageImportPage> {
  static const String _taskSlot = 'task';

  final MangaAudioPackageTasks _tasks = MangaAudioPackageTasks.instance;
  AudiobookPackageImportPlan? _plan;
  String? _planError;
  bool _asNew = false;
  bool _addRules = false;
  MangaAudioPackageTask? _task;
  bool _undoing = false;

  /// 撤销之后的说明；null = 没撤销过。
  String? _undone;

  late final TtsServices _tts = TtsServices.of(
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(preferencesRepositoryProvider),
  );

  TtsTextRulesStore get _rules => _tts.textRules;

  String? _busy(String bookKey, {MangaAudioPackageTask? except}) =>
      audiobookPackageBusy(
        bookKey,
        renderQueue: ttsRenderQueueFor(widget.appModel),
        packages: _tasks,
        except: except,
      );

  @override
  void initState() {
    super.initState();
    unawaited(_loadPlan());
  }

  void _onTask() {
    if (mounted) setState(() {});
  }

  Future<void> _loadPlan() async {
    try {
      final AudiobookPackageImportPlan plan = await planAudiobookPackageImport(
        widget.appModel,
        widget.path,
        rules: _rules,
        asNew: _asNew,
        availableVoices: <String>{
          for (final TtsVoicePreset v in ttsProductionPresets(
            _tts,
            widget.appModel,
          ))
            v.id,
        },
        busy: _busy,
      );
      if (mounted) setState(() => _plan = plan);
    } on MediaPackageException catch (e) {
      if (mounted) {
        setState(() => _planError = audiobookPackageErrorText(e.code));
      }
    }
  }

  void _error(String? code) => FushiToast.show(
    msg: audiobookPackageErrorText(code),
    severity: ToastSeverity.error,
  );

  Future<void> _import(AudiobookPackageImportPlan plan) async {
    if (plan.busy != null) {
      _error(plan.busy);
      return;
    }
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    if (plan.needsConfirm) {
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.audiobook_package_replace_title,
        message: t.audiobook_package_replace_body(title: plan.localTitle ?? ''),
        confirmLabel: t.manga_audio_package_import_action,
        icon: FushiIcons.warning,
        destructive: true,
      );
      if (!ok || !mounted) return;
    }
    final MangaAudioPackageTask task;
    try {
      task = startAudiobookPackageImport(
        widget.appModel,
        plan,
        tasks: _tasks,
        rules: _rules,
        addRules: _addRules,
        busy: _busy,
      );
    } on MediaPackageException catch (e) {
      _error(e.code);
      return;
    }
    listenTo(task, _onTask, slot: _taskSlot);
    setState(() => _task = task);
    await task.whenDone;
    if (task.status == MangaAudioPackageTaskStatus.done) {
      refreshShelfAfterAudiobookPackage(container);
      FushiToast.show(
        msg: t.audiobook_package_import_done(title: '${task.result?['title']}'),
        severity: ToastSeverity.success,
      );
    } else if (task.status == MangaAudioPackageTaskStatus.failed) {
      _error(task.errorCode);
    }
  }

  Future<void> _undo(MangaAudioPackageTask task) async {
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    setState(() => _undoing = true);
    String message;
    try {
      final MediaPackageUndoResult result = await revertAudiobookPackageImport(
        widget.appModel,
        task.id.value,
        rules: _rules,
        tasks: _tasks,
        busy: _busy,
      );
      message = switch (result.status) {
        'done' => t.audiobook_package_undo_done,
        'partial' => t.audiobook_package_undo_partial,
        'superseded' => t.audiobook_package_undo_changed,
        _ => t.audiobook_package_error_busy,
      };
      refreshShelfAfterAudiobookPackage(container);
      if (mounted && result.status != 'failed') _undone = message;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AudiobookPackage.undo', e, stack);
      message = t.manga_audio_package_error_generic(code: 'internal');
    } finally {
      if (mounted) setState(() => _undoing = false);
    }
    FushiToast.show(msg: message, severity: ToastSeverity.info);
  }

  String _planLine(AudiobookPackageImportPlan plan) => <String>[
    switch (plan.action) {
      AudiobookPackageImportAction.useExisting =>
        t.audiobook_package_plan_existing(title: plan.localTitle ?? ''),
      AudiobookPackageImportAction.create => t.audiobook_package_plan_create,
      AudiobookPackageImportAction.conflict =>
        t.audiobook_package_plan_conflict(title: plan.localTitle ?? ''),
    },
    t.manga_audio_package_volume_audio(n: plan.manifest.lines),
    if (plan.needsConfirm) t.audiobook_package_replaces,
    if (plan.busy != null) t.audiobook_package_error_busy,
  ].join(' · ');

  List<Widget> _sections(AudiobookPackageImportPlan plan) {
    const String k = AudiobookPackageImportPage.keyPrefix;
    final MangaAudioPackageTask? task = _task;
    final bool running = task != null && !task.isTerminal;
    final bool done = task?.status == MangaAudioPackageTaskStatus.done;
    // 导入失败又没能全部放回：给一个重试放回的入口。
    final bool stuck = task?.errorCode == 'rollback_failed';
    final bool locked = running || done || stuck;
    final String? series = plan.manifest.seriesTitle;
    return <Widget>[
      MediaPackageSection(
        key: const ValueKey<String>('$k-book'),
        title: p.basename(widget.path),
        children: <Widget>[
          AdaptiveSettingsRow(
            title: plan.manifest.title,
            subtitle: done
                ? t.audiobook_package_import_done(
                    title: '${task!.result?['title']}',
                  )
                : _planLine(plan),
            subtitleMaxLines: 4,
          ),
          if (series != null && series.isNotEmpty)
            AdaptiveSettingsRow(
              icon: FushiIcons.collection,
              showIcon: true,
              title: t.manga_audio_package_series(title: series),
            ),
          if (_asNew || plan.action == AudiobookPackageImportAction.conflict)
            AdaptiveSettingsSwitchRow(
              key: const ValueKey<String>('$k-as-new'),
              title: t.audiobook_package_as_new,
              value: _asNew,
              onChanged: locked
                  ? null
                  : (bool on) {
                      setState(() {
                        _asNew = on;
                        _plan = null;
                      });
                      unawaited(_loadPlan());
                    },
            ),
          if (plan.newRuleCount > 0)
            AdaptiveSettingsSwitchRow(
              key: const ValueKey<String>('$k-rules'),
              title: t.audiobook_package_rules_title(n: plan.newRuleCount),
              subtitle: t.audiobook_package_rules_hint(
                rules: <String>[
                  for (final TtsPronunciationRule r in <TtsPronunciationRule>[
                    ...plan.newRules.pronunciation,
                    ...plan.newRules.preSynthesis,
                  ])
                    '${r.written} → ${r.spoken}',
                ].join('、'),
              ),
              value: _addRules,
              onChanged: locked
                  ? null
                  : (bool on) => setState(() => _addRules = on),
            ),
        ],
      ),
      if (plan.missingVoices.isNotEmpty)
        FushiInlineNotice(
          key: const ValueKey<String>('$k-missing-voices'),
          severity: FushiNoticeSeverity.warning,
          message: t.manga_audio_package_missing_voices(
            voices: plan.missingVoices
                .map((AudiobookPackageVoice v) => v.name)
                .join('、'),
          ),
        ),
      if (stuck && _undone == null)
        FushiInlineNotice(
          key: const ValueKey<String>('$k-rollback-failed'),
          severity: FushiNoticeSeverity.error,
          message: t.audiobook_package_error_rollback,
        ),
      if (_undone case final String message)
        FushiInlineNotice(
          key: const ValueKey<String>('$k-undone'),
          severity: FushiNoticeSeverity.info,
          message: message,
        )
      else if (done || stuck)
        MediaPackageSection(
          children: <Widget>[
            AdaptiveSettingsRow(
              key: const ValueKey<String>('$k-undo'),
              title: t.audiobook_package_undo,
              onTap: _undoing ? null : () => unawaited(_undo(task!)),
            ),
          ],
        )
      else
        MediaPackageTaskFooter(
          keyPrefix: k,
          task: task,
          tasks: _tasks,
          runningLabel: t.audiobook_package_importing,
          actionLabel: t.manga_audio_package_import_action,
          actionIcon: FushiIcons.importFile,
          onAction:
              running || plan.action == AudiobookPackageImportAction.conflict
              ? null
              : () => unawaited(_import(plan)),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final AudiobookPackageImportPlan? plan = _plan;
    final String? error = _planError;
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, bool? result) {
        if (didPop) return;
        Navigator.of(context).pop(
          _task?.status == MangaAudioPackageTaskStatus.done && _undone == null,
        );
      },
      child: FushiPageScaffold(
        masthead: true,
        title: t.audiobook_package_import,
        body: error == null && plan == null
            ? const Center(child: FushiCircularProgressIndicator())
            : MediaPackagePageBody(
                sections: error != null
                    ? <Widget>[
                        FushiInlineNotice(
                          key: const ValueKey<String>(
                            '${AudiobookPackageImportPage.keyPrefix}-error',
                          ),
                          severity: FushiNoticeSeverity.error,
                          message: error,
                        ),
                      ]
                    : _sections(plan!),
              ),
      ),
    );
  }
}
