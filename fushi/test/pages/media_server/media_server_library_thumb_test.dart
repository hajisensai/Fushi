import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_home_view.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_session.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_widgets.dart';
import 'package:fushi/src/sync/remote_cover_cache.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';

import '../../helpers/pump_real_until.dart';
import 'fake_media_server_browser.dart';

/// 左栏媒体库缩略图的封面回退（BUG-2602）：库自身没图、或服务器**声称**有图但
/// 图片端点 404（UHD Media Server 兼容层的真实形态：16 个库全报
/// `ImageTags.Primary`，其中 4 个任何取图变体都 404），都要用库里条目的海报顶上，
/// 而不是只剩一个类型图标。
void main() {
  late Directory coverDir;

  setUpAll(() {
    coverDir = Directory.systemTemp.createTempSync('fushi-library-card-covers');
  });

  setUp(() {
    LocaleSettings.setLocale(AppLocale.zhCn);
    RemoteCoverCache.debugSetDirResolver(() async => coverDir);
  });

  tearDownAll(() {
    RemoteCoverCache.debugSetDirResolver(null);
    coverDir.deleteSync(recursive: true);
  });

  const MediaServerLibrary noCover = MediaServerLibrary(
    id: 'lib-nocover',
    name: '国产动漫',
    kind: MediaServerLibraryKind.tvShows,
  );
  const MediaServerLibrary lyingCover = MediaServerLibrary(
    id: 'lib-404',
    name: '追新',
    kind: MediaServerLibraryKind.tvShows,
    hasCover: true,
  );

  Widget harness(Widget child) {
    return TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: Center(child: SizedBox.square(dimension: 36, child: child)),
        ),
      ),
    );
  }

  testWidgets('库无封面 → 用第一张有海报的条目（跳过无图条目），不请求库封面', (WidgetTester tester) async {
    final _CoverFakeBrowser browser = _CoverFakeBrowser();
    await tester.pumpWidget(
      harness(
        MediaServerLibraryThumb(
          browser: browser,
          library: noCover,
          fallbackItems: <MediaServerItem>[
            _series('s1', hasCover: false),
            _series('s2'),
            _series('s3'),
          ],
        ),
      ),
    );
    await _settleWithImages(
      tester,
      () => browser.fetchedUrls.isNotEmpty && _noPlaceholder(),
    );

    expect(find.byType(ShelfCoverPlaceholder), findsNothing);
    expect(browser.fetchedUrls, <String>['item|s2|primary']);
  });

  testWidgets('库声称有封面但取图 404 → 换条目海报', (WidgetTester tester) async {
    final _CoverFakeBrowser browser = _CoverFakeBrowser(libraryCover404: true);
    await tester.pumpWidget(
      harness(
        MediaServerLibraryThumb(
          browser: browser,
          library: lyingCover,
          fallbackItems: <MediaServerItem>[_series('t1')],
        ),
      ),
    );
    await _settleWithImages(
      tester,
      () =>
          browser.fetchedUrls.contains('lib|lib-404') &&
          browser.fetchedUrls.contains('item|t1|primary') &&
          _noPlaceholder(),
    );

    expect(browser.fetchedUrls, contains('lib|lib-404'));
    expect(browser.fetchedUrls, contains('item|t1|primary'));
    expect(find.byType(ShelfCoverPlaceholder), findsNothing);
  });

  testWidgets('库无封面且条目也全无图 → 才画类型图标', (WidgetTester tester) async {
    await tester.pumpWidget(
      harness(
        MediaServerLibraryThumb(
          browser: _CoverFakeBrowser(),
          library: noCover,
          fallbackItems: <MediaServerItem>[_series('s1', hasCover: false)],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ShelfCoverPlaceholder), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('首页把每库一行的条目喂给左栏缩略图做回退', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final _CoverFakeBrowser browser = _CoverFakeBrowser(libraryCover404: true);
    browser.libraries.addAll(<MediaServerLibrary>[noCover, lyingCover]);
    browser.children['lib-nocover'] = <MediaServerItem>[_series('a1')];
    browser.children['lib-404'] = <MediaServerItem>[_series('b1')];

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: MediaServerHomeView(
              session: MediaServerSession(
                browser: browser,
                play: (BuildContext _, MediaServerPlayRequest __) {},
              ),
            ),
          ),
        ),
      ),
    );
    Finder railEntry(String id) =>
        find.byKey(ValueKey<String>('media-server-rail-library-$id'));
    bool shows(String id, Type type) => find
        .descendant(of: railEntry(id), matching: find.byType(type))
        .evaluate()
        .isNotEmpty;
    await _settleWithImages(
      tester,
      () => <String>['lib-nocover', 'lib-404'].every(
        (String id) => shows(id, Image) && !shows(id, ShelfCoverPlaceholder),
      ),
    );

    for (final String id in <String>['lib-nocover', 'lib-404']) {
      final Finder entry = find.byKey(
        ValueKey<String>('media-server-rail-library-$id'),
      );
      expect(entry, findsOneWidget);
      expect(
        find.descendant(of: entry, matching: find.byType(Image)),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: entry,
          matching: find.byType(ShelfCoverPlaceholder),
        ),
        findsNothing,
      );
    }
  });
}

MediaServerItem _series(String id, {bool hasCover = true}) => MediaServerItem(
  id: id,
  name: 'Series $id',
  type: MediaServerItemType.series,
  hasCover: hasCover,
);

bool _noPlaceholder() => find.byType(ShelfCoverPlaceholder).evaluate().isEmpty;

/// 让真实的 `RemoteCoverImage` 读盘 / 拉网 / 解码在 FakeAsync 之外跑，直到 [done]；成立后
/// 再多转几轮，给「取到却解不出、又换回占位」留出露面的机会。
Future<void> _settleWithImages(
  WidgetTester tester,
  bool Function() done,
) async {
  await tester.pumpAndSettle();
  await pumpRealUntil(
    tester,
    done,
    what: '媒体库缩略图落定',
    realStep: const Duration(milliseconds: 20),
    pumpStep: const Duration(milliseconds: 50),
    minRounds: 10,
  );
  await tester.pumpAndSettle();
}

/// 1×1 透明 PNG：让条目海报真的解码出来（拼贴列不走 errorBuilder）。
final Uint8List _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

/// 有封面的假浏览器：条目海报按 `hasCover` 给 URL 并真的返回一张 PNG；库封面
/// 按 `hasCover` 给 URL，[libraryCover404] 时取图抛（= 真服务器的 404）。
class _CoverFakeBrowser extends FakeMediaServerBrowser {
  _CoverFakeBrowser({this.libraryCover404 = false})
    : super(serverId: 'fake:covers');

  final bool libraryCover404;
  final List<String> fetchedUrls = <String>[];

  @override
  String? coverUrl(
    MediaServerItem item, {
    int maxWidth = kMediaServerCoverMaxWidth,
    MediaServerImageKind kind = MediaServerImageKind.primary,
  }) => item.hasCover ? 'item|${item.id}|${kind.name}' : null;

  @override
  String? libraryCoverUrl(
    MediaServerLibrary library, {
    int maxWidth = kMediaServerCoverMaxWidth,
  }) => library.hasCover ? 'lib|${library.id}' : null;

  @override
  Future<Uint8List> fetchRemoteCover(String coverUrl) async {
    fetchedUrls.add(coverUrl);
    if (coverUrl.startsWith('lib|') && libraryCover404) {
      throw StateError('404 $coverUrl');
    }
    return _onePixelPng;
  }
}
