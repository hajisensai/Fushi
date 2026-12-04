// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 源码守卫（v183 I1 / BUG-5782）：「按正文 bookKey 找有声书 / 字幕书」只有一个入口，
/// 即 `packages/fushi_audio/lib/src/audiobook/audiobook_identity.dart` 的身份换算
/// （`loadAudiobookIdentityRowsForBody` / `AudiobookRepository.resolveReaderBook`）。
///
/// v182 各处自己按 `srt_books.book_key` 查（`getSrtBookByBookKey`、
/// `SrtBookRepository.findByBookKey`），再各自猜「这行是配对行还是生成正文的独立字幕书」，
/// 猜法互不相同，同一本书在不同入口落到不同的 cue / 进度命名空间。这条守卫让这种
/// 旁路写不出来：
/// - `getSrtBookByBookKey` 只允许出现在它在 fushi_core 里的定义处；
/// - `SrtBookRepository` 不再有 `findByBookKey`（按正文查走身份换算）；
/// - 「一条字幕书行是有声书的第二份登记还是独立字幕书」只认身份绑定
///   （`SrtBook.textBookKey` / `bookKeyOfAudiobookId`）。
///   v183 复审：书架「重新导入」与 `audiobook attach` 曾按「这个 bookKey 有没有
///   audiobooks 行」判有声书，只剩配对行的书被当成独立字幕书，换完字幕 cue 落进它不读
///   的命名空间；
/// - 「这本书有没有有声书、现有的音频 / 对齐」只经 `AudiobookRepository.registrationForBook`
///   （`findByBookKey` 已删），`getAudiobookByBookKey` 只留在行级读写处；
/// - 「这本有声书是哪一种」只看身份绑定：身份记录上的 `audiobooksRow` 字段只留在行级
///   读写处（不能按它在不在分派种类）。
void main() {
  final Directory repoRoot = Directory.current.parent;

  List<File> libDartFiles() {
    final List<Directory> roots = <Directory>[
      Directory(p.join(repoRoot.path, 'fushi', 'lib')),
      for (final FileSystemEntity e in Directory(
        p.join(repoRoot.path, 'packages'),
      ).listSync())
        if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
          Directory(p.join(e.path, 'lib')),
    ];
    return <File>[
      for (final Directory root in roots)
        for (final FileSystemEntity f in root.listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              !f.path.endsWith('.g.dart'))
            f,
    ];
  }

  String rel(File f) =>
      p.relative(f.path, from: repoRoot.path).replaceAll(r'\', '/');

  test('lib 里 getSrtBookByBookKey 只剩 fushi_core 的定义', () {
    final List<File> files = libDartFiles();
    expect(files.length, greaterThan(100), reason: '扫描根找错了');
    final List<String> offenders = <String>[
      for (final File f in files)
        if (f.readAsStringSync().contains('getSrtBookByBookKey(') &&
            rel(f) !=
                'packages/fushi_core/lib/src/database/database_library.part.dart')
          rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '按正文 bookKey 找字幕书一律走 loadAudiobookIdentityRowsForBody / '
          'AudiobookRepository.resolveReaderBook',
    );
  });

  test('SrtBookRepository 不再按正文 bookKey 查', () {
    final String src = File(
      p.join(
        repoRoot.path,
        'packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart',
      ),
    ).readAsStringSync();
    expect(src.contains('findByBookKey('), isFalse);
    expect(src.contains('getSrtBookByBookKey('), isFalse);
  });

  test('「这本书有没有有声书 / 现有登记」只经 registrationForBook', () {
    // v183 I1 复审第 4 轮：attach 按身份读口判「已是有声书」，下游换音频、导入对话框、
    // rematch 仍按「有没有 audiobooks 行」判，只剩配对行的书在两处得到相反的答案，
    // 换音频时补出一行空对齐、盖掉配对行上的登记。模型级的按 bookKey 读行入口
    // （`AudiobookRepository.findByBookKey`）已删，读登记只剩
    // `AudiobookRepository.registrationForBook`。
    final List<String> offenders = <String>[
      for (final File f in libDartFiles())
        if (f.readAsStringSync().contains('findByBookKey(')) rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason: '读正文书的有声书登记一律走 AudiobookRepository.registrationForBook',
    );
  });

  test('audiobooks 行级查询只留在行级读写处', () {
    // 文件 → 它为什么要的是 `audiobooks` 那一行本身（不是「这本书的有声书登记」）。新
    // 文件要判「这本书有没有有声书 / 现有音频与对齐」时改用 registrationForBook，
    // 不进这张表。
    const Map<String, String> rowLevel = <String, String>{
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart':
          '定义处',
      'packages/fushi_audio/lib/src/audiobook/audiobook_repository.dart':
          '窄写入口改行前读本行（ensureAudiobook 之后，行必在）',
      'packages/fushi_engine/lib/sync/sync_asset_package_service.dart':
          '同步包按行原样序列化 audiobooks 段',
      'fushi/lib/src/media/manga/audio/manga_audio_library.dart':
          '漫画有声成品的清单登记行（alignmentFormat = manga）与它的快照 / 指纹',
      'fushi/lib/src/media/manga/audio/manga_audio_package_export.dart':
          '漫画有声包导出读清单登记行',
      'fushi/lib/src/media/manga/audio/manga_audio_package_import.dart':
          '漫画有声包导入判是否覆盖已登记的成品行',
      'fushi/lib/src/media/manga/audio/manga_audio_stores.dart':
          '漫画有声编辑目标读清单登记行',
      'fushi/lib/src/media/manga/audio/manga_audio_workbench_entry.dart':
          '漫画有声成品存在性（清单登记行）',
      'fushi/lib/src/ops/ctl_tts_routes.dart': '漫画有声成品导入判是否覆盖已登记的清单行',
    };
    final List<String> offenders = <String>[
      for (final File f in libDartFiles())
        if (!rowLevel.containsKey(rel(f)) &&
            f.readAsStringSync().contains('getAudiobookByBookKey('))
          rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '「这本书有没有有声书」按身份读（registrationForBook），不按「有没有 '
          'audiobooks 行」：只剩配对行的书没有那一行，照样是正文书的配音',
    );
    for (final String path in rowLevel.keys) {
      final File f = File(p.join(repoRoot.path, path));
      expect(f.existsSync(), isTrue, reason: '白名单里的 $path 已不存在，删掉这一条');
      expect(
        f.readAsStringSync().contains('getAudiobookByBookKey('),
        isTrue,
        reason: '$path 已不再按行查 audiobooks，从白名单删掉',
      );
    }
  });

  test('有声书种类只看身份绑定，audiobooks 行字段只留在行级读写处', () {
    // v183 I1 复审第 5 轮：有声书来源重扫按 `record.audiobook == null` 分派，只剩配对行
    // 的 EPUB 有声书被当成独立字幕书，扁平 cue 写进正文命名空间；同一个扫描器里
    // 挂有声书却按 registrationForBook 判成「已挂 EPUB 有声书」。「是哪一种」只看
    // `identity.binding` / `textBookKey`，身份记录上的 `audiobooks` 行字段
    // （`AudiobookSessionRecord.audiobooksRow` / `AudiobookIdentityRows.audiobooksRow`）
    // 只在下面列明理由的行级读写处读——新文件要判种类用绑定，要取播放登记用
    // `playbackAudiobook` / `registrationForBook`，要判「这本在不在」用 `exists`。
    const Map<String, String> rowLevel = <String, String>{
      'packages/fushi_audio/lib/src/audiobook/audiobook_identity.dart':
          '定义处：按身份装行（resolveAudiobookSession）、playbackAudiobook、exists',
      'packages/fushi_audio/lib/src/audiobook/audiobook_repository.dart':
          'recordsForBody 把行级结果装成模型版',
      'packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart':
          '互联 host 的内容版本按两表的行原样算（audiobookContentState）',
      'fushi/lib/src/media/sources/reader_fushi_source.dart':
          '删书前快照 audiobooks 行登记的原件路径、判有没有原件（两表的行逐一看）',
    };
    final RegExp field = RegExp(r'\baudiobooksRow\b');
    bool usesField(File f) => f
        .readAsLinesSync()
        .where((String l) => !l.trimLeft().startsWith('//'))
        .any(field.hasMatch);
    final List<String> offenders = <String>[
      for (final File f in libDartFiles())
        if (!rowLevel.containsKey(rel(f)) && usesField(f)) rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '有声书种类按 identity.binding 判，不按「有没有 audiobooks 行」：只剩配对行的'
          '正文书配音没有那一行，照样是 BookTextBinding',
    );
    for (final String path in rowLevel.keys) {
      final File f = File(p.join(repoRoot.path, path));
      expect(f.existsSync(), isTrue, reason: '白名单里的 $path 已不存在，删掉这一条');
      expect(usesField(f), isTrue, reason: '$path 已不再读 audiobooksRow，从白名单删掉');
    }
  });

  test('建 audiobooks 行只经 AudiobookRepository.ensureAudiobook（生成正文判据在那一层）', () {
    // v183 I1 复审第 6 轮：「独立字幕书的生成正文不能另配有声书」曾只接在 ctl 的 attach /
    // transcribe 两个入口，服务端 CLI `audiobook align`、TTS 渲染、导入对话框照样能给同一
    // 个书架条目再造一个 `bk:` 身份。判据收进建行入口 ensureAudiobook
    // （requireBodyBook），直接建行（`ensureAudiobookRow` / `upsertAudiobook`）只留在下面
    // 列明理由的地方。
    const Map<String, String> direct = <String, String>{
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart':
          '定义处',
      'packages/fushi_audio/lib/src/audiobook/audiobook_repository.dart':
          'ensureAudiobook：先 requireBodyBook 再建行',
      'packages/fushi_engine/lib/sync/sync_asset_package_service.dart':
          '同步包按行原样落地对端的 audiobooks 段（对端的状态，不是本机往书上挂有声书）',
      'fushi/lib/src/media/manga/audio/manga_audio_library.dart':
          '漫画有声成品的清单登记行：漫画书不会是独立字幕书的生成正文（生成正文恒为 EPUB）',
    };
    final RegExp create = RegExp(r'\b(?:ensureAudiobookRow|upsertAudiobook)\(');
    final List<String> offenders = <String>[
      for (final File f in libDartFiles())
        if (!direct.containsKey(rel(f)) &&
            create.hasMatch(f.readAsStringSync()))
          rel(f),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '往书上挂有声书一律经 AudiobookRepository.ensureAudiobook（或它之上的 '
          'replaceAudio / replaceAlignment / alignAndPersistAudiobook），'
          '生成正文判据在那一层',
    );
    for (final String path in direct.keys) {
      final File f = File(p.join(repoRoot.path, path));
      expect(f.existsSync(), isTrue, reason: '白名单里的 $path 已不存在，删掉这一条');
      expect(
        create.hasMatch(f.readAsStringSync()),
        isTrue,
        reason: '$path 已不再直接建行，从白名单删掉',
      );
    }
    final String repo = File(
      p.join(
        repoRoot.path,
        'packages/fushi_audio/lib/src/audiobook/audiobook_repository.dart',
      ),
    ).readAsStringSync();
    final int ensure = repo.indexOf('Future<void> ensureAudiobook(');
    expect(ensure, greaterThan(0));
    final String body = repo.substring(ensure);
    expect(
      body.indexOf('requireBodyBook('),
      allOf(greaterThan(0), lessThan(body.indexOf('ensureAudiobookRow('))),
      reason: 'ensureAudiobook 建行前必须先过 requireBodyBook',
    );
  });

  test('有声书库操作按身份绑定判字幕书种类', () {
    // attach / rematch / transcribe 判「这条字幕书行是正文书的配音还是独立字幕书」只认
    // SrtBook.textBookKey。`book_key` 非空不等于有正文书绑定：独立字幕书的 book_key 指向
    // 由 cue 生成的正文（BUG-4197），往那本正文挂音频会给同一个书架条目再造一个身份。
    final String src = File(
      p.join(repoRoot.path, 'fushi/lib/src/ops/ctl_audiobook_routes.dart'),
    ).readAsStringSync();
    expect(src.contains('textBookKey'), isTrue, reason: '扫描对象找错了');
    expect(
      RegExp(r'\bsrt\w*\.bookKey\b').hasMatch(src),
      isFalse,
      reason: '用 SrtBook.textBookKey 判种类，不看 srt.bookKey',
    );
  });
}
