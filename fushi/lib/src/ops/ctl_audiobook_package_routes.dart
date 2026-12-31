import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/tts/package/audiobook_package.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/package/audiobook_package_export.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_import.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/media/package/media_package_page_parts.dart'
    show mediaPackageAppLabel;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 有声书包（`.fushi-audiobook`）的操作实现（声明见 [AudiobookPackageOps]）。业务与界面同一对
/// 函数（`audiobook_package_export.dart` / `audiobook_package_import.dart`），任务与有声漫画包
/// 同一张进程级任务表。
///
/// 撤销：导入 = 按任务 id 的撤销日志放回（[revertAudiobookPackageImport]）；导出写的是调用方
/// 给的文件，不可撤销、先确认。
List<FushiOp> buildAudiobookPackageOps(OpDescribeKit kit) =>
    buildAudiobookPackageOpsFor(AudiobookPackageOpsDeps.of(kit.context));

/// 实现用到的依赖（测试换成假件）。
class AudiobookPackageOpsDeps {
  const AudiobookPackageOpsDeps({
    required this.gates,
    required this.host,
    required this.rules,
    required this.voices,
    required this.busy,
    required this.tasks,
    required this.appLabel,
  });

  factory AudiobookPackageOpsDeps.of(OpContext context) =>
      AudiobookPackageOpsDeps(
        gates: context.gates,
        host: () => context.appModel,
        rules: () => TtsServices.of(
          context.ref.read(preferencesRepositoryProvider),
        ).textRules,
        voices: () => ttsProductionPresets(
          TtsServices.of(context.ref.read(preferencesRepositoryProvider)),
          context.appModel,
        ),
        busy: (String bookKey, {MangaAudioPackageTask? except}) =>
            audiobookPackageBusy(
              bookKey,
              renderQueue: ttsRenderQueueFor(context.appModel),
              packages: MangaAudioPackageTasks.instance,
              except: except,
            ),
        tasks: () => MangaAudioPackageTasks.instance,
        appLabel: () => mediaPackageAppLabel(context.appModel),
      );

  final OpGates gates;
  final AudioProductionHost Function() host;
  final TtsTextRulesStore Function() rules;

  /// 本机能用的声音。
  final List<TtsVoicePreset> Function() voices;

  /// 这本书现在被什么占着（原因码）。
  final String? Function(String bookKey, {MangaAudioPackageTask? except}) busy;
  final MangaAudioPackageTasks Function() tasks;
  final String Function() appLabel;
}

/// 撤销导入时一起放回的几块。
const Set<String> _importedFields = <String>{
  'book',
  'audiobook',
  'cast',
  'series',
  'rules',
};

List<FushiOp> buildAudiobookPackageOpsFor(AudiobookPackageOpsDeps deps) {
  final _AudiobookPackageCtl ctl = _AudiobookPackageCtl(deps);
  final OpGate books = deps.gates.module(ModuleId.books, '书架模块已在设置里关闭');
  return <FushiOp>[
    AudiobookPackageOps.export.bind(
      availability: books,
      handler: ctl.export,
      taskStatus: ctl.taskStatus,
    ),
    AudiobookPackageOps.plan.bind(
      availability: books,
      handler: (OpArgs args) async => _planJson(await ctl.plan(args)),
    ),
    AudiobookPackageOps.importPackage.bind(
      availability: books,
      availabilityFor: deps.gates.writes,
      handler: ctl.importPackage,
      taskStatus: ctl.taskStatus,
      undo: opCustomUndo(
        ownedFields: _importedFields,
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{
                  'runId': result is Map ? result['taskId'] : null,
                  'file': result is Map ? result['path'] : null,
                },
        describe: (Map<String, Object?> p) => 'audiobook package ${p['file']}',
        restore: ConditionalRestore(ctl.undoImport),
      ),
    ),
    AudiobookPackageOps.task.bind(availability: books, handler: ctl.task),
    AudiobookPackageOps.cancel.bind(availability: books, handler: ctl.cancel),
  ];
}

String _wire(String bookKey) =>
    LibraryCtlKey(LibraryCtlStore.book, bookKey).wire;

/// 结果 / 计划里的 bookKey 换成条目键（`key`）。
Map<String, Object?> _withWireKey(Map<String, Object?> json) {
  final Object? bookKey = json['bookKey'];
  return <String, Object?>{
    if (bookKey is String) 'key': _wire(bookKey),
    for (final MapEntry<String, Object?> e in json.entries)
      if (e.key != 'bookKey') e.key: e.value,
  };
}

Map<String, Object?> _planJson(AudiobookPackageImportPlan plan) =>
    _withWireKey(<String, Object?>{
      ...plan.toJson(),
      if (plan.busy case final String code)
        'busy': audiobookPackageBusyMessage(code),
    });

class _AudiobookPackageCtl {
  const _AudiobookPackageCtl(this.deps);

  final AudiobookPackageOpsDeps deps;

  /// 业务错误 → 控制通道错误（码 `audiobook_package_<code>`）。
  Future<T> _translated<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on MediaPackageException catch (e) {
      throw CtlFailure(
        switch (e.code) {
          'not_found' => 404,
          'busy' || 'export_running' || 'import_running' || 'plan_stale' => 409,
          _ => 422,
        },
        'audiobook_package_${e.code}',
        e.message,
      );
    }
  }

  String _path(OpArgs args, OpParam param) {
    final String raw = args.requiredText(param);
    if (!p.isAbsolute(raw)) {
      throw CtlFailure.badRequest('${param.name} 应为绝对路径，收到「$raw」');
    }
    return p.normalize(raw);
  }

  Future<Map<String, Object?>> _json(MangaAudioPackageTask task) async =>
      ctlPackageTaskJson(task, await CtlLockedWorks.load(deps.host().database));

  Future<Object?> _started(OpArgs args, MangaAudioPackageTask task) async {
    if (args.boolean(AudiobookPackageOps.wait) ?? false) await task.whenDone;
    return await _json(task);
  }

  Future<Object?> export(OpArgs args) => _translated(() async {
    final String raw = args.requiredText(AudiobookPackageOps.key);
    final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
    if (key == null || key.store != LibraryCtlStore.book) {
      throw CtlFailure.badRequest('条目键应为 book:<bookKey>，收到「$raw」');
    }
    await CtlLibraryLookup(deps.host().database).requireBook(key.id);
    String out = _path(args, AudiobookPackageOps.out);
    if (!out.toLowerCase().endsWith(kAudiobookPackageExtension)) {
      out = '$out$kAudiobookPackageExtension';
    }
    final AudiobookPackageExportPlan plan = await planAudiobookPackageExport(
      deps.host(),
      key.id,
      busy: deps.busy,
    );
    return _started(
      args,
      startAudiobookPackageExport(
        deps.host(),
        plan,
        tasks: deps.tasks(),
        rules: deps.rules(),
        voices: deps.voices(),
        outputPath: out,
        appLabel: deps.appLabel(),
        resultOf: _withWireKey,
      ),
    );
  });

  Future<AudiobookPackageImportPlan> plan(OpArgs args) => _translated(
    () => planAudiobookPackageImport(
      deps.host(),
      _path(args, AudiobookPackageOps.file),
      rules: deps.rules(),
      asNew: args.boolean(AudiobookPackageOps.asNew) ?? false,
      availableVoices: <String>{
        for (final TtsVoicePreset v in deps.voices()) v.id,
      },
      busy: deps.busy,
    ),
  );

  Future<Object?> importPackage(OpArgs args) async {
    final AudiobookPackageImportPlan plan = await this.plan(args);
    if (plan.busy case final String code) {
      throw CtlFailure(
        409,
        'audiobook_package_$code',
        audiobookPackageBusyMessage(code),
      );
    }
    if (plan.action == AudiobookPackageImportAction.conflict) {
      throw CtlFailure.rejected(
        '本机的「${plan.localTitle}」与包里的书同名但正文不同：要作为新书导入带 asNew=true',
      );
    }
    if (plan.needsConfirm &&
        !(args.boolean(AudiobookPackageOps.replace) ?? false)) {
      throw CtlFailure(
        409,
        'audiobook_package_replaces',
        '导入会替换本机「${plan.localTitle}」已有的有声书 / 选角；同意就带 replace=true 再导入',
      );
    }
    return _translated(
      () => _started(
        args,
        startAudiobookPackageImport(
          deps.host(),
          plan,
          tasks: deps.tasks(),
          rules: deps.rules(),
          addRules: args.boolean(AudiobookPackageOps.addRules) ?? false,
          busy: deps.busy,
          resultOf: _withWireKey,
        ),
      ),
    );
  }

  MangaAudioPackageTask _requireTask(String id) {
    final MangaAudioPackageTask? task = deps.tasks().byId(id);
    if (task == null) throw CtlFailure.notFound('没有导出 / 导入任务 $id');
    return task;
  }

  Future<Object?> task(OpArgs args) => _started(
    args,
    _requireTask(args.requiredText(AudiobookPackageOps.taskId)),
  );

  Future<Object?> cancel(OpArgs args) async {
    final MangaAudioPackageTask task = _requireTask(
      args.requiredText(AudiobookPackageOps.taskId),
    );
    return switch (deps.tasks().cancel(task)) {
      MangaAudioPackageCancelOutcome.requested => await _json(task),
      MangaAudioPackageCancelOutcome.committing =>
        throw const CtlFailure.conflict('导入已经开始落库，不能取消（结束后可撤销）'),
      MangaAudioPackageCancelOutcome.finished =>
        throw const CtlFailure.conflict('任务已经结束'),
    };
  }

  Future<OpTaskStatus> taskStatus(String id) async {
    final MangaAudioPackageTask? task = deps.tasks().byId(id);
    if (task == null) {
      return const OpTaskStatus(terminal: true, summary: '任务已不在');
    }
    final CtlLockedWorks locked = await CtlLockedWorks.load(
      deps.host().database,
    );
    return locked.taskStatus(
      task.toJson(),
      terminal: task.isTerminal,
      succeeded: task.status == MangaAudioPackageTaskStatus.done,
      hidden: locked.names(task.claims),
    );
  }

  Future<OpUndoOutcome> undoImport(
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!fields.containsAll(_importedFields)) {
      return const OpUndoOutcome.failed('导入有声书包的撤销范围不完整');
    }
    final Object? runId = payload['runId'];
    if (runId is! String) return const OpUndoOutcome.failed('撤销记录里没有任务 id');
    final MangaAudioPackageTask? task = deps.tasks().byId(runId);
    if (task != null && !task.isTerminal) {
      return const OpUndoOutcome.failed('导入还在进行，结束后再撤销');
    }
    final MediaPackageUndoResult result = await revertAudiobookPackageImport(
      deps.host(),
      runId,
      rules: deps.rules(),
      tasks: deps.tasks(),
      busy: deps.busy,
    );
    return switch (result.status) {
      'done' => OpUndoOutcome.done(result.message),
      'partial' => OpUndoOutcome.partial(result.message),
      'superseded' => OpUndoOutcome.superseded(result.message),
      _ => OpUndoOutcome.failed(result.message),
    };
  }
}
