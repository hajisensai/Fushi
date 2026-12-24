// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/fushi_audio/lib/**
// tests-for-changes: packages/fushi_audio/test/**
// tests-for-changes: packages/fushi_core/lib/**
// tests-for-changes: packages/fushi_core/test/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_engine/test/**
// tests-for-changes: packages/fushi_server/lib/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart' show managedLedgerAreaIds;

import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

/// 第 3 批 D3 守卫（BUG-5825）：受管文件账本覆盖的区域只有一个删除者——回收器
/// `ManagedFileKeeper`。
///
/// 起因：有声书 / 字幕书持久目录（`<documents>/audiobooks/<fnv1a32(书键)>`）在账本把它
/// 当受管文件之前，删书路径自己 `deletePersistDir` 递归删，回收器又按账本删一遍，两个删除者
/// 互不知道对方：同名重导时删书尾活把新书刚写进的目录删掉，或回收器删了删书路径以为还在的
/// 东西。这类问题能出现，是因为「谁能删受管区域里的东西」没有收口。收口后：
///  1. 删受管区域里的东西只有三条路：删属主行（账本跟随者把它的受管文件置待删）；
///     `discardIntoManagedReclaim`（没登记的残留以待删交给回收器）；写入事务自己还没提交的
///     残留走 fushi_core `deleteWriteResidue` / `deleteWriteResidueSync` /
///     `deleteIncompleteCopy`（调用点写明残留种类 `WriteResidueKind`）。真正对账本条目
///     `delete` 的只有 `managed_file_keeper.dart`；
///  2. 旧的直接删除口（`deletePersistDir` / `deleteBookAudioPersistDirs` /
///     `persistDirContains` / `MangaStorage.deleteBookDir`）全仓不许再出现；
///  3. **按落点判**：一个文件只要以任何方式派生了受管区域的路径（注释之外任何位置出现
///     [ManagedTokens]：区域目录名字面量从登记表派生，加上按区域派生路径的入口名 / 列名），
///     它里面的**每一处**递归删（不论接收者怎么写：`Directory(x.path)`、形参、循环变量……）
///     都必须是可证明的会话临时目录（这个名字在文件里的每一处绑定都来自一次性目录工厂），
///     或者在下面的白名单里写明为什么它删的不是账本覆盖的东西。白名单只许减。
///
/// 以前的判据是「接收者往上 80 行内最近一处声明之后的 4 行里有没有区域记号」：
/// `Directory(bak.path)`、`staging`、`entity`、经形参传进来再删的写法都认不出来，
/// fushi_books 里的导入暂存 / .bak / 半成品递归删照样是绿的（复审 BUG-5818/5825）。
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

  late final List<SourceFile> sources = <SourceFile>[
    for (final String corpusRoot in scanRoots) ...dartSourcesUnder(corpusRoot),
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
      r'\b(?:deletePersistDir|deleteBookAudioPersistDirs|persistDirContains'
      r'|deletePersistedSubtitleCopy)\b'
      r'|MangaStorage\.deleteBookDir\b',
    );
    final List<String> hits = <String>[
      for (final SourceFile f in <SourceFile>[
        ...sources,
        ...dartSourcesUnder('test'),
        ...dartSourcesUnder('../packages/fushi_engine/test'),
        ...dartSourcesUnder('../packages/fushi_audio/test'),
        ...dartSourcesUnder('../packages/fushi_core/test'),
      ])
        if (retired.hasMatch(f.masked) &&
            !f.path.endsWith('managed_area_single_deleter_guard_test.dart'))
          f.path,
    ];
    expect(
      hits,
      isEmpty,
      reason: '受管区域只由回收器删：删属主行，或 discardIntoManagedReclaim 交给回收器',
    );
  });

  test('派生受管区域路径的文件里，每一处递归删都是会话临时目录或白名单里说明过的', () {
    final ManagedTokens tokens = ManagedTokens.derive();
    final Map<String, Set<String>> found = <String, Set<String>>{};
    for (final SourceFile f in sources) {
      final String path = f.path;
      if (path.endsWith(reclaimer)) continue;
      for (final String receiver in managedRecursiveDeletes(f.masked, tokens)) {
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
          'discardIntoManagedReclaim 交给回收器，写入事务自己的残留用 '
          'deleteWriteResidue（BUG-5825）。确实不在账本区域里的，进白名单并写明理由',
    );
    final List<String> stale = <String>[
      for (final MapEntry<String, Map<String, String>> e in _allowed.entries)
        for (final String r in e.value.keys)
          if (!(found[e.key]?.contains(r) ?? false)) '${e.key}  $r',
    ];
    expect(stale, isEmpty, reason: '白名单只许减：命中消失的条目删掉');
  });

  // BUG-5818 第三轮复审：账本里持久目录的整树字节只在内容变动之后失效。以前只靠属主行
  // 写入的触发器，成立的前提是调用方「先落盘、再写属主行」，而换音频删旧音频、换字幕删旧
  // 副本都排在写库之后。失效改由往持久目录里写 / 删的原语自己做：AudiobookStorage 里凡是
  // 接一个目录去写的公开原语，签名都要带 ManagedContentSink（落盘结束时按落点上报）。
  test('AudiobookStorage 往目录里写的公开原语都带 ManagedContentSink', () {
    final Map<String, FormalParameterList> params = _staticParams(
      '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart',
    );
    expect(
      params.keys,
      containsAll(<String>[
        'adoptFile',
        'persistFileWithProgress',
        'syncAudioFiles',
      ]),
      reason: '扫描器自检：已知的写入原语要能认出来',
    );
    final List<String> missing = <String>[
      for (final MapEntry<String, FormalParameterList> e in params.entries)
        if (!e.key.startsWith('_') &&
            _typeNamesIn(e.value).contains('Directory') &&
            !_typeNamesIn(e.value).contains('ManagedContentSink'))
          e.key,
    ];
    expect(
      missing,
      isEmpty,
      reason:
          '往持久目录里写 / 删的原语要在落盘结束时经 ManagedContentSink 上报，'
          '账本字节失效不能依赖调用方的写库顺序',
    );
  });

  test('扫描器自检：按落点认，接收者怎么写都算；会话临时目录与不派生区域路径的文件不报', () {
    final ManagedTokens tokens = ManagedTokens.derive();
    expect(
      managedRecursiveDeletes('''
const String area = 'fushi_books';
Future<void> a(String key) async {
  final Directory dir = await AudiobookStorage.ensurePersistDir(key);
  await dir.delete(recursive: true);
}
Future<void> b(({String path}) bak) =>
    Directory(bak.path).delete(recursive: true);
void c(Directory staging) {
  for (final Directory entity in staging.listSync().whereType<Directory>()) {
    entity
        .deleteSync(recursive: true);
  }
}
void d() {
  final Directory tmp = createScratchTempSync('x');
  tmp.deleteSync(recursive: true);
}
void e(Directory? work) => work?.delete(recursive: true);
''', tokens),
      <String>['dir', 'Directory(bak.path)', 'entity', 'work?'],
    );
    expect(
      managedRecursiveDeletes('''
void f(String root) {
  final Directory tmp = Directory(p.join(root, 'scratch'));
  tmp.deleteSync(recursive: true);
}
''', tokens),
      isEmpty,
      reason: '不派生受管区域路径的文件不在范围内',
    );
  });
}

/// 白名单：文件（去掉 `packages/` / `fushi/` 前缀）→ 接收者（去掉空白的表达式）→ 为什么它删的
/// 不是账本覆盖的东西。账本覆盖的区域见 `managedLedgerAreaIds()`（书解压目录 `fushi_books`、
/// 有声书持久目录 `audiobooks`、视频封面 / 字幕副本、游戏封面）。
const Map<String, Map<String, String>> _allowed = <String, Map<String, String>>{
  'fushi/lib/src/media/audiobook/package/audiobook_package_export.dart':
      <String, String>{
        'staging': '有声书包导出的暂存（audiobookPackageRoot 下 .export-<runId>），不是账本区域',
      },
  'fushi/lib/src/media/audiobook/package/audiobook_package_import.dart':
      <String, String>{
        'staging': '有声书包导入的解包暂存（audiobookPackageRoot 下），不是账本区域',
        'undo': '有声书包导入的撤销目录（audiobookPackageRoot 下），不是账本区域',
        'run': '有声书包区域里过期的撤销目录（只留最近几次）',
      },
  'fushi/lib/src/media/audiobook/tts/studio/tts_render_runner.dart':
      <String, String>{'workDir': 'TTS 制作的作业工作目录（ttsRenderWorkRoot 下），不在账本区域'},
  'fushi/lib/src/media/manga/audio/manga_audio_package_import.dart':
      <String, String>{
        'staging': '漫画音频包导入的暂存，在漫画音频区域（EngineStorageArea.mangaAudio）',
        'target': '漫画音频区域里的卷目录（换包时整卷替换），不是账本区域',
        'd': '漫画音频区域里过期的撤销目录',
        'dir': '漫画音频包暂存 / 卷目录，不是账本区域',
        'undoDir': '漫画音频包导入的撤销目录（mangaPackageUndoDir）',
      },
  'fushi/lib/src/media/manga/library/online_manga_library_service.dart':
      <String, String>{'staleCache': '在线漫画阅读器的章节缓存（reader-cache），不是账本区域'},
  'fushi/lib/src/media/manga/online/mokuro_moe_volume_downloader.dart':
      <String, String>{
        'staging': '下载根里的解包暂存（不在受管根上）',
        'extractDir': '下载根里的解包暂存（不在受管根上），幂等重解前清半成品',
        'dir': '下载根里的解包暂存（_tryDelete 只收本文件的暂存目录）',
      },
  'fushi/lib/src/media/video/subtitle/remote_video_subtitle_service.dart':
      <String, String>{'out': '远程字幕作业的工作目录（_workRoot 下），不是账本区域'},
  'fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart':
      <String, String>{'dir': '制卡剪辑的帧临时目录'},
  'fushi/lib/src/settings/storage_owners.dart': <String, String>{
    'Directory(path)':
        '存储页「删除 = 删路径」原语：只给可删性为 confirm / cacheBulk 的条目用；账本区域是 '
        'libraryContent / userData（默认不可删），没登记的残留也到不了这里',
  },
  'fushi/lib/src/sync/backup_service.dart': <String, String>{
    'directory': '备份打包的临时目录',
  },
  'fushi/lib/src/sync/backup_service/restore.part.dart': <String, String>{
    'targetRoot': '恢复备份时整棵换掉的词典资源 / 本地音频库根（不是账本区域）',
    'd': '上一次恢复留下的词典资源 / 本地音频库换树暂存',
    'tmpDir': '恢复时的换树暂存',
    'aside': '恢复时挪开的旧词典资源 / 本地音频库树',
  },
  // macOS 安装器从 platform_updater 拆出（develop 的更新子系统重构）后，原先登记在
  // platform_updater 的更新包暂存搬到这里；落进范围只因局部变量名 `extractDir` 撞上记号，
  // 文件里没有任何受管区域路径。
  'fushi/lib/src/utils/misc/updaters/mac_updater.dart': <String, String>{
    'extractDir': 'macOS 更新包的解包暂存（updates 目录下 mac-update-<版本>.extracted），与书库无关',
    'entity': 'cleanupMacUpdateScratch：updates 目录里 mac-update-* 前缀的替换残留，与书库无关',
  },
  'fushi_engine/lib/epub/epub_storage.dart': <String, String>{
    'dir': 'deleteBookDir：只给受管区域外的书目录（下载根里的在线漫画卷）用，见它的文档',
  },
  'fushi_engine/lib/media/library_scan/source_library_scanner.dart':
      <String, String>{
        'dir': '_deleteScanTempDir：只收扫描导入建的会话临时目录（createScratchTempSync）',
        'tmp': '扫描导入的会话临时目录（createScratchTempSync）',
        'playlistTmp': '扫描导入播放列表的会话临时目录',
      },
  'fushi_engine/lib/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart':
      <String, String>{'e': 'ASR 校对作业目录（jobDir）里的中间产物'},
  'fushi_engine/lib/media/video/video_storage.dart': <String, String>{
    'cacheDir': '内嵌字幕抽取缓存（embeddedSubtitleCacheDir），不是账本区域',
  },
  'fushi_engine/lib/sync/fushi_sync_server/library.part.dart': <String, String>{
    'pkg.parent': '导出字幕包所在的临时目录',
  },
  'fushi_engine/lib/sync/local_library_host_service/books.part.dart':
      <String, String>{'dir': '导出失败时清掉刚建的临时目录'},
  'fushi_engine/lib/sync/local_library_host_service/videos.part.dart':
      <String, String>{'owned': '互联上传的视频副本（remote_videos），不是账本区域'},
  'fushi_engine/lib/sync/manga_sync_package.dart': <String, String>{
    'unpacked': 'extractMangaPackage 解到的会话临时目录（createScratchTemp）',
  },
};

String _key(String posix) {
  final int pkg = posix.indexOf('packages/');
  if (pkg >= 0) return posix.substring(pkg + 'packages/'.length);
  final int lib = posix.indexOf('lib/');
  return 'fushi/${posix.substring(lib)}';
}

/// [path] 里的 `static` 方法名 → 它的形参表（按语法树取：注释里的同名声明不是 AST 节点）。
Map<String, FormalParameterList> _staticParams(String path) =>
    <String, FormalParameterList>{
      for (final MethodDeclaration m in nodesOf<MethodDeclaration>(
        DartSource.file(path).unit,
      ))
        if (m.isStatic && m.parameters != null) m.name.lexeme: m.parameters!,
    };

/// [params] 里写到的类型名（`Directory`、`ManagedContentSink?`、泛型实参里的也算）。
Set<String> _typeNamesIn(FormalParameterList params) => <String>{
  for (final NamedType t in nodesOf<NamedType>(params)) t.name.lexeme,
};

/// 认受管区域落点的记号：账本区域目录名的字面量（从宿主登记表派生，新账本区域自动覆盖），
/// 加上按区域派生路径的入口名与账本列名。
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
        r'|\b(?:ensurePersistDir|persistDirOf|persistDirPathUnder|persistDir|'
        r'extractDir|'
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
  r'\.\s*(?:delete|deleteSync)\(\s*recursive:\s*true\s*\)',
);

/// 一次性目录工厂（与 `storage_derivation_scan.dart` 的「不是根」证据同口径）：会话临时
/// 目录，进程一死整个回收，不在任何受管根上。
final RegExp _scratchFactory = RegExp(
  r'\bcreate\w*Temp\w*\(|\bscratchSessionDirectory\(|\bsessionTempDirectory\(',
);

/// [code]（注释已掩）里需要说明的递归删接收者（按出现顺序，去掉空白）。
///
/// 范围按落点：[code] 里任何位置出现受管区域记号，文件里的每一处递归删都算；否则一处都
/// 不算。可证明是会话临时目录的不算：接收者是个名字，且它在文件里的每一处绑定（`x = …`
/// 的变量初值、赋值与形参默认值，按语法树取）都来自一次性目录工厂。
List<String> managedRecursiveDeletes(String code, ManagedTokens tokens) {
  if (!tokens.pattern.hasMatch(code)) return const <String>[];
  final CompilationUnit unit = DartSource(code).unit;
  return <String>[
    for (final RegExpMatch m in _recursiveDelete.allMatches(code))
      if (_receiverBefore(code, m.start) case final String receiver
          when !_scratchOnly(unit, receiver))
        receiver,
  ];
}

/// `.delete(` 前面的接收者表达式：往回跨过空白（换行续写的级联），再跨过名字、`.`、`!`、
/// `?` 与成对的括号。
String _receiverBefore(String code, int dot) {
  int end = dot;
  while (end > 0 && _isSpace(code.codeUnitAt(end - 1))) {
    end--;
  }
  int start = end;
  int depth = 0;
  while (start > 0) {
    final String c = code[start - 1];
    if (c == ')' || c == ']') {
      depth++;
    } else if (c == '(' || c == '[') {
      if (depth == 0) break;
      depth--;
    } else if (depth == 0 && !_receiverChar.hasMatch(c)) {
      break;
    }
    start--;
  }
  return code.substring(start, end).replaceAll(RegExp(r'\s+'), '');
}

final RegExp _receiverChar = RegExp(r'[\w.!?$]');

bool _isSpace(int c) => c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09;

bool _scratchOnly(CompilationUnit unit, String receiver) {
  if (!RegExp(r'^[A-Za-z_]\w*$').hasMatch(receiver)) return false;
  final List<Expression> bindings = <Expression>[
    for (final VariableDeclaration v in nodesOf<VariableDeclaration>(unit))
      if (v.name.lexeme == receiver && v.initializer != null) v.initializer!,
    for (final AssignmentExpression a in nodesOf<AssignmentExpression>(unit))
      if (a.operator.lexeme == '=' && _assignedName(a.leftHandSide) == receiver)
        a.rightHandSide,
    for (final FormalParameter p in nodesOf<FormalParameter>(unit))
      if (p.name?.lexeme == receiver && p.defaultClause != null)
        p.defaultClause!.value,
  ];
  return bindings.isNotEmpty &&
      bindings.every((Expression e) => _scratchFactory.hasMatch(e.toSource()));
}

/// 赋值左侧的名字（`x`、`a.x`、`a?.x` 都取 `x`）；别的形态返回 null。
String? _assignedName(Expression lhs) => switch (lhs) {
  SimpleIdentifier(:final String name) => name,
  PrefixedIdentifier(:final SimpleIdentifier identifier) => identifier.name,
  PropertyAccess(:final SimpleIdentifier propertyName) => propertyName.name,
  _ => null,
};
