import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_platform_services.dart';

class _DbAppModel extends AppModel {
  _DbAppModel(this._db) : super(testPlatformServices());

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

/// 书架路径体检（[srtBookPathHealthProvider]）由书单本身触发，与字幕书卡可见性脱钩。
///
/// 书架 `buildBody` 与 [srtBooksProvider] 并列 watch 它；以前唯一的订阅者是已 build
/// 出来的字幕书卡（经 [srtBookMissingAudioUidsProvider]），卡没滚到 / 收在合集里 /
/// 被筛选掉时体检与自愈一律不跑。这里只订书单 + 体检（没有任何卡的那条 provider），
/// 锁「体检照样跑、改写了行就让书单重读出修好的路径」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory docs;
  late Directory root;
  late FushiDatabase db;

  setUp(() async {
    docs = await Directory.systemTemp.createTemp('srt_health_provider_');
    root = Directory(p.join(docs.path, 'audiobooks'))
      ..createSync(recursive: true);
    AudiobookStorage.documentsRootResolver = () async => docs;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    if (docs.existsSync()) {
      try {
        docs.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上偶发句柄未释放，与测试结论无关。
      }
    }
  });

  test('without any srt card watching, the shelf list alone runs the health '
      'check and re-reads the healed list', () async {
    final String healed = p.join(root.path, 'u1', 'sub.srt');
    File(healed)
      ..createSync(recursive: true)
      ..writeAsStringSync('S');
    await db.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srtbook_u1',
        title: 'u1',
        srtPath: '/old/hibiki/audiobooks/u1/sub.srt',
        importedAt: 0,
      ),
    );

    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((_) => _DbAppModel(db))],
    );
    addTearDown(container.dispose);
    // 书架 buildBody 的两条订阅：书单 + 体检。不订 srtBookMissingAudioUidsProvider。
    final ProviderSubscription<AsyncValue<List<SrtBook>>> books = container
        .listen(srtBooksProvider, (_, _) {});
    container.listen(srtBookPathHealthProvider, (_, _) {});

    final AudiobookPathHealth first = await container.read(
      srtBookPathHealthProvider.future,
    );
    expect(first.rowsChanged, 1, reason: '体检必须在没有卡订阅时照样自愈');

    // rowsChanged>0 让书单重读，重读后的这次体检已无可修的行。
    final List<SrtBook> reread = await container.read(srtBooksProvider.future);
    expect(reread.single.srtPath, healed);
    expect(books.read().valueOrNull?.single.srtPath, healed);
    final AudiobookPathHealth second = await container.read(
      srtBookPathHealthProvider.future,
    );
    expect(second.rowsChanged, 0);
  });

  test('the shelf body subscribes the health check next to the book list', () {
    // 与卡片可见性脱钩的接线点：buildBody 在 watch 书单的同一处 watch 体检。
    final String src = File(
      'lib/src/pages/implementations/reader_fushi_history_page.dart',
    ).readAsStringSync();
    final int body = src.indexOf('  Widget buildBody(');
    expect(body, isNonNegative);
    final String bodySrc = src.substring(body, src.indexOf('\n  }\n', body));
    expect(bodySrc, contains('ref.watch(srtBookPathHealthProvider)'));
    expect(bodySrc, contains('ref.watch(srtBooksProvider)'));
  });
}
