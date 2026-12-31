import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_model_ports.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_moss_cli.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_settings.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:material_ui/material_ui.dart';

class _Moss implements VideoSubtitleMossPort {
  _Moss(this.disk);

  int disk;
  int deletes = 0;

  /// 非 null 时 status 抛这个错误。
  String? statusFailure;

  @override
  Future<VideoSubtitleMossState> status(MossBackendPreference backend) async {
    final String? failure = statusFailure;
    if (failure != null) throw StateError(failure);
    return VideoSubtitleMossState(
      ready: disk > 0,
      totalBytes: 3000,
      obtainedBytes: disk,
      unavailableReason: unavailable,
    );
  }

  @override
  Stream<ModelAssetProgress> ensure(MossBackendPreference backend) =>
      const Stream<ModelAssetProgress>.empty();

  @override
  Stream<ModelAssetProgress>? resumeEnsure() => null;

  /// 控制通道用：起跑次数、进行中的进度、上次失败原因、本机用不了的原因。
  int starts = 0;
  ModelAssetProgress? running;
  String? failure;
  String? unavailable;

  @override
  bool start(MossBackendPreference backend) {
    if (running != null) return false;
    starts++;
    running = const ModelAssetProgress(
      receivedBytes: 0,
      totalBytes: 3000,
      currentItem: null,
      cancelling: false,
    );
    return true;
  }

  @override
  ModelAssetProgress? progress() => running;

  @override
  String? lastError() => failure;

  @override
  Future<int> diskBytes() async => disk;

  @override
  Future<int> delete() async {
    deletes++;
    final int freed = disk;
    disk = 0;
    return freed;
  }
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    _Moss moss, {
    MossBackendPreference backend = MossBackendPreference.auto,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VideoSubtitleMossSettingsRow(backend: backend, port: moss),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('读状态失败后再读成功：错误清掉、出现下载钮（不会一直停在错误上）', (WidgetTester tester) async {
    final _Moss moss = _Moss(0)..statusFailure = 'probe exploded';
    await pump(tester, moss);
    expect(find.textContaining('probe exploded'), findsOneWidget);
    final Finder download = find.byKey(
      const ValueKey<String>('video-subtitle-moss-files-download'),
    );
    expect(download, findsNothing);

    moss.statusFailure = null;
    await pump(tester, moss, backend: MossBackendPreference.cuda);
    expect(find.textContaining('probe exploded'), findsNothing);
    expect(
      find.text(
        t.video_subtitle_ai_moss_missing(size: FushiByteFormat.bytes(3000)),
      ),
      findsOneWidget,
    );
    expect(download, findsOneWidget);
  });

  testWidgets('盘上没有 MOSS 文件：不给删除', (WidgetTester tester) async {
    await pump(tester, _Moss(0));
    expect(
      find.byKey(const ValueKey<String>('video-subtitle-moss-files-delete')),
      findsNothing,
    );
  });

  testWidgets('删除：确认框写清大小；取消不删，确认后删除并刷新为未下载', (WidgetTester tester) async {
    final _Moss moss = _Moss(2 * 1024 * 1024);
    await pump(tester, moss);
    final Finder delete = find.byKey(
      const ValueKey<String>('video-subtitle-moss-files-delete'),
    );
    expect(delete, findsOneWidget);

    await tester.tap(delete);
    await tester.pumpAndSettle();
    final String message = t.video_subtitle_ai_moss_delete_confirm(
      size: FushiByteFormat.bytes(2 * 1024 * 1024),
    );
    expect(find.text(message), findsOneWidget);
    // 点面板外就是取消。
    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();
    expect(moss.deletes, 0);

    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-confirm-popover-action')),
    );
    await tester.pumpAndSettle();
    expect(moss.deletes, 1);
    expect(delete, findsNothing);
    expect(
      find.text(
        t.video_subtitle_ai_moss_missing(size: FushiByteFormat.bytes(3000)),
      ),
      findsOneWidget,
    );
  });

  group('控制通道 models.video_subtitle.moss_files', () {
    const MossBackendPreference backend = MossBackendPreference.auto;

    test('status：就绪 / 缺多少 / 盘上占用 / 进度 / 上次失败', () async {
      final _Moss moss = _Moss(0)..failure = 'net down';
      final Map<String, Object?> s = await videoSubtitleMossForCli(
        moss,
        backend,
        null,
      );
      expect(s['ready'], isFalse);
      expect(s['remainingBytes'], 3000);
      expect(s['downloading'], isFalse);
      expect(s['lastError'], 'net down');
    });

    test('download：后台起跑返回 started，再跑一次不另起；就绪 / 用不了不起跑', () async {
      final _Moss moss = _Moss(0);
      final Map<String, Object?> first = await videoSubtitleMossForCli(
        moss,
        backend,
        'download',
      );
      expect(first['started'], isTrue);
      expect(first['hint'], contains('op=status'));
      final Map<String, Object?> again = await videoSubtitleMossForCli(
        moss,
        backend,
        'download',
      );
      expect(again['alreadyRunning'], isTrue);
      expect(moss.starts, 1);
      final Map<String, Object?> status = await videoSubtitleMossForCli(
        moss,
        backend,
        'status',
      );
      expect(status['downloading'], isTrue);
      expect((status['progress']! as Map<String, Object?>)['totalBytes'], 3000);

      expect(
        (await videoSubtitleMossForCli(
          _Moss(3000),
          backend,
          'download',
        ))['ready'],
        isTrue,
      );
      expect(
        () => videoSubtitleMossForCli(
          _Moss(0)..unavailable = 'no gpu',
          backend,
          'download',
        ),
        throwsStateError,
      );
    });

    test('delete：走端口同一个 delete；下载中拒；未知 op 给 ArgumentError', () async {
      final _Moss moss = _Moss(2500);
      final Map<String, Object?> out = await videoSubtitleMossForCli(
        moss,
        backend,
        'delete',
      );
      expect(out['freedBytes'], 2500);
      expect(moss.deletes, 1);
      final _Moss busy = _Moss(0)..start(backend);
      expect(
        () => videoSubtitleMossForCli(busy, backend, 'delete'),
        throwsStateError,
      );
      expect(
        () => videoSubtitleMossForCli(moss, backend, 'wipe'),
        throwsArgumentError,
      );
      final SettingsCliAction action = videoSubtitleMossFilesCliAction(
        port: moss,
      );
      expect(
        action.needsConfirm(const <String, String>{'op': 'delete'}),
        isTrue,
      );
      expect(
        action.needsConfirm(const <String, String>{'op': 'download'}),
        isFalse,
      );
    });
  });
}
