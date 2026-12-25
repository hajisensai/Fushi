import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_home_layout.dart';
import 'package:fushi/src/media/video/video_library_filter_controller.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/dvd/dvd_disc.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:path/path.dart' as p;

import '../../helpers/pump_real_until.dart';

/// 规格需求替身：记下交进来的批次；交过的就算「已交」，直到用例从 [wanted] 里拿掉。
class _FakeDemand implements VideoSpecsDemand {
  _FakeDemand(this.specs, this.onSettled, this.onDeferred, this.onInvalidated);

  final _FakeSpecs specs;
  final Set<String> wanted = <String>{};
  int retries = 0;
  bool paused = false;

  @override
  final void Function(Map<String, VideoProbeFacts?> settled)? onSettled;

  @override
  final void Function(String path)? onDeferred;

  @override
  final VoidCallback? onInvalidated;

  @override
  bool isIdle = true;

  @override
  void pause() => paused = true;

  @override
  void resume() {
    paused = false;
    retry();
  }

  @override
  bool contains(String path) => wanted.contains(path);

  @override
  Future<void> want(Iterable<String> paths) async {
    specs.primed.add(paths.toList());
    wanted.addAll(paths);
  }

  @override
  void retry() => retries++;

  @override
  void close() => specs.openDemands.remove(this);

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 规格服务替身：只记录交进来的批次与开着的需求，结论由用例手动放出。
class _FakeSpecs implements VideoSpecsService {
  final Map<String, VideoProbeFacts?> resolved = <String, VideoProbeFacts?>{};
  final List<List<String>> primed = <List<String>>[];
  final List<String> isResolvedReads = <String>[];
  final List<_FakeDemand> openDemands = <_FakeDemand>[];

  /// 一条命中 4K / HDR 的结论回来了。
  void emit() {
    for (final _FakeDemand demand in openDemands.toList()) {
      demand.onSettled!(const <String, VideoProbeFacts?>{'x.mkv': _uhdHdr});
    }
  }

  @override
  bool isResolved(String? filePath) {
    isResolvedReads.add(filePath!);
    return resolved.containsKey(filePath);
  }

  @override
  VideoProbeFacts? specsFor(String? filePath) => resolved[filePath];

  @override
  VideoSpecsDemand openDemand({
    void Function(Map<String, VideoProbeFacts?> settled)? onSettled,
    void Function(String path)? onDeferred,
    VoidCallback? onInvalidated,
  }) {
    final _FakeDemand demand = _FakeDemand(
      this,
      onSettled,
      onDeferred,
      onInvalidated,
    );
    openDemands.add(demand);
    return demand;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const VideoProbeFacts _uhdHdr = VideoProbeFacts(
  video: VideoStreamFacts(
    width: 3840,
    height: 2160,
    colorPrimaries: 'bt2020',
    colorTransfer: 'smpte2084',
  ),
);
const VideoProbeFacts _hdSdr = VideoProbeFacts(
  video: VideoStreamFacts(width: 1920, height: 1080, colorTransfer: 'bt709'),
);

MediaSourceRow _source(int id) => MediaSourceRow(
  id: id,
  label: 'S$id',
  mediaKind: 'video',
  transport: 'local',
  rootPath: '/s$id',
  mediaCount: 0,
  recursive: true,
  videoGroupingMode: 'series',
  isPrivate: false,
  autoScan: false,
  sortOrder: 0,
  createdAt: 0,
  lastScanId: 0,
);

String _path(String name) => p.join(p.separator, 'lib', name);

String _bluray(String disc, [String id = '00001']) =>
    p.join(p.separator, 'lib', disc, 'BDMV', 'PLAYLIST', '$id.mpls');

VideoBookRow _book({
  String? path,
  int positionMs = 0,
  DateTime? completedAt,
  int? archivedAt,
  int? sourceId,
}) => VideoBookRow(
  bookUid: path ?? 'uid',
  title: 't',
  videoPath: rootRegistry.toStored(path ?? _path('a.mkv')),
  lastPositionMs: positionMs,
  currentEpisode: 0,
  completedAt: completedAt,
  archivedAt: archivedAt,
  sourceId: sourceId,
);

void main() {
  late VideoLibrarySection section;
  late String searchQuery;
  late Map<int, MediaSourceRow> sources;
  late VideoSeriesFilter storedSeries;
  late List<VideoSeriesFilter> seriesWrites;
  late List<String> discReads;
  late Future<DiscFormat?> Function(String root) readDisc;
  late DiscFormatResolver discs;
  late _FakeSpecs specs;
  late void Function(VideoSpecsService service)? followed;
  late VideoLibraryFilterController filters;
  late int notified;

  setUp(() {
    section = VideoLibrarySection.allVideos;
    searchQuery = '';
    sources = <int, MediaSourceRow>{1: _source(1), 2: _source(2)};
    storedSeries = kDefaultVideoSeriesFilter;
    seriesWrites = <VideoSeriesFilter>[];
    discReads = <String>[];
    readDisc = (String root) async => p.basename(root).contains('UHD')
        ? DiscFormat.uhdBluray
        : DiscFormat.bluray;
    discs = DiscFormatResolver(
      readFormat: (String root) {
        discReads.add(p.basename(root));
        return readDisc(root);
      },
    );
    specs = _FakeSpecs();
    followed = null;
    notified = 0;
    filters = VideoLibraryFilterController(
      section: () => section,
      searchQuery: () => searchQuery,
      sourcesById: () => sources,
      readSeriesFilter: () => storedSeries,
      writeSeriesFilter: (VideoSeriesFilter value) {
        seriesWrites.add(value);
        storedSeries = value;
      },
      discFormats: () => discs,
      followSpecs: (void Function(VideoSpecsService) onService) {
        followed = onService;
        onService(specs);
        return () => followed = null;
      },
    )..addListener(() => notified++);
  });

  /// 换库：provider 交出新的服务实例（没人跟着就只换当前值）。
  _FakeSpecs swapSpecs() {
    final _FakeSpecs old = specs;
    specs = _FakeSpecs();
    followed?.call(specs);
    return old;
  }

  bool local(
    VideoBookRow book, {
    int? airYear,
    bool inSeries = false,
    bool isAttachedExtra = false,
    bool isAudio = false,
    bool isExtra = false,
  }) => filters.matchesLocal(
    book,
    airYear: airYear,
    inSeries: inSeries,
    isAttachedExtra: isAttachedExtra,
    isAudioOnly: (String _) => isAudio,
    isExtra: (VideoBookRow _) => isExtra,
  );

  bool remote({bool inSeries = false, int positionMs = 0}) =>
      filters.matchesRemote(inSeries: inSeries, positionMs: positionMs);

  group('逐个维度：本地与远端判定', () {
    test('默认档位全部放行，不碰规格服务与解析器', () {
      expect(local(_book()), isTrue);
      expect(remote(), isTrue);
      expect(filters.hasActivePanelFilter, isFalse);
      expect(filters.allVideosLayout, VideoAllVideosLayout.grid);
      expect(specs.isResolvedReads, isEmpty);
    });

    test('年份：指定年份 / 未知桶；远端恒为未知', () {
      filters.setYearFilter(const VideoYearFilter.year(2023));
      expect(local(_book(), airYear: 2023), isTrue);
      expect(local(_book(), airYear: 2022), isFalse);
      expect(local(_book()), isFalse);
      expect(remote(), isFalse);

      filters.setYearFilter(const VideoYearFilter.unknown());
      expect(local(_book()), isTrue);
      expect(local(_book(), airYear: 2023), isFalse);
      expect(remote(), isTrue);
      expect(filters.hasActivePanelFilter, isTrue);
    });

    test('看完状态：三档互斥；远端没有完成标记', () {
      final VideoBookRow fresh = _book();
      final VideoBookRow watching = _book(positionMs: 5);
      final VideoBookRow done = _book(
        positionMs: 5,
        completedAt: DateTime(2026),
      );
      const Map<VideoWatchStatusFilter, List<bool>> expected =
          <VideoWatchStatusFilter, List<bool>>{
            VideoWatchStatusFilter.unwatched: <bool>[true, false, false],
            VideoWatchStatusFilter.watching: <bool>[false, true, false],
            VideoWatchStatusFilter.completed: <bool>[false, false, true],
          };
      expected.forEach((VideoWatchStatusFilter filter, List<bool> hits) {
        filters.setWatchStatusFilter(filter);
        expect(<bool>[local(fresh), local(watching), local(done)], hits);
        expect(<bool>[remote(), remote(positionMs: 5)], hits.sublist(0, 2));
        expect(filters.hasActivePanelFilter, isTrue);
      });
    });

    test('归档：远端按未归档算', () {
      filters.setArchiveFilter(VideoArchiveFilter.archived);
      expect(local(_book(archivedAt: 1)), isTrue);
      expect(local(_book()), isFalse);
      expect(remote(), isFalse);
      filters.setArchiveFilter(VideoArchiveFilter.present);
      expect(local(_book(archivedAt: 1)), isFalse);
      expect(remote(), isTrue);
      expect(filters.hasActivePanelFilter, isTrue);
    });

    test('系列归属：已挂作品的特典算系列内；写穿偏好、不留镜像', () {
      filters.setSeriesFilter(VideoSeriesFilter.standalone);
      expect(seriesWrites, <VideoSeriesFilter>[VideoSeriesFilter.standalone]);
      expect(local(_book()), isTrue);
      expect(local(_book(), inSeries: true), isFalse);
      expect(local(_book(), isAttachedExtra: true), isFalse);
      expect(remote(), isTrue);
      expect(remote(inSeries: true), isFalse);

      filters.setSeriesFilter(VideoSeriesFilter.inSeries);
      expect(local(_book()), isFalse);
      expect(local(_book(), isAttachedExtra: true), isTrue);
      expect(remote(inSeries: true), isTrue);

      // 偏好被别处改掉时立即跟着走。
      storedSeries = VideoSeriesFilter.all;
      expect(filters.seriesFilter, VideoSeriesFilter.all);
      expect(local(_book()), isTrue);
    });

    test('媒体类型：远端判不出，只在「全部」时出现', () {
      filters.setMediaTypeFilter(VideoMediaTypeFilter.audio);
      expect(local(_book(), isAudio: true), isTrue);
      expect(local(_book()), isFalse);
      expect(remote(), isFalse);
      filters.setMediaTypeFilter(VideoMediaTypeFilter.video);
      expect(local(_book(), isAudio: true), isFalse);
      expect(remote(), isFalse);
      expect(filters.hasActivePanelFilter, isTrue);
    });

    test('正片 / 特典：「全部」档不求值路径规则', () {
      int evaluated = 0;
      bool match() => filters.matchesLocal(
        _book(),
        airYear: null,
        inSeries: false,
        isAttachedExtra: false,
        isAudioOnly: (String _) => false,
        isExtra: (VideoBookRow _) {
          evaluated++;
          return true;
        },
      );
      expect(match(), isTrue);
      expect(evaluated, 0);
      filters.setExtrasFilter(VideoExtrasFilter.main);
      expect(match(), isFalse);
      expect(evaluated, 1);
      filters.setExtrasFilter(VideoExtrasFilter.extras);
      expect(match(), isTrue);
      expect(remote(), isFalse);
      expect(filters.hasActivePanelFilter, isTrue);
    });

    test('来源：只留该来源；来源被删或只剩一个时失效', () {
      filters.setSourceFilter(2);
      expect(filters.effectiveSourceFilter, 2);
      expect(local(_book(sourceId: 2)), isTrue);
      expect(local(_book(sourceId: 1)), isFalse);
      expect(local(_book()), isFalse);
      expect(remote(), isFalse);
      expect(filters.hasActivePanelFilter, isTrue);

      sources = <int, MediaSourceRow>{1: _source(1), 3: _source(3)};
      expect(filters.effectiveSourceFilter, isNull);
      expect(local(_book(sourceId: 1)), isTrue);
      expect(filters.hasActivePanelFilter, isFalse);

      sources = <int, MediaSourceRow>{2: _source(2)};
      expect(filters.effectiveSourceFilter, isNull);

      sources = <int, MediaSourceRow>{1: _source(1), 2: _source(2)};
      expect(filters.effectiveSourceFilter, 2);
      filters.setSourceFilter(null);
      expect(filters.effectiveSourceFilter, isNull);
      expect(remote(), isTrue);
    });

    test('规格 · 载体：DVD / 普通文件纯看路径；远端判不出', () {
      final VideoBookRow dvd = _book(path: dvdTitlePath(_path('Show'), 2));
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.dvd});
      expect(local(dvd), isTrue);
      expect(local(_book()), isFalse);
      expect(remote(), isFalse);
      filters.setSpecFilters(const <VideoSpecFilter>{
        VideoSpecFilter.plainFile,
      });
      expect(local(dvd), isFalse);
      expect(local(_book()), isTrue);
      expect(filters.hasActivePanelFilter, isTrue);
      expect(specs.openDemands, isEmpty, reason: '只有 4K / HDR 才订阅');
    });

    test('规格 · 画质：4K / HDR 取规格服务的结论', () {
      specs.resolved[_path('uhd.mkv')] = _uhdHdr;
      specs.resolved[_path('hd.mkv')] = _hdSdr;
      for (final VideoSpecFilter f in <VideoSpecFilter>[
        VideoSpecFilter.uhd4k,
        VideoSpecFilter.hdr,
      ]) {
        filters.setSpecFilters(<VideoSpecFilter>{f});
        expect(local(_book(path: _path('uhd.mkv'))), isTrue, reason: '$f');
        expect(local(_book(path: _path('hd.mkv'))), isFalse, reason: '$f');
      }
    });
  });

  group('分区生效口径', () {
    test('系列归属 / 媒体类型 / 特典 / 来源在别的分区恒按「全部」，切回来还在', () {
      storedSeries = VideoSeriesFilter.inSeries;
      filters
        ..setMediaTypeFilter(VideoMediaTypeFilter.audio)
        ..setExtrasFilter(VideoExtrasFilter.extras)
        ..setSourceFilter(2);
      for (final VideoLibrarySection s in VideoLibrarySection.values) {
        section = s;
        final bool own = s == VideoLibrarySection.allVideos;
        expect(
          filters.effectiveSeriesFilter,
          own ? VideoSeriesFilter.inSeries : VideoSeriesFilter.all,
        );
        expect(
          filters.effectiveMediaTypeFilter,
          own ? VideoMediaTypeFilter.audio : VideoMediaTypeFilter.all,
        );
        expect(
          filters.effectiveExtrasFilter,
          own ? VideoExtrasFilter.extras : VideoExtrasFilter.all,
        );
        expect(filters.effectiveSourceFilter, own ? 2 : isNull);
        expect(filters.seriesFilterIsNonDefault, own);
        expect(filters.hasActivePanelFilter, own);
        expect(local(_book()), !own);
        expect(remote(), !own);
      }
    });

    test('年份 / 看完状态 / 归档 / 规格不分分区', () {
      section = VideoLibrarySection.series;
      filters.setWatchStatusFilter(VideoWatchStatusFilter.watching);
      expect(local(_book()), isFalse);
      expect(filters.hasActivePanelFilter, isTrue);
    });

    test('有搜索词时不套系列归属，空白不算；圆点仍按存的档位', () {
      storedSeries = VideoSeriesFilter.inSeries;
      searchQuery = '悲愴';
      expect(filters.effectiveSeriesFilter, VideoSeriesFilter.all);
      expect(local(_book()), isTrue);
      expect(filters.seriesFilterIsNonDefault, isTrue);
      searchQuery = '  ';
      expect(filters.effectiveSeriesFilter, VideoSeriesFilter.inSeries);
    });

    test('「全部视频」默认的「非系列」不算偏离，「全部」算', () {
      storedSeries = kDefaultVideoSeriesFilter;
      expect(filters.hasActivePanelFilter, isFalse);
      storedSeries = VideoSeriesFilter.all;
      expect(filters.seriesFilterIsNonDefault, isTrue);
      expect(filters.hasActivePanelFilter, isTrue);
    });
  });

  test('清空：全部维度回分区默认值、系列归属写回偏好、退订；布局不动', () {
    filters
      ..setAllVideosLayout(VideoAllVideosLayout.list)
      ..setYearFilter(const VideoYearFilter.year(2023))
      ..setWatchStatusFilter(VideoWatchStatusFilter.completed)
      ..setArchiveFilter(VideoArchiveFilter.archived)
      ..setMediaTypeFilter(VideoMediaTypeFilter.audio)
      ..setExtrasFilter(VideoExtrasFilter.extras)
      ..setSourceFilter(2)
      ..setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.hdr})
      ..setSeriesFilter(VideoSeriesFilter.inSeries);
    expect(notified, 9, reason: '每次改动通知一次');
    expect(specs.openDemands, hasLength(1));

    filters.clearPanelFilters();

    expect(notified, 10);
    expect(filters.yearFilter.isAll, isTrue);
    expect(filters.watchStatusFilter, VideoWatchStatusFilter.all);
    expect(filters.archiveFilter, VideoArchiveFilter.all);
    expect(filters.mediaTypeFilter, VideoMediaTypeFilter.all);
    expect(filters.extrasFilter, VideoExtrasFilter.all);
    expect(filters.effectiveSourceFilter, isNull);
    expect(filters.specFilters, isEmpty);
    expect(seriesWrites.last, kDefaultVideoSeriesFilter);
    expect(filters.seriesFilter, kDefaultVideoSeriesFilter);
    expect(filters.hasActivePanelFilter, isFalse);
    expect(specs.openDemands, isEmpty, reason: '没探到的随之撤掉');
    expect(followed, isNull);
    expect(filters.allVideosLayout, VideoAllVideosLayout.list);
  });

  /// 页面里判定总发生在 build 期间、那一帧必定收尾；单测里没有 build，先要一帧。
  Future<void> endFrame(WidgetTester tester) {
    tester.binding.scheduleFrame();
    return tester.pump();
  }

  group('规格探测批队列', () {
    testWidgets('原盘：一帧内判过的路径合成一批，帧后才读盘，同盘只读一次，结论回来通知', (
      WidgetTester tester,
    ) async {
      filters.setSpecFilters(const <VideoSpecFilter>{
        VideoSpecFilter.uhdBluray,
      });
      final VideoBookRow uhd = _book(path: _bluray('Movie UHD'));
      expect(local(uhd), isFalse, reason: '还分不清 BD / UHD 时不猜');
      expect(local(uhd), isFalse);
      expect(local(_book(path: _bluray('Movie UHD', '00002'))), isFalse);
      expect(local(_book(path: _bluray('Vol1'))), isFalse);
      expect(discReads, isEmpty, reason: '不在 build 里发 IO');
      final int before = notified;

      await endFrame(tester);
      expect(discReads, <String>['Movie UHD', 'Vol1']);
      expect(notified, before + 1, reason: '整批只重筛一次');
      expect(local(uhd), isTrue);

      // 已有结论的不再排队。
      await endFrame(tester);
      expect(discReads, hasLength(2));
      expect(notified, before + 1);
    });

    testWidgets('4K / HDR：合成一批交一次，交过的不再交；后到的另成一批', (WidgetTester tester) async {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.hdr});
      local(_book(path: _path('a.mkv')));
      local(_book(path: _path('b.mkv')));
      local(_book(path: _path('a.mkv')));
      expect(specs.primed, isEmpty);

      await endFrame(tester);
      expect(specs.primed, <List<String>>[
        <String>[_path('a.mkv'), _path('b.mkv')],
      ]);

      // 仍没结论，重筛时不反复排队；新路径照常成批。
      local(_book(path: _path('a.mkv')));
      local(_book(path: _path('c.mkv')));
      await endFrame(tester);
      expect(specs.primed.skip(1), <List<String>>[
        <String>[_path('c.mkv')],
      ]);
      expect(discReads, isEmpty, reason: '没选载体档就不解析原盘');
    });

    testWidgets('被更早维度挡掉的条目不排探测', (WidgetTester tester) async {
      filters
        ..setYearFilter(const VideoYearFilter.year(2023))
        ..setSpecFilters(const <VideoSpecFilter>{
          VideoSpecFilter.hdr,
          VideoSpecFilter.bluray,
        });
      local(_book(path: _bluray('Vol1')));
      await endFrame(tester);
      expect(specs.primed, isEmpty);
      expect(discReads, isEmpty);
    });

    testWidgets('帧后回调先于它销毁：两条队列都不再发 IO', (WidgetTester tester) async {
      filters.setSpecFilters(const <VideoSpecFilter>{
        VideoSpecFilter.hdr,
        VideoSpecFilter.bluray,
      });
      local(_book(path: _bluray('Vol1')));
      final int before = notified;
      filters.dispose();
      await endFrame(tester);
      expect(specs.primed, isEmpty);
      expect(discReads, isEmpty);
      expect(notified, before);
    });

    testWidgets('解析在途时销毁：迟到的结论不通知、不抛', (WidgetTester tester) async {
      final Completer<DiscFormat?> pending = Completer<DiscFormat?>();
      readDisc = (String _) => pending.future;
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.bluray});
      local(_book(path: _bluray('Vol1')));
      await endFrame(tester);
      expect(discReads, <String>['Vol1']);
      final int before = notified;

      filters.dispose();
      pending.complete(DiscFormat.bluray);
      await endFrame(tester);

      expect(discs.isResolved(_bluray('Vol1')), isTrue);
      expect(tester.takeException(), isNull);
      expect(notified, before);
    });
  });

  group('规格服务订阅', () {
    test('含 4K / HDR 才订阅，重复设置不叠加，去掉就退订', () {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      filters.setSpecFilters(const <VideoSpecFilter>{
        VideoSpecFilter.uhd4k,
        VideoSpecFilter.hdr,
      });
      expect(specs.openDemands, hasLength(1));
      expect(
        specs.openDemands.single.retries,
        2,
        reason: '用户动这一档 = 明示要结果，没探成的再试',
      );
      int before = notified;
      specs.emit();
      expect(notified, before + 1, reason: '探测结论回来要重筛');

      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.dvd});
      expect(specs.openDemands, isEmpty);
      before = notified;
      specs.emit();
      expect(notified, before);
    });

    testWidgets('BUG-6836 筛选开着时换库：当场改跟新服务，条目在新服务上重新判、重新交', (
      WidgetTester tester,
    ) async {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final VideoBookRow book = _book(path: _path('a.mkv'));
      local(book);
      await endFrame(tester);
      specs.resolved[_path('a.mkv')] = _uhdHdr;
      expect(local(book), isTrue);

      int before = notified;
      final _FakeSpecs old = swapSpecs();
      expect(old.openDemands, isEmpty);
      expect(specs.openDemands, hasLength(1));
      expect(notified, before + 1, reason: '旧库的结论不作数了，要重筛');

      expect(local(book), isFalse);
      await endFrame(tester);
      expect(specs.primed, <List<String>>[
        <String>[_path('a.mkv')],
      ], reason: '在旧服务上交过不算数');

      before = notified;
      old.emit();
      expect(notified, before);
      specs.emit();
      expect(notified, before + 1);
    });

    testWidgets('攒好的批在帧后交给那一刻的服务；期间关掉筛选就不交', (WidgetTester tester) async {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      local(_book(path: _path('a.mkv')));
      final _FakeSpecs old = swapSpecs();
      await endFrame(tester);
      expect(old.primed, isEmpty);
      expect(specs.primed, hasLength(1));

      local(_book(path: _path('b.mkv')));
      filters.setSpecFilters(const <VideoSpecFilter>{});
      await endFrame(tester);
      expect(specs.primed, hasLength(1));
      expect(tester.takeException(), isNull);
    });

    test('没开 4K / HDR 时换库：不碰任何一个服务', () {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.dvd});
      final int before = notified;
      final _FakeSpecs old = swapSpecs();
      expect(old.openDemands, isEmpty);
      expect(specs.openDemands, isEmpty);
      expect(notified, before);
    });

    test('销毁即退订，迟到的规格通知到不了', () {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.hdr});
      final _FakeDemand demand = specs.openDemands.single;
      final int before = notified;
      filters.dispose();
      expect(specs.openDemands, isEmpty);
      expect(followed, isNull);
      demand.onSettled!(const <String, VideoProbeFacts?>{'x.mkv': _uhdHdr});
      demand.onInvalidated!();
      filters.setActive(false);
      expect(notified, before);
      expect(demand.paused, isFalse);
    });

    test('BUG-6845 不在眼前：需求暂停、结论只记一笔；回来补一次重筛', () {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final int revision = filters.specResultsRevision;
      filters.setActive(false);
      expect(specs.openDemands.single.paused, isTrue);
      final int before = notified;
      specs
        ..emit()
        ..emit();
      expect(notified, before);

      final int retries = specs.openDemands.single.retries;
      filters.setActive(true);
      expect(specs.openDemands.single.paused, isFalse);
      expect(specs.openDemands.single.retries, retries + 1);
      expect(notified, before + 1);
      expect(filters.specResultsRevision, revision + 1);

      filters
        ..setActive(false)
        ..setActive(true);
      expect(notified, before + 1, reason: '期间没有新结论就不重筛');
    });

    test('BUG-6845 不在眼前时换服务：新需求也停着', () {
      filters
        ..setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k})
        ..setActive(false);
      final int before = notified;
      swapSpecs();
      expect(specs.openDemands.single.paused, isTrue);
      expect(notified, before);
      filters.setActive(true);
      expect(notified, before + 1);
    });

    test('BUG-6845 一轮没完时成批重筛：搁下的也算进展，同一个反复搁下只算一个', () {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final _FakeDemand demand = specs.openDemands.single..isIdle = false;
      final int before = notified;
      specs.emit();
      expect(notified, before + 1, reason: '第一条命中立刻上墙');

      // 这一批要攒够 2 个文件。
      specs.emit();
      expect(notified, before + 1);
      demand.onDeferred!('y.mkv');
      expect(notified, before + 2);

      // 下一批 4 个：反复搁下的同一个文件凑不满它。
      specs.emit();
      for (int i = 0; i < 8; i++) {
        demand.onDeferred!('y.mkv');
      }
      expect(notified, before + 2);
      demand
        ..onDeferred!('z.mkv')
        ..onDeferred!('w.mkv');
      expect(notified, before + 3);

      // 没有新命中就不重筛；这一轮收尾时零头也刷出来。
      for (int i = 0; i < 40; i++) {
        demand.onDeferred!('$i.mkv');
      }
      expect(notified, before + 3);
      demand.isIdle = true;
      specs.emit();
      expect(notified, before + 4);
    });

    test('文件被换掉：不管命不命中都重筛', () {
      filters.setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final int before = notified;
      specs.openDemands.single.onInvalidated!();
      expect(notified, before + 1);
    });
  });

  // 真服务（探测入口换掉、文件与库是真的）：筛选与服务之间的记账对不对，替身看不出来。
  group('BUG-6835 每个文件都要等到结论', () {
    late Directory dir;
    late FushiDatabase db;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('fushi_spec_filter');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
    });

    VideoLibraryFilterController wire(VideoSpecsService service) {
      final VideoLibraryFilterController real = VideoLibraryFilterController(
        section: () => section,
        searchQuery: () => searchQuery,
        sourcesById: () => sources,
        readSeriesFilter: () => VideoSeriesFilter.all,
        writeSeriesFilter: (_) {},
        discFormats: () => discs,
        followSpecs: (void Function(VideoSpecsService) onService) {
          onService(service);
          return () {};
        },
      );
      addTearDown(() async {
        real.dispose();
        service.dispose();
        await db.close();
        dir.deleteSync(recursive: true);
      });
      return real;
    }

    List<VideoBookRow> files(int count) => <VideoBookRow>[
      for (int i = 0; i < count; i++)
        _book(
          path: (File(
            p.join(dir.path, 'v$i.mkv'),
          )..writeAsStringSync('x')).path,
        ),
    ];

    testWidgets('条目比视口队列的容量还多：一条不漏', (WidgetTester tester) async {
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String _) async => _uhdHdr,
      );
      filters = wire(service)
        ..setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final List<VideoBookRow> books = files(kVideoSpecsQueueCapacity + 44);
      await pumpRealUntil(tester, () {
        tester.binding.scheduleFrame();
        return books.where(local).length == books.length;
      }, what: '全部条目命中 4K');
    });

    testWidgets('没探成的文件被替换后：筛选还开着就会补探', (WidgetTester tester) async {
      int probes = 0;
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String _) async =>
            probes++ == 0 ? VideoProbeFacts.unavailable : _uhdHdr,
      );
      filters = wire(service)
        ..setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final VideoBookRow book = files(1).single;
      await pumpRealUntil(
        tester,
        () {
          tester.binding.scheduleFrame();
          local(book);
          return probes == 1;
        },
        what: '第一次探测',
        minRounds: 20,
      );
      expect(local(book), isFalse);
      expect(probes, 1, reason: '重筛不等于重探');

      unawaited(
        service.invalidate(rootRegistry.localPathOrEmpty(book.videoPath)),
      );
      await pumpRealUntil(tester, () {
        tester.binding.scheduleFrame();
        return local(book);
      }, what: '补探出 4K');
      expect(probes, 2);
    });

    testWidgets('BUG-6845 结论成批重筛：全库命中时通知次数远少于文件数', (WidgetTester tester) async {
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String _) async => _uhdHdr,
      );
      filters = wire(service)
        ..setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final List<VideoBookRow> books = files(200);
      int refilters = 0;
      filters.addListener(() => refilters++);
      await pumpRealUntil(tester, () {
        tester.binding.scheduleFrame();
        return books.where(local).length == books.length;
      }, what: '全部条目命中 4K');
      expect(refilters, lessThan(30));
    });

    testWidgets('BUG-6845 没有命中的结论不重筛', (WidgetTester tester) async {
      final VideoSpecsService service = VideoSpecsService(
        db,
        probe: (String _) async => _hdSdr,
      );
      filters = wire(service)
        ..setSpecFilters(const <VideoSpecFilter>{VideoSpecFilter.uhd4k});
      final List<VideoBookRow> books = files(20);
      int refilters = 0;
      filters.addListener(() => refilters++);
      await pumpRealUntil(tester, () {
        tester.binding.scheduleFrame();
        books.forEach(local);
        return books.every(
          (VideoBookRow b) =>
              service.isResolved(rootRegistry.localPathOrEmpty(b.videoPath)),
        );
      }, what: '全部得出结论');
      expect(refilters, 0);
    });
  });
}
