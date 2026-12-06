import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_subtitle_ref/fushi_subtitle_ref.dart';
import 'package:sqlite3/sqlite3.dart' show Database;
import 'package:test/test.dart';

/// 第 3 批 D2-core：引擎根注册表——运行期把逻辑路径解析成本机路径的唯一入口。
void main() {
  tearDown(rootRegistry.reset);

  test('没登记根就解析是编程错误：直接抛 InvariantError', () {
    expect(
      () => rootRegistry.resolve(StoredPath.external('/x')),
      throwsA(isA<InvariantError>()),
    );
  });

  test('登记根后 toStored / resolve 往返；空值换成 null', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final StoredPath stored = rootRegistry.toStored('/d/a/b.jpg');
    expect(stored, StoredPath.inRoot(StorageRootId.documents, 'a/b.jpg'));
    expect(rootRegistry.resolve(stored), '/d/a/b.jpg');
    expect(rootRegistry.toStoredNullable(''), isNull);
    expect(rootRegistry.resolveNullable(null), isNull);
  });

  test('测试开库默认按生产宿主绑定库里定义的根，用例不另调绑定；关库时清掉', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'anime',
        mediaKind: 'video',
        transport: const Value<String>('local'),
        rootPath: '/mnt/anime',
        createdAt: 1,
      ),
    );
    // 写口与 insertMediaSource 收编已有路径用同一张根表（生产上宿主开库后绑定）。
    expect(
      rootRegistry.toStored('/mnt/anime/s1/e1.mkv'),
      StoredPath.inSource(id, 's1/e1.mkv'),
    );
    await db.close();
    expect(
      rootRegistry.toStored('/mnt/anime/s1/e1.mkv'),
      StoredPath.external('/mnt/anime/s1/e1.mkv'),
      reason: '测试库关掉后它定义的根不漏到后面的用例',
    );
  });

  test('表变化驱动的重读跑在写库方的 Zone：与构造库、开库（绑定）的 Zone 无关', () async {
    // widget 测试的形态：库在一个 Zone 构造、在另一个 Zone 开（beforeOpen 里绑根），之后由
    // 用例自己的 Zone 写库；构造 / 开库的 Zone 事后不再推进（用例的 FakeAsync 结束、或
    // `runAsync` 外的真事件循环在假时钟里轮不到）。重读若钉在其中任何一个，表变化永远跟不上、
    // 关库永远等不完。
    bool openerStalled = false;
    Zone stallable(bool Function() stalled) => Zone.current.fork(
      specification: ZoneSpecification(
        scheduleMicrotask:
            (Zone self, ZoneDelegate parent, Zone zone, void Function() f) {
              if (!stalled()) parent.scheduleMicrotask(zone, f);
            },
      ),
    );
    final Zone constructor = stallable(() => true);
    final Zone opener = stallable(() => openerStalled);
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final FushiDatabase db = constructor.run(
      () => FushiDatabase.forTesting(NativeDatabase.memory()),
    );
    final StoredPath inSource = StoredPath.inSource(1, 'ep1.mkv');
    expect(await opener.run(() => db.select(db.mediaSources).get()), isEmpty);
    openerStalled = true;
    expect(rootRegistry.tryResolve(inSource), isNull);

    // 经 drift 直接对表写（不走会同步刷新的写入口），只有绑定的表更新订阅能跟上。
    await db
        .into(db.mediaSources)
        .insert(
          MediaSourcesCompanion.insert(
            id: const Value<int>(1),
            label: 'src1',
            mediaKind: 'video',
            transport: const Value<String>('local'),
            rootPath: '/mnt/anime',
            createdAt: 1,
          ),
        );
    await expectLater(
      Stream<String?>.periodic(
        const Duration(milliseconds: 10),
        (_) => rootRegistry.tryResolve(inSource),
      ).firstWhere((String? v) => v != null),
      completion('/mnt/anime/ep1.mkv'),
    );
    await db.close().timeout(const Duration(seconds: 10));
    expect(rootRegistry.tryResolve(inSource), isNull, reason: '测试库关掉后它定义的根清掉');
  });

  test('偏好底表整体替换后紧接着关库：快照驱动的重读随关库收尾，不冒未捕获错误（BUG-5848）', () async {
    // 快照替换（切 Profile / 设置导入 / 跨进程水位）触发的重读与关库竞争：重读必须是这条
    // 连接登记的后台工作，关库封口后等它退出或打断它；漏登记时它会在已封口的连接上被拒，
    // 以未捕获的 DatabaseWorkCancelledException 冒出。
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final List<Object> uncaught = <Object>[];
    final Completer<void> done = Completer<void>();
    runZonedGuarded(
      () async {
        for (final PrefsSnapshotCause cause in <PrefsSnapshotCause>[
          PrefsSnapshotCause.profileSwitch,
          PrefsSnapshotCause.settingsImport,
          PrefsSnapshotCause.crossProcess,
        ]) {
          final FushiDatabase db = FushiDatabase.forTesting(
            NativeDatabase.memory(),
          );
          await db.insertMediaSource(
            MediaSourcesCompanion.insert(
              label: 'anime',
              mediaKind: 'video',
              transport: const Value<String>('local'),
              rootPath: '/mnt/anime',
              createdAt: 1,
            ),
          );
          await db.prefsCore.load();
          await db.prefsCore.reload(cause);
          await db.close().timeout(const Duration(seconds: 10));
        }
        // 让被打断的重读（若漏登记）有机会把错误冒到本 Zone。
        await Future<void>.delayed(const Duration(milliseconds: 50));
        done.complete();
      },
      (Object error, StackTrace _) {
        uncaught.add(error);
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future;
    expect(uncaught, isEmpty);
    expect(
      rootRegistry.toStored('/mnt/anime/e1.mkv'),
      StoredPath.external('/mnt/anime/e1.mkv'),
      reason: '关掉的库定义的根不留在注册表里',
    );
  });

  test('本连接事务里绕过写入口直接增来源：事务返回时注册表已是新的（写库方自己重读，不另起脱钩的重读）', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.select(db.mediaSources).get(), isEmpty);
    final StoredPath inSource = StoredPath.inSource(1, 'ep1.mkv');
    await db.transaction(
      () => db
          .into(db.mediaSources)
          .insert(
            MediaSourcesCompanion.insert(
              id: const Value<int>(1),
              label: 'src1',
              mediaKind: 'video',
              transport: const Value<String>('local'),
              rootPath: '/mnt/anime',
              createdAt: 1,
            ),
          ),
    );
    expect(rootRegistry.tryResolve(inSource), '/mnt/anime/ep1.mkv');
  });

  test('来源根跟着 media_sources 变化（直接对表写的兜底：tableUpdates 流）', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final DatabaseRootsBinding binding = await bindDatabaseDefinedRoots(db);
    addTearDown(binding.cancel);
    final StoredPath inSource = StoredPath.inSource(1, 'ep1.mkv');
    expect(rootRegistry.tryResolve(inSource), isNull);

    // 经 drift 写入（原生 SQL 不通知 watch），与生产的来源写入口同一条路。
    for (final (int id, String transport, String root)
        in <(int, String, String)>[
          (1, 'local', '/mnt/anime'),
          (2, 'sftp', 'sftp://h/x'),
        ]) {
      await db
          .into(db.mediaSources)
          .insert(
            MediaSourcesCompanion.insert(
              id: Value<int>(id),
              label: 'src$id',
              mediaKind: 'video',
              transport: Value<String>(transport),
              rootPath: root,
              createdAt: 1,
            ),
          );
    }
    await expectLater(
      Stream<String?>.periodic(
        const Duration(milliseconds: 10),
        (_) => rootRegistry.tryResolve(inSource),
      ).firstWhere((String? v) => v != null),
      completion('/mnt/anime/ep1.mkv'),
    );
    expect(rootRegistry.tryResolve(StoredPath.inSource(2, 'x')), isNull);
    expect(
      rootRegistry.toStored('/mnt/anime/s2/e.mkv'),
      StoredPath.inSource(1, 's2/e.mkv'),
    );
  });

  test('下载根跟着 download_save_root 偏好变化；偏好本身按不含 downloads 的根表换算', () async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: '/d',
        StorageRootId.downloads: '/d/anime_downloads/content',
      }),
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final DatabaseRootsBinding binding = await bindDatabaseDefinedRoots(db);
    addTearDown(binding.cancel);
    final StoredPath episode = StoredPath.inRoot(
      StorageRootId.downloads,
      'manga/show/ep1.cbz',
    );
    // 没设偏好：宿主给的默认下载根（比 documents 长，最长前缀优先）。
    expect(
      rootRegistry.resolve(episode),
      '/d/anime_downloads/content/manga/show/ep1.cbz',
    );
    expect(
      rootRegistry.toStored('/d/anime_downloads/content/manga/show/ep1.cbz'),
      episode,
    );

    await db
        .into(db.preferences)
        .insert(
          PreferencesCompanion.insert(
            key: kDownloadSaveRootPrefKey,
            value: PrefCodec.encode('fushi-ext:/mnt/sd/dl'),
          ),
        );
    await expectLater(
      Stream<String?>.periodic(
        const Duration(milliseconds: 10),
        (_) => rootRegistry.tryResolve(episode),
      ).firstWhere(
        (String? v) => v != '/d/anime_downloads/content/manga/show/ep1.cbz',
      ),
      completion('/mnt/sd/dl/manga/show/ep1.cbz'),
    );
    expect(
      rootRegistry.toStored('/mnt/sd/dl/music/a.flac'),
      StoredPath.inRoot(StorageRootId.downloads, 'music/a.flac'),
    );
  });

  test('同一处的别名写法（Android 两种包路径）运行期与迁移同样归一', () {
    rootRegistry.registerRoots(
      StorageRootTable(
        <StorageRootId, String>{
          StorageRootId.documents: '/data/user/0/app.fushi.reader/app_flutter',
        },
        pathAliases: const <PathPrefixAlias>[
          PathPrefixAlias(
            '/data/data/app.fushi.reader',
            '/data/user/0/app.fushi.reader',
          ),
        ],
      ),
    );
    expect(
      rootRegistry.toStored('/data/data/app.fushi.reader/app_flutter/b/x.epub'),
      StoredPath.inRoot(StorageRootId.documents, 'b/x.epub'),
    );
  });

  test('写入边界解不开的值抛 UnstorablePathValueException，不把未换算的值写进库', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    const PathValueShape list = JsonPathShape(JsonListOf(JsonPathString()));
    expect(
      storePathValue(list, '["/d/a.ttf"]'),
      '["fushi-root://documents/a.ttf"]',
    );
    expect(
      () => storePathValue(list, 'not json'),
      throwsA(isA<UnstorablePathValueException>()),
    );
    expect(
      () => storePrefPathValue(list, 's:not json'),
      throwsA(isA<UnstorablePathValueException>()),
    );
  });

  test('读出边界解不开的值不静默：整值坏读成「没有」、坏元素单独降级、偏好原值交回，都计数', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    PathValueReadDiagnostics.reset();
    const PathValueShape list = JsonPathShape(JsonListOf(JsonPathString()));
    expect(const StoredPathListConverter().fromSql('not json'), isNull);
    final List<StoredPathElement>? partial = const StoredPathListConverter()
        .fromSql('["/d/not-a-stored-form","fushi-root://documents/a.ttf"]');
    expect(partial, <StoredPathElement>[
      const UnreadablePathElement('/d/not-a-stored-form'),
      StoredPath.inRoot(StorageRootId.documents, 'a.ttf'),
    ], reason: '元素不是库内形态：只这一个元素读不出，不猜、不坏整值');
    expect(
      rootRegistry.tryResolveElement(partial!.first),
      isNull,
      reason: '读不出的元素不指向任何文件（没有回退文本）',
    );
    expect(storedPathNamingText(partial.first), '');
    expect(resolvePrefPathValue(list, 's:{'), 's:{');
    expect(PathValueReadDiagnostics.undecodable, 3);
    expect(
      const StoredPathListConverter().fromSql(
        '["fushi-root://documents/a.ttf"]',
      ),
      <StoredPathElement>[StoredPath.inRoot(StorageRootId.documents, 'a.ttf')],
    );
    expect(PathValueReadDiagnostics.undecodable, 3);
  });

  test('坏元素按元素降级：空串 / 非字符串元素、坏条目、坏封面读出再写回逐字不变', () {
    rootRegistry.registerRoots(StorageRootTable.none);
    PathValueReadDiagnostics.reset();
    const String list =
        '["fushi-src://999/a.mp3","",5,null,"fushi-root://documents/b.mp3"]';
    final List<StoredPathElement> paths = const StoredPathListConverter()
        .fromSql(list)!;
    expect(paths, hasLength(5), reason: '下标不变（cue 的文件下标按它排）');
    expect(paths[1], const UnreadablePathElement(''));
    expect(paths[2], const UnreadablePathElement(5));
    expect(paths[3], const UnreadablePathElement(null));
    expect(const StoredPathListConverter().toSql(paths), list);
    // 经模型改别的元素再写回：坏元素仍是库里的原文。
    final List<StoredPathElement> edited = <StoredPathElement>[
      ...paths.take(4),
      StoredPath.inRoot(StorageRootId.documents, 'c.mp3'),
    ];
    expect(
      const StoredPathListConverter().toSql(edited),
      '["fushi-src://999/a.mp3","",5,null,"fushi-root://documents/c.mp3"]',
    );

    const String playlist =
        '[{"title":"E1","path":"","positionMs":3},"junk",'
        '{"title":"E3"},{"path":"fushi-src://999/e4.mkv","extra":true}]';
    final List<StoredPlaylistEntry> entries = const StoredPlaylistConverter()
        .fromSql(playlist)!;
    expect(entries, hasLength(4), reason: '坏一集不坏整列，集号不变');
    expect(entries.map((StoredPlaylistEntry e) => e.title), <String>[
      'E1',
      '',
      'E3',
      '',
    ]);
    expect(entries[0].path, const UnreadablePathElement(''));
    expect(entries[2].path, const UnreadablePathElement(null));
    expect(entries[3].path, StoredPath.inSource(999, 'e4.mkv'));
    expect(const StoredPlaylistConverter().toSql(entries), playlist);

    const String snapshot = '{"title":"t","imageUrl":"not a stored form"}';
    final MediaOpenSnapshot read = const MediaOpenSnapshotConverter().fromSql(
      snapshot,
    );
    expect(read.fields, <String, Object?>{'title': 't'});
    expect(read.image, const UnreadablePathElement('not a stored form'));
    expect(localImageUrlOf(read.image!), isNull);
    expect(const MediaOpenSnapshotConverter().toSql(read), snapshot);
    expect(
      const MediaOpenSnapshotConverter().toSql(
        const MediaOpenSnapshotConverter().fromSql('{"imageUrl":""}'),
      ),
      '{"imageUrl":""}',
    );
    // 空串、null 元素与坏文本都计数（快照里的空封面不算坏值）；没有一处整值作废。
    expect(PathValueReadDiagnostics.undecodable, 7);

    // 空快照：列默认值是 `{}`，库里的空串与它等价（读成空快照，写回 `{}`）。
    expect(
      const MediaOpenSnapshotConverter().fromSql(''),
      MediaOpenSnapshot.empty,
    );
    expect(
      const MediaOpenSnapshotConverter().toSql(
        const MediaOpenSnapshotConverter().fromSql('{}'),
      ),
      '{}',
    );

    // 读不出的元素不是 StoredPath：单值路径列、按值比较、以 StoredPath 为键的 API 在类型上
    // 就收不到它（编译期），取路径必须先解包。
    const StoredPathElement bad = UnreadablePathElement('');
    expect(bad, isNot(isA<StoredPath>()));
    expect(bad.readable, isNull);
    expect(entries[3].path.readable, StoredPath.inSource(999, 'e4.mkv'));
  });

  test('字幕来源的本地文件读不出时仍是「有来源」：原文原样写回，不读成无偏好', () {
    rootRegistry.registerRoots(StorageRootTable.none);
    PathValueReadDiagnostics.reset();
    for (final String raw in <String>[
      'fushi-root://no-such-root/a.srt',
      'fushi-src://0/a.srt',
      '/not/a/stored/form.srt',
    ]) {
      final StoredSubtitleSource? read = const StoredSubtitleSourceConverter()
          .fromSql(raw);
      expect(read, StoredSubtitleFile(UnreadablePathElement(raw)), reason: raw);
      expect(const StoredSubtitleSourceConverter().toSql(read), raw);
      expect(localSubtitleSourceText(read), isNull, reason: '本机给不出文本');
      expect(localSubtitleFileOf(read), isNull);
    }
    expect(PathValueReadDiagnostics.undecodable, 3);
    expect(const StoredSubtitleSourceConverter().fromSql(null), isNull);
    expect(const StoredSubtitleSourceConverter().fromSql(''), isNull);
  });

  test('类型化模型读出不解析元素：本机解析不了的元素原样留在模型里，解析交给根注册表', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    final List<StoredPathElement>? paths = const StoredPathListConverter()
        .fromSql('["fushi-src://999/a.mp3","fushi-root://documents/b.mp3"]');
    expect(paths, <StoredPathElement>[
      StoredPath.inSource(999, 'a.mp3'),
      StoredPath.inRoot(StorageRootId.documents, 'b.mp3'),
    ]);
    expect(
      rootRegistry.tryResolveElement(paths!.first),
      isNull,
      reason: '没有回退文本',
    );
    expect(rootRegistry.localPathOrEmpty(paths.first), '');
    expect(rootRegistry.resolve(paths.last.readable!), '/d/b.mp3');
    expect(
      localSubtitleSourceText(StoredSubtitleSource.file(paths.first.readable!)),
      isNull,
    );
    expect(localSubtitleSourceText(StoredSubtitleSource.off), 'off:');
    expect(
      storedSubtitleSourceOf('embedded:2'),
      StoredSubtitleSource.embedded(2),
    );
    expect(
      storedSubtitleSourceOf('/d/s.ass'),
      StoredSubtitleSource.file(
        StoredPath.inRoot(StorageRootId.documents, 's.ass'),
      ),
    );
  });

  test('字幕来源的非路径态（含 host 外挂 hostsidecar:）经唯一编码解释，换根 / 判根不碰（BUG-5861）', () {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/d'}),
    );
    const SubtitleTrackRef hostSidecar = SubtitleTrackHostSidecar('a.ja.srt');
    for (final String raw in <String>[
      'off:',
      'embedded:3',
      'hostsidecar:a.ja.srt',
      'embedded:abc',
      'off:x',
    ]) {
      final StoredSubtitleSource? read = const StoredSubtitleSourceConverter()
          .fromSql(raw);
      expect(read, StoredSubtitleNonPath(SubtitleTrackRef.parse(raw)!));
      expect(const StoredSubtitleSourceConverter().toSql(read), raw);
      expect(localSubtitleSourceText(read), raw);
      expect(localSubtitleFileOf(read), isNull);
      // 换根改写（库内形态之间）与写入边界（本机路径 → 库内形态）都原样放过非路径态。
      final MappingStoredPathElements remap = MappingStoredPathElements(
        (StoredPath p) => StoredPath.inRoot(StorageRootId.documents, 'x'),
      );
      expect(kSubtitleSourceShape.rewrite(raw, remap), raw);
      final StoringPathElements store = StoringPathElements(
        (String v) => fail('非路径态不该判根：$v'),
      );
      expect(kSubtitleSourceShape.rewrite(raw, store), raw);
    }
    expect(
      storedSubtitleSourceOf('hostsidecar:a.ja.srt'),
      const StoredSubtitleNonPath(hostSidecar),
    );
    expect(
      localSubtitleTrackOf(const StoredSubtitleNonPath(hostSidecar)),
      hostSidecar,
    );
    expect(
      kSubtitleSourceShape.rewrite(
        '/d/s.ass',
        StoringPathElements(rootRegistry.toStored),
      ),
      'fushi-root://documents/s.ass',
    );
  });

  group('写入口返回时注册表已是新的', () {
    late FushiDatabase db;
    late DatabaseRootsBinding binding;

    setUp(() async {
      rootRegistry.registerRoots(
        StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: '/d',
          StorageRootId.downloads: '/d/dl',
        }),
      );
      // 与生产连接同样开外键：删来源后保留条目靠 FK `ON DELETE SET NULL` 清空 source_id。
      db = FushiDatabase.forTesting(
        NativeDatabase.memory(
          setup: (Database raw) => raw.execute('PRAGMA foreign_keys = ON'),
        ),
      );
      binding = await bindDatabaseDefinedRoots(db);
    });

    tearDown(() async {
      await binding.cancel();
      await db.close();
    });

    MediaSourcesCompanion local(String root, {String kind = 'video'}) =>
        MediaSourcesCompanion.insert(
          label: root,
          mediaKind: kind,
          transport: const Value<String>('local'),
          rootPath: root,
          createdAt: 1,
        );

    test('insertMediaSource 之后立刻 toStored 来源下的文件得到 fushi-src 形态', () async {
      final int id = await db.insertMediaSource(local('/mnt/anime'));
      expect(
        rootRegistry.toStored('/mnt/anime/s1/e1.mkv'),
        StoredPath.inSource(id, 's1/e1.mkv'),
      );
    });

    // BUG-5857：服务端恢复 / 布局步骤搬来源目录后改根，以前用裸 SQL 改 root_path，注册表要
    // 到重开库才知道。改根写入口返回时注册表已按新根解析，并抬跨进程水位。
    test('relocateMediaSourceRoot 返回时注册表已按新根解析，并抬跨进程水位', () async {
      final int id = await db.insertMediaSource(local('/old/anime'));
      final StoredPath file = StoredPath.inSource(id, 's1/e1.mkv');
      expect(rootRegistry.resolve(file), '/old/anime/s1/e1.mkv');
      final String? before = await db.getPref(FushiDatabase.prefsVersionKey);

      expect(await db.relocateMediaSourceRoot(id, '/new/anime'), isTrue);
      expect(rootRegistry.resolve(file), '/new/anime/s1/e1.mkv');
      expect(
        rootRegistry.toStored('/new/anime/s2/e1.mkv'),
        StoredPath.inSource(id, 's2/e1.mkv'),
      );
      expect(await db.getPref(FushiDatabase.prefsVersionKey), isNot(before));
      // 不存在的来源：什么都不写。
      expect(await db.relocateMediaSourceRoot(id + 100, '/x'), isFalse);
    });

    test('事务里插来源：同一事务接着写的路径按新根判；回滚后注册表退回库里的真值', () async {
      await expectLater(
        db.transaction(() async {
          final int id = await db.insertMediaSource(local('/mnt/rolled'));
          expect(
            rootRegistry.toStored('/mnt/rolled/a.mkv'),
            StoredPath.inSource(id, 'a.mkv'),
          );
          throw StateError('rollback');
        }),
        throwsStateError,
      );
      expect(
        rootRegistry.toStored('/mnt/rolled/a.mkv'),
        StoredPath.external('/mnt/rolled/a.mkv'),
      );
    });

    test('setPref(download_save_root) 返回时下载根已换', () async {
      await db.setPref(
        kDownloadSaveRootPrefKey,
        PrefCodec.encode('/mnt/sd/dl'),
      );
      expect(
        rootRegistry.toStored('/mnt/sd/dl/manga/a.cbz'),
        StoredPath.inRoot(StorageRootId.downloads, 'manga/a.cbz'),
      );
    });

    test('插 / 删来源抬跨进程水位（别的进程按水位重读根）', () async {
      Future<String?> version() => db.getPref(FushiDatabase.prefsVersionKey);
      final String? before = await version();
      final int id = await db.insertMediaSource(local('/mnt/v'));
      final String? afterInsert = await version();
      expect(afterInsert, isNot(before));
      await db.deleteMediaSource(id);
      expect(await version(), isNot(afterInsert));
    });

    test('删掉同根两条来源里 id 小的那条：另一条名下的行改挂到剩下的来源，照样解析', () async {
      final int video = await db.insertMediaSource(local('/mnt/m'));
      final int book = await db.insertMediaSource(
        local('/mnt/m', kind: 'book'),
      );
      expect(video, lessThan(book));
      final StoredPath episode = rootRegistry.toStored('/mnt/m/a.mkv');
      expect(episode, StoredPath.inSource(video, 'a.mkv'), reason: '同根取 id 小的');
      await db
          .into(db.videoBooks)
          .insert(
            VideoBooksCompanion.insert(
              bookUid: 'v1',
              title: 'A',
              videoPath: episode,
              sourceId: Value<int?>(book),
              playlistJson:
                  Value<List<StoredPlaylistEntry>?>(<StoredPlaylistEntry>[
                    StoredPlaylistEntry(title: 'E1', path: episode),
                    StoredPlaylistEntry(
                      title: 'E2',
                      path: rootRegistry.toStored('https://h/x'),
                    ),
                  ]),
            ),
          );

      await db.deleteMediaSource(video);

      final VideoBookRecord row = await (db.select(
        db.videoBooks,
      )..where(($VideoBooksTable t) => t.bookUid.equals('v1'))).getSingle();
      expect(row.videoPath, StoredPath.inSource(book, 'a.mkv'));
      expect(rootRegistry.resolve(row.videoPath!), '/mnt/m/a.mkv');
      expect(
        <String>[
          for (final StoredPlaylistEntry e in row.playlistJson!)
            rootRegistry.resolve(e.path.readable!),
        ],
        <String>['/mnt/m/a.mkv', 'https://h/x'],
      );
      final String stored =
          (await db
                  .customSelect(
                    "SELECT playlist_json FROM video_books WHERE book_uid = 'v1'",
                  )
                  .getSingle())
              .read<String>('playlist_json');
      expect(
        stored,
        '[{"title":"E1","path":"fushi-src://$book/a.mkv"},'
        '{"title":"E2","path":"https://h/x"}]',
        reason: '库内的播放列表路径改挂到剩下的来源',
      );
    });

    test('删掉有保留条目的视频来源：条目路径落到受管根 / fushi-ext:，删完照样解析', () async {
      final int id = await db.insertMediaSource(local('/mnt/solo'));
      final int inDocs = await db.insertMediaSource(local('/d/videos'));
      await db
          .into(db.videoBooks)
          .insert(
            VideoBooksCompanion.insert(
              bookUid: 'kept',
              title: 'K',
              videoPath: rootRegistry.toStored('/mnt/solo/k.mkv'),
              sourceId: Value<int?>(id),
              coverPath: Value<StoredPath?>(
                rootRegistry.toStored('/mnt/solo/k.jpg'),
              ),
            ),
          );
      await db
          .into(db.videoBooks)
          .insert(
            VideoBooksCompanion.insert(
              bookUid: 'docs',
              title: 'D',
              videoPath: rootRegistry.toStored('/d/videos/x.mkv'),
              sourceId: Value<int?>(inDocs),
            ),
          );

      await db.deleteMediaSource(id);
      await db.deleteMediaSource(inDocs);

      final Map<String, VideoBookRecord> rows = <String, VideoBookRecord>{
        for (final VideoBookRecord r in await db.select(db.videoBooks).get())
          r.bookUid: r,
      };
      expect(rows['kept']!.sourceId, isNull, reason: '条目保留（FK setNull）');
      expect(rows['kept']!.videoPath, StoredPath.external('/mnt/solo/k.mkv'));
      expect(rows['kept']!.coverPath, StoredPath.external('/mnt/solo/k.jpg'));
      expect(
        rows['docs']!.videoPath,
        StoredPath.inRoot(StorageRootId.documents, 'videos/x.mkv'),
      );
      for (final VideoBookRecord r in rows.values) {
        expect(rootRegistry.tryResolve(r.videoPath!), isNotNull);
      }
    });
  });
}
