import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/library/manga_ai_geometry_repair.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart'
    show MangaOcrTarget;
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';
import 'package:path/path.dart' as p;

/// BUG-7092：旧版大模型重读把文字摊错列、丢了逐字热区；开书时拿 `manga_ocr_out` 里的
/// 本地原件把几何锚回来，落盘并通知阅读器，文字不变、只修一次。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late FushiDatabase db;
  late MangaOcrJobRegistry registry;
  late MangaOcrTarget target;

  List<double> cell(int column, int row) => <double>[
    100 - column * 20,
    row * 20,
    120 - column * 20,
    row * 20 + 20,
  ];

  Map<String, Object?> block(
    List<String> lines, {
    required List<int> columns,
    required bool ai,
  }) {
    int at = 0;
    return <String, Object?>{
      'box': <int>[60, 0, 120, 200],
      'vertical': true,
      'font_size': 20,
      'lines': lines,
      'lines_coords': <Object?>[
        for (int i = 0; i < columns.length; i++)
          <Object?>[
            <num>[100 - i * 20, 0],
            <num>[120 - i * 20, 0],
            <num>[120 - i * 20, columns[i] * 20],
            <num>[100 - i * 20, columns[i] * 20],
          ],
      ],
      'confidence': 0.35,
      if (ai) 'ai_recognized': true,
      if (!ai)
        'regions': <Object?>[
          for (int i = 0; i < lines.length; i++)
            for (int k = 0; k < lines[i].length; k++)
              <String, Object?>{
                'box': cell(i, k),
                'utf16_start': at,
                'utf16_end': ++at,
              },
        ],
    };
  }

  String volume(Map<String, Object?> block) => jsonEncode(<String, Object?>{
    'ocr': <String, Object?>{
      'engine': 'local_onnx',
      'engine_signature': 'sig',
      'schema_version': 1,
    },
    'pages': <Object?>[
      <String, Object?>{
        'url': 'images/p0.png',
        'width': 200,
        'height': 300,
        'blocks': <Object?>[block],
      },
    ],
  });

  MokuroPayload onDisk() =>
      parseMangaJson(File(target.mangaJsonPath).readAsStringSync());

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ai_geometry_');
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    mangaAudioVolumeGate = SoleMangaAudioVolumeGate();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    registry = MangaOcrJobRegistry();
    final Directory dir = Directory(p.join(tmp.path, 'vol'))..createSync();
    Directory(p.join(dir.path, 'manga_ocr_out')).createSync();
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'vol',
        title: 'vol',
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored(dir.path),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
      ),
    );
    target = MangaOcrTarget(
      bookKey: 'vol',
      directory: dir.path,
      mangaJsonPath: p.join(dir.path, 'manga.json'),
      title: 'vol',
    );
    File(target.mangaJsonPath).writeAsStringSync(
      volume(
        block(
          <String>['一度', 'の失恋でそ', 'んなに泣きなさんな'],
          columns: <int>[2, 6, 10],
          ai: true,
        ),
      ),
    );
  });
  tearDown(() async {
    await registry.cancelAll();
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<int> repair() => repairMangaAiVolumeGeometry(
    db: db,
    registry: registry,
    target: target,
    local: true,
  );

  test('锚回原来的字、落盘、通知阅读器；第二次没有可修的', () async {
    File(
      p.join(target.directory, 'manga_ocr_out', 'manga.json'),
    ).writeAsStringSync(
      volume(
        block(
          <String>['いっ', '一度の失恋で', 'そんなに泣きなさんな'],
          columns: <int>[2, 6, 10],
          ai: false,
        ),
      ),
    );
    final List<String> notified = <String>[];
    final StreamSubscription<String> sub = registry.textEdits.listen(
      notified.add,
    );
    addTearDown(sub.cancel);
    expect(mangaPayloadLostAiAnchors(onDisk()), isTrue);

    expect(await repair(), 1);
    final MokuroBlock out = onDisk().images.single.blocks.single;
    expect(out.lines, <String>['一度の失恋で', 'そんなに泣きなさんな']);
    final int at = out.lines.join().indexOf('泣');
    final MokuroRect cry = out.regions!
        .singleWhere((MangaOcrTextRegion r) => r.utf16Start == at)
        .rectangle;
    expect(<double>[cry.left, cry.top, cry.right, cry.bottom], cell(2, 4));
    expect(mangaPayloadLostAiAnchors(onDisk()), isFalse);
    await pumpEventQueue();
    expect(notified, <String>[target.directory]);

    expect(await repair(), 0);
  });

  test('没有本地原件：一个字节都不写', () async {
    final String before = File(target.mangaJsonPath).readAsStringSync();
    expect(await repair(), 0);
    expect(File(target.mangaJsonPath).readAsStringSync(), before);
  });
}
