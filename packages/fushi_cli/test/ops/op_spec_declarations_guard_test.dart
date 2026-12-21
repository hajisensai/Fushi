import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

/// `lib/src/ops/specs/` 里声明的**全部** [OpSpec]，按 `类名.成员名` 记。
///
/// 新增一条声明不进这张表，下面的「表与源码一致」就红——这张表是对齐守卫的运行时一侧，
/// 源码扫描是另一侧。服务端 admin 自己声明的那批（`fushi_server` 的
/// `admin_endpoints.dart`）由 `packages/fushi_server/test/admin_route_table_guard_test.dart`
/// 按登记后的路由表逐条过同一道 [validateOpSpec]。
const Map<String, OpSpec> _declared = <String, OpSpec>{
  'AppDownloadOps.list': AppDownloadOps.list,
  'AppDownloadOps.targets': AppDownloadOps.targets,
  'AppDownloadOps.details': AppDownloadOps.details,
  'AppDownloadOps.subtitles': AppDownloadOps.subtitles,
  'AppDownloadOps.getOne': AppDownloadOps.getOne,
  'AppDownloadOps.add': AppDownloadOps.add,
  'AppDownloadOps.cancel': AppDownloadOps.cancel,
  'AppDownloadOps.retry': AppDownloadOps.retry,
  'AppDownloadOps.resume': AppDownloadOps.resume,
  'AppDownloadOps.priority': AppDownloadOps.priority,
  'AppDownloadOps.delete': AppDownloadOps.delete,
  'ServerDownloadOps.list': ServerDownloadOps.list,
  'ServerDownloadOps.details': ServerDownloadOps.details,
  'ServerDownloadOps.subtitles': ServerDownloadOps.subtitles,
  'ServerDownloadOps.getOne': ServerDownloadOps.getOne,
  'ServerDownloadOps.add': ServerDownloadOps.add,
  'ServerDownloadOps.addWithTrackers': ServerDownloadOps.addWithTrackers,
  'ServerDownloadOps.cancel': ServerDownloadOps.cancel,
  'ServerDownloadOps.retry': ServerDownloadOps.retry,
  'ServerDownloadOps.resume': ServerDownloadOps.resume,
  'ServerDownloadOps.priority': ServerDownloadOps.priority,
  'ServerDownloadOps.delete': ServerDownloadOps.delete,
  'InterconnectDownloadOps.list': InterconnectDownloadOps.list,
  'InterconnectDownloadOps.subtitles': InterconnectDownloadOps.subtitles,
  'InterconnectDownloadOps.add': InterconnectDownloadOps.add,
  'InterconnectDownloadOps.cancel': InterconnectDownloadOps.cancel,
  'InterconnectDownloadOps.retry': InterconnectDownloadOps.retry,
  'InterconnectDownloadOps.delete': InterconnectDownloadOps.delete,
  'DictionaryOps.headwordsSearch': DictionaryOps.headwordsSearch,
  'DictionaryOps.articleGet': DictionaryOps.articleGet,
  'DownloadJobOps.relocate': DownloadJobOps.relocate,
  'DownloadJobOps.importEarly': DownloadJobOps.importEarly,
  'GameOcrOps.pause': GameOcrOps.pause,
  'HostJobOps.input': HostJobOps.input,
  'HostJobOps.result': HostJobOps.result,
  'HostJobOps.resultNamed': HostJobOps.resultNamed,
  'ServerHostJobOps.list': ServerHostJobOps.list,
  'ServerHostJobOps.delete': ServerHostJobOps.delete,
  'InterconnectHostJobOps.list': InterconnectHostJobOps.list,
  'InterconnectHostJobOps.create': InterconnectHostJobOps.create,
  'InterconnectHostJobOps.getOne': InterconnectHostJobOps.getOne,
  'InterconnectHostJobOps.match': InterconnectHostJobOps.match,
  'InterconnectHostJobOps.start': InterconnectHostJobOps.start,
  'InterconnectHostJobOps.delete': InterconnectHostJobOps.delete,
  'LeaderboardOps.status': LeaderboardOps.status,
  'LeaderboardOps.recoveryImport': LeaderboardOps.recoveryImport,
  'LibraryArchiveOps.archive': LibraryArchiveOps.archive,
  'LibraryArchiveOps.unarchive': LibraryArchiveOps.unarchive,
  'ProfileComboOps.show': ProfileComboOps.show,
  'ProfileComboOps.split': ProfileComboOps.split,
  'ProfileComboOps.restore': ProfileComboOps.restore,
  'ProfileComboOps.workShow': ProfileComboOps.workShow,
  'ProfileComboOps.workSplit': ProfileComboOps.workSplit,
  'ProfileComboOps.workRestore': ProfileComboOps.workRestore,
  'SrsPendingOps.resolve': SrsPendingOps.resolve,
  'SrsModelOps.templates': SrsModelOps.templates,
  'SrsModelOps.styling': SrsModelOps.styling,
  'SrsModelOps.updateTemplates': SrsModelOps.updateTemplates,
  'SrsModelOps.updateStyling': SrsModelOps.updateStyling,
  'InterconnectRemoteDebugOps.status': InterconnectRemoteDebugOps.status,
  'InterconnectRemoteDebugOps.logs': InterconnectRemoteDebugOps.logs,
  'InterconnectRemoteDebugOps.inbox': InterconnectRemoteDebugOps.inbox,
  'AppRemoteDebugOps.status': AppRemoteDebugOps.status,
  'AppRemoteDebugOps.open': AppRemoteDebugOps.open,
  'AppRemoteDebugOps.close': AppRemoteDebugOps.close,
  'AppRemoteDebugOps.hostStatus': AppRemoteDebugOps.hostStatus,
  'AppRemoteDebugOps.hostLogs': AppRemoteDebugOps.hostLogs,
  'AppRemoteDebugOps.peers': AppRemoteDebugOps.peers,
  'AppRemoteDebugOps.peerLogs': AppRemoteDebugOps.peerLogs,
  'ServerStorageOps.usage': ServerStorageOps.usage,
  'ServerTaskOps.get': ServerTaskOps.get,
  'AppSubscriptionOps.list': AppSubscriptionOps.list,
  'AppSubscriptionOps.getOne': AppSubscriptionOps.getOne,
  'AppSubscriptionOps.items': AppSubscriptionOps.items,
  'AppSubscriptionOps.create': AppSubscriptionOps.create,
  'AppSubscriptionOps.checkAll': AppSubscriptionOps.checkAll,
  'AppSubscriptionOps.check': AppSubscriptionOps.check,
  'AppSubscriptionOps.setEnabled': AppSubscriptionOps.setEnabled,
  'AppSubscriptionOps.edit': AppSubscriptionOps.edit,
  'AppSubscriptionOps.delete': AppSubscriptionOps.delete,
  'ServerSubscriptionOps.list': ServerSubscriptionOps.list,
  'ServerSubscriptionOps.getOne': ServerSubscriptionOps.getOne,
  'ServerSubscriptionOps.items': ServerSubscriptionOps.items,
  'ServerSubscriptionOps.create': ServerSubscriptionOps.create,
  'ServerSubscriptionOps.checkAll': ServerSubscriptionOps.checkAll,
  'ServerSubscriptionOps.check': ServerSubscriptionOps.check,
  'ServerSubscriptionOps.setEnabled': ServerSubscriptionOps.setEnabled,
  'ServerSubscriptionOps.edit': ServerSubscriptionOps.edit,
  'ServerSubscriptionOps.delete': ServerSubscriptionOps.delete,
  'InterconnectSubscriptionOps.list': InterconnectSubscriptionOps.list,
  'InterconnectSubscriptionOps.create': InterconnectSubscriptionOps.create,
  'InterconnectSubscriptionOps.checkAll': InterconnectSubscriptionOps.checkAll,
  'InterconnectSubscriptionOps.check': InterconnectSubscriptionOps.check,
  'InterconnectSubscriptionOps.setEnabled':
      InterconnectSubscriptionOps.setEnabled,
  'InterconnectSubscriptionOps.delete': InterconnectSubscriptionOps.delete,
  'TtsStudioOps.voices': TtsStudioOps.voices,
  'TtsStudioOps.overview': TtsStudioOps.overview,
  'TtsStudioOps.status': TtsStudioOps.status,
  'TtsStudioOps.unvoiced': TtsStudioOps.unvoiced,
  'TtsStudioOps.render': TtsStudioOps.render,
  'TtsStudioOps.cancel': TtsStudioOps.cancel,
  'TtsStudioOps.retry': TtsStudioOps.retry,
  'UrlImportOps.probe': UrlImportOps.probe,
  'UrlImportOps.importVideo': UrlImportOps.importVideo,
  'VideoDiscoveryOps.search': VideoDiscoveryOps.search,
  'VideoDiscoveryOps.resources': VideoDiscoveryOps.resources,
  'VideoDiscoveryOps.acquire': VideoDiscoveryOps.acquire,
  'WebSearchOps.search': WebSearchOps.search,
  'WebSearchOps.read': WebSearchOps.read,
  'RestorePointOps.list': RestorePointOps.list,
  'RestorePointOps.receivedList': RestorePointOps.receivedList,
  'RestorePointOps.receivedDelete': RestorePointOps.receivedDelete,
  'RestorePointOps.receivedExport': RestorePointOps.receivedExport,
  'RestorePointOps.autoStatus': RestorePointOps.autoStatus,
  'RestorePointOps.autoRun': RestorePointOps.autoRun,
  'RestorePointOps.restore': RestorePointOps.restore,
};

final RegExp _classDecl = RegExp(
  r'^(?:abstract\s+)?(?:final\s+)?class\s+(\w+)',
  multiLine: true,
);
final RegExp _specMember = RegExp(
  r'^\s*static\s+(?:const|final)\s+OpSpec\s+(\w+)\s*=',
  multiLine: true,
);
final RegExp _specLiteral = RegExp(r'\bOpSpec(?:\.raw)?\(');

/// 源码里每条 OpSpec 声明的 `类名.成员名`（cwd 是 `packages/fushi_cli/`）。
/// 另回 `OpSpec(` / `OpSpec.raw(` 字面量的总数：不是 `static OpSpec` 字段形式的声明
/// （顶层常量、内联在别处）数不进成员集合，两个数对不上就红。
(Set<String>, int) _scanSources() {
  final Set<String> members = <String>{};
  int literals = 0;
  final List<File> files =
      Directory('lib/src/ops/specs')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  for (final File file in files) {
    final String src = file.readAsStringSync().replaceAll(
      RegExp(r'^\s*///?.*$', multiLine: true),
      '',
    );
    literals += _specLiteral.allMatches(src).length;
    final List<RegExpMatch> classes = _classDecl.allMatches(src).toList();
    for (final RegExpMatch m in _specMember.allMatches(src)) {
      final RegExpMatch owner = classes.lastWhere(
        (RegExpMatch c) => c.start < m.start,
        orElse: () => throw StateError('${file.path}：${m[1]} 不在类里'),
      );
      members.add('${owner[1]}.${m[1]}');
    }
  }
  return (members, literals);
}

void main() {
  test('表与源码一致：specs/ 里的每条 OpSpec 声明都在守卫表里', () {
    final (Set<String> members, int literals) = _scanSources();
    expect(
      members.length,
      literals,
      reason: 'specs/ 里有不是 `static const OpSpec 名 = …` 形式的声明，守卫数不到它',
    );
    expect(
      members.difference(_declared.keys.toSet()),
      isEmpty,
      reason: '新声明的 OpSpec 要加进本文件的 _declared',
    );
    expect(
      _declared.keys.toSet().difference(members),
      isEmpty,
      reason: '_declared 里有源码已经没有的声明',
    );
  });

  test('导出收到的设备备份往调用方给的路径写整库数据：必须先确认（2026-12-14 拍板）', () {
    expect(RestorePointOps.receivedExport.needsConfirmation, isTrue);
    expect(RestorePointOps.receivedExport.risk, OpRisk.write);
    expect(RestorePointOps.receivedExportTo.role, OpParamRole.writePath);
  });

  test('已声明的 OpSpec 里往调用方路径写 / 搬文件的参数都是 writePath，操作都先确认', () {
    expect(DownloadJobOps.moveTo.role, OpParamRole.writePath);
    for (final MapEntry<String, OpSpec> e in _declared.entries) {
      for (final OpParam p in e.value.params) {
        if (p.role != OpParamRole.writePath) continue;
        expect(
          e.value.needsConfirmation,
          isTrue,
          reason: '${e.key}（${e.value.id}）的 ${p.name}',
        );
      }
    }
  });

  test('每条已声明的 OpSpec 都过登记期约束（参数正式名 + 旧名全局唯一等）', () {
    for (final MapEntry<String, OpSpec> e in _declared.entries) {
      expect(
        () => validateOpSpec(e.value),
        returnsNormally,
        reason: '${e.key}（${e.value.id}）',
      );
      // 与实现无关地再数一遍：同一条声明里正式名 + 旧名没有重复。
      final List<String> names = <String>[
        for (final OpParam p in e.value.params) ...<String>[
          p.name,
          ...p.legacyNames,
        ],
      ];
      expect(
        names.toSet(),
        hasLength(names.length),
        reason: '${e.key}（${e.value.id}）参数名 / 旧名撞名：$names',
      );
    }
  });

  test('操作 id 在全部声明里唯一', () {
    final Map<String, String> byId = <String, String>{};
    for (final MapEntry<String, OpSpec> e in _declared.entries) {
      final String? prior = byId[e.value.id];
      expect(prior, isNull, reason: '${e.key} 与 $prior 同 id ${e.value.id}');
      byId[e.value.id] = e.key;
    }
  });
}
