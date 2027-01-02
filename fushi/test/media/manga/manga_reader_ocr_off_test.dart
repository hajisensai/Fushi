import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/reader/manga_read_aloud_controller.dart'
    show MangaPageTextUnavailableReason;
import 'package:fushi/src/media/manga/reader/manga_reader_auto_ocr.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_ocr_controller.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:path/path.dart' as p;

import '../../helpers/memory_prefs.dart';
import '../../helpers/real_until.dart';

/// 本地模型已就绪；[statusGate] 非空时引擎探测要等它放行（模拟探测期间改设置）。
/// 整卷识别挂着不出结果，直到订阅被取消。
class _LocalOcr extends MangaOcrService
    implements MangaOcrEngineSignatureSource {
  Completer<void>? statusGate;
  int statusCalls = 0;
  final List<String> folders = <String>[];
  int cancelled = 0;

  @override
  Future<String> resolveEngineSignature() async => 'fake-local';

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async {
    statusCalls++;
    await statusGate?.future;
    return const MangaOcrModelStatus(
      detectorReady: true,
      recognizerReady: true,
      diskBytes: 0,
      totalBytes: 0,
    );
  }

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() =>
      const Stream<MangaOcrDownloadEvent>.empty();

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) {
    folders.add(imageDirPath);
    return StreamController<MangaOcrVolumeEvent>(
      onCancel: () => cancelled++,
    ).stream;
  }
}

class _Prefs extends PreferencesRepository {
  _Prefs() : super.sharing(fixedTestPrefs());

  @override
  String get mangaOcrEnginePreference => 'local_onnx';

  @override
  String get mangaOcrLensLanguage => 'ja';
}

class _Host extends Fake implements MangaReaderOcrHost {
  _Host(this.trigger, this.service, this.ocrHostBookRow);

  String trigger;
  final MangaOcrService service;
  final List<MangaPageTextUnavailableReason> unavailable =
      <MangaPageTextUnavailableReason>[];

  @override
  bool ocrHostAlive = true;
  @override
  String get ocrHostBookKey => 'book';
  @override
  final EpubBookRow ocrHostBookRow;
  @override
  MokuroPayload? ocrHostPayload = const MokuroPayload(
    images: <MokuroImage>[
      MokuroImage(
        url: 'p1.jpg',
        size: MokuroSize(10, 10),
        blocks: <MokuroBlock>[],
      ),
    ],
  );
  @override
  MangaReaderSession? get ocrHostPageSession => null;
  @override
  int get ocrHostCurrentPage => 0;
  @override
  bool get ocrHostStreamingChapter => false;
  @override
  bool get ocrHostChapterNotDownloaded => false;
  @override
  bool get ocrHostLoadFailed => false;
  @override
  bool get ocrHostSourceReviewActive => false;
  @override
  String get ocrHostVolumeTitle => 'vol';
  @override
  String get ocrHostTrigger => trigger;
  @override
  MangaOcrWizardEngines ocrHostEngines() =>
      MangaOcrWizardEngines(service: service);
  @override
  void ocrHostChanged() {}
  @override
  void ocrPageTextUnavailable(MangaPageTextUnavailableReason reason) =>
      unavailable.add(reason);
  @override
  void ocrPageTextSourcesChanged() {}
  int recovered = 0;
  final Map<int, String> overlays = <int, String>{};
  @override
  void ocrHostApplyPayload(MokuroPayload payload) => ocrHostPayload = payload;
  @override
  void ocrVolumeTextRecovered() => recovered++;
  @override
  Set<int> ocrHostLoadedPageIndices() => <int>{0};
  @override
  Future<void> ocrHostReplacePageOverlay(int page, MokuroImage image) async =>
      overlays[page] = image.blocks.single.lines.join();
}

EpubBookRow _rowAt(String directory) => EpubBookRow(
  bookKey: 'book',
  uid: 'uid',
  title: 'book',
  epubPath: 'manga.json',
  extractDir: rootRegistry.toStored(directory),
  chapterCount: 1,
  chaptersJson: '[]',
  importedAt: 0,
  format: 'manga',
  completedStampAt: 0,
);

/// 反馈 YFy_VDxXbL：漫画作品可以停用阅读时的文字识别。自动触发（打开、改设置、朗读
/// 要文字）一律不起；用户点「识别本卷」照常识别，停用也不会把它停掉。
void main() {
  late _LocalOcr service;
  late MangaOcrJobRegistry registry;
  late _Host host;
  late MangaReaderOcrController ocr;
  final List<String> repaired = <String>[];

  void open(String trigger) {
    service = _LocalOcr();
    final MangaOcrJobRegistry jobs = registry = MangaOcrJobRegistry();
    final Directory volume = Directory.systemTemp.createTempSync('ocr_off_');
    Directory(p.join(volume.path, 'images')).createSync();
    File(p.join(volume.path, 'images', 'p1.jpg')).writeAsBytesSync(<int>[1]);
    host = _Host(trigger, service, _rowAt(volume.path));
    final MangaReaderOcrController controller = ocr = MangaReaderOcrController(
      host: host,
      registry: registry,
      prefs: _Prefs(),
      ocrService: () => service,
      repairAiGeometry: (EpubBookRow row) async => repaired.add(row.bookKey),
    );
    addTearDown(() async {
      controller.dispose();
      await jobs.cancelAll();
      volume.deleteSync(recursive: true);
    });
  }

  Future<void> settle() => pumpEventQueue(times: 50);

  test('停用：打开不探测引擎也不排任务，「识别本卷」入口仍在', () async {
    open('off');
    await ocr.maybeStartVolume();
    await settle();
    expect(service.statusCalls, 0);
    expect(registry.running('book'), isNull);
    expect(registry.queuedDirectories('book'), isEmpty);
    expect(ocr.showManualVolumeAction, isTrue);
  });

  test('停用：用户点「识别本卷」照常识别，之后的自动路径不把它停掉', () async {
    open('off');
    await ocr.maybeStartVolume(userInitiated: true);
    await settle();
    final MangaOcrRunningJob? job = registry.running('book');
    expect(job, isNotNull);
    expect(job!.job.readerAutomatic, isFalse);
    await ocr.maybeStartVolume();
    await settle();
    expect(registry.running('book'), same(job));
    expect(service.cancelled, 0);
  });

  test('停用：朗读不起新识别，以「本作品已停用」落定；手动模式照旧会起', () async {
    open('off');
    await ocr.requestPageText(0);
    await settle();
    expect(host.unavailable, <MangaPageTextUnavailableReason>[
      MangaPageTextUnavailableReason.ocrOff,
    ]);
    expect(registry.running('book'), isNull);

    open('manual');
    await ocr.requestPageText(0);
    await settle();
    expect(registry.running('book'), isNotNull);
  });

  test('自动识别途中停用：停掉自动任务；改回「打开即识别」能重新排上', () async {
    open('automatic');
    await ocr.maybeStartVolume();
    await settle();
    expect(registry.running('book')!.job.readerAutomatic, isTrue);

    host.trigger = 'off';
    await ocr.maybeStartVolume();
    await settle();
    expect(registry.running('book'), isNull);
    expect(ocr.volumeRunning, isFalse);

    host.trigger = 'automatic';
    await ocr.maybeStartVolume();
    await settle();
    expect(registry.running('book'), isNotNull);
  });

  test('引擎探测期间停用：探测完不留下自动任务', () async {
    open('automatic');
    service.statusGate = Completer<void>();
    final Future<void> starting = ocr.maybeStartVolume();
    await settle();
    host.trigger = 'off';
    service.statusGate!.complete();
    await starting;
    await settle();
    expect(registry.running('book'), isNull);
    expect(registry.queuedDirectories('book'), isEmpty);
  });

  test('识别文字被外部改过：开着的阅读器重读眼前这一卷，别的目录的通知不理', () async {
    open('off');
    final String directory = rootRegistry.localPathOrEmpty(
      host.ocrHostBookRow.extractDir,
    );
    File(p.join(directory, 'manga.json')).writeAsStringSync(
      '{"pages":[{"url":"p1.jpg","width":10,"height":10,"blocks":'
      '[{"box":[0,0,5,5],"vertical":true,"font_size":4,"lines":["改后"]}]}]}',
    );
    registry.notifyTextEdited(p.join(directory, 'other'));
    await settle();
    expect(host.recovered, 0);

    registry.notifyTextEdited(directory);
    await untilReal(() => host.overlays.isNotEmpty, what: '重读后的文字上到页面');
    expect(host.recovered, 1);
    expect(host.ocrHostPayload!.images.single.blocks.single.lines, <String>[
      '改后',
    ]);
    expect(host.overlays, <int, String>{0: '改后'});
  });

  test('开书：只有丢了逐字热区的大模型块才去修几何', () async {
    MokuroPayload payload({required bool ai}) => MokuroPayload(
      images: <MokuroImage>[
        MokuroImage(
          url: 'p1.jpg',
          size: const MokuroSize(10, 10),
          blocks: <MokuroBlock>[
            MokuroBlock(
              rectangle: const MokuroRect.fromLTRB(0, 0, 5, 5),
              isVertical: true,
              fontSize: 4,
              zIndex: 0,
              lines: const <String>['字'],
              aiRecognized: ai,
            ),
          ],
        ),
      ],
    );
    open('off');
    repaired.clear();
    for (final bool ai in <bool>[false, true]) {
      ocr.onChapterPresented(
        row: host.ocrHostBookRow,
        payload: payload(ai: ai),
        streaming: false,
      );
      await settle();
      expect(repaired, ai ? <String>['book'] : isEmpty);
    }
  });

  test('cancelReaderAutomatic 只停阅读器自动排的（含排队的其它章）', () async {
    final MangaOcrJobRegistry jobs = MangaOcrJobRegistry();
    addTearDown(jobs.cancelAll);
    Future<void> queue(String dir, {required bool automatic}) async {
      await startMangaReaderVolumeOcr(
        bookKey: 'book',
        imageDirPath: dir,
        mangaJsonPath: '$dir/manga.json',
        volumeTitle: dir,
        startPage: 0,
        engines: MangaOcrWizardEngines(service: _LocalOcr()),
        registry: jobs,
        preference: MangaOcrEnginePreference.localOnnx,
        lensLanguage: 'ja',
        confirmLensUpload: () async => true,
        automatic: automatic,
        buildEvents: (MangaOcrJobSpec _) =>
            StreamController<MangaOcrBackgroundEvent>().stream,
      );
      await settle();
    }

    await queue('c1', automatic: false);
    await queue('c2', automatic: true);
    await queue('c3', automatic: false);
    expect(jobs.cancelReaderAutomatic('book'), isTrue);
    await settle();
    expect(jobs.running('book')!.job.managedDirectory, 'c1');
    expect(jobs.queuedDirectories('book'), <String>['c3']);
    expect(jobs.cancelReaderAutomatic('book'), isFalse);
  });
}
