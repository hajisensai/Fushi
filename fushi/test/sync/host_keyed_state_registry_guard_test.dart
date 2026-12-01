/// 批 3 B5：按 host 记账的状态只有一张登记表（`kHostKeyedStates`，
/// `fushi/lib/src/sync/host_keyed_state.dart`）。
///
/// 此前每类按 host 记账的状态各自决定「host 键变了怎么办」：远端书隐藏清单、有声书
/// 版本记录在升级时就换了键（BUG-5718 / 5719），来源共享账本的搬键读错了编码，复习库
/// 目录键根本没人搬。这里把「谁在用 host 身份键」收成一张表：
///
/// 扫 `fushi/lib` 与 `packages/*/lib` 的手写 Dart（注释行不算），凡是取 host 身份键
/// （[_tokens]：`connectedHostIdentity()` / `resolvedHostIdentity` /
/// `identityOf(..).key` / `identity.key` / `remoteBookSourceHost(` / `.baselineTag`）的
/// 文件都必须在 [_users] 里登记它碰的状态名；状态名必须在 `kHostKeyedStates` 里。
/// 新文件开始用 host 键 → 红；登记了却不再用 → 也红（棘轮，删掉那一行）。新增一类按
/// host 记账的状态，就在 `kHostKeyedStates` 加一项（merged 必带搬键实现）再来这里登记。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/host_keyed_state.dart';
import 'package:path/path.dart' as p;

final List<RegExp> _tokens = <RegExp>[
  RegExp(r'\bconnectedHostIdentity\('),
  RegExp(r'\bresolvedHostIdentity\b'),
  RegExp(r'identityOf\([^)]*\)\??\.key\b'),
  RegExp(r'\bidentity\.key\b'),
  RegExp(r'\bremoteBookSourceHost\('),
  RegExp(r'\.baselineTag\b'),
];

const String _home = 'fushi/lib/src/sync/host_keyed_state.dart';
const Set<String> _exempt = <String>{
  _home,
  // 定义 HostIdentity.key / baselineTag 本身。
  'packages/fushi_engine/lib/sync/host_identity.dart',
};

/// 文件 → 它用 host 身份键碰的状态（`kHostKeyedStates` 的名字）。空集只给「这里的
/// `identity` 不是 host 身份」的文件，并写明理由。
const Map<String, ({Set<String> states, String why})>
_users = <String, ({Set<String> states, String why})>{
  'fushi/lib/src/models/app_model.dart': (
    states: <String>{'remoteDictionaryCatalog', 'sessionIdentity'},
    why: '词典来源名按目录 host 键；查词对端按身份分组',
  ),
  'fushi/lib/src/pages/implementations/home_video_page.dart': (
    states: <String>{'videoRemoteCoverCache'},
    why: '光盘遥控客户端的封面缓存命名空间',
  ),
  'fushi/lib/src/pages/implementations/reader_history/remote.part.dart': (
    states: <String>{'hiddenRemoteBooks'},
    why: '「仅从本机移除」记来源 host',
  ),
  'fushi/lib/src/srs/srs_directory_key.dart': (
    states: <String>{'srsSyncDirectory'},
    why: '复习库同步目录键',
  ),
  'fushi/lib/src/sync/fushi_remote_lookup_client.dart': (
    states: <String>{'sessionIdentity'},
    why: '查词回执 / 选路按身份',
  ),
  'fushi/lib/src/sync/interconnect_dictionary_lookup_section.dart': (
    states: <String>{'remoteDictionaryCatalog', 'sessionIdentity'},
    why: '词典目录按 host 键；查词开关按身份',
  ),
  'fushi/lib/src/sync/interconnect_sync_backend.dart': (
    states: <String>{'sessionIdentity', 'syncBaselineSlots'},
    why: '会话身份与基线作用域',
  ),
  'fushi/lib/src/sync/remote_audiobook_revision_store.dart': (
    states: <String>{'audiobookRevisions'},
    why: '有声书下载版本记录来源',
  ),
  'fushi/lib/src/sync/remote_book_source_host.dart': (
    states: <String>{'hiddenRemoteBooks', 'audiobookRevisions'},
    why: '远端书来源 host 键（隐藏清单 / 有声书版本共用）',
  ),
  'fushi/lib/src/sync/remote_dictionary_catalog_service.dart': (
    states: <String>{'remoteDictionaryCatalog', 'profileRemoteDictionaryMeta'},
    why: '服务器词典目录与配置快照键',
  ),
  'fushi/lib/src/sync/remote_dictionary_reachability.dart': (
    states: <String>{'sessionIdentity'},
    why: '词典 host 可达性（进程内）',
  ),
  'fushi/lib/src/sync/remote_disc_host_open.dart': (
    states: <String>{'videoRemoteCoverCache'},
    why: '光盘遥控按身份找对端',
  ),
  'fushi/lib/src/sync/sync_orchestrator/aggregate.part.dart': (
    states: <String>{'sourceShareLedger'},
    why: '来源共享账本分账',
  ),
  'fushi/lib/src/sync/sync_orchestrator/dictionaries.part.dart': (
    states: <String>{'remoteDictionaryCatalog'},
    why: '同步后对账词典目录',
  ),
  'fushi/lib/src/sync/sync_orchestrator.dart': (
    states: <String>{'remoteDictionaryCatalog'},
    why: '单本词典传输后对账目录',
  ),
  'fushi/lib/src/sync/sync_settings_schema.dart': (
    states: <String>{'hiddenRemoteBooks'},
    why: '找回页核对来源 host',
  ),
  'fushi/lib/src/sync/sync_settings_schema/interconnect.part.dart': (
    states: <String>{'remoteDictionaryCatalog', 'profileRemoteDictionaryMeta'},
    why: '解除配对时问要不要忘掉这台 host 的词典设置',
  ),
  'fushi/lib/src/sync/backup_merge_engine.dart': (
    states: <String>{},
    why: '`identity` 是合集身份（organize key），不是 host 键',
  ),
  'packages/fushi_engine/lib/sync/collection_sync_engine.dart': (
    states: <String>{},
    why: '`identity` 是合集身份（organize key），不是 host 键',
  ),
};

List<Directory> _roots(Directory repo) => <Directory>[
  Directory(p.join(repo.path, 'fushi', 'lib')),
  for (final FileSystemEntity e in Directory(
    p.join(repo.path, 'packages'),
  ).listSync())
    if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
      Directory(p.join(e.path, 'lib')),
];

bool _generated(String path) =>
    path.endsWith('.g.dart') ||
    path.endsWith('.freezed.dart') ||
    path.endsWith('.mocks.dart');

void main() {
  test('取 host 身份键的文件都登记了它碰的状态，状态都在 kHostKeyedStates', () {
    final Directory repo = Directory.current.parent;
    expect(
      File(p.join(repo.path, _home)).existsSync(),
      isTrue,
      reason: '测试要从 fushi/ 目录跑',
    );
    final Set<String> users = <String>{};
    int scanned = 0;
    for (final Directory root in _roots(repo)) {
      for (final FileSystemEntity e in root.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart') || _generated(e.path)) {
          continue;
        }
        final String rel = p
            .relative(e.path, from: repo.path)
            .replaceAll(r'\', '/');
        if (_exempt.contains(rel)) continue;
        scanned++;
        for (final String line in e.readAsLinesSync()) {
          final String code = line.trimLeft();
          if (code.startsWith('//')) continue;
          if (_tokens.any((RegExp r) => r.hasMatch(code))) {
            users.add(rel);
            break;
          }
        }
      }
    }
    expect(scanned, greaterThan(100), reason: '扫描范围不对');

    final Set<String> registered = <String>{
      for (final HostKeyedState s in kHostKeyedStates) s.name,
    };
    final List<String> problems = <String>[
      for (final String f in users.difference(_users.keys.toSet()))
        '$f 取了 host 身份键但没登记（在 _users 里写明它碰哪几项状态）',
      for (final String f in _users.keys.toSet().difference(users))
        '$f 已不再取 host 身份键，删掉这一行',
      for (final MapEntry<String, ({Set<String> states, String why})> e
          in _users.entries)
        for (final String s in e.value.states.difference(registered))
          '${e.key} 登记的状态 $s 不在 kHostKeyedStates',
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('每项登记状态至少有一个文件在用；merged 都有搬键实现', () {
    final Set<String> used = <String>{
      for (final ({Set<String> states, String why}) u in _users.values)
        ...u.states,
    };
    for (final HostKeyedState s in kHostKeyedStates) {
      expect(used, contains(s.name), reason: '${s.name} 登记了却没有文件在用');
      if (s.handling == HostKeyedStateHandling.merged) {
        expect(s.merge, isNotNull, reason: s.name);
      }
    }
  });
}
