@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_chapter_head.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart';
import 'package:fushi_engine/stats/study_char_count.dart';
import 'package:path/path.dart' as p;

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_js_fixture.dart';

/// 用自定义写法分章的 TXT 书正文丢了再导入，一次沿用存着的写法、一次改选自动：存着的阅读位置
/// （第几章 + 章内字数）在真 Chrome 里用三种 view mode 打开，屏上仍是原来那一句。
void main() {
  const String title = '样书';
  const int section = 2;
  const String marker = '标记句在这里';
  const ReaderLayoutGeometry geometry = ReaderLayoutGeometry(
    chromeTopInset: 0,
    chromeBottomInset: 0,
    pageWidth: 420,
    pageHeight: 760,
    marginTop: 2,
    marginBottom: 2,
    marginLeft: 3,
    marginRight: 3,
  );

  Future<String> chapterPage(ReaderViewMode mode, String html) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    await settings.setWritingMode('horizontal-tb');
    await settings.setViewMode(mode);
    return utf8.decode(
      ReaderChapterHead.splice(
        ReaderResourceSanitizer.buildChapterHtml(
          utf8.encode(html),
          mergedImagesHtml: '',
          headStart: ReaderChapterHead.cachedStart,
          headEnd:
              '<style id="fushi-reader-style">'
              '${ReaderContentStyles.css(settings: settings, spreadLayout: ReaderSpreadLayout.single)}</style>',
          contentLanguage: 'zh',
        ).bytes,
        ReaderChapterHead.liveScripts(
          mode: mode,
          verticalWriting: false,
          geometry: geometry,
          spread: ReaderSpreadLayout.single,
          columnGapPx: ReaderLayoutDefaults.columnGapPx,
          engineUrl:
              'data:text/javascript;base64,'
              '${base64.encode(ReaderEngineBundle.script(mode).bytes)}',
        ),
      ),
    );
  }

  test('重新导入后三种 view mode 都停在原来那一句', () async {
    final String? nodeExe = resolveNodeExecutable();
    if (nodeExe == null) {
      markTestSkipped('node not found on PATH; skipping JS execution');
      return;
    }
    final Directory tmp = Directory.systemTemp.createTempSync('txt_pos_');
    EpubStorage.debugBaseDirectoryOverride = tmp.path;
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      EpubStorage.debugBaseDirectoryOverride = null;
      enginePaths = const UninstalledEnginePaths();
      tmp.deleteSync(recursive: true);
    });
    final String text = <String>[
      for (int c = 0; c < 4; c++) ...<String>[
        '【$c】',
        for (int i = 0; i < 120; i++) ...<String>[
          if (i % 40 == 0) '第${c * 3 + i ~/ 40 + 1}章 计数的写法',
          if (c == section && i == 70) marker,
          '第$c段第$i句，林秋石抬头看了眼阴沉沉的天空，想着接下来该往哪里走。',
          '',
        ],
      ],
    ].join('\n');
    final String key = await EpubImporter.import(
      db: db,
      bytes: TextToEpub.convertText(
        content: text,
        title: title,
        language: BookLanguageEvidence.none,
        chapterRule: const TextChapterRule.custom('^【.】'),
      ),
      fileName: '$title.epub',
    );
    Future<EpubBook> read() async => EpubParser.parseFromExtracted(
      rootRegistry.localPathOrEmpty((await db.getEpubBook(key))!.extractDir),
    );
    final EpubBook old = await read();
    final String plain = old.chapterPlainText(section);
    expect(plain, contains(marker));
    final int offset = countStudyChars(plain.split(marker).first);
    expect(offset, greaterThan(1000));

    final ReaderProgressStore store = ReaderProgressStore(db);
    final String uid = (await db.getEpubBook(key))!.uid;
    await store.commit(
      LocalProgressWrite(
        bookUid: uid,
        sectionIndex: section,
        normCharOffset: 1,
        charAnchor: ReaderCharAnchor.exact(offset),
      ),
    );
    Directory(old.rootDirectory!).deleteSync(recursive: true);
    final File txt = File(p.join(tmp.path, '$title.txt'))
      ..writeAsStringSync(text);
    expect(await importDiscoveryText(db, txt.path), key);
    final EpubBook restored = await read();
    expect(restored.chapters, hasLength(4));
    final ReaderPosition kept = (await store.findByBookUid(uid))!;
    expect((kept.sectionIndex, kept.charOffset), (section, offset));

    // 正文是懒读的，换树之前先取出来。
    final String keptHtml = restored.chapters[section].html;

    Directory(restored.rootDirectory!).deleteSync(recursive: true);
    await EpubImporter.import(
      db: db,
      bytes: TextToEpub.convertText(
        content: text,
        title: title,
        language: BookLanguageEvidence.none,
        chapterRule: TextChapterRule.automatic,
      ),
      fileName: '$title.epub',
    );
    final EpubBook resplit = await read();
    expect(resplit.chapters.length, greaterThan(4));
    final ReaderPosition moved = (await store.findByBookUid(uid))!;
    expect(moved.sectionIndex, isNot(section));

    final NodeHarnessResult run = await runNodeHarness(
      nodeExe,
      'test/reader/txt_reimport_position_harness.mjs',
      <String, Object>{
        'marker': marker,
        'bridge': webViewEventBridgeScript(),
        'pages': <Object>[
          for (final (String name, String html, ReaderPosition at)
              in <(String, String, ReaderPosition)>[
                ('stored', keptHtml, kept),
                ('resplit', resplit.chapters[moved.sectionIndex].html, moved),
              ])
            for (final ReaderViewMode mode in ReaderViewMode.values)
              <String, Object>{
                'name': '$name/${mode.storedName}',
                'html': await chapterPage(mode, html),
                'boot': ReaderEngineBundle.boot(
                  readerEngineFixtureConfig(mode, geometry, at.charOffset!),
                ),
              },
        ],
      },
      timeout: const Duration(seconds: 100),
    );
    if (run.exitCode == 77) {
      markTestSkipped('Chrome unavailable: ${run.stdout}');
      return;
    }
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    expect(run.stdout, contains('PASS 6 modes'));
  }, timeout: const Timeout(Duration(seconds: 150)));
}
