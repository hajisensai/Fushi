import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart'
    show
        ManagedFileOwner,
        ManagedFileOwnerKind,
        StorageRootId,
        StorageRootTable,
        StoredPath,
        audiobookPersistDirName,
        fnv1a32Hex,
        kAudiobookPersistArea,
        kRestorePointsDirName,
        managedLedgerAreaIds,
        rootRegistry;
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';
import 'package:fushi/src/sync/backup_archive_name.dart'
    show isBackupArchiveName;

import '../helpers/storage_test_owners.dart';

void main() {
  late Directory tempRoot;
  late Directory docs;
  late Directory support;

  /// BUG-1905：app 的**缓存根**（`AppPaths.tempRoot`，iOS 上是 `Library/Caches`）。
  /// 它是新增的第三个扫描根，与上面那个仅仅是本测试沙箱容器的 [tempRoot] 无关，
  /// 必须像 docs/support 一样注入——否则默认实现会打真 path_provider，
  /// 在无 binding 的纯 `test()` 里直接抛。
  late Directory cache;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('storage_usage_test');
    docs = Directory(p.join(tempRoot.path, 'docs'))..createSync();
    support = Directory(p.join(tempRoot.path, 'support'))..createSync();
    cache = Directory(p.join(tempRoot.path, 'cache'))..createSync();
  });

  tearDown(() {
    try {
      tempRoot.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶发句柄延迟释放：留给系统临时目录清理。
    }
  });

  void writeFile(String path, int bytes) {
    final File f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(List<int>.filled(bytes, 0x61));
  }

  StorageUsageService service({
    bool documentsRootIsFushiOwned = true,
    List<Directory> sharedDocumentsRoots = const <Directory>[],
    StorageLedgerView? ledger,
  }) {
    final StorageUsageService svc = StorageUsageService(
      documentsRoot: () async => docs,
      supportRoot: () async => support,
      cacheRoots: () async => <Directory>[cache],
      documentsRootIsFushiOwned: () async => documentsRootIsFushiOwned,
      sharedDocumentsRoots: () async => sharedDocumentsRoots,
    );
    if (ledger != null) svc.attachManagedLedger(() async => ledger);
    return svc;
  }

  /// 受管文件账本的一轮快照（BUG-5818）。
  StorageLedgerView ledgerOf(
    List<StorageLedgerEntry> entries, {
    Future<bool> Function()? onMeasure,
  }) => StorageLedgerView(
    areaIds: managedLedgerAreaIds(),
    entries: entries,
    requestMeasure: onMeasure ?? () async => false,
  );

  StorageLedgerEntry ledgerEntry(
    String path,
    String areaId,
    int? bytes,
    Set<ManagedFileOwner> owners,
  ) => StorageLedgerEntry(
    path: path,
    areaId: areaId,
    isDir: true,
    bytes: bytes,
    owners: owners,
  );

  ManagedFileOwner epub(String key) =>
      (kind: ManagedFileOwnerKind.epubBook, id: key);
  ManagedFileOwner audiobook(String id) =>
      (kind: ManagedFileOwnerKind.audiobook, id: id);
  ManagedFileOwner audiobookHome(String id) =>
      (kind: ManagedFileOwnerKind.audiobookPersistDir, id: id);
  ManagedFileOwner srtBook(String id) =>
      (kind: ManagedFileOwnerKind.srtBook, id: id);
  ManagedFileOwner srtHome(String id) =>
      (kind: ManagedFileOwnerKind.srtBookPersistDir, id: id);

  group('treeBytesSync', () {
    test('递归求和整棵树', () {
      writeFile(p.join(docs.path, 'a', 'x.bin'), 100);
      writeFile(p.join(docs.path, 'a', 'b', 'y.bin'), 50);
      writeFile(p.join(docs.path, 'z.bin'), 7);
      expect(treeBytesSync(docs.path), 157);
    });

    test('不存在的路径返回 0', () {
      expect(treeBytesSync(p.join(docs.path, 'missing')), 0);
    });

    test('单文件路径按文件长度算（随包组件有单文件项）', () {
      final String file = p.join(docs.path, 'ffmpeg.exe');
      writeFile(file, 42);
      expect(treeBytesSync(file), 42);
    });
  });

  test('账本按书键派生的持久目录就是导入原语的真实落盘目录（BUG-5825）', () async {
    // 用真实导入原语落盘（不是自算哈希自验自证）：ensurePersistDir 是唯一的持久目录
    // 创建点，账本登记持久目录用的是它背后的同一个函数（存储页的书明细按账本属主取，
    // 不再自己派生）。
    AudiobookStorage.documentsRootResolver = () async => docs;
    addTearDown(() => AudiobookStorage.documentsRootResolver = null);
    const String persistKey = 'book-key-123';
    final Directory real = await AudiobookStorage.ensurePersistDir(persistKey);
    expect(
      real.path,
      p.join(
        docs.path,
        kAudiobookPersistArea,
        audiobookPersistDirName(persistKey),
      ),
    );
    // 哈希口径回归锚（与 fushi_core stable_hash 金标同源）。
    expect(
      real.path,
      p.join(docs.path, 'audiobooks', fnv1a32Hex(utf8.encode(persistKey))),
    );
  });

  test('库里记着的音频路径：audioRoot 与 audioPaths 两列全取，本机解析不了的不计', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: p.join(Directory.systemTemp.path, 'docs'),
      }),
    );
    addTearDown(rootRegistry.reset);
    final StoredPath audioRoot = StoredPath.inRoot(
      StorageRootId.documents,
      'root',
    );
    final StoredPath inRoot = StoredPath.inRoot(
      StorageRootId.documents,
      'root/1.mp3',
    );
    final StoredPath external = StoredPath.external('/b/2.mp3');
    expect(
      AudiobookStorage.recordedAudioPaths(
        audioRoot: audioRoot,
        audioPaths: <StoredPath>[
          inRoot,
          StoredPath.inSource(999, 'gone.mp3'),
          external,
        ],
      ),
      <String>[
        rootRegistry.resolve(audioRoot),
        rootRegistry.resolve(inRoot),
        '/b/2.mp3',
      ],
    );
    expect(
      AudiobookStorage.recordedAudioPaths(audioRoot: null, audioPaths: null),
      isEmpty,
    );
  });

  group('scanCategories', () {
    test(
      'tutorial receipts are counted once as read-only internal data',
      () async {
        writeFile(p.join(docs.path, 'onboarding_tutorial', 'pending.flag'), 1);
        writeFile(
          p.join(docs.path, 'onboarding_tutorial', 'dismissed.flag'),
          1,
        );
        final List<StorageCategoryUsage> categories = await service()
            .scanWith(
              books: const <StorageBookRef>[],
              dictionaryNames: const <String>[],
            )
            .toList();
        final StorageCategoryUsage internal = categories.singleWhere(
          (StorageCategoryUsage usage) =>
              usage.id == StorageCategoryId.database,
        );
        expect(internal.bytes, 2);
        expect(internal.entries, hasLength(2));
        expect(
          internal.entries.every(
            (StorageEntryUsage entry) => entry.wireKind == 'readOnly',
          ),
          isTrue,
        );
        expect(
          categories.fold<int>(
            0,
            (int sum, StorageCategoryUsage usage) => sum + usage.bytes,
          ),
          2,
        );
      },
    );
    test('复习自动备份（srs_backups）归本地数据类目且只读：裸删 media/ 会毁掉全部备份', () async {
      writeFile(
        p.join(docs.path, 'srs_backups', 'uid-1', 'fushi-review-a.fushisrs'),
        5,
      );
      writeFile(p.join(docs.path, 'srs_backups', 'media', 'a' * 64), 7);
      final List<StorageCategoryUsage> categories = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage internal = categories.singleWhere(
        (StorageCategoryUsage usage) => usage.id == StorageCategoryId.database,
      );
      expect(internal.bytes, 12);
      expect(internal.entries, isNotEmpty);
      expect(
        internal.entries.every(
          (StorageEntryUsage entry) => entry.wireKind == 'readOnly',
        ),
        isTrue,
      );
      // 不进「其它」，也不被重复计入别的类目。
      expect(
        categories.fold<int>(
          0,
          (int sum, StorageCategoryUsage usage) => sum + usage.bytes,
        ),
        12,
      );
    });
    test('书籍类目：总量按目录整树，明细含真实原语落盘的配对音频，按字节降序', () async {
      // 两本书 + 一个孤儿目录（不在 DB 里）。
      final String bookA = p.join(docs.path, 'fushi_books', 'keyA');
      final String bookB = p.join(docs.path, 'fushi_books', 'keyB');
      writeFile(p.join(bookA, 'ch1.html'), 100);
      writeFile(p.join(bookB, 'ch1.html'), 300);
      writeFile(p.join(docs.path, 'fushi_books', 'orphan', 'x.html'), 11);
      // 书 A 的配对音频用**真实导入原语**落盘（键 = bookKey，与
      // AudiobookRepository 删除侧同口径；EpubBooks.uid 从不入哈希——审查 H1）；
      // 书 A 另挂一条字幕书音频（键 = SrtBooks.uid）。
      AudiobookStorage.documentsRootResolver = () async => docs;
      addTearDown(() => AudiobookStorage.documentsRootResolver = null);
      final Directory audioA = await AudiobookStorage.ensurePersistDir('keyA');
      writeFile(p.join(audioA.path, 'audio.mp3'), 500);
      final Directory srtAudioA = await AudiobookStorage.ensurePersistDir(
        'srtbook_1',
      );
      writeFile(p.join(srtAudioA.path, 'audio2.mp3'), 40);

      // 账本（BUG-5818）：解压目录与两个持久目录都是登记过的受管目录，字节已测。
      final List<StorageCategoryUsage> all =
          await service(
                ledger: ledgerOf(<StorageLedgerEntry>[
                  ledgerEntry(bookA, 'epub_books', 100, <ManagedFileOwner>{
                    epub('keyA'),
                  }),
                  ledgerEntry(bookB, 'epub_books', 300, <ManagedFileOwner>{
                    epub('keyB'),
                  }),
                  ledgerEntry(
                    audioA.path,
                    'audiobooks',
                    500,
                    <ManagedFileOwner>{audiobookHome('1')},
                  ),
                  ledgerEntry(
                    srtAudioA.path,
                    'audiobooks',
                    40,
                    <ManagedFileOwner>{srtHome('7')},
                  ),
                ]),
              )
              .scanWith(
                books: <StorageBookRef>[
                  StorageBookRef(
                    id: 'keyA',
                    title: 'A',
                    extractDir: bookA,
                    ledgerOwners: <ManagedFileOwner>{
                      epub('keyA'),
                      audiobook('1'),
                      audiobookHome('1'),
                      srtBook('7'),
                      srtHome('7'),
                    },
                  ),
                  StorageBookRef(
                    id: 'keyB',
                    title: 'B',
                    extractDir: bookB,
                    ledgerOwners: <ManagedFileOwner>{epub('keyB')},
                  ),
                ],
                dictionaryNames: const <String>[],
              )
              .toList();

      final StorageCategoryUsage books = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.books,
      );
      // 100 + 300 + 11（孤儿）+ 500 + 40（audiobooks 整树）。
      expect(books.bytes, 951);
      // BUG-2096：孤儿目录也是一条明细。旧实现只铺 DB 已知的书，孤儿只体现在
      // 「类目总量 − 明细之和」的差里，而页面从不显示那个差。
      expect(books.entries.length, 3);
      // 降序：A = 100 + 500 + 40 = 640 在前，B = 300 次之，孤儿 11（不在账本里，
      // 照旧整树量）最后。
      expect(books.entries[0].id, 'keyA');
      expect(books.entries[0].bytes, 640);
      expect(books.entries[1].id, 'keyB');
      expect(books.entries[1].bytes, 300);
      // label 由 `_childEntriesSync` 用字面 '/' 拼接，跨平台恒定——这里若写
      // p.join，Windows 绿而 CI Linux 红。
      expect(books.entries[2].label, 'fushi_books/orphan');
      expect(books.entries[2].bytes, 11);
      // 只读：裸删会绕过墓碑/引用护栏。
      expect(books.entries[2].wireKind, 'readOnly');
      // 账对得上：明细之和 == 类目总量，页面上再没有解释不了的差额。
      expect(
        books.entries.fold<int>(
          0,
          (int sum, StorageEntryUsage e) => sum + e.bytes,
        ),
        books.bytes,
      );
    });

    test('BUG-5818：账本区域的字节取账本记的（不走盘），没测过的计待测并唤醒对账；账本外的残留照旧量', () async {
      final String bookA = p.join(docs.path, 'fushi_books', 'keyA');
      final String bookC = p.join(docs.path, 'fushi_books', 'keyC');
      writeFile(p.join(bookA, 'ch1.html'), 100);
      writeFile(p.join(bookC, 'ch1.html'), 30);
      writeFile(p.join(docs.path, 'fushi_books', 'orphan', 'x.html'), 11);
      int measureRequests = 0;

      final List<StorageCategoryUsage> all =
          await service(
                ledger: ledgerOf(
                  <StorageLedgerEntry>[
                    // 账本记的字节与盘上不同：以账本为准，证明没有整树走盘。
                    ledgerEntry(bookA, 'epub_books', 999, <ManagedFileOwner>{
                      epub('keyA'),
                    }),
                    ledgerEntry(bookC, 'epub_books', null, <ManagedFileOwner>{
                      epub('keyC'),
                    }),
                  ],
                  onMeasure: () async {
                    measureRequests++;
                    return false;
                  },
                ),
              )
              .scanWith(
                books: <StorageBookRef>[
                  StorageBookRef(
                    id: 'keyA',
                    title: 'A',
                    extractDir: bookA,
                    ledgerOwners: <ManagedFileOwner>{epub('keyA')},
                  ),
                  StorageBookRef(
                    id: 'keyC',
                    title: 'C',
                    extractDir: bookC,
                    ledgerOwners: <ManagedFileOwner>{epub('keyC')},
                  ),
                ],
                dictionaryNames: const <String>[],
              )
              .toList();

      final StorageCategoryUsage books = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.books,
      );
      expect(books.bytes, 999 + 0 + 11);
      expect(books.unmeasured, 1, reason: 'keyC 还没测过');
      expect(measureRequests, 1, reason: '一轮扫描唤醒一次测量');
      expect(
        <String, int>{
          for (final StorageEntryUsage e in books.entries) e.id: e.bytes,
        },
        <String, int>{
          'keyA': 999,
          'keyC': 0,
          p.join(docs.path, 'fushi_books', 'orphan'): 11,
        },
      );
      for (final StorageCategoryUsage u in all) {
        if (u.id != StorageCategoryId.books) expect(u.unmeasured, 0);
      }
    });

    test('measureManagedLedger：转给这一代账本的测量口；没接账本 / 撤掉后返回 false', () async {
      expect(await service().measureManagedLedger(), isFalse);
      int calls = 0;
      final StorageLedgerView view = ledgerOf(
        const <StorageLedgerEntry>[],
        onMeasure: () async {
          calls++;
          return true;
        },
      );
      Future<StorageLedgerView> source() async => view;
      final StorageUsageService svc = service()..attachManagedLedger(source);
      expect(await svc.measureManagedLedger(), isTrue);
      expect(calls, 1);
      svc.detachManagedLedger(source);
      expect(await svc.measureManagedLedger(), isFalse);
      expect(calls, 1);
    });

    test('detachManagedLedger 只撤自己接上的那一代：新一代先接、旧一代后撤，新一代的账本留着', () async {
      int newer = 0;
      Future<StorageLedgerView> older() async =>
          ledgerOf(const <StorageLedgerEntry>[], onMeasure: () async => false);
      Future<StorageLedgerView> current() async => ledgerOf(
        const <StorageLedgerEntry>[],
        onMeasure: () async {
          newer++;
          return true;
        },
      );
      final StorageUsageService svc = service()
        ..attachManagedLedger(older)
        ..attachManagedLedger(current)
        ..detachManagedLedger(older);
      expect(await svc.measureManagedLedger(), isTrue);
      expect(newer, 1, reason: '旧一代后撤不清掉新一代');
      svc.detachManagedLedger(current);
      expect(await svc.measureManagedLedger(), isFalse);
    });

    test('BUG-1893：同步导入的明文音频目录（非哈希）计进明细，且不重复计数', () async {
      // 互联/同步拉来的有声书落 audiobooks/<safeDirName(bookKey)>——**明文**目录，
      // 不是 fnv1a32Hex(key)。旧实现只按哈希反推，这本书的明细恒为 0，几 GB 音频
      // 全掉进「类目总量 − 明细之和」的差额里。
      final String bookA = p.join(docs.path, 'fushi_books', 'keyA');
      writeFile(p.join(bookA, 'ch1.html'), 100);
      final String plainDir = p.join(docs.path, 'audiobooks', 'My Sync Book');
      writeFile(p.join(plainDir, 'a.mp3'), 500);
      writeFile(p.join(plainDir, 'b.mp3'), 200);
      final List<StorageCategoryUsage> all =
          await service(
                ledger: ledgerOf(<StorageLedgerEntry>[
                  ledgerEntry(bookA, 'epub_books', 100, <ManagedFileOwner>{
                    epub('keyA'),
                  }),
                  // 明文目录按 audio_root 登记成目录型受管文件，里面的音频并到它上面。
                  ledgerEntry(plainDir, 'audiobooks', 700, <ManagedFileOwner>{
                    audiobook('1'),
                  }),
                ]),
              )
              .scanWith(
                books: <StorageBookRef>[
                  StorageBookRef(
                    id: 'keyA',
                    title: 'A',
                    extractDir: bookA,
                    ledgerOwners: <ManagedFileOwner>{
                      epub('keyA'),
                      audiobook('1'),
                      audiobookHome('1'),
                    },
                    // DB 真相源：audioRoot（目录）+ audioPathsJson（它下面的文件）。
                    audioPaths: <String>[
                      plainDir,
                      p.join(plainDir, 'a.mp3'),
                      p.join(plainDir, 'b.mp3'),
                    ],
                  ),
                ],
                dictionaryNames: const <String>[],
              )
              .toList();

      final StorageCategoryUsage books = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.books,
      );
      expect(books.bytes, 800);
      // 明细之和 == 类目总量：音频不再只出现在差额里。
      expect(books.entries.single.bytes, 800);
      // 目录与它下面的文件同时喂进来时只留目录（去嵌套），不会 800 变 1500。
      expect(books.entries.single.paths, <String>[bookA, plainDir]);
      expect(books.entries.single.externalPaths, isEmpty);
    });

    test('BUG-1893：哈希目录形态与 DB 路径指向同一目录时只算一次', () async {
      // 本地导入的存量形态：audioPathsJson 里的文件就落在哈希持久目录内。
      AudiobookStorage.documentsRootResolver = () async => docs;
      addTearDown(() => AudiobookStorage.documentsRootResolver = null);
      final Directory persist = await AudiobookStorage.ensurePersistDir('keyA');
      writeFile(p.join(persist.path, 'audio.mp3'), 640);

      final List<StorageCategoryUsage> all =
          await service(
                ledger: ledgerOf(<StorageLedgerEntry>[
                  ledgerEntry(
                    persist.path,
                    'audiobooks',
                    640,
                    <ManagedFileOwner>{audiobook('1'), audiobookHome('1')},
                  ),
                ]),
              )
              .scanWith(
                books: <StorageBookRef>[
                  StorageBookRef(
                    id: 'keyA',
                    title: 'A',
                    extractDir: p.join(docs.path, 'fushi_books', 'keyA'),
                    ledgerOwners: <ManagedFileOwner>{
                      epub('keyA'),
                      audiobook('1'),
                      audiobookHome('1'),
                    },
                    audioPaths: <String>[
                      persist.path,
                      p.join(persist.path, 'audio.mp3'),
                    ],
                  ),
                ],
                dictionaryNames: const <String>[],
              )
              .toList();

      final StorageCategoryUsage books = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.books,
      );
      expect(books.entries.single.bytes, 640);
      expect(books.bytes, 640);
    });

    test('BUG-1893：standalone 字幕书（bookKey 空、无 EPUB 正文）单独出条目', () async {
      // 这类书只有 SrtBooks 行，旧接线按 bookKey 过滤掉 → 存储页永远无行、
      // 也没有删除入口。
      AudiobookStorage.documentsRootResolver = () async => docs;
      addTearDown(() => AudiobookStorage.documentsRootResolver = null);
      final Directory persist = await AudiobookStorage.ensurePersistDir(
        'srt-uid-1',
      );
      writeFile(p.join(persist.path, 'ch1.mp3'), 300);
      writeFile(p.join(persist.path, 'sub.srt'), 20);

      final List<StorageCategoryUsage> all =
          await service(
                ledger: ledgerOf(<StorageLedgerEntry>[
                  ledgerEntry(
                    persist.path,
                    'audiobooks',
                    320,
                    <ManagedFileOwner>{srtHome('3')},
                  ),
                ]),
              )
              .scanWith(
                books: <StorageBookRef>[
                  StorageBookRef(
                    id: 'srt-uid-1',
                    title: 'S',
                    extractDir: '',
                    ledgerOwners: <ManagedFileOwner>{
                      srtBook('3'),
                      srtHome('3'),
                    },
                    standaloneSubtitleBook: true,
                  ),
                ],
                dictionaryNames: const <String>[],
              )
              .toList();

      final StorageCategoryUsage books = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.books,
      );
      final StorageEntryUsage entry = books.entries.single;
      expect(entry.id, 'srt-uid-1');
      expect(entry.wireKind, 'srtBook');
      expect(entry.bytes, 320);
      // extractDir 为空串时不能混进求和路径（Directory('') 是个陷阱）。
      expect(entry.paths, <String>[persist.path]);
    });

    test('BUG-1893：桌面「引用原文件」的外部音频不计体积，但如实报进 externalPaths', () async {
      final String bookA = p.join(docs.path, 'fushi_books', 'keyA');
      writeFile(p.join(bookA, 'ch1.html'), 100);
      // app 目录之外：既不占应用空间，也删不掉。
      final String external = p.join(tempRoot.path, 'external', 'audio.mp3');
      writeFile(external, 900);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: <StorageBookRef>[
              StorageBookRef(
                id: 'keyA',
                title: 'A',
                extractDir: bookA,
                audioPaths: <String>[external],
              ),
            ],
            dictionaryNames: const <String>[],
          )
          .toList();

      final StorageCategoryUsage books = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.books,
      );
      // 类目总量本来就扫不到 app 目录外的文件；明细必须同口径，否则明细之和 >
      // 类目总量，页面自相矛盾。
      expect(books.bytes, 100);
      expect(books.entries.single.bytes, 100);
      expect(books.entries.single.externalPaths, <String>[external]);
      expect(books.entries.single.paths, isNot(contains(external)));
    });

    test('词典类目：明细按词典名对应资源子目录', () async {
      writeFile(
        p.join(docs.path, 'dictionaryResources', 'JMdict', 'blobs.bin'),
        800,
      );
      writeFile(
        p.join(docs.path, 'dictionaryResources', 'Pixiv', 'blobs.bin'),
        200,
      );
      writeFile(
        p.join(docs.path, 'dictionaryImportWorkingDirectory', 'tmp.bin'),
        5,
      );

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>['JMdict', 'Pixiv'],
          )
          .toList();

      final StorageCategoryUsage dicts = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.dictionaries,
      );
      expect(dicts.bytes, 1005);
      expect(dicts.entries.length, 3);
      expect(dicts.entries[0].id, 'JMdict');
      expect(dicts.entries[0].bytes, 800);
      expect(dicts.entries[1].id, 'Pixiv');
      expect(dicts.entries[1].bytes, 200);
      // BUG-2096：DB 只认识 `dictionaryResources/<名>`，导入工作目录的残留同样
      // 占盘，必须自己冒出来。
      expect(
        dicts.entries[2].label,
        'dictionaryImportWorkingDirectory/tmp.bin',
      );
      expect(dicts.entries[2].bytes, 5);
      expect(
        dicts.entries.fold<int>(
          0,
          (int sum, StorageEntryUsage e) => sum + e.bytes,
        ),
        dicts.bytes,
      );
    });

    test('词典改名：明细显示用户改的名字，id 与磁盘目录仍是真名', () async {
      // id 是删除路由主键（词典所有者按它调 DictionaryMaintenanceService.deleteDictionary），也是磁盘
      // 目录名；翻译了会删不掉 / 删错目录。
      final String dir = p.join(docs.path, 'dictionaryResources', 'JMdict');
      writeFile(p.join(dir, 'a.bin'), 10);
      final List<String> deleted = <String>[];
      final List<StorageCategoryUsage> all = await service()
          .scanCategories(
            owners: fakeStorageActions(
              dictionaryNames: const <String>['JMdict'],
              dictionaryDisplayNames: const <String, String>{'JMdict': '我的词典'},
              deleteDictionary: (String name) async {
                deleted.add(name);
                return null;
              },
            ).owners,
          )
          .toList();
      final StorageEntryUsage entry = all
          .singleWhere(
            (StorageCategoryUsage u) => u.id == StorageCategoryId.dictionaries,
          )
          .entries
          .single;
      expect(entry.id, 'JMdict');
      expect(entry.title, '我的词典');
      expect(entry.paths, <String>[dir]);
      expect(entry.wireKind, 'dictionary');
      await deleteStorageEntry(entry);
      expect(deleted, <String>['JMdict']);
    });

    test('BUG-2096：推荐包暂存的整包 zip 出现在词典明细里，而不是只体现为差额', () async {
      // 用户实测：词典类目 11.3 GB，展开只有 583 MB 的词典条目——差的 10.7 GB
      // 是新手引导下载的推荐包（`recommended_pack/` 与 `dictionaryResources/`
      // 同属词典类目），旧实现下既看不见也删不掉。
      writeFile(
        p.join(docs.path, 'dictionaryResources', 'JMdict', 'blobs.bin'),
        600,
      );
      writeFile(
        p.join(docs.path, 'recommended_pack', 'fushi_recommended_pack.zip'),
        9500,
      );

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>['JMdict'],
          )
          .toList();

      final StorageCategoryUsage dicts = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.dictionaries,
      );
      expect(dicts.bytes, 10100);
      final StorageEntryUsage pack = dicts.entries.singleWhere(
        (StorageEntryUsage e) => e.label.contains('recommended_pack'),
      );
      expect(pack.bytes, 9500);
      expect(
        dicts.entries.fold<int>(
          0,
          (int sum, StorageEntryUsage e) => sum + e.bytes,
        ),
        dicts.bytes,
      );
    });

    test('BUG-2096：认领判据按「类目根的直接子项」收敛，不与已知条目重复计数', () async {
      // 书的 extractDir 深于直接子项时（音频落在 `fushi_books/<key>/audio/`），
      // 直接子项 `fushi_books/<key>` 整个已被那本书认领——若按路径全等去重，它会
      // 被当成没人认领而再计一遍，类目总量凭空翻倍。
      final String bookA = p.join(docs.path, 'fushi_books', 'keyA');
      writeFile(p.join(bookA, 'ch1.html'), 100);
      writeFile(p.join(bookA, 'audio', 'a.mp3'), 400);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: <StorageBookRef>[
              StorageBookRef(id: 'keyA', title: 'A', extractDir: bookA),
            ],
            dictionaryNames: const <String>[],
          )
          .toList();

      final StorageCategoryUsage books = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.books,
      );
      expect(books.entries.length, 1);
      expect(books.entries.single.id, 'keyA');
      expect(books.bytes, 500);
    });

    test('database 类目 = support 根整体减去 OCR 模型；ocrModels 单列', () async {
      writeFile(p.join(support.path, 'fushi.sqlite'), 1000);
      writeFile(
        p.join(
          support.path,
          EngineStorageArea.ocrModels.relativePath,
          'manga',
          'a.onnx',
        ),
        300,
      );

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();

      expect(
        all
            .singleWhere(
              (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
            )
            .bytes,
        1000,
      );
      expect(
        all
            .singleWhere(
              (StorageCategoryUsage u) => u.id == StorageCategoryId.ocrModels,
            )
            .bytes,
        300,
      );
    });

    test('字幕生成任务单列一类：任务缓存可删、登记着的产物只读，不再混进 database', () async {
      final String asr = p.join(
        support.path,
        EngineStorageArea.asrJobs.relativePath,
      );
      final String videoJobs = p.join(asr, 'video_subtitles');
      writeFile(p.join(support.path, 'fushi.sqlite'), 1000);
      // 日语任务（state.json 记着媒体路径）与普通话任务（目录名带语言后缀）。
      writeFile(p.join(videoJobs, 'aaa', 'drafts.sliding_mixed.json'), 200);
      File(
        p.join(videoJobs, 'aaa', 'state.json'),
      ).writeAsStringSync('{"videoPath": "/v/ep01.mkv"}');
      writeFile(p.join(videoJobs, 'bbb.zh', 'audio_bbb.zh.wav'), 300);
      File(
        p.join(videoJobs, 'bbb.zh', 'state.json'),
      ).writeAsStringSync('{"videoPath": "/v/ep02.mkv"}');
      // 原盘字幕产物（库行的字幕选择指着）：只读。
      writeFile(p.join(videoJobs, 'disc_out', 'ccc', '00001.ja.srt'), 40);
      // 音乐字幕产物：只读；插件音频副本：可删。
      writeFile(p.join(asr, 'music_subtitles', 'out', 'ddd', 'a.ja.srt'), 50);
      writeFile(p.join(asr, 'music_subtitles', 'plugin_audio', 'x.m4a'), 60);
      // 上游转录任务目录。
      writeFile(p.join(asr, '0f0f', 'transcript.srt'), 70);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage jobs = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.subtitleJobs,
      );
      final StorageCategoryUsage database = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      expect(database.bytes, 1000, reason: 'asr_jobs 不再算进数据库类目');
      final int stateBytes =
          File(p.join(videoJobs, 'aaa', 'state.json')).lengthSync() +
          File(p.join(videoJobs, 'bbb.zh', 'state.json')).lengthSync();
      expect(jobs.bytes, 200 + 300 + 40 + 50 + 60 + 70 + stateBytes);
      final Map<String, String> kinds = <String, String>{
        for (final StorageEntryUsage e in jobs.entries) e.label: e.wireKind,
      };
      expect(kinds, <String, String>{
        'video_subtitles/ep01.mkv': 'derivedFile',
        'video_subtitles/ep02.mkv (zh)': 'derivedFile',
        'video_subtitles/disc_out/00001.ja.srt': 'readOnly',
        'music_subtitles/out/a.ja.srt': 'readOnly',
        'music_subtitles/plugin_audio': 'derivedFile',
        '0f0f': 'derivedFile',
      });
    });

    test('通用类目：明细 = 类目根下直接子项，label 带顶层目录前缀，总量 = 明细之和', () async {
      writeFile(p.join(docs.path, 'videos', 'a.mkv'), 700);
      writeFile(p.join(docs.path, 'remote_videos', 'series', 'ep1.mp4'), 300);
      writeFile(p.join(docs.path, 'mpv_shaders', 'Anime4K_Clamp.glsl'), 12);
      writeFile(p.join(docs.path, 'custom_fonts', 'NotoSerif.ttf'), 55);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();

      final StorageCategoryUsage video = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.videoDownloads,
      );
      // 跨 4 个根（videos / remote_videos / anime_downloads / manual_torrents）
      // 的直接子项合成一张明细，按字节降序。
      expect(video.bytes, 1000);
      expect(
        video.entries.map((StorageEntryUsage e) => e.label).toList(),
        <String>['videos/a.mkv', 'remote_videos/series'],
      );
      expect(video.entries[0].bytes, 700);
      expect(video.entries[1].bytes, 300);
      // 通用条目的 id 是绝对路径（没有域内主键）。
      expect(video.entries[0].id, p.join(docs.path, 'videos', 'a.mkv'));

      final StorageCategoryUsage shaders = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.shaders,
      );
      expect(shaders.entries.single.label, 'mpv_shaders/Anime4K_Clamp.glsl');
      expect(shaders.bytes, 12);

      final StorageCategoryUsage fonts = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.customFonts,
      );
      expect(fonts.entries.single.label, 'custom_fonts/NotoSerif.ttf');
      expect(fonts.bytes, 55);
    });

    test('BUG-5613：没有所有者认领时，封面与着色器的区域子项一律只读（有库行指着 / 混着用户数据）', () async {
      // 封面根下的直接子项：成员封面（video_books.cover_path 指着）、来源账本
      // （手动封面的 CoverOrigin.manual 就记在这里）、合集封面子目录、游戏封面
      // （进备份包）、音乐封面（music_albums.cover_path 指着）、书籍 override 缩略图。
      writeFile(p.join(docs.path, 'video_covers', 'uid1.jpg'), 10);
      writeFile(p.join(docs.path, 'video_covers', 'cover_meta.json'), 10);
      writeFile(p.join(docs.path, 'video_covers', 'collections', 'c1.jpg'), 10);
      writeFile(p.join(docs.path, 'game_covers', '7.png'), 10);
      writeFile(p.join(docs.path, 'music_covers', 'mbid-1.jpg'), 10);
      writeFile(p.join(docs.path, 'thumbnails', '123456'), 10);
      // 着色器：用户自导入的与 Anime4K 混放；Lua 脚本全是用户导入的。
      writeFile(p.join(docs.path, 'mpv_shaders', 'my_own.glsl'), 10);
      writeFile(p.join(docs.path, 'mpv_shaders', 'Anime4K_Clamp.glsl'), 10);
      writeFile(p.join(docs.path, 'mpv_scripts', 'skip.lua'), 10);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();

      for (final StorageCategoryId id in <StorageCategoryId>[
        StorageCategoryId.covers,
        StorageCategoryId.shaders,
      ]) {
        final StorageCategoryUsage usage = all.singleWhere(
          (StorageCategoryUsage u) => u.id == id,
        );
        expect(usage.entries, isNotEmpty, reason: '$id 必须真的扫到明细，否则断言是空转');
        for (final StorageEntryUsage entry in usage.entries) {
          expect(
            entry.wireKind,
            'readOnly',
            reason: '${entry.label} 裸删会丢用户数据或留下悬空引用',
          );
          expect(
            entry.deletability,
            StorageEntryDeletability.no,
            reason: '${entry.label} 裸删会丢用户数据或留下悬空引用',
          );
        }
        // 判据的出处是区域登记：这两个类目下的每个区域都声明成不可逐条删。
        final List<StorageArea> areas = <StorageArea>[
          for (final StorageArea a in kAppStorageAreas.areas)
            if (a.category == id) a,
        ];
        expect(areas, isNotEmpty);
        for (final StorageArea a in areas) {
          expect(
            a.entryDeletability,
            StorageEntryDeletability.no,
            reason: '${a.id} 不许逐条裸删',
          );
        }
      }
      expect(
        all
            .singleWhere(
              (StorageCategoryUsage u) => u.id == StorageCategoryId.covers,
            )
            .entries
            .length,
        6,
      );
    });

    test('database 明细列出 support 根子项，且不含被单列的 OCR 模型目录', () async {
      writeFile(p.join(support.path, 'fushi.sqlite'), 1000);
      writeFile(p.join(support.path, 'local_audio_1.db'), 20);
      writeFile(
        p.join(
          support.path,
          EngineStorageArea.ocrModels.relativePath,
          'manga',
          'a.onnx',
        ),
        300,
      );

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();

      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      expect(db.bytes, 1020);
      expect(
        db.entries.map((StorageEntryUsage e) => e.label).toList(),
        <String>['support/fushi.sqlite', 'support/local_audio_1.db'],
      );

      final StorageCategoryUsage ocr = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.ocrModels,
      );
      expect(ocr.entries.single.label, 'ocr_models/manga');
      expect(ocr.bytes, 300);
    });

    test('更新前还原点目录单列一条带名字的只读条目，计入总量、不混进别的条目', () async {
      writeFile(p.join(support.path, 'fushi.db'), 1000);
      writeFile(
        p.join(
          support.path,
          kRestorePointsDirName,
          '20261125-142530-123-fushi-pre_update',
          'fushi.db',
        ),
        400,
      );
      writeFile(
        p.join(
          support.path,
          kRestorePointsDirName,
          'last_snapshot_status.fushi.json',
        ),
        2,
      );

      final List<StorageCategoryUsage> all = await service()
          .scanWith()
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      final StorageEntryUsage points = db.entries.singleWhere(
        (StorageEntryUsage e) => e.id == RestorePointsStorageOwner.kEntryId,
      );
      expect(points.deletable, isFalse);
      expect(points.wireKind, 'readOnly');
      expect(points.title, t.storage_entry_restore_points_label);
      expect(points.bytes, 402);
      expect(points.paths, <String>[
        p.join(support.path, kRestorePointsDirName),
      ]);
      expect(
        db.entries.where(
          (StorageEntryUsage e) => e.paths.contains(points.paths.single),
        ),
        hasLength(1),
      );
      expect(db.bytes, 1402);
    });

    test('BUG-1870：database 明细把主库快照残留聚成一条可删条目，活库/侧车仍只读单列', () async {
      // 用户机器实测：support 根下几十个 hibiki.db.bak.v16.* / fushi.db.corrupt-bak-*
      // 逐条按原始文件名铺开、没有删除按钮。修复后它们聚成一条 databaseSnapshots。
      writeFile(p.join(support.path, 'fushi.db'), 1000);
      writeFile(p.join(support.path, 'fushi.db-wal'), 100);
      writeFile(p.join(support.path, 'fushi.db-shm'), 10);
      writeFile(p.join(support.path, 'fushi.db.corrupt-bak-1.db'), 7);
      writeFile(p.join(support.path, 'fushi.db.corrupt-bak-1.db-wal'), 5);
      writeFile(p.join(support.path, 'hibiki.db.bak.v16.1780592923530'), 3);
      writeFile(p.join(support.path, 'hibiki.db-wal.bak.v20.1'), 1);
      writeFile(p.join(support.path, 'local_audio_1.db'), 20);
      // BUG-1870 审查：backup_service 的活控制文件同样以主库名开头，但它们不是
      // 副本——被聚进可删条目就是永久丢 LAN 配对/同步基线（必须留在只读明细里）。
      writeFile(p.join(support.path, 'fushi.db.merge-src'), 9);
      writeFile(p.join(support.path, 'fushi.db.merge-preview-src'), 8);
      // 同名子目录不是文件，不进快照集合（按只读目录单列）。
      writeFile(p.join(support.path, 'fushi.db.corrupt-bak-2.db', 'x'), 2);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );

      final StorageEntryUsage snapshots = db.entries.singleWhere(
        (StorageEntryUsage e) => e.wireKind == 'databaseSnapshots',
      );
      expect(snapshots.id, DatabaseSnapshotsOwner.kEntryId);
      expect(snapshots.bytes, 7 + 5 + 3 + 1);
      expect(snapshots.paths.map(p.basename).toSet(), <String>{
        'fushi.db.corrupt-bak-1.db',
        'fushi.db.corrupt-bak-1.db-wal',
        'hibiki.db.bak.v16.1780592923530',
        'hibiki.db-wal.bak.v20.1',
      });
      // 新旧两个库名都命中时 fallback label 并列列出，不再写死 fushi.db。
      expect(snapshots.label, 'support/{fushi.db,hibiki.db}.*');
      // 其余条目全是只读，且活库 + 侧车 + 活控制文件 + 无关文件 + 同名目录
      // 一个不少、一个不多。
      final List<StorageEntryUsage> readOnly = db.entries
          .where((StorageEntryUsage e) => e.wireKind == 'readOnly')
          .toList();
      expect(readOnly.map((StorageEntryUsage e) => e.label).toSet(), <String>{
        'support/fushi.db',
        'support/fushi.db-wal',
        'support/fushi.db-shm',
        'support/local_audio_1.db',
        'support/fushi.db.merge-src',
        'support/fushi.db.merge-preview-src',
        'support/fushi.db.corrupt-bak-2.db',
      });
      // 类目总量 = 全部明细之和（快照没有被算两次、也没有丢）。
      expect(db.bytes, 1000 + 100 + 10 + 7 + 5 + 3 + 1 + 20 + 9 + 8 + 2);
      expect(db.entries.length, readOnly.length + 1);
    });

    test('BUG-1870 审查：待恢复的 pre-restore.bak 有 sidecar 时不进可删条目', () async {
      // 覆盖导入的 device-local replay 没跑完时，sidecar + bak 会被刻意保留，
      // 下次启动 recoverPendingRestore 靠它们补完。此时把 bak 聚进「可删」＝
      // 用户点一下删除就永久丢 LAN 配对/同步基线。
      writeFile(p.join(support.path, 'fushi.db'), 1000);
      writeFile(p.join(support.path, 'fushi.db.sync-preserve.json'), 50);
      writeFile(p.join(support.path, 'fushi.db.pre-restore.bak'), 300);
      writeFile(p.join(support.path, 'fushi.db.corrupt-bak-9.db'), 7);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      final StorageEntryUsage snapshots = db.entries.singleWhere(
        (StorageEntryUsage e) => e.wireKind == 'databaseSnapshots',
      );
      expect(snapshots.paths.map(p.basename).toSet(), <String>{
        'fushi.db.corrupt-bak-9.db',
      });
      // 只命中新库名 ⇒ label 不带并列括号。
      expect(snapshots.label, 'support/fushi.db.*');
      expect(
        db.entries
            .where((StorageEntryUsage e) => e.wireKind == 'readOnly')
            .map((StorageEntryUsage e) => e.label)
            .toSet(),
        containsAll(<String>[
          'support/fushi.db.sync-preserve.json',
          'support/fushi.db.pre-restore.bak',
        ]),
      );
    });

    test('BUG-1870 审查：sidecar 已消失的 pre-restore.bak 是孤儿，可删', () async {
      writeFile(p.join(support.path, 'fushi.db'), 1000);
      writeFile(p.join(support.path, 'fushi.db.pre-restore.bak'), 300);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      final StorageEntryUsage snapshots = db.entries.singleWhere(
        (StorageEntryUsage e) => e.wireKind == 'databaseSnapshots',
      );
      expect(snapshots.paths.map(p.basename).toSet(), <String>{
        'fushi.db.pre-restore.bak',
      });
      expect(snapshots.bytes, 300);
    });

    test('无快照残留时 database 明细不出现空的聚合条目', () async {
      writeFile(p.join(support.path, 'fushi.db'), 1000);
      writeFile(p.join(support.path, 'fushi.db-wal'), 100);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      expect(
        db.entries.map((StorageEntryUsage e) => e.wireKind).toSet(),
        <String>{'readOnly'},
      );
    });

    test('BUG-4991：互联 sync-data 拆成共享 / 复习同步 / 旧版残留 / 其他，总量不少算', () async {
      final String syncData = p.join(
        support.path,
        EngineStorageArea.interconnectSyncData.relativePath,
      );
      final String root = p.join(syncData, 'fushi-data');
      writeFile(p.join(support.path, 'fushi.db'), 1000);
      // 共享命名空间（__x__）。
      writeFile(p.join(root, '__dictionaries__', 'a.bin'), 300);
      writeFile(p.join(root, '__fonts__', 'sub', 'f.ttf'), 20);
      // 复习同步。
      writeFile(p.join(root, 'fushi-srs', 'log', 'b.bin'), 50);
      // 旧版残留：平的书文件夹两个。
      writeFile(p.join(root, '吾輩は猫である', 'book.epub'), 4000);
      writeFile(p.join(root, '吾輩は猫である', 'progress_x.json'), 6);
      writeFile(p.join(root, 'Book B', 'cover_1.jpg'), 700);
      // 其他：带子目录的未知目录、根下散落文件、同步根以外的东西。
      writeFile(p.join(root, 'unknown', 'deep', 'c.bin'), 9);
      writeFile(p.join(root, 'spill.json'), 2);
      writeFile(p.join(syncData, 'manga_ocr_jobs', 'p.png'), 30);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      StorageEntryUsage byId(String id) =>
          db.entries.singleWhere((StorageEntryUsage e) => e.id == id);

      final StorageEntryUsage shared = byId(
        InterconnectSyncDataOwner.kSharedEntryId,
      );
      final StorageEntryUsage srs = byId(InterconnectSyncDataOwner.kSrsEntryId);
      final StorageEntryUsage legacy = byId(
        InterconnectSyncDataOwner.kLegacyEntryId,
      );
      final StorageEntryUsage other = byId(
        InterconnectSyncDataOwner.kOtherEntryId,
      );
      expect(shared.bytes, 320);
      expect(shared.wireKind, 'readOnly');
      expect(srs.bytes, 50);
      expect(srs.wireKind, 'readOnly');
      expect(legacy.bytes, 4706);
      expect(legacy.itemCount, 2);
      expect(legacy.wireKind, 'interconnectLegacyFileBox');
      expect(legacy.paths, <String>[syncData]);
      expect(other.bytes, 41);
      expect(other.wireKind, 'readOnly');

      // 不再整块一行；类目总量 = 主库 + sync-data 整树，一字节不少。
      expect(
        db.entries.where((StorageEntryUsage e) => e.paths.contains(syncData)),
        hasLength(4),
      );
      expect(
        db.entries.map((StorageEntryUsage e) => e.label),
        isNot(contains('support/sync-data')),
      );
      expect(db.bytes, 1000 + 320 + 50 + 4706 + 41);
      expect(
        db.bytes,
        db.entries.fold<int>(
          0,
          (int sum, StorageEntryUsage e) => sum + e.bytes,
        ),
      );

      // 旧版残留不进一键清缓存（走自己的删除原语、逐条确认）。
      expect(legacy.deletability, StorageEntryDeletability.confirm);
    });

    test('BUG-4991：无旧版残留 / 无其他时只出共享与复习同步两条（0 也显示）', () async {
      final String syncData = p.join(
        support.path,
        EngineStorageArea.interconnectSyncData.relativePath,
      );
      Directory(p.join(syncData, 'fushi-data')).createSync(recursive: true);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      expect(db.entries.map((StorageEntryUsage e) => e.id).toSet(), <String>{
        InterconnectSyncDataOwner.kSharedEntryId,
        InterconnectSyncDataOwner.kSrsEntryId,
      });
      expect(db.bytes, 0);
    });

    test('BUG-4991：没有 sync-data 时不出任何互联条目', () async {
      writeFile(p.join(support.path, 'fushi.db'), 10);
      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      final StorageCategoryUsage db = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.database,
      );
      expect(db.entries.map((StorageEntryUsage e) => e.label), <String>[
        'support/fushi.db',
      ]);
    });

    test('每个类目恰好产出一次结果', () async {
      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      expect(
        all.map((StorageCategoryUsage u) => u.id).toSet(),
        StorageCategoryId.values.toSet(),
      );
      expect(all.length, StorageCategoryId.values.length);
    });

    // ── BUG-1905：漏算的两块 ────────────────────────────────────────────
    //
    // 用户 2026-08-28 报 iOS 上 app 内总计 6.9 GB、系统「文稿与数据」13.68 GB。
    // 根因是 scanCategories 只取 documents + support 两个根，而 iOS 的
    // Library/Caches（= AppPaths.tempRoot）与 <沙盒>/tmp 一个都没扫；再加上
    // 「总计 = 各类目之和」这个口径，漏了多少都没人发现得了。

    Future<StorageCategoryUsage> categoryOf(
      StorageCategoryId id, {
      bool documentsRootIsFushiOwned = true,
      List<Directory> sharedDocumentsRoots = const <Directory>[],
    }) async {
      final List<StorageCategoryUsage> all =
          await service(
                documentsRootIsFushiOwned: documentsRootIsFushiOwned,
                sharedDocumentsRoots: sharedDocumentsRoots,
              )
              .scanWith(
                books: const <StorageBookRef>[],
                dictionaryNames: const <String>[],
              )
              .toList();
      return all.firstWhere((StorageCategoryUsage u) => u.id == id);
    }

    test('cache 类目统计缓存根（此前完全没被扫过，BUG-1905）', () async {
      writeFile(p.join(cache.path, 'remote_cover_cache', 'a.jpg'), 4000);
      writeFile(p.join(cache.path, 'hibiki_remote_audiobooks', 'x.zip'), 6000);

      final StorageCategoryUsage usage = await categoryOf(
        StorageCategoryId.cache,
      );

      expect(usage.bytes, 10000);
      expect(
        usage.entries.map((StorageEntryUsage e) => e.bytes).toList(),
        <int>[6000, 4000],
        reason: '明细按字节降序，与其余类目同口径',
      );
    });

    test('本地备份独立聚合且不再重复计入缓存（BUG-1979）', () async {
      writeFile(p.join(cache.path, 'fushi-backup-2026-08-31.fushi.zip'), 9000);
      writeFile(p.join(cache.path, 'hibiki-backup-old.hibiki.zip'), 3000);
      writeFile(p.join(cache.path, 'ordinary-cache.bin'), 700);

      final StorageCategoryUsage backups = await categoryOf(
        StorageCategoryId.backups,
      );
      final StorageCategoryUsage cached = await categoryOf(
        StorageCategoryId.cache,
      );

      expect(backups.bytes, 12000);
      expect(backups.entries, hasLength(1));
      expect(backups.entries.single.wireKind, 'backupArchives');
      expect(backups.entries.single.paths, hasLength(2));
      expect(cached.bytes, 700, reason: '总计必须每个字节只算一次');
      expect(
        cached.entries.any(
          (StorageEntryUsage e) => e.paths.any(
            (String path) => isBackupArchiveName(p.basename(path)),
          ),
        ),
        isFalse,
      );
    });

    test('缓存根整树只列举一次：cache 与 backups 共用同一份 raw', () async {
      writeFile(p.join(cache.path, 'fushi-backup-2026-08-31.fushi.zip'), 9000);
      writeFile(p.join(cache.path, 'ordinary-cache.bin'), 700);
      // 两个类目各起一个 isolate、各把整棵树递归 stat 一遍时，注入的根解析器会被
      // 问两次。iOS 上 `Library/Caches` + 沙盒 `tmp` 是 GB 级大头，那是实打实的
      // 双倍耗时——所以「问了几次根」正是「扫了几遍树」的忠实代理。
      int cacheRootsCalls = 0;
      final StorageUsageService svc = StorageUsageService(
        documentsRoot: () async => docs,
        supportRoot: () async => support,
        cacheRoots: () async {
          cacheRootsCalls++;
          return <Directory>[cache];
        },
        documentsRootIsFushiOwned: () async => true,
      );
      final List<StorageCategoryUsage> all = await svc
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();

      expect(cacheRootsCalls, 1, reason: '两个类目共用一次列举，不得各扫一遍');
      expect(
        all
            .firstWhere(
              (StorageCategoryUsage u) => u.id == StorageCategoryId.backups,
            )
            .bytes,
        9000,
      );
      expect(
        all
            .firstWhere(
              (StorageCategoryUsage u) => u.id == StorageCategoryId.cache,
            )
            .bytes,
        700,
      );
    });

    test('可删明细的可删性来自所属区域：备份 / 缓存可删，封面只读（BUG-5613）', () async {
      writeFile(p.join(cache.path, 'fushi-backup-2026-08-31.fushi.zip'), 9000);
      writeFile(p.join(cache.path, 'ordinary-cache.bin'), 700);
      writeFile(p.join(docs.path, 'video_covers', 'c.jpg'), 100);
      writeFile(p.join(docs.path, 'browser', 'Cookies'), 50);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      StorageEntryUsage only(StorageCategoryId id) =>
          all.firstWhere((StorageCategoryUsage u) => u.id == id).entries.single;

      expect(
        only(StorageCategoryId.backups).deletability,
        StorageEntryDeletability.confirm,
      );
      expect(
        only(StorageCategoryId.cache).deletability,
        StorageEntryDeletability.cacheBulk,
      );
      expect(only(StorageCategoryId.covers).wireKind, 'readOnly');
      expect(
        only(StorageCategoryId.covers).deletability,
        StorageEntryDeletability.no,
      );
      expect(only(StorageCategoryId.web).wireKind, 'derivedFile');
      expect(
        only(StorageCategoryId.web).deletability,
        StorageEntryDeletability.confirm,
      );
    });

    test('备份聚合项的 label 是路径形状身份串，不是写死的英文 UI 文案', () async {
      writeFile(p.join(cache.path, 'fushi-backup-2026-08-31.fushi.zip'), 9000);
      final StorageCategoryUsage backups = await categoryOf(
        StorageCategoryId.backups,
      );
      final String label = backups.entries.single.label;
      expect(label, contains('fushi-backup-2026-08-31.fushi.zip'));
      expect(
        label,
        isNot(contains('backup archives')),
        reason: '显示名由 UI 按 paths.length 翻译；服务层不产出未翻译的英文',
      );
    });

    test('书库根里的记账物（哨兵单文件、覆盖导入暂存目录）归登记的类目、只读，'
        '不进 other、不重复计数', () async {
      // documents 根下的单文件区域：它自己就是唯一的子项。
      writeFile(p.join(docs.path, '.fushi_library_sentinel'), 32);
      writeFile(p.join(docs.path, '.fushi_library_sentinel.tmp'), 5);
      // 覆盖导入崩在半途留下的两棵暂存树（跟着目标的类目）。
      writeFile(
        p.join(docs.path, 'fushi_books.import-old', 'b1', 'a.html'),
        70,
      );
      writeFile(p.join(docs.path, 'custom_fonts.import-tmp', 'f.ttf'), 11);
      writeFile(p.join(support.path, 'srs_media.import-tmp', 'u', 'm.png'), 13);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
          )
          .toList();
      StorageCategoryUsage of(StorageCategoryId id) =>
          all.singleWhere((StorageCategoryUsage u) => u.id == id);
      Map<String, String> kinds(StorageCategoryId id) => <String, String>{
        for (final StorageEntryUsage e in of(id).entries) e.label: e.wireKind,
      };

      expect(kinds(StorageCategoryId.database), <String, String>{
        '.fushi_library_sentinel': 'readOnly',
        '.fushi_library_sentinel.tmp': 'readOnly',
        'support/srs_media.import-tmp': 'readOnly',
      });
      expect(of(StorageCategoryId.database).bytes, 32 + 5 + 13);
      expect(kinds(StorageCategoryId.books), <String, String>{
        'fushi_books.import-old/b1': 'readOnly',
      });
      expect(of(StorageCategoryId.books).bytes, 70);
      expect(kinds(StorageCategoryId.customFonts), <String, String>{
        'custom_fonts.import-tmp/f.ttf': 'readOnly',
      });
      expect(of(StorageCategoryId.other).bytes, 0);
      expect(
        all.fold<int>(0, (int sum, StorageCategoryUsage u) => sum + u.bytes),
        32 + 5 + 70 + 11 + 13,
        reason: '每个字节只算进一个类目',
      );
    });

    test('other 类目收白名单之外的顶层项（video_clips / 日志，BUG-1905）', () async {
      // 白名单内的目录：必须归它自己的类目，绝不能在 other 里被重复计一次。
      writeFile(p.join(docs.path, 'video_covers', 'c.jpg'), 100);
      // 白名单外的既有漏点：剪辑导出与错误日志。
      writeFile(p.join(docs.path, 'video_clips', 'clip.mp4'), 7000);
      writeFile(p.join(docs.path, 'fushi_error_log.txt'), 300);

      final StorageCategoryUsage usage = await categoryOf(
        StorageCategoryId.other,
      );

      expect(usage.bytes, 7300);
      final List<String> labels = usage.entries
          .map((StorageEntryUsage e) => e.label)
          .toList();
      expect(labels.any((String l) => l.contains('video_clips')), isTrue);
      expect(labels.any((String l) => l.contains('fushi_error_log')), isTrue);
      expect(
        labels.any((String l) => l.contains('video_covers')),
        isFalse,
        reason: '白名单内的目录已归属别的类目，出现在 other 就是重复计数',
      );
    });

    test('iOS 平台 Documents（收件箱）在 documents 根之外：其子项全进 other，不受白名单过滤', () async {
      // 拍板台 nLXhu0d7gV：iOS 书库搬到 Library/Fushi/data 后，平台 Documents 里的剪辑导出、
      // 收件箱原件、搬迁失败留下的旧书库项都不在 documents 根里，漏算就是 BUG-1905 回归。
      final Directory platformDocs = Directory(
        p.join(tempRoot.path, 'Documents'),
      )..createSync();
      writeFile(p.join(platformDocs.path, 'video_clips', 'clip.mp4'), 4000);
      writeFile(p.join(platformDocs.path, 'Books', 'novel.epub'), 600);
      // 与白名单同名也照算：共享根不是 documents 根，那里的 `videos` 不归视频类目。
      writeFile(p.join(platformDocs.path, 'videos', 'left.mkv'), 50);
      writeFile(p.join(docs.path, 'video_clips', 'clip2.mp4'), 7);

      final StorageCategoryUsage usage = await categoryOf(
        StorageCategoryId.other,
        sharedDocumentsRoots: <Directory>[platformDocs],
      );

      expect(usage.bytes, 4657);
      final List<String> labels = usage.entries
          .map((StorageEntryUsage e) => e.label)
          .toList();
      expect(labels, contains('Documents/video_clips'));
      expect(labels, contains('Documents/Books'));
      expect(labels, contains('Documents/videos'));
    });

    test('共享根与 documents 根重合时不重复计数', () async {
      writeFile(p.join(docs.path, 'video_clips', 'clip.mp4'), 70);

      final StorageCategoryUsage usage = await categoryOf(
        StorageCategoryId.other,
        sharedDocumentsRoots: <Directory>[docs],
      );

      expect(usage.bytes, 70);
    });

    test('documents 根不是 Fushi 专属容器时 other 恒为 0（不把用户自己的文件算进来）', () async {
      writeFile(p.join(docs.path, '我的简历.docx'), 5000);

      final StorageCategoryUsage usage = await categoryOf(
        StorageCategoryId.other,
        documentsRootIsFushiOwned: false,
      );

      expect(usage.bytes, 0);
      expect(usage.entries, isEmpty);
    });
  });

  group('视频下载类目逐条列出（用户反馈：只有一个总分类、删不了）', () {
    test('库认识的视频逐条成可删明细并按作品分组，其余字节只读铺开且不重复计数', () async {
      final String dir = p.join(docs.path, 'remote_videos', 'anime_sources');
      final String ep2 = p.join(dir, 'ep2.mp4');
      final String ep10 = p.join(dir, 'ep10.mp4');
      final String movie = p.join(docs.path, 'videos', 'movie.mkv');
      writeFile(ep2, 100);
      writeFile(ep10, 50);
      writeFile(p.join(dir, 'ep11.mp4.part'), 30);
      writeFile(movie, 400);
      writeFile(p.join(docs.path, 'remote_videos', 'x.cover.jpg'), 5);
      final String outside = p.join(tempRoot.path, 'elsewhere', 'ext.mkv');
      writeFile(outside, 9999);

      final List<StorageCategoryUsage> all = await service()
          .scanWith(
            books: const <StorageBookRef>[],
            dictionaryNames: const <String>[],
            videos: <StorageVideoRef>[
              StorageVideoRef(
                id: 'u10',
                title: 'Episode 10',
                videoPath: ep10,
                group: 'W',
              ),
              StorageVideoRef(
                id: 'u2',
                title: 'Episode 2',
                videoPath: ep2,
                group: 'W',
              ),
              StorageVideoRef(id: 'm', title: 'Movie', videoPath: movie),
              // 桌面原位引用的外部视频：不是 app 的占用，不列。
              StorageVideoRef(id: 'x', title: 'Ext', videoPath: outside),
              // 网络行：不列。
              const StorageVideoRef(
                id: 'n',
                title: 'Net',
                videoPath: 'https://example.com/a.m3u8',
              ),
            ],
          )
          .toList();
      final StorageCategoryUsage usage = all.singleWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.videoDownloads,
      );

      expect(usage.bytes, 100 + 50 + 30 + 400 + 5);
      // 明细之和 == 类目总量：视频字节不在目录行里再算一遍。
      expect(
        usage.entries.fold<int>(0, (int s, StorageEntryUsage e) => s + e.bytes),
        usage.bytes,
      );
      expect(
        <String>[for (final StorageEntryUsage e in usage.entries) e.id],
        <String>[
          'm',
          'u2',
          'u10',
          dir,
          p.join(docs.path, 'remote_videos', 'x.cover.jpg'),
        ],
      );
      final StorageEntryUsage e2 = usage.entries[1];
      expect(e2.wireKind, 'videoBook');
      expect(e2.group, 'W');
      expect(e2.bytes, 100);
      // anime_sources 目录只剩没人认领的 .part。
      final StorageEntryUsage rest = usage.entries[3];
      expect(rest.wireKind, 'readOnly');
      expect(rest.bytes, 30);
      expect(
        usage.entries.where(
          (StorageEntryUsage e) => e.id == 'x' || e.id == 'n',
        ),
        isEmpty,
      );
    });
  });

  group('resolveStorageClaimPaths 去重去嵌套（storage-scan-ui-freeze）', () {
    List<String> categoryRoots() => <String>[
      p.join(docs.path, 'fushi_books'),
      p.join(docs.path, 'audiobooks'),
    ];

    test('重复与被包住的路径都去掉，保留原序；兄弟目录与同前缀目录不误判', () {
      final String root = p.join(docs.path, 'audiobooks', 'Book');
      final String extract = p.join(docs.path, 'fushi_books', 'keyA');
      final String external = p.join(tempRoot.path, 'external');
      final StorageClaimPaths paths = resolveStorageClaimPaths(
        claim: StorageClaim(
          id: 'keyA',
          label: 'A',
          owner: const StorageFilesOwner(),
          paths: <String>[extract],
          referencedPaths: <String>[
            p.join(root, 'disc1', '01.mp3'),
            root,
            // 同一目录的另一种写法（尾随分隔符 / `.` 段）只算一次。
            '$root${p.separator}',
            p.join(root, '.', 'disc2', '02.mp3'),
            // 「Book2」与「Book」同前缀但不是父子，不能被吞。
            p.join(docs.path, 'audiobooks', 'Book2', '01.mp3'),
            p.join(external, 'a.mp3'),
            p.join(external, 'a.mp3'),
            external,
          ],
        ),
        managedRoots: categoryRoots(),
      );

      expect(paths.counted, <String>[
        extract,
        root,
        p.join(docs.path, 'audiobooks', 'Book2', '01.mp3'),
      ]);
      expect(paths.external, <String>[external]);
    });

    test('逐文件音频清单上千条也是近线性：不能在 UI isolate 上做 O(n²) 次 canonicalize', () {
      // 用户真机：有声书 `audioPathsJson` 逐文件登记，几千条路径在 UI isolate 上
      // 两两 canonicalize，开存储页整窗冻结 7～10 秒。旧实现 6000 条要数分钟。
      final String root = p.join(docs.path, 'audiobooks', 'Long');
      final List<String> files = <String>[
        for (int i = 0; i < 3000; i++)
          p.join(root, 'track${i.toString().padLeft(4, '0')}.mp3'),
      ];
      final List<String> siblings = <String>[
        for (int i = 0; i < 3000; i++)
          p.join(docs.path, 'audiobooks', 'Other', 'part$i.mp3'),
      ];
      final Stopwatch sw = Stopwatch()..start();
      final StorageClaimPaths paths = resolveStorageClaimPaths(
        claim: StorageClaim(
          id: 'long',
          label: 'Long',
          owner: const StorageFilesOwner(),
          referencedPaths: <String>[...files, root, ...siblings],
        ),
        managedRoots: categoryRoots(),
      );
      sw.stop();

      expect(paths.counted, <String>[root, ...siblings]);
      expect(paths.external, isEmpty);
      expect(
        sw.elapsed,
        lessThan(const Duration(seconds: 3)),
        reason: '6000 条路径去嵌套耗时 ${sw.elapsedMilliseconds} ms',
      );
    });
  });

  group('formatStorageBytes', () {
    test('分档口径', () {
      expect(formatStorageBytes(0), '0 B');
      expect(formatStorageBytes(1023), '1023 B');
      expect(formatStorageBytes(1024), '1.0 KB');
      expect(formatStorageBytes(5 * 1024 * 1024), '5.0 MB');
      expect(formatStorageBytes((2.5 * 1024 * 1024 * 1024).round()), '2.5 GB');
      expect(formatStorageBytes(200 * 1024 * 1024), '200 MB');
    });
  });

  group('resolveStorageCacheRoots（反馈 UjgERnk4jd：macOS 共享 Caches）', () {
    test('桌面（macOS 例）只扫本 app 专属缓存目录，从不碰共享临时根', () async {
      // 未沙盒 macOS：临时根 = 全用户共享的 ~/Library/Caches，
      // 专属缓存 = ~/Library/Caches/<bundle id>。
      final Directory sharedCaches = Directory(p.join(tempRoot.path, 'Caches'))
        ..createSync();
      final Directory owned = Directory(
        p.join(sharedCaches.path, 'app.fushi.reader'),
      )..createSync();
      writeFile(p.join(sharedCaches.path, 'com.spotify.client', 'x.bin'), 9000);
      writeFile(p.join(sharedCaches.path, 'Google', 'Chrome', 'y.bin'), 7000);
      writeFile(p.join(owned.path, 'remote_cover_cache', 'a.jpg'), 300);
      int tempCalls = 0;
      final Directory scratch = Directory(p.join(tempRoot.path, 'scratch'))
        ..createSync();
      writeFile(p.join(scratch.path, 'fushi_word_audio', 'w.mp3'), 20);

      final List<Directory> roots = await resolveStorageCacheRoots(
        platform: StorageCacheRootPlatform.desktop,
        tempRoot: () async {
          tempCalls++;
          return sharedCaches;
        },
        scratchRoot: () => scratch,
        appCacheRoot: () async => owned,
      );

      // 专属缓存目录 + 专属临时根（D5）；共享的临时根不解析。
      expect(roots.map((Directory d) => d.path), <String>[
        owned.path,
        scratch.path,
      ]);
      expect(tempCalls, 0);

      // 端到端：按这组根扫出来的「缓存」类目里没有别的 app 的目录，
      // 也就没有能删到它们的派生文件条目。
      final List<StorageCategoryUsage> all =
          await StorageUsageService(
                documentsRoot: () async => docs,
                supportRoot: () async => support,
                cacheRoots: () async => roots,
                documentsRootIsFushiOwned: () async => true,
              )
              .scanWith(
                books: const <StorageBookRef>[],
                dictionaryNames: const <String>[],
              )
              .toList();
      final StorageCategoryUsage cached = all.firstWhere(
        (StorageCategoryUsage u) => u.id == StorageCategoryId.cache,
      );
      expect(cached.bytes, 320);
      for (final StorageEntryUsage entry in cached.entries) {
        for (final String path in entry.paths) {
          expect(
            p.isWithin(owned.path, path) || p.isWithin(scratch.path, path),
            isTrue,
            reason: path,
          );
        }
      }
    });

    test('Windows / Linux：应用缓存目录与专属临时根都整根统计，共享临时目录不碰', () async {
      // Windows：`%LOCALAPPDATA%\Fushi\Fushi`（崩溃转储在它的兄弟目录
      // `%LOCALAPPDATA%\Fushi\crashdumps`）；Linux：`~/.cache/app.fushi.reader`。
      final Directory local = Directory(p.join(tempRoot.path, 'LocalAppData'));
      final Directory appCache = Directory(
        p.join(local.path, 'Fushi', 'Fushi'),
      );
      writeFile(p.join(local.path, 'Fushi', 'crashdumps', 'a.dmp'), 5000);
      writeFile(p.join(appCache.path, 'fushidicts', 'f.bin'), 70);
      final Directory scratch = Directory(p.join(tempRoot.path, 'scratch'));
      writeFile(p.join(scratch.path, 'fushi_word_audio', 'w.mp3'), 20);
      final List<Directory> roots = await resolveStorageCacheRoots(
        platform: StorageCacheRootPlatform.desktop,
        tempRoot: () async => fail('不该解析临时根'),
        scratchRoot: () => scratch,
        appCacheRoot: () async => appCache,
      );
      expect(roots.map((Directory d) => d.path), <String>[
        appCache.path,
        scratch.path,
      ]);
      final List<StorageCategoryUsage> all =
          await StorageUsageService(
                documentsRoot: () async => docs,
                supportRoot: () async => support,
                cacheRoots: () async => roots,
                documentsRootIsFushiOwned: () async => true,
              )
              .scanWith(
                books: const <StorageBookRef>[],
                dictionaryNames: const <String>[],
              )
              .toList();
      expect(
        all
            .firstWhere(
              (StorageCategoryUsage u) => u.id == StorageCategoryId.cache,
            )
            .bytes,
        90,
        reason: '崩溃转储不在应用缓存根下，不算',
      );
    });

    test('两个根互相嵌套直接抛（外层会把内层当成可一键清掉的散件）', () async {
      // Linux 上专属临时根曾放在 `~/.cache/fushi/scratch`：path_provider_linux 在
      // `~/.cache/<application id>` 不存在时退回已存在的 `~/.cache/fushi`，应用缓存根
      // 就成了专属临时根的父目录。
      final Directory appCache = Directory(p.join(tempRoot.path, 'fushi'));
      await expectLater(
        resolveStorageCacheRoots(
          platform: StorageCacheRootPlatform.desktop,
          tempRoot: () async => fail('不该解析临时根'),
          scratchRoot: () => Directory(p.join(appCache.path, 'scratch')),
          appCacheRoot: () async => appCache,
        ),
        throwsStateError,
      );
    });

    test('iOS / Android 沙盒：临时根 + 专属临时根，相同则去重', () async {
      final Directory caches = Directory(p.join(tempRoot.path, 'Library'));
      final Directory tmp = Directory(p.join(tempRoot.path, 'tmp'));
      final List<Directory> both = await resolveStorageCacheRoots(
        platform: StorageCacheRootPlatform.sandboxedMobile,
        tempRoot: () async => caches,
        scratchRoot: () => tmp,
        appCacheRoot: () async => fail('沙盒平台不需要专属缓存根'),
      );
      expect(both.map((Directory d) => d.path), <String>[
        caches.path,
        tmp.path,
      ]);

      final List<Directory> same = await resolveStorageCacheRoots(
        platform: StorageCacheRootPlatform.sandboxedMobile,
        tempRoot: () async => caches,
        scratchRoot: () => Directory(caches.path),
        appCacheRoot: () async => fail('沙盒平台不需要专属缓存根'),
      );
      expect(same.map((Directory d) => d.path), <String>[caches.path]);
    });
  });
}
