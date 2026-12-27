// 「上传只有确认框这一个出口」扫整棵 lib。
// tests-for-changes: fushi/lib/**
import 'dart:async';
import 'dart:io';

import 'package:crop_image/crop_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/crop_image_dialog_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/visual_search/visual_search_dialog.dart';
import 'package:fushi/src/visual_search/visual_search_flow.dart';
import 'package:fushi/src/visual_search/visual_search_service.dart';
import 'package:fushi_core/fushi_core.dart'
    show createScratchTempSync, scratchSessionDirectory;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/source_corpus.dart';

/// 图片搜索「确认前不传图片」（反馈 GmRP58c-0v）。
class _FakeClient implements VisualSearchClient {
  final List<(VisualSearchService, Uint8List)> uploads =
      <(VisualSearchService, Uint8List)>[];
  Exception? failure;
  Completer<Uri>? gate;
  bool closed = false;

  static final Uri result = Uri.parse('https://results.example/1');

  @override
  Future<Uri> upload(VisualSearchService service, Uint8List jpeg) async {
    uploads.add((service, jpeg));
    final Exception? error = failure;
    if (error != null) throw error;
    return gate == null ? result : gate!.future;
  }

  @override
  void close() => closed = true;
}

void main() {
  final Uint8List jpeg = img.encodeJpg(img.Image(width: 40, height: 20));
  late _FakeClient client;
  late int created;
  late List<Uri> launched;
  late bool launchOk;

  setUp(() {
    client = _FakeClient();
    created = 0;
    launched = <Uri>[];
    launchOk = true;
  });

  final Finder upload = find.byKey(
    const ValueKey<String>('visual_search_upload'),
  );
  final Finder cancel = find.byKey(
    const ValueKey<String>('visual_search_cancel'),
  );

  Future<void> open(WidgetTester tester, {bool apple = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: <ThemeExtension<dynamic>>[
            if (apple)
              const FushiGlassTheme(FushiGlassMaterial.off, glassDesign: true),
          ],
        ),
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => VisualSearchDialog(
                jpeg: jpeg,
                createClient: () {
                  created++;
                  return client;
                },
                launch: (Uri url) async {
                  launched.add(url);
                  return launchOk;
                },
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  for (final bool apple in <bool>[false, true]) {
    testWidgets('${apple ? 'Apple' : 'MD3'}：先预览要发的图、写明服务名与域名；取消则从未建过上传客户端', (
      WidgetTester tester,
    ) async {
      await open(tester, apple: apple);
      final Image preview = tester.widget<Image>(
        find.byKey(const ValueKey<String>('visual_search_preview')),
      );
      expect((preview.image as MemoryImage).bytes, same(jpeg));
      expect(
        find.text(
          t.visual_search_confirm_body(
            service: 'Google Lens',
            host: 'lens.google.com',
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(find.byType(VisualSearchDialog), findsNothing);
      expect(created, 0);
      expect(launched, isEmpty);
    });
  }

  testWidgets('回车落在取消上：不会误发', (WidgetTester tester) async {
    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(created, 0);
  });

  testWidgets('换服务后确认：上传的就是预览那份字节，打开结果页并关框', (WidgetTester tester) async {
    await open(tester);
    await tester.tap(find.text('Bing'));
    await tester.pumpAndSettle();
    expect(created, 0, reason: '换服务不联网');
    expect(find.textContaining('www.bing.com'), findsOneWidget);
    await tester.tap(upload);
    await tester.pumpAndSettle();
    expect(client.uploads.single.$1, VisualSearchService.bing);
    expect(client.uploads.single.$2, same(jpeg));
    expect(launched, <Uri>[_FakeClient.result]);
    expect(find.byType(VisualSearchDialog), findsNothing);
    expect(client.closed, isTrue);
  });

  testWidgets('上传失败：留在框里说明，可以重试', (WidgetTester tester) async {
    client.failure = const VisualSearchException(
      VisualSearchFailure.unreachable,
    );
    await open(tester);
    await tester.tap(upload);
    await tester.pumpAndSettle();
    expect(
      find.text(t.visual_search_upload_failed(service: 'Google Lens')),
      findsOneWidget,
    );
    expect(launched, isEmpty);
    client.failure = null;
    await tester.tap(upload);
    await tester.pumpAndSettle();
    expect(launched, hasLength(1));
  });

  testWidgets('打不开浏览器：重试只重开结果页，不再上传一次', (WidgetTester tester) async {
    launchOk = false;
    await open(tester);
    await tester.tap(upload);
    await tester.pumpAndSettle();
    expect(find.text(t.visual_search_browser_failed), findsOneWidget);
    launchOk = true;
    await tester.tap(upload);
    await tester.pumpAndSettle();
    expect(client.uploads, hasLength(1));
    expect(launched, hasLength(2));
    expect(find.byType(VisualSearchDialog), findsNothing);
  });

  testWidgets('上传途中取消：中止连接，之后也不弹浏览器', (WidgetTester tester) async {
    client.gate = Completer<Uri>();
    await open(tester);
    await tester.tap(upload);
    await tester.pump();
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(client.closed, isTrue);
    client.gate!.complete(_FakeClient.result);
    await tester.pumpAndSettle();
    expect(launched, isEmpty);
  });

  Set<String> cropFiles() => <String>{
    for (final File f in scratchSessionDirectory().listSync().whereType<File>())
      if (f.path.contains('fushi_crop_')) f.path,
  };

  Future<void> openCropAfterOcrFailure(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => unawaited(
              offerVisualSearchAfterOcr(
                context,
                reason: t.floating_ball_ocr_empty,
                bytes: jpeg,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text(t.floating_ball_ocr_empty), findsOneWidget);
    expect(find.byType(CropImageDialogPage), findsNothing);
    await tester.tap(find.text(t.visual_search_ocr_offer_confirm));
    // 落临时件与解码源图都是真实异步。
    await pumpRealUntil(
      tester,
      () =>
          find.byType(CropImageDialogPage).evaluate().isNotEmpty &&
          find.text(t.floating_ball_ocr_empty).evaluate().isEmpty &&
          tester
                  .widget<CropImage>(find.byType(CropImage))
                  .controller!
                  .getImage() !=
              null,
      what: '裁切框打开且源图就绪',
      pumpStep: const Duration(milliseconds: 20),
    );
  }

  Finder cropAction(String label) => find.descendant(
    of: find.byType(CropImageDialogPage),
    matching: find.text(label),
  );

  testWidgets('识字失败后的提示：先问，再裁切；裁切里取消就到此为止', (WidgetTester tester) async {
    await openCropAfterOcrFailure(tester);
    await tester.tap(cropAction(t.dialog_cancel));
    await pumpRealUntil(
      tester,
      () => find.byType(CropImageDialogPage).evaluate().isEmpty,
      what: '裁切框关闭',
      pumpStep: const Duration(milliseconds: 20),
    );
    expect(find.byType(VisualSearchDialog), findsNothing);
  });

  testWidgets('裁切完进确认框，预览的是裁出来的 JPEG；盘上不留裁切件', (WidgetTester tester) async {
    final Set<String> before = cropFiles();
    await openCropAfterOcrFailure(tester);
    await tester.tap(cropAction(t.dialog_crop));
    await pumpRealUntil(
      tester,
      () => find.byType(VisualSearchDialog).evaluate().isNotEmpty,
      what: '确认框打开',
      pumpStep: const Duration(milliseconds: 20),
    );
    final Uint8List shown = tester
        .widget<VisualSearchDialog>(find.byType(VisualSearchDialog))
        .jpeg;
    expect(img.decodeJpg(shown), isNotNull);
    expect(cropFiles().difference(before), isEmpty, reason: '裁切件读完就删');
  });

  testWidgets('裁好还没用的那张（制卡编辑器拿着）不会被下一次裁切删掉', (WidgetTester tester) async {
    final Directory support = createScratchTempSync('visual_search_test_');
    addTearDown(() => support.deleteSync(recursive: true));
    final TestDefaultBinaryMessenger messenger =
        tester.binding.defaultBinaryMessenger;
    const MethodChannel paths = MethodChannel(
      'plugins.flutter.io/path_provider',
    );
    messenger.setMockMethodCallHandler(paths, (_) async => support.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final File source = File('${support.path}/source.jpg')
      ..writeAsBytesSync(jpeg);
    final List<File?> results = <File?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async =>
                results.add(await showCropImageDialog(context, source)),
            child: const Text('open'),
          ),
        ),
      ),
    );
    Future<File> cropOnce() async {
      final int done = results.length;
      await tester.tap(find.text('open'));
      // 先走完弹框转场（解码中的转圈让 pumpAndSettle 停不下来），再等源图解码。
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await pumpRealUntil(
        tester,
        () =>
            tester
                .widget<CropImage>(find.byType(CropImage))
                .controller!
                .getImage() !=
            null,
        what: '源图就绪',
        pumpStep: const Duration(milliseconds: 20),
      );
      await tester.tap(cropAction(t.dialog_crop));
      await pumpRealUntil(
        tester,
        () => results.length > done,
        what: '裁好',
        pumpStep: const Duration(milliseconds: 20),
      );
      // 关框转场走完，下一次才点得到按钮。
      await tester.pump(const Duration(seconds: 1));
      return results.last!;
    }

    final File held = await cropOnce();
    addTearDown(() => held.deleteSync());
    final File next = await cropOnce();
    expect(next.path, isNot(held.path));
    expect(img.decodePng(held.readAsBytesSync()), isNotNull);
    await tester.runAsync(() => discardCroppedImage(next));
    expect(next.existsSync(), isFalse);
    expect(held.existsSync(), isTrue);
  });

  test('上传只有确认框这一个出口', () {
    final List<String> users = <String>[
      for (final SourceFile source in dartSourcesUnder('lib'))
        if (source.text.contains('HttpVisualSearchClient'))
          source.path.replaceAll('\\', '/').split('/').last,
    ]..sort();
    expect(users, <String>[
      'visual_search_dialog.dart',
      'visual_search_service.dart',
    ]);
  });
}
