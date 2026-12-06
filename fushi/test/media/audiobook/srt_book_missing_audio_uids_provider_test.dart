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

/// 书架字幕书卡的断链集合（[srtBookMissingAudioUidsProvider]）由书单驱动：
/// [srtBooksProvider] 每出一份新书单就后台探一次盘，只判定不改写行（v183 路径是
/// 「根 + 相对路径」，读时自愈已删）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory docs;
  late FushiDatabase db;
  late SrtBookRepository repo;

  setUp(() async {
    docs = await Directory.systemTemp.createTemp('srt_missing_provider_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SrtBookRepository(db);
  });

  tearDown(() async {
    await db.close();
    if (docs.existsSync()) {
      try {
        docs.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上偶发句柄未释放，与测试结论无关。
      }
    }
  });

  SrtBook book(String uid, List<String> audio) => SrtBook()
    ..uid = uid
    ..title = uid
    ..srtPath = p.join(docs.path, '$uid.srt')
    ..importedAt = 1
    ..bookKey = 'K_$uid'
    ..audioPaths = audio;

  test('missing-audio uids follow the shelf list: a newly imported broken '
      'book shows up without any explicit refresh, and nothing is '
      'rewritten', () async {
    final File present = File(p.join(docs.path, 'present.mp3'))
      ..writeAsStringSync('a');
    final String gone = p.join(docs.path, 'gone.mp3');
    await repo.save(book('srtbook_fine', <String>[present.path]));

    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((_) => _DbAppModel(db))],
    );
    addTearDown(container.dispose);
    container.listen(srtBookMissingAudioUidsProvider, (_, _) {});

    expect(
      await container.read(srtBookMissingAudioUidsProvider.future),
      isEmpty,
    );

    // 新导入一本断链书：书单的 uid 流变化 → 书单重读 → 断链集合重算。
    await repo.save(book('srtbook_broken', <String>[present.path, gone]));
    await pumpEventQueue();
    await container.read(srtBooksProvider.future);
    expect(
      await container.read(srtBookMissingAudioUidsProvider.future),
      <String>{'srtbook_broken'},
    );

    final SrtBook stored = (await repo.listAll()).singleWhere(
      (SrtBook b) => b.uid == 'srtbook_broken',
    );
    expect(stored.audioPaths, <String>[present.path, gone], reason: '只判定、不改写行');
  });
}
