// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

/// 批 3 B5：按 host 记账的状态只有一张登记表（`kHostKeyedStates`，
/// `fushi/lib/src/sync/host_keyed_state.dart`）。
///
/// 此前每类按 host 记账的状态各自决定「host 键变了怎么办」：远端书隐藏清单、有声书
/// 版本记录在升级时就换了键（BUG-5718 / 5719），来源共享账本的搬键读错了编码，复习库
/// 目录键根本没人搬。这里把「谁在用 host 身份键」收成一张表：
///
/// 扫 `fushi/lib` 与 `packages/*/lib` 的手写 Dart（注释行不算），凡是取 host 身份键
/// （[_tokens]：`connectedHostIdentity()` / `resolvedHostIdentity` /
/// `identityOf(..).key` / `identity.key` / `remoteBookSourceHost(` / `.baselineTag`，以及由
/// host 键派生键的构造函数 `srsInterconnectDirectoryKey(` / `srsInterconnectLocationIds(`）的
/// 文件都必须在 [_users] 里登记它碰的状态名；状态名必须在 `kHostKeyedStates` 里。
/// 新文件开始用 host 键 → 红；登记了却不再用 → 也红（棘轮，删掉那一行）。新增一类按
/// host 记账的状态，就在 `kHostKeyedStates` 加一项（merged 必带搬键实现）再来这里登记。
///
/// 另一条（批 3 B5 复审）：按 host 记账的存储的原始写口与条目构造只许在存储文件里
/// 出现（[_storageWrites]），存储按 host 新建条目的写方法签名必须收 `HostKeyedScope`
/// （[_scopedWrites]，查签名而不是查文件里出现过这个字串），入口
/// `runInHostKeyedScope` 只由 `SyncRepository.updateHostKeyedState` 调用。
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
  // 由 host 键派生的键（复习同步的位置身份 `interconnect:<host 键>`）同样按 host 记账：
  // 按位置身份落库的状态（关掉的位置、加密密钥）随 host 键归并（批 3 B5 复审）。
  RegExp(r'\bsrsInterconnectDirectoryKey\('),
  RegExp(r'\bsrsInterconnectLocationIds\('),
];

const String _home = 'fushi/lib/src/sync/host_keyed_state.dart';
const Set<String> _exempt = <String>{
  _home,
  // 定义 HostIdentity.key / baselineTag 本身。
  'packages/fushi_engine/lib/sync/host_identity.dart',
  // 定义由 host 键派生的复习同步位置身份。
  'packages/fushi_engine/lib/srs/sync2/srs_host_directory.dart',
};

/// 按 host 记账的存储的原始写口（表写方法 / 偏好键）→ 允许出现的文件（批 3 B5 复审）。
///
/// 写入方在会话开头拿 host 键、隔了网络往返才写，期间配对写口可能已把键并走；整份写回
/// 会抹掉并进来的数据、把旧键写回成孤儿。所以这些存储只许在「存储本身」的文件里碰，
/// 而存储按 host 写的 API 只收 `HostKeyedScope`（`host_keyed_scope.dart`，只由
/// `SyncRepository.updateHostKeyedState` 在库事务里按现读的配对账本规范化后构造）。
/// 新文件直接碰这些写口 → 红：改成经存储的 HostKeyedScope API 写。
final Map<RegExp, Map<String, String>> _storageWrites =
    <RegExp, Map<String, String>>{
      RegExp(
        r'\bupsertRemoteDictionaryCatalog\(|\bmarkRemoteDictionariesMissing\(',
      ): <String, String>{
        'fushi/lib/src/sync/remote_dictionary_catalog_service.dart':
            'reconcileHost 收 HostKeyedScope',
        'packages/fushi_core/lib/src/database/database_content_misc.part.dart':
            '表写方法定义处',
      },
      RegExp(
        r'\bkSourceShareLedgerPrefKey\b|SourceShareLedger\.prefKey',
      ): <String, String>{
        'fushi/lib/src/sync/source_share_ledger.dart':
            '按 host 读写只收 HostKeyedScope（entriesOf / updateHost），整本写回只给键归并',
        'packages/fushi_engine/lib/sync/interconnect_source_share.dart':
            '偏好键定义处',
      },
      RegExp(
        r"\bkHiddenRemoteBooksPrefKey\b|'hidden_remote_books'",
      ): <String, String>{
        'fushi/lib/src/models/preferences_repository.dart':
            '新增只经 hideRemoteBook（_putHiddenRemoteBook 收 HostKeyedScope）；其余写口只删',
        'fushi/lib/src/sync/host_keyed_state.dart': '键归并',
        'fushi/lib/src/sync/sync_repository.dart': '设备本地偏好键清单（不写）',
      },
      // 隐藏清单的条目（带来源 host）只在存储里造：页面拿不到「造一条带任意 host 的条目
      // 再交给存储」的写法。
      RegExp(r'\bHiddenRemoteBook(\.of)?\('): <String, String>{
        'fushi/lib/src/sync/hidden_remote_book.dart': '类型定义 / 解码',
        'fushi/lib/src/models/preferences_repository.dart':
            '_putHiddenRemoteBook 按 HostKeyedScope 的键造条目',
        'fushi/lib/src/sync/host_keyed_state.dart': '键归并',
      },
      // 已删的「任意改写」口（可新增带任意 host 的条目），不许再出现。
      RegExp(r'\bupdateHiddenRemoteBooks\b'): <String, String>{},
      RegExp(r'\bkInterconnectAudiobookRevisionsPrefKey\b'): <String, String>{
        'fushi/lib/src/sync/remote_audiobook_revision.dart': '偏好键定义处',
        'fushi/lib/src/sync/remote_audiobook_revision_store.dart':
            '互联记录只经 recordHostedRevision（收 HostKeyedScope）',
        'fushi/lib/src/sync/host_keyed_state.dart': '键归并',
        'fushi/lib/src/sync/sync_repository.dart': '设备本地偏好键清单（不写）',
      },
      // 复习同步位置偏好（关掉的位置 / 加密密钥，按位置身份 `interconnect:<host 键>` 记）：
      // 读改写只经 PreferencesRepository._updateSrsLocation（互联位置经
      // _srsLocationIdIn 收 HostKeyedScope 规范化）。
      RegExp(
        r'\bkSrsDisabledLocationsPrefKey\b|\bkSrsLocationKeysPrefKey\b|'
        r'\bsrsDisabledLocationsKey\b|\bsrsLocationKeysKey\b|'
        r"'srs_sync2_disabled_locations'|'srs_sync2_location_keys'",
      ): <String, String>{
        'fushi/lib/src/models/preferences_repository.dart':
            '_updateSrsLocation：互联位置经 _srsLocationIdIn（收 HostKeyedScope）规范化',
        'fushi/lib/src/sync/host_keyed_state.dart': '偏好键定义处 / 键归并',
        'fushi/lib/src/sync/sync_repository.dart': '设备本地偏好键清单（不写）',
      },
      // 有声书版本记录（sourceId 里带 host 键）只在存储里造；不分 host 的写口只在存储文件
      // 里用（recordRemoteAudiobookPackageDownload 按「有没有 host」分流）。
      RegExp(
        r'\bRemoteAudiobookRevisionRecord\(|\brecordUnhostedRevision\(',
      ): <String, String>{
        'fushi/lib/src/sync/remote_audiobook_revision.dart': '类型定义 / 解码',
        'fushi/lib/src/sync/remote_audiobook_revision_store.dart':
            'sourceId 由存储按 HostKeyedScope 的键拼',
        'fushi/lib/src/sync/host_keyed_state.dart': '键归并',
      },
    };

/// 按 host 键**新建**条目的写方法：文件 → 必须出现的签名（参数表第一项是
/// `HostKeyedScope`）。查签名本身，不是查文件里出现过 `HostKeyedScope` 这个字串。
final Map<String, List<RegExp>> _scopedWrites = <String, List<RegExp>>{
  'fushi/lib/src/sync/remote_dictionary_catalog_service.dart': <RegExp>[
    RegExp(r'\breconcileHost\(\s*HostKeyedScope scope\b'),
  ],
  'fushi/lib/src/models/dictionary_repository.dart': <RegExp>[
    RegExp(r'\badoptCatalogPlacement\(\s*HostKeyedScope scope\b'),
  ],
  'fushi/lib/src/sync/source_share_ledger.dart': <RegExp>[
    RegExp(r'\bentriesOf\(\s*HostKeyedScope scope\b'),
    RegExp(r'\bupdateHost\(\s*HostKeyedScope scope\b'),
  ],
  'fushi/lib/src/models/preferences_repository.dart': <RegExp>[
    RegExp(r'\b_putHiddenRemoteBook\(\s*HostKeyedScope\? scope\b'),
    RegExp(r'\b_srsLocationIdIn\(\s*HostKeyedScope scope\b'),
  ],
  'fushi/lib/src/sync/remote_audiobook_revision_store.dart': <RegExp>[
    RegExp(r'\brecordHostedRevision\(\s*HostKeyedScope scope\b'),
  ],
};

/// 文件 → 它用 host 身份键碰的状态（`kHostKeyedStates` 的名字）。空集只给「这里的
/// `identity` 不是 host 身份」的文件，并写明理由。
const Map<String, ({Set<String> states, String why})>
_users = <String, ({Set<String> states, String why})>{
  'fushi/lib/src/models/app_model.dart': (
    states: <String>{'remoteDictionaryCatalog', 'sessionIdentity'},
    why: '词典来源名按目录 host 键；查词对端按身份分组',
  ),
  'fushi/lib/src/models/preferences_repository.dart': (
    states: <String>{'srsLocationPrefs'},
    why: '复习同步位置偏好按规范化后的 host 键拼位置身份',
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
    states: <String>{'srsSyncDirectory', 'srsLocationPrefs'},
    why: '复习库同步目录键（也是关掉的位置 / 加密密钥的位置身份）',
  ),
  'fushi/lib/src/srs/srs_app_runtime.dart': (
    states: <String>{},
    why: '本机作为 host 时自己目录的位置身份，用的是本机设备 id，不是所连 host 的键',
  ),
  'packages/fushi_server/lib/src/server_srs.dart': (
    states: <String>{},
    why: '服务端自己目录的位置身份，用的是本机设备 id，不是所连 host 的键',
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
  'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart': (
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

  test('按 host 记账的存储只在存储文件里写，存储按 host 写只收 HostKeyedScope', () {
    final Directory repo = Directory.current.parent;
    final Map<String, Set<String>> seen = <String, Set<String>>{};
    final Set<String> seenScoped = <String>{};
    final List<String> problems = <String>[];
    final RegExp entry = RegExp(r'\brunInHostKeyedScope\b');
    final RegExp ctor = RegExp(r'\bHostKeyedScope\._\(');
    final RegExp forTesting = RegExp(r'\bHostKeyedScope\.forTesting\(');
    for (final Directory root in _roots(repo)) {
      for (final FileSystemEntity e in root.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart') || _generated(e.path)) {
          continue;
        }
        final String rel = p
            .relative(e.path, from: repo.path)
            .replaceAll(r'\', '/');
        final List<String> code = <String>[
          for (final String line in e.readAsLinesSync())
            if (!line.trimLeft().startsWith('//')) line,
        ];
        for (final MapEntry<RegExp, Map<String, String>> w
            in _storageWrites.entries) {
          if (code.any(w.key.hasMatch)) {
            seen.putIfAbsent(w.key.pattern, () => <String>{}).add(rel);
            if (!w.value.containsKey(rel)) {
              problems.add(
                '$rel 直接碰按 host 记账的存储（${w.key.pattern}）：改经存储的 HostKeyedScope API',
              );
            }
          }
        }
        const String home = 'fushi/lib/src/sync/host_keyed_scope.dart';
        if (rel != home &&
            rel != 'fushi/lib/src/sync/sync_repository.dart' &&
            code.any(entry.hasMatch)) {
          problems.add(
            '$rel 直接调 runInHostKeyedScope：改用 SyncRepository.updateHostKeyedState',
          );
        }
        if (rel != home && code.any(ctor.hasMatch)) {
          problems.add('$rel 构造 HostKeyedScope：只有入口能构造');
        }
        if (rel != home && code.any(forTesting.hasMatch)) {
          problems.add('$rel 在产品代码里用 HostKeyedScope.forTesting（绕过配对账本核对）');
        }
        final List<RegExp>? signatures = _scopedWrites[rel];
        if (signatures != null) {
          seenScoped.add(rel);
          final String joined = code.join('\n');
          for (final RegExp sig in signatures) {
            if (!sig.hasMatch(joined)) {
              problems.add(
                '$rel 按 host 新建条目的写方法（${sig.pattern}）不再收 HostKeyedScope',
              );
            }
          }
        }
      }
    }
    for (final MapEntry<RegExp, Map<String, String>> w
        in _storageWrites.entries) {
      for (final String f in w.value.keys.toSet().difference(
        seen[w.key.pattern] ?? const <String>{},
      )) {
        problems.add('$f 已不再碰 ${w.key.pattern}，从 _storageWrites 删掉这一行');
      }
    }
    for (final String f in _scopedWrites.keys.toSet().difference(seenScoped)) {
      problems.add('$f 不存在了，从 _scopedWrites 删掉这一行');
    }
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
