import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, ProfileMediaKind;

import 'package:fushi/i18n/strings.g.dart';

import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/profile/book_profile_context.dart';
import 'package:fushi/src/profile/combo/combo_node_widgets.dart'
    show comboValuePreview;
import 'package:fushi/src/profile/combo/combo_repository.dart';
import 'package:fushi/src/profile/combo/fushi_settings_tree.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/sync/pref_redaction_policy.dart';

/// 组合设置的操作实现（拍板台 design-combo-node-split 设计 §5；声明见
/// `packages/fushi_cli/lib/src/ops/specs/profile_combo_ops.dart`）：组合编辑页与作品「作品配置」
/// 背后的同一组 [ProfileViewModel] 方法（都在配置变更锁里做）。
///
/// 撤销只记录此次受影响的拆分，恢复时在配置锁与事务内合并。复习库归属不在这里改。
List<FushiOp> buildProfileComboOps(OpContext context) =>
    buildProfileComboOpsFor(
      viewModel: () => context.ref.read(profileViewModelProvider.notifier),
      workContext: (String book) =>
          resolveBookProfileContext(context.appModel.database, book),
      workTitle: (String book) => _workTitleOf(context.appModel.database, book),
    );

/// 作品的显示名（作品上第一次拆出的匿名组合用它起名，与书架「作品配置」同一个「作品：<名>」）：
/// 正文书 / 字幕书 / 视频的标题，都没有时用作品键。
Future<String> _workTitleOf(FushiDatabase db, String book) async =>
    (await db.getEpubBook(book))?.title ??
    (await db.getSrtBookByUid(book))?.title ??
    (await db.getVideoBookByBookUid(book))?.title ??
    book;

/// 操作本体：视图模型与作品解析入参按回调注入（测试给真库上的视图模型 / 固定入参）。
List<FushiOp> buildProfileComboOpsFor({
  required ProfileViewModel Function() viewModel,
  required Future<({ProfileMediaKind mediaType, String? languageTag})> Function(
    String book,
  )
  workContext,
  required Future<String> Function(String book) workTitle,
}) {
  Future<ProfileViewModel> vm() async {
    final ProfileViewModel model = viewModel();
    await model.reload();
    return model;
  }

  return <FushiOp>[
    ProfileComboOps.show.bind(
      handler: (OpArgs args) async {
        final ComboEditorData data = await _editorData(
          await vm(),
          _profileIdOf(args),
        );
        return _comboJson(data);
      },
    ),
    ProfileComboOps.split.bind(
      handler: (OpArgs args) async {
        final ProfileViewModel model = await vm();
        final int id = _profileIdOf(args);
        final String node = _nodeOf(args);
        await _editableOrThrow(model, id);
        await model.editComboNode(
          id,
          node,
          split: true,
          onChange: _comboRecorder(args),
        );
        return _comboJson(await _editorData(model, id));
      },
      undo: _comboUndo(vm),
    ),
    ProfileComboOps.restore.bind(
      handler: (OpArgs args) async {
        final ProfileViewModel model = await vm();
        final int id = _profileIdOf(args);
        final String node = _nodeOf(args);
        await _editableOrThrow(model, id);
        await model.editComboNode(
          id,
          node,
          split: false,
          onChange: _comboRecorder(args),
        );
        return _comboJson(await _editorData(model, id));
      },
      undo: _comboUndo(vm),
    ),
    ProfileComboOps.workShow.bind(
      handler: (OpArgs args) async {
        final String book = args.requiredText(ProfileComboOps.book);
        return _workJson(await _workTable(await vm(), workContext, book));
      },
    ),
    ProfileComboOps.workSplit.bind(
      handler: (OpArgs args) async {
        final ProfileViewModel model = await vm();
        final String book = args.requiredText(ProfileComboOps.book);
        final String node = _nodeOf(args);
        final ({ProfileMediaKind mediaType, String? languageTag}) work =
            await workContext(book);
        final WorkComboTable before = await model.loadWorkComboTable(
          bookUid: book,
          languageTag: work.languageTag,
          mediaType: work.mediaType,
        );
        if (!before.canEditOnWork) throw _workNotEditable(before);
        await model.editWorkComboNode(
          split: true,
          onChange: _workRecorder(args),
          bookUid: book,
          languageTag: work.languageTag,
          mediaType: work.mediaType,
          nodeId: node,
          anonymousName: t.profile_combo_work_anonymous_name(
            title: await workTitle(book),
          ),
        );
        return _workJson(await _workTable(model, workContext, book));
      },
      undo: _workUndo(vm),
    ),
    ProfileComboOps.workRestore.bind(
      handler: (OpArgs args) async {
        final ProfileViewModel model = await vm();
        final String book = args.requiredText(ProfileComboOps.book);
        final String node = _nodeOf(args);
        final WorkComboTable before = await _workTable(
          model,
          workContext,
          book,
        );
        if (!before.canEditOnWork) throw _workNotEditable(before);
        await model.editWorkComboNode(
          split: false,
          onChange: _workRecorder(args),
          bookUid: book,
          nodeId: node,
        );
        return _workJson(await _workTable(model, workContext, book));
      },
      undo: _workUndo(vm),
    ),
  ];
}

int _profileIdOf(OpArgs args) {
  final String raw = args.requiredText(ProfileComboOps.profileId);
  final int? id = int.tryParse(raw);
  if (id == null) throw CtlFailure.badRequest('Profile id 必须是整数：$raw');
  return id;
}

/// 节点 id 必须在设置树上；复习库归属不经这里改（见库注释）。
String _nodeOf(OpArgs args) {
  final String node = args.requiredText(ProfileComboOps.node);
  if (!fushiSettingsTree.contains(node)) {
    throw CtlFailure.badRequest('设置树上没有节点「$node」（见 combo show）');
  }
  if (node == FushiComboNode.srsLibrary) {
    throw const CtlFailure.rejected('复习库归属不在这里改：拆成独立复习库 / 合并进共享库请在组合编辑页里做');
  }
  return node;
}

Future<ComboEditorData> _editorData(ProfileViewModel model, int id) async {
  final ComboEditorData? data = await model.loadComboEditor(id);
  if (data == null) {
    throw CtlFailure.notFound('没有 Profile $id，或配置还没迁成组合格式');
  }
  return data;
}

/// 默认组合每一项都有值、没有继承 / 拆分可言，拆 / 恢复只对普通组合与作品匿名组合。
Future<void> _editableOrThrow(ProfileViewModel model, int id) async {
  final ComboEditorData data = await _editorData(model, id);
  if (data.isDefault) {
    throw const CtlFailure.rejected('默认组合每一项都有值，没有继承 / 单独设置可言；改值请直接改设置');
  }
}

Future<WorkComboTable> _workTable(
  ProfileViewModel model,
  Future<({ProfileMediaKind mediaType, String? languageTag})> Function(
    String book,
  )
  workContext,
  String book,
) async {
  final ({ProfileMediaKind mediaType, String? languageTag}) work =
      await workContext(book);
  return model.loadWorkComboTable(
    bookUid: book,
    languageTag: work.languageTag,
    mediaType: work.mediaType,
  );
}

CtlFailure _workNotEditable(WorkComboTable table) => !table.comboFormat
    ? const CtlFailure.conflict('配置还没迁成组合格式')
    : CtlFailure.rejected(
        '这部作品绑的是组合「${table.profiles[table.workProfileId]?.name ?? ''}」，'
        '别的作品可能也在用：在组合上改（profile.combo.split / restore），或先解绑',
      );

// ── 撤销 ────────────────────────────────────────────────────────────────────

final Expando<Map<String, Object?>> _receipts = Expando<Map<String, Object?>>();

Future<Map<String, Object?>> _capture(OpArgs args) async {
  final Map<String, Object?> receipt = <String, Object?>{'node': _nodeOf(args)};
  _receipts[args] = receipt;
  return <String, Object?>{'receipt': receipt};
}

OpUndoRecord _record(
  OpArgs args,
  Map<String, Object?> before,
  Object? result,
) => OpUndoRecord(
  payload: before['receipt']! as Map<String, Object?>,
  after: args.text(ProfileComboOps.node),
);

void Function(ComboDocument, ComboDocument)? _comboRecorder(OpArgs args) {
  final Map<String, Object?>? receipt = _receipts[args];
  if (receipt == null) return null;
  return (ComboDocument before, ComboDocument after) {
    final Set<String> leaves = _changedLeaves(_nodeOf(args), before, after);
    receipt.addAll(<String, Object?>{
      'id': _profileIdOf(args),
      'before': _encodeDocument(before, leaves),
      'after': _encodeDocument(after, leaves),
    });
  };
}

Set<String> _changedLeaves(
  String node,
  ComboDocument before,
  ComboDocument after,
) => <String>{
  for (final SettingsNode leaf in fushiSettingsTree.leavesUnder(node))
    if (leaf.diffable && before.isSplit(leaf.id) != after.isSplit(leaf.id))
      leaf.id,
};

void Function(WorkComboSnapshot, WorkComboSnapshot)? _workRecorder(
  OpArgs args,
) {
  final Map<String, Object?>? receipt = _receipts[args];
  if (receipt == null) return null;
  return (WorkComboSnapshot before, WorkComboSnapshot after) {
    final Set<String> leaves = _changedLeaves(
      _nodeOf(args),
      before.workLocalDocument ?? ComboDocument.empty,
      after.workLocalDocument ?? ComboDocument.empty,
    );
    receipt.addAll(<String, Object?>{
      'book': args.requiredText(ProfileComboOps.book),
      'before': _encodeWorkSnapshot(before, leaves),
      'after': _encodeWorkSnapshot(after, leaves),
    });
  };
}

OpUndo _comboUndo(Future<ProfileViewModel> Function() vm) => OpUndo(
  ownedFields: const <String>{'splits'},
  capture: _capture,
  record: _record,
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!fields.contains('splits')) return const OpUndoOutcome.superseded();
    final Object? id = payload['id'], node = payload['node'];
    final ComboDocument? before = _decodeComboSplits(payload['before']),
        after = _decodeComboSplits(payload['after']);
    if (id is! int || node is! String || before == null || after == null) {
      return const OpUndoOutcome.failed('撤销载荷不完整');
    }
    return await (await vm()).restoreComboFields(id, node, before, after)
        ? const OpUndoOutcome.done()
        : const OpUndoOutcome.superseded();
  }),
);

OpUndo _workUndo(Future<ProfileViewModel> Function() vm) => OpUndo(
  ownedFields: const <String>{'workLocal', 'splits'},
  capture: _capture,
  record: _record,
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (!fields.containsAll(const <String>{'workLocal', 'splits'})) {
      return const OpUndoOutcome.superseded();
    }
    final Object? book = payload['book'], node = payload['node'];
    final WorkComboSnapshot? before = _decodeWorkSnapshot(payload['before']),
        after = _decodeWorkSnapshot(payload['after']);
    if (book is! String || node is! String || before == null || after == null) {
      return const OpUndoOutcome.failed('撤销载荷不完整');
    }
    return await (await vm()).restoreWorkComboFields(book, node, before, after)
        ? const OpUndoOutcome.done()
        : const OpUndoOutcome.superseded();
  }),
);

/// [ComboDocument] → 可 JSON 编码的撤销载荷：`{节点: [[category, key, value], …]}`。
Map<String, Object?> _encodeDocument(
  ComboDocument d,
  Set<String> leaves,
) => <String, Object?>{
  for (final MapEntry<String, Map<SettingKey, String>> e in d.splits.entries)
    if (leaves.contains(e.key))
      e.key: <List<String>>[
        for (final MapEntry<SettingKey, String> kv in e.value.entries)
          <String>[kv.key.category, kv.key.key, kv.value],
      ],
};

/// [_encodeDocument] 的逆；形状不对时 null。
ComboDocument? _decodeComboSplits(Object? raw) {
  if (raw is! Map) return null;
  final Map<String, Map<SettingKey, String>> splits =
      <String, Map<SettingKey, String>>{};
  for (final MapEntry<Object?, Object?> e in raw.entries) {
    final Object? node = e.key;
    final Object? rows = e.value;
    if (node is! String || rows is! List) return null;
    final Map<SettingKey, String> values = <SettingKey, String>{};
    for (final Object? row in rows) {
      if (row is! List || row.length != 3) return null;
      final Object? category = row[0];
      final Object? key = row[1];
      final Object? value = row[2];
      if (category is! String || key is! String || value is! String) {
        return null;
      }
      values[SettingKey(category, key)] = value;
    }
    splits[node] = values;
  }
  return ComboDocument(splits);
}

Map<String, Object?> _encodeWorkSnapshot(
  WorkComboSnapshot s,
  Set<String> leaves,
) => <String, Object?>{
  if (s.sharedProfileId case final int id) 'shared': id,
  if (s.workLocalProfileId case final int id) 'workLocal': id,
  if (s.workLocalName case final String name) 'name': name,
  if (s.workLocalDocument case final ComboDocument d)
    'splits': _encodeDocument(d, leaves),
};

WorkComboSnapshot? _decodeWorkSnapshot(Object? raw) {
  if (raw is! Map) return null;
  final Object? shared = raw['shared'];
  final Object? workLocal = raw['workLocal'];
  if (shared is int) return WorkComboSnapshot.shared(shared);
  if (workLocal is int) {
    final ComboDocument? d = _decodeComboSplits(raw['splits']);
    if (d == null) return null;
    return WorkComboSnapshot.workLocal(
      profileId: workLocal,
      name: raw['name'] is String ? raw['name']! as String : '',
      document: d,
    );
  }
  return const WorkComboSnapshot.followDefault();
}

// ── 输出 ────────────────────────────────────────────────────────────────────

/// 叶子的生效值（打码设备本地 / 凭据偏好，与 ctl 读设置同一谓词）。
Map<String, String> _leafValuesJson(ResolvedSettings settings, String leafId) =>
    <String, String>{
      for (final MapEntry<SettingKey, String> e
          in settings.leafValues(fushiSettingsTree, leafId).entries)
        e.key.toString():
            e.key.category == ProfileKeys.categoryPref &&
                PrefRedactionPolicy.isDeviceLocalOrCredential(e.key.key)
            ? '<redacted>'
            : comboValuePreview(e.value),
    };

Map<String, Object?> _comboJson(ComboEditorData data) {
  final Set<String> split = data.document.splits.keys.toSet();
  return <String, Object?>{
    'id': data.profile.id,
    'name': data.profile.name,
    'default': data.isDefault,
    'active': data.active,
    'role': data.role.wire,
    'defaultCombo': data.defaultName,
    'ownSrsLibrary': data.ownSrsLibrary,
    'leaves': <Map<String, Object?>>[
      for (final SettingsNode leaf in fushiSettingsTree.leaves)
        <String, Object?>{
          'node': leaf.id,
          if (fushiSettingsTree.parentOf(leaf.id) case final String parent)
            'group': parent,
          'state': data.isDefault
              ? 'default'
              : split.contains(leaf.id)
              ? 'split'
              : 'inherited',
          'splittable':
              !data.isDefault &&
              leaf.diffable &&
              leaf.splittableAt.contains(data.scope),
          'values': _leafValuesJson(data.effective, leaf.id),
        },
    ],
  };
}

Map<String, Object?> _workJson(WorkComboTable table) {
  final ResolvedSettings settings = table.stack.settings;
  Map<String, Object?> source(String leafId) {
    final ComboSource s = settings.sourceOf(leafId);
    final int? id = s.scope == ComboScope.defaults
        ? table.stack.defaultProfileId
        : table.stack.sourceProfileIdOf(leafId);
    return <String, Object?>{
      'layer': s.scope.name,
      'profileId': id,
      'profile': table.profiles[id]?.name,
    };
  }

  return <String, Object?>{
    'comboFormat': table.comboFormat,
    'workProfileId': table.workProfileId,
    'workOnly': table.workRole == ComboRole.workLocal,
    'editable': table.canEditOnWork,
    'leaves': <Map<String, Object?>>[
      for (final SettingsNode leaf in fushiSettingsTree.leaves)
        <String, Object?>{
          'node': leaf.id,
          'source': source(leaf.id),
          'splittableOnWork':
              leaf.diffable && leaf.splittableAt.contains(ComboScope.work),
          'values': _leafValuesJson(settings, leaf.id),
        },
    ],
    'ignored': <Map<String, Object?>>[
      for (final IgnoredSplit s in settings.ignoredSplits)
        <String, Object?>{
          'node': s.leafId,
          'layer': s.scope.name,
          'profile':
              table.profiles[table.stack.profileIdByRef[s.comboRef]]?.name,
        },
    ],
  };
}
