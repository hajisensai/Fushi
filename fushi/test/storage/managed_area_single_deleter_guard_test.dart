import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart' show managedLedgerAreaIds;

import '../helpers/scan_scale.dart';
import '../helpers/storage_derivation_scan.dart';

/// 第 3 批 D3 守卫（BUG-5825）：受管文件账本覆盖的区域只有一个删除者——回收器
/// `ManagedFileKeeper`。
///
/// 起因：有声书 / 字幕书持久目录（`<documents>/audiobooks/<fnv1a32(书键)>`）在账本把它
/// 当受管文件之前，删书路径自己 `deletePersistDir` 递归删，回收器又按账本删一遍，两个删除者
/// 互不知道对方：同名重导时删书尾活把新书刚写进的目录删掉，或回收器删了删书路径以为还在的
/// 东西。这类问题能出现，是因为「谁能删受管区域里的东西」没有收口。收口后：
///  1. 删受管区域里的东西只有两条路：删属主行（账本跟随者把它的受管文件置待删），或
///     `discardIntoManagedReclaim`（没登记的残留以待删交给回收器）；真正 `delete` 的只有
///     `managed_file_keeper.dart`；
///  2. 旧的直接删除口（`deletePersistDir` / `deleteBookAudioPersistDirs` /
///     `persistDirContains` / `MangaStorage.deleteBookDir`）全仓不许再出现；
///  3. 业务代码里的递归删，接收者的来历（声明 / 赋值那几行）里出现受管区域的落点（区域
///     目录名字面量从登记表派生，加上按区域派生路径的入口名）的，必须在下面的白名单里写明
///     为什么它删的不是账本覆盖的东西。白名单只许减。
void main() {
  const List<String> scanRoots = <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
    '../packages/fushi_core/lib',
    '../packages/fushi_audio/lib',
  ];
  const String reclaimer =
      'fushi_engine/lib/foundation/managed_file_keeper.dart';

  late final List<File> sources = <File>[
    for (final String root in scanRoots) ...dartSourcesUnder(root),
  ];

  test('扫描规模哨兵（cwd = fushi/）', () {
    expectScanScale(
      sources.length,
      what:
          'fushi/lib + fushi_engine / fushi_server / fushi_core / fushi_audio 的 lib',
      atLeast: 3800,
      measured: 4711,
    );
  });

  test('旧的受管区域直接删除口全仓不再出现', () {
    final RegExp retired = RegExp(
      r'\b(?:deletePersistDir|deleteBookAudioPersistDirs|persistDirContains)\b'
      r'|MangaStorage\.deleteBookDir\b',
    );
    final List<String> hits = <String>[
      for (final File f in <File>[
        ...sources,
        ...dartSourcesUnder('test'),
        ...dartSourcesUnder('../packages/fushi_engine/test'),
        ...dartSourcesUnder('../packages/fushi_audio/test'),
        ...dartSourcesUnder('../packages/fushi_core/test'),
      ])
        if (retired.hasMatch(codeOf(f)) &&
            !posixPath(
              f,
            ).endsWith('managed_area_single_deleter_guard_test.dart'))
          posixPath(f),
    ];
    expect(
      hits,
      isEmpty,
      reason: '受管区域只由回收器删：删属主行，或 discardIntoManagedReclaim 交给回收器',
    );
  });

  test('递归删的接收者来自受管区域的，只能是回收器或白名单里说明过的', () {
    final ManagedTokens tokens = ManagedTokens.derive();
    final Map<String, Set<String>> found = <String, Set<String>>{};
    for (final File f in sources) {
      final String path = posixPath(f);
      if (path.endsWith(reclaimer)) continue;
      for (final String receiver in managedRecursiveDeletes(
        codeOf(f),
        tokens,
      )) {
        (found[_key(path)] ??= <String>{}).add(receiver);
      }
    }
    final List<String> unexplained = <String>[
      for (final MapEntry<String, Set<String>> e in found.entries)
        for (final String r in e.value)
          if (!(_allowed[e.key]?.containsKey(r) ?? false)) '${e.key}  $r',
    ];
    expect(
      unexplained,
      isEmpty,
      reason:
          '受管区域里的东西不直接递归删：删属主行让账本置待删，没登记的残留用 '
          'discardIntoManagedReclaim 交给回收器（BUG-5825）。确实不在账本区域里的，'
          '进白名单并写明理由',
    );
    final List<String> stale = <String>[
      for (final MapEntry<String, Map<String, String>> e in _allowed.entries)
        for (final String r in e.value.keys)
          if (!(found[e.key]?.contains(r) ?? false)) '${e.key}  $r',
    ];
    expect(stale, isEmpty, reason: '白名单只许减：命中消失的条目删掉');
  });

  test('扫描器自检：派生接收者能认出来，无关的不误报', () {
    final ManagedTokens tokens = ManagedTokens.derive();
    expect(
      managedRecursiveDeletes('''
Future<void> a(String key) async {
  final Directory dir = await AudiobookStorage.ensurePersistDir(key);
  await dir.delete(recursive: true);
}
void b(String root) {
  final Directory covers = Directory(p.join(root, 'video_covers', 'x'));
  covers.deleteSync(recursive: true);
}
void c(String root) {
  final Directory tmp = Directory(p.join(root, 'scratch'));
  tmp.deleteSync(recursive: true);
}
''', tokens),
      <String>['dir', 'covers'],
    );
  });
}

/// 白名单：文件（去掉 `packages/` / `fushi/` 前缀）→ 接收者 → 为什么它删的不是账本覆盖的东西。
const Map<String, Map<String, String>> _allowed = <String, Map<String, String>>{
  'fushi/lib/src/media/manga/online/mokuro_moe_volume_downloader.dart':
      <String, String>{'extractDir': '下载根里的解包暂存（不在受管根上），幂等重解前清半成品'},
  'fushi/lib/src/utils/misc/platform_updater.dart': <String, String>{
    'extractDir': '更新包暂存目录（updates 目录下），与书库无关',
  },
  'fushi_engine/lib/epub/epub_parser.dart': <String, String>{
    'dir': '本次调用自己新建（createdHere）、还没有任何行引用过的解压目录：导入失败回滚自己的写入',
  },
  'fushi_engine/lib/epub/epub_storage.dart': <String, String>{
    'dir': 'deleteBookDir：只给受管区域外的书目录（下载根里的在线漫画卷）用，见它的文档',
  },
};

String _key(String posix) {
  final int pkg = posix.indexOf('packages/');
  if (pkg >= 0) return posix.substring(pkg + 'packages/'.length);
  final int lib = posix.indexOf('lib/');
  return 'fushi/${posix.substring(lib)}';
}

/// 认受管区域落点的记号：账本区域目录名的字面量（从宿主登记表派生，新账本区域自动覆盖），
/// 加上按区域派生路径的入口名。
class ManagedTokens {
  ManagedTokens._(this.pattern);

  factory ManagedTokens.derive() {
    final List<String> literals = <String>[
      for (final String id in managedLedgerAreaIds())
        if (kAppStorageAreas.managedAreas.byId[id] case final area?)
          RegExp.escape(area.relativePath.split('/').last),
    ];
    expect(literals, hasLength(managedLedgerAreaIds().length));
    return ManagedTokens._(
      RegExp(
        "['\"/](?:${literals.join('|')})['\"/]"
        r'|\b(?:ensurePersistDir|persistDirPathUnder|persistDir|extractDir|'
        r'extract_dir|booksRoot|audiobooksRootDir|bookDirectory|coversDir|'
        r'subtitlesDir)\b'
        r'|\b(?:EngineStorageArea\.(?:epubBooks|audiobooks|videoCovers|'
        r'videoSubtitles)|AppStorageArea\.gameCovers)\b',
      ),
    );
  }

  final RegExp pattern;
}

final RegExp _recursiveDelete = RegExp(
  r'([A-Za-z_]\w*)[\w.()!?]*?\s*\.\s*(?:delete|deleteSync)\(\s*recursive:\s*true\s*\)',
);

/// [code]（注释已掩）里递归删的接收者中，来历出现受管区域记号的那些（按出现顺序）。
///
/// 来历：接收者本身，加上往上 80 行内它最近一次声明 / 赋值起的 4 行。
List<String> managedRecursiveDeletes(String code, ManagedTokens tokens) {
  final List<String> lines = code.split('\n');
  final List<String> out = <String>[];
  for (int i = 0; i < lines.length; i++) {
    for (final RegExpMatch m in _recursiveDelete.allMatches(lines[i])) {
      final String ident = m.group(1)!;
      final String receiver = m.group(0)!;
      final RegExp decl = RegExp(
        '\\b${RegExp.escape(ident)}\\s*=[^=]'
        '|(?:Directory|File|String|FileSystemEntity)\\??\\s+'
        '${RegExp.escape(ident)}\\b',
      );
      final StringBuffer origin = StringBuffer(receiver);
      for (int j = i; j >= 0 && j > i - 80; j--) {
        if (decl.hasMatch(lines[j])) {
          origin.write(
            ' ${lines.sublist(j, (j + 4).clamp(0, lines.length)).join(' ')}',
          );
          break;
        }
      }
      if (tokens.pattern.hasMatch(origin.toString())) out.add(ident);
    }
  }
  return out;
}
