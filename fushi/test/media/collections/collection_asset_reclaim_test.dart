import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/collections/collection_asset_reclaim.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../helpers/source_guard.dart';
import '../../helpers/scan_scale.dart';

/// BUG-1319 守卫：删合集必须回收该合集**自有**的磁盘资产，且**只**回收它自己的。
///
/// 两个方向都要锁死：
/// - 漏删（本 BUG 的症状）：合集封面落在 `video_covers/collections/<id>.jpg`，
///   `VideoStorage.gcOrphanCovers` 故意扫不到那个子目录，DB 行一删路径就永久
///   丢失 —— 删除时不回收 = 确定性空间泄漏。
/// - 误删（修复本身的风险）：这是**删文件**的代码，判据必须精确到「这个文件确实
///   只属于这个被删的合集」。别的合集的封面、目录外的用户图片一律不许碰。
Future<FushiDatabase> _openDb() async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

Future<Directory> _tempCoversDir() async {
  final Directory dir = await Directory.systemTemp.createTemp(
    'collection_covers_',
  );
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

/// 在合集封面目录内建一个占位封面文件，并把路径写进合集行。
Future<File> _giveCover(
  FushiDatabase db,
  Directory coversDir,
  int collectionId,
) async {
  final File file = File(p.join(coversDir.path, '$collectionId.jpg'));
  await file.writeAsBytes(<int>[0xFF, 0xD8, 0xFF]);
  await db.updateMediaCollectionCoverPath(
    collectionId,
    rootRegistry.toStored(file.path),
  );
  return file;
}

void main() {
  // clearCollectionOwnCover 会驱逐解码缓存（PaintingBinding.imageCache），
  // 没有 binding 直接抛 "Binding has not yet been initialized"。
  TestWidgetsFlutterBinding.ensureInitialized();

  group('deleteMediaCollectionWithAssets', () {
    test('回收被删合集自己的封面文件，同时删掉 DB 行', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int id = await db.createMediaCollection('A');
      final File cover = await _giveCover(db, covers, id);
      expect(cover.existsSync(), isTrue);

      final int removed = await deleteMediaCollectionWithAssets(
        db,
        id,
        collectionCoversDirectory: covers,
      );

      expect(removed, 1, reason: '返回值必须透传被删的合集行数，调用方判据零变化');
      expect(await db.getMediaCollectionById(id), isNull);
      expect(
        cover.existsSync(),
        isFalse,
        reason: '合集自有封面必须随合集一起回收，否则永久泄漏（BUG-1319）',
      );
    });

    test('别的合集的封面文件一根汗毛都不许动', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int victim = await db.createMediaCollection('victim');
      final int bystander = await db.createMediaCollection('bystander');
      final File victimCover = await _giveCover(db, covers, victim);
      final File bystanderCover = await _giveCover(db, covers, bystander);

      await deleteMediaCollectionWithAssets(
        db,
        victim,
        collectionCoversDirectory: covers,
      );

      expect(victimCover.existsSync(), isFalse);
      expect(
        bystanderCover.existsSync(),
        isTrue,
        reason: '同目录里其余合集的封面必须原样保留——这是删文件代码的第一红线',
      );
      expect(
        rootRegistry.readPathNullable(
          (await db.getMediaCollectionById(bystander))!.coverPath,
        ),
        bystanderCover.path,
      );
    });

    test('两个合集共用同一张封面时，另一个还引用着就保留', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int victim = await db.createMediaCollection('victim');
      final int sharer = await db.createMediaCollection('sharer');
      final File shared = await _giveCover(db, covers, victim);
      await db.updateMediaCollectionCoverPath(
        sharer,
        rootRegistry.toStored(shared.path),
      );

      await deleteMediaCollectionWithAssets(
        db,
        victim,
        collectionCoversDirectory: covers,
      );

      expect(shared.existsSync(), isTrue, reason: '仍被存活合集引用的文件是活数据，宁可漏删也不能误删');
    });

    test('落在合集封面目录之外的文件绝不删（用户外部图片）', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final Directory outside = await Directory.systemTemp.createTemp(
        'user_pictures_',
      );
      addTearDown(() async {
        if (await outside.exists()) await outside.delete(recursive: true);
      });
      final File external = File(p.join(outside.path, 'my_photo.jpg'));
      await external.writeAsBytes(<int>[1, 2, 3]);
      final int id = await db.createMediaCollection('A');
      await db.updateMediaCollectionCoverPath(
        id,
        rootRegistry.toStored(external.path),
      );

      await deleteMediaCollectionWithAssets(
        db,
        id,
        collectionCoversDirectory: covers,
      );

      expect(external.existsSync(), isTrue, reason: '目录外的路径是用户自己的文件，删合集不该动它');
    });

    test('无封面的合集不碰文件系统，且删除照常完成', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int id = await db.createMediaCollection('A');

      final int removed = await deleteMediaCollectionWithAssets(
        db,
        id,
        collectionCoversDirectory: covers,
      );

      expect(removed, 1);
      expect(await db.getMediaCollectionById(id), isNull);
      expect(covers.listSync(), isEmpty);
    });

    test('合集不存在时不抛、返回 0', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      expect(
        await deleteMediaCollectionWithAssets(
          db,
          4242,
          collectionCoversDirectory: covers,
        ),
        0,
      );
    });
  });

  group('reclaimDeletedCollectionAssets（事务外回收，同步删除传播用）', () {
    test('批量回收多个已删合集的封面，存活合集的封面不受影响', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int a = await db.createMediaCollection('A');
      final int b = await db.createMediaCollection('B');
      final int keep = await db.createMediaCollection('keep');
      final File coverA = await _giveCover(db, covers, a);
      final File coverB = await _giveCover(db, covers, b);
      final File coverKeep = await _giveCover(db, covers, keep);

      final MediaCollectionRow rowA = (await db.getMediaCollectionById(a))!;
      final MediaCollectionRow rowB = (await db.getMediaCollectionById(b))!;
      await db.deleteMediaCollectionRaw(a);
      await db.deleteMediaCollectionRaw(b);

      final int reclaimed = await reclaimDeletedCollectionAssets(
        db,
        <MediaCollectionRow>[rowA, rowB],
        collectionCoversDirectory: covers,
      );

      expect(reclaimed, 2);
      expect(coverA.existsSync(), isFalse);
      expect(coverB.existsSync(), isFalse);
      expect(coverKeep.existsSync(), isTrue, reason: '同一轮同步里没被删的合集，封面必须完好');
    });
  });

  group('源码守卫：删合集只有一个入口', () {
    // 根因不是「某个页面忘了删文件」，而是回收挂在某个调用点上、不挂在删除动作上。
    // 只要生产代码里还允许裸调 DAO 的删除方法，下一个新入口就会重演泄漏。
    test('生产代码不得裸调 DAO 删合集方法 —— 一律走带回收的入口', () {
      final Directory lib = Directory('lib');
      expect(lib.existsSync(), isTrue, reason: '必须在 fushi/ 包根下跑');
      // 唯一豁免：回收入口自己，它就是那层包装。
      const String allowed =
          '../packages/fushi_engine/lib/media/collections/collection_asset_reclaim.dart';
      // 前置负向后顾定标识符边界：deleteMediaCollectionWithAssets(（新入口）与
      // deleteMediaCollectionRaw(（同步引擎另行处理）都不该被这条判据命中。
      final RegExp bare = RegExp(
        '(?<![A-Za-z0-9_\$])deleteMediaCollection'
        r'\s*\(',
      );
      final List<String> offenders = <String>[];
      int scanned = 0;
      for (final FileSystemEntity entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        scanned++;
        final String rel = entity.path.replaceAll(r'\', '/');
        if (rel.endsWith(allowed)) continue;
        final String source = entity.readAsStringSync();
        // 便宜的预筛：掩码只会**减少**命中、绝不会新增，整文件没这个符号就不必逐字符扫。
        if (!source.contains('deleteMediaCollection')) continue;
        // 注释里的调用不算违规。旧写法逐行判 `startsWith('//') || startsWith('*')`，
        // 后者是为了跳过文档块注释的**续行**——maskComments 把整个 `/** ... */` 连同
        // 续行一起换成等长空白，这个特例分支随之消失（好代码没有特殊情况）。而旧写法
        // 真正的洞在另一边：`/* await db.deleteMediaCollection(id); */` 这种块注释的
        // **首行**既不以 `//` 也不以 `*` 开头，会被当成真实违规（假红）；反过来把违规
        // 调用写成 `foo(); /* deleteMediaCollection( */` 也一样误判。
        // 等长掩码还让下标与原文逐字节对齐，可以直接报出原始行号与原文行。
        final List<String> lines = source.split('\n');
        final List<String> masked = maskComments(source).split('\n');
        for (int i = 0; i < masked.length; i++) {
          if (!bare.hasMatch(masked[i].trim())) continue;
          offenders.add('$rel:${i + 1}: ${lines[i].trim()}');
        }
      }
      expectScanScale(
        scanned,
        what: 'lib/ 下的 .dart',
        atLeast: 750,
        measured: 939,
      );
      expect(
        offenders,
        isEmpty,
        reason:
            '这些调用点删了 DB 行却不回收合集自有封面 = 确定性磁盘泄漏'
            '（BUG-1319）。改调 deleteMediaCollectionWithAssets；'
            '事务内删行的调用方用 reclaimDeletedCollectionAssets 在事务外收尾。',
      );
    });

    test('同步删除传播必须在事务外回收被解散合集的资产', () {
      final String src = File(
        '../packages/fushi_engine/lib/sync/collection_sync_engine.dart',
      ).readAsStringSync();
      final String body = methodBody(
        src,
        'Future<int> applyCollectionLocalChanges(',
      );
      expect(
        containsCodeLine(body, 'dissolved.add(row)'),
        isTrue,
        reason: '删行前必须入列行快照——行一删 coverPath 就推导不出来了',
      );
      expect(
        containsCodeLine(body, 'collectionOwnedImagePaths(db, row.id)'),
        isTrue,
        reason: 'v68 附加图行随删行 cascade 消失，路径同样必须删前快照',
      );
      expect(
        containsCodeLine(body, 'reclaimDeletedCollectionAssets('),
        isTrue,
        reason: '同步删除传播同样会解散合集，不回收就同样泄漏',
      );
      expect(
        containsCodeLine(body, 'ownedImagePaths: dissolvedImagePaths'),
        isTrue,
        reason: 'v68 附加图快照必须真的传给回收入口，光快照不回收等于没做',
      );
      final int txEnd = body.indexOf('});');
      final int reclaimAt = body.indexOf('reclaimDeletedCollectionAssets(');
      expect(
        txEnd >= 0 && reclaimAt > txEnd,
        isTrue,
        reason: '文件 IO 必须落在 db.transaction 之后，不能在事务里做',
      );
    });
  });

  group('clearCollectionOwnCover', () {
    test('清掉自有封面：coverPath 置 null 且文件被回收，合集本身还在', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int id = await db.createMediaCollection('A');
      final File cover = await _giveCover(db, covers, id);
      expect(cover.existsSync(), isTrue);

      await clearCollectionOwnCover(db, id, collectionCoversDirectory: covers);

      final MediaCollectionRow? row = await db.getMediaCollectionById(id);
      expect(row, isNotNull, reason: '恢复默认封面绝不能把合集本身删掉');
      expect(row!.coverPath, isNull);
      expect(
        cover.existsSync(),
        isFalse,
        reason: '清掉的自有封面不回收就是泄漏——gcOrphanCovers 扫不到这个子目录',
      );
    });

    test('别的合集仍引用同一张图时保留文件，只清本合集的 coverPath', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int a = await db.createMediaCollection('A');
      final int b = await db.createMediaCollection('B');
      final File shared = await _giveCover(db, covers, a);
      await db.updateMediaCollectionCoverPath(
        b,
        rootRegistry.toStored(shared.path),
      );

      await clearCollectionOwnCover(db, a, collectionCoversDirectory: covers);

      expect((await db.getMediaCollectionById(a))!.coverPath, isNull);
      expect(
        rootRegistry.readPathNullable(
          (await db.getMediaCollectionById(b))!.coverPath,
        ),
        shared.path,
      );
      expect(shared.existsSync(), isTrue, reason: '还有合集指着这张图，删了就是误删——护栏第 3 条');
    });

    test('目录外的用户图片只解引用，绝不删除', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final Directory outside = await Directory.systemTemp.createTemp(
        'outside_cover_',
      );
      addTearDown(() async {
        if (await outside.exists()) await outside.delete(recursive: true);
      });
      final File userImage = File(p.join(outside.path, 'my.jpg'));
      await userImage.writeAsBytes(<int>[0xFF, 0xD8, 0xFF]);
      final int id = await db.createMediaCollection('A');
      await db.updateMediaCollectionCoverPath(
        id,
        rootRegistry.toStored(userImage.path),
      );

      await clearCollectionOwnCover(db, id, collectionCoversDirectory: covers);

      expect((await db.getMediaCollectionById(id))!.coverPath, isNull);
      expect(
        userImage.existsSync(),
        isTrue,
        reason: '合集封面目录之外的文件是用户自己的，任何情况下都不许删',
      );
    });

    test('本来就没有自有封面时是彻底的空操作', () async {
      final FushiDatabase db = await _openDb();
      final Directory covers = await _tempCoversDir();
      final int id = await db.createMediaCollection('A');

      await clearCollectionOwnCover(db, id, collectionCoversDirectory: covers);

      expect((await db.getMediaCollectionById(id))!.coverPath, isNull);
    });
  });
}
