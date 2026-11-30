import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/main.dart' show FushiReaderApp;
import 'package:fushi/src/media/media_item.dart' show MediaItem;
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show ReaderFushiSource, bookLastReadAtProvider;
import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:fushi/src/pages/implementations/home_page.dart'
    show HomePage, HomeTab;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderFushiPage;
import 'package:fushi/src/pages/implementations/reader_pdf_page.dart'
    show ReaderPdfPage;
import 'package:fushi/src/pdf/pdf_importer.dart';
import 'package:fushi/src/reader/reader_page_spread.dart' show ReaderPageSpread;
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi_audio/fushi_audio.dart' show Bookmark;
import 'package:fushi_core/fushi_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/library_fixture.dart' show readyAppModel, seedReaderBook;
import 'helpers/observe_capture.dart';
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// BUG-5630 真 app 回归探针：开书不翻页就关不得换新 `reader_positions.updatedAt`。
///
/// 阅读位置跨设备按 `updatedAt` 新者胜、书架 / 首页「最近阅读」也按它排，所以「只打开」
/// 若照样换戳，这台设备会盖掉别的设备更远的进度、把书顶到最近阅读前面。本探针走真
/// app 的开书 / 关书链（[AppModel.openMedia] → 阅读页 → 系统返回 `handlePopRoute` →
/// PopScope → flush），每一步前后读真库的位置行：
///
/// - 三种 view mode（paginated / continuous / vn）各一本书：首开即关建行；读到长章
///   中段后另开一本「诱饵书」翻一页让它成为最近阅读；再开本书等 4 s 不翻页就关 → 行
///   四列（含 updatedAt）原样、最近阅读顺序不变；翻一页再关 → 行移动、戳变大；把行改
///   成同步采用来的形态（精确锚 -1、旧戳）再开即关 → 戳原样；经书签打开 → 新位置照常
///   落盘、换新戳。
/// - 双页（paginated + 横排 + spread=double）：本排版落下的存档开即关 → 原样；另记一条
///   「换成单页排版再开即关」的刻画（已知残余，只记录不判红）。
/// - PDF：首开建行；翻到第 3 页关；再开即关 → 原样；翻一页关 → 移动、戳变大。
///
/// 翻页一律合成按键（PageDown，焦点驱动）；PDF 若键盘不翻页，退回阅读页遥控
/// [ReaderSessionRemote.turnPage]（与翻页条 / 控制通道同一个 goToPage），日志里写明。
///
/// Run (from fushi/):
///   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -File
///     tool/run_windows_itest.ps1
///     integration_test/reader_position_unchanged_save_probe_itest.dart

const Key _kWebViewKey = ValueKey<String>('fushi_webview');
const Key _kContentReadyKey = ValueKey<String>('fushi_content_ready');
const List<String> _kViewModes = <String>['paginated', 'continuous', 'vn'];
const int _kLongChapter = 6; // chapter_07_long
const int _kBookmarkChapter = 3; // chapter_04_ruby
const Duration _kPeek = Duration(seconds: 4);

/// 位置行的四列快照。
class _Pos {
  const _Pos(this.section, this.norm, this.charOffset, this.updatedAt);

  final int section;
  final int norm;
  final int charOffset;
  final int updatedAt;

  bool sameColumns(_Pos o) =>
      section == o.section &&
      norm == o.norm &&
      charOffset == o.charOffset &&
      updatedAt == o.updatedAt;

  bool samePlace(_Pos o) => section == o.section && norm == o.norm;

  Map<String, int> toJson() => <String, int>{
    'section': section,
    'norm': norm,
    'charOffset': charOffset,
    'updatedAt': updatedAt,
  };

  @override
  String toString() => jsonEncode(toJson());
}

class _Check {
  _Check(this.label);

  final String label;
  final List<String> failures = <String>[];
  late final _LoggedEvidence evidence = _LoggedEvidence(label);

  void expectThat(bool ok, String what) {
    if (!ok) {
      failures.add('$label: $what');
      debugPrint('[rpus]   x $label: $what');
    }
  }
}

/// 证据表：每记一条立刻打印，跑到一半卡住 / 超时也留得下已测到的数据。
class _LoggedEvidence extends MapBase<String, Object?> {
  _LoggedEvidence(this._label);

  final String _label;
  final Map<String, Object?> _inner = <String, Object?>{};

  @override
  Object? operator [](Object? key) => _inner[key];

  @override
  void operator []=(String key, Object? value) {
    _inner[key] = value;
    debugPrint('[rpus] $_label $key ${jsonEncode(value)}');
  }

  @override
  void clear() => _inner.clear();

  @override
  Iterable<String> get keys => _inner.keys;

  @override
  Object? remove(Object? key) => _inner.remove(key);
}

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  final DateTime end = DateTime.now().add(total);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<bool> _waitFor(
  WidgetTester tester,
  bool Function() ready, {
  int polls = 240,
}) async {
  for (int i = 0; i < polls; i++) {
    if (ready()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return ready();
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));

WidgetRef _ref(WidgetTester tester) =>
    tester.element(find.byType(FushiReaderApp)) as ConsumerStatefulElement;

Future<_Pos?> _readPos(FushiDatabase db, String uid) async {
  final ReaderPositionRow? row = await db.getReaderPosition(uid);
  if (row == null) return null;
  return _Pos(
    row.sectionIndex,
    row.normCharOffset,
    row.charOffset,
    row.updatedAt,
  );
}

Future<String> _uidOf(FushiDatabase db, String bookKey) async {
  final EpubBookRow? row = await db.getEpubBook(bookKey);
  expect(row, isNotNull, reason: 'book row for $bookKey');
  return row!.uid;
}

/// 「最近阅读」顺序（[bookLastReadAtProvider]，书架与首页继续阅读的 recency 真相源），
/// 只列 [uids] 里的书，最新的在前。
Future<List<String>> _recentOrder(
  WidgetTester tester,
  List<String> uids,
) async {
  final ProviderContainer c = _container(tester);
  c.invalidate(bookLastReadAtProvider);
  final Map<String, int> at = await c.read(bookLastReadAtProvider.future);
  final List<String> present = uids.where(at.containsKey).toList()
    ..sort((String a, String b) => at[b]!.compareTo(at[a]!));
  return present;
}

bool _epubReady() =>
    find.byKey(_kWebViewKey).evaluate().isNotEmpty &&
    find.byKey(_kContentReadyKey).evaluate().isNotEmpty &&
    ReaderFushiPage.debugEvaluateJavascript != null;

bool _readerGone() =>
    find.byType(ReaderFushiPage).evaluate().isEmpty &&
    find.byType(ReaderPdfPage).evaluate().isEmpty;

Future<bool> _openEpub(
  WidgetTester tester,
  AppModel appModel,
  String bookKey, {
  Bookmark? bookmark,
}) async {
  final MediaItem? item = await ReaderFushiSource.instance.mediaItemForBookKey(
    bookKey,
  );
  expect(item, isNotNull, reason: 'media item for $bookKey');
  unawaited(
    appModel.openMedia(
      ref: _ref(tester),
      mediaSource: ReaderFushiSource.instance,
      item: item,
      initialBookmarkJump: bookmark,
    ),
  );
  final bool ready = await _waitFor(tester, _epubReady);
  return ready;
}

/// 系统返回键（与 Android 返回 / 桌面返回快捷键同一条 `handlePopRoute` →
/// PopScope → onWillPop flush → closeMedia 链）。
Future<bool> _close(WidgetTester tester) async {
  if (_readerGone()) return true;
  unawaited(tester.binding.handlePopRoute());
  final bool gone = await _waitFor(tester, _readerGone, polls: 120);
  // 关书后的落库 / 失效在 pop 之后的微任务里收尾，留一点余量再读库。
  await _pumpFor(tester, const Duration(milliseconds: 1500));
  return gone;
}

Future<void> _pageDown(WidgetTester tester, int times) async {
  for (int i = 0; i < times; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _pumpFor(tester, const Duration(milliseconds: 700));
  }
}

Future<bool> _jumpSection(WidgetTester tester, int section) async {
  final Future<void> Function(int sectionIndex)? jump =
      ReaderFushiPage.debugJumpSection;
  if (jump == null) return false;
  await jump(section);
  final bool ready = await _waitFor(tester, _epubReady);
  await _pumpFor(tester, const Duration(milliseconds: 1500));
  return ready;
}

Future<void> _shot(WidgetTester tester, String name, _Check c) async {
  try {
    HomePage.debugSelectTab?.call(HomeTab.home);
    await _pumpFor(tester, const Duration(milliseconds: 1500));
    final ObserveShot shot = await captureFlutterFrame(tester, name);
    c.evidence['shot-$name'] = shot.path;
  } catch (e) {
    c.evidence['shot-$name'] = 'capture failed: $e';
  }
}

Future<void> _runViewMode(
  WidgetTester tester,
  AppModel appModel,
  String mode,
  String decoyKey,
  String decoyUid,
  _Check c,
) async {
  final FushiDatabase db = appModel.database;
  await ReaderFushiSource.instance.setReaderViewMode(mode);
  await _pumpFor(tester, const Duration(milliseconds: 800));

  final String bookKey = await seedReaderBook(
    tester,
    fileName: 'rpus_$mode.epub',
  );
  final String uid = await _uidOf(db, bookKey);
  final List<String> uids = <String>[uid, decoyUid];

  // ── 3. 没有存档的书：首开即关建行（与修复前相同）。
  c.evidence['0-before-first-open'] = (await _readPos(db, uid))?.toJson();
  c.expectThat(await _readPos(db, uid) == null, 'fresh book already has a row');
  c.expectThat(await _openEpub(tester, appModel, bookKey), 'first open ready');
  await _pumpFor(tester, _kPeek);
  c.expectThat(await _close(tester), 'first close');
  final _Pos? created = await _readPos(db, uid);
  c.evidence['1-after-first-open-close'] = created?.toJson();
  c.expectThat(created != null, 'first open + close did not create a row');

  // 读到长章中段，留下一个带精确锚的真实存档。
  c.expectThat(await _openEpub(tester, appModel, bookKey), 'read open ready');
  c.expectThat(await _jumpSection(tester, _kLongChapter), 'jump long chapter');
  await _pageDown(tester, 3);
  await _pumpFor(tester, const Duration(seconds: 2));
  c.expectThat(await _close(tester), 'read close');
  final _Pos? read = await _readPos(db, uid);
  c.evidence['2-after-reading-to-mid-chapter'] = read?.toJson();
  c.expectThat(
    read != null && read.section == _kLongChapter,
    'reading did not land the row in the long chapter: $read',
  );

  // 诱饵书翻一页，成为最近阅读。
  c.expectThat(await _openEpub(tester, appModel, decoyKey), 'decoy open');
  await _pageDown(tester, 1);
  await _pumpFor(tester, const Duration(seconds: 2));
  c.expectThat(await _close(tester), 'decoy close');
  final List<String> orderBefore = await _recentOrder(tester, uids);
  c.evidence['3-recent-order-before-peek'] = <String>[
    for (final String u in orderBefore) u == uid ? 'book' : 'decoy',
  ];
  await _shot(tester, 'rpus-$mode-home-before-peek', c);

  // ── 1a. 已有存档：开书等 4 s 不翻页就关 → 四列原样、最近阅读顺序不变。
  final _Pos? beforePeek = await _readPos(db, uid);
  c.expectThat(await _openEpub(tester, appModel, bookKey), 'peek open ready');
  await _pumpFor(tester, _kPeek);
  final _Pos? duringPeek = await _readPos(db, uid);
  try {
    final ObserveShot s = await captureReaderWebView('rpus-$mode-peek-reader');
    c.evidence['shot-rpus-$mode-peek-reader'] = s.path;
  } catch (e) {
    c.evidence['shot-rpus-$mode-peek-reader'] = 'capture failed: $e';
  }
  c.expectThat(await _close(tester), 'peek close');
  final _Pos? afterPeek = await _readPos(db, uid);
  final List<String> orderAfter = await _recentOrder(tester, uids);
  c.evidence['4-peek'] = <String, Object?>{
    'before': beforePeek?.toJson(),
    'during(4s after ready)': duringPeek?.toJson(),
    'after': afterPeek?.toJson(),
    'recentOrderAfter': <String>[
      for (final String u in orderAfter) u == uid ? 'book' : 'decoy',
    ],
  };
  await _shot(tester, 'rpus-$mode-home-after-peek', c);
  c.expectThat(
    beforePeek != null &&
        duringPeek != null &&
        beforePeek.sameColumns(duringPeek),
    'row changed while the book was open but not paged: '
    '$beforePeek -> $duringPeek',
  );
  c.expectThat(
    beforePeek != null &&
        afterPeek != null &&
        beforePeek.sameColumns(afterPeek),
    'open + close without paging rewrote the row: $beforePeek -> $afterPeek',
  );
  c.expectThat(
    orderBefore.join(',') == orderAfter.join(','),
    'recent order changed after a peek: $orderBefore -> $orderAfter',
  );

  // ── 1b. 翻一页再关 → 行移动、戳变大。
  c.expectThat(await _openEpub(tester, appModel, bookKey), 'page open ready');
  await _pumpFor(tester, const Duration(seconds: 2));
  await _pageDown(tester, 1);
  await _pumpFor(tester, const Duration(seconds: 2));
  c.expectThat(await _close(tester), 'page close');
  final _Pos? afterPage = await _readPos(db, uid);
  final List<String> orderAfterPage = await _recentOrder(tester, uids);
  c.evidence['5-turn-one-page'] = <String, Object?>{
    'before': afterPeek?.toJson(),
    'after': afterPage?.toJson(),
    'recentOrderAfter': <String>[
      for (final String u in orderAfterPage) u == uid ? 'book' : 'decoy',
    ],
  };
  c.expectThat(
    afterPeek != null &&
        afterPage != null &&
        !afterPeek.samePlace(afterPage) &&
        afterPage.updatedAt > afterPeek.updatedAt,
    'turning a page did not move the row with a newer stamp: '
    '$afterPeek -> $afterPage',
  );
  c.expectThat(
    orderAfterPage.isNotEmpty && orderAfterPage.first == uid,
    'reading did not move the book to the top of recent order',
  );

  // ── 2. 同步采用形态（精确锚 -1、旧戳）：开即关 → 戳原样（锚可以补上）。
  final int oldStamp = DateTime.now()
      .subtract(const Duration(days: 1))
      .millisecondsSinceEpoch;
  await db.upsertReaderPosition(
    ReaderPositionsCompanion(
      bookUid: Value(uid),
      sectionIndex: Value(afterPage!.section),
      normCharOffset: Value(afterPage.norm),
      charOffset: const Value(-1),
      updatedAt: Value(oldStamp),
    ),
  );
  final _Pos? adopted = await _readPos(db, uid);
  c.expectThat(await _openEpub(tester, appModel, bookKey), 'adopt open ready');
  await _pumpFor(tester, _kPeek);
  c.expectThat(await _close(tester), 'adopt close');
  final _Pos? afterAdoptPeek = await _readPos(db, uid);
  c.evidence['6-anchorless-peek'] = <String, Object?>{
    'before': adopted?.toJson(),
    'after': afterAdoptPeek?.toJson(),
  };
  c.expectThat(
    afterAdoptPeek != null &&
        afterAdoptPeek.updatedAt == oldStamp &&
        afterAdoptPeek.samePlace(adopted!),
    'open + close of an anchorless (sync-adopted) row re-stamped or moved it: '
    '$adopted -> $afterAdoptPeek',
  );

  // ── 4. 书签打开：新位置照常落盘、换新戳。
  final Bookmark bookmark = Bookmark(
    sectionIndex: _kBookmarkChapter,
    normCharOffset: 5000,
    label: 'rpus probe',
    createdAt: DateTime.now(),
    bookUid: uid,
  );
  final _Pos? beforeBookmark = await _readPos(db, uid);
  c.expectThat(
    await _openEpub(tester, appModel, bookKey, bookmark: bookmark),
    'bookmark open ready',
  );
  await _pumpFor(tester, _kPeek);
  c.expectThat(await _close(tester), 'bookmark close');
  final _Pos? afterBookmark = await _readPos(db, uid);
  c.evidence['7-bookmark-open'] = <String, Object?>{
    'before': beforeBookmark?.toJson(),
    'after': afterBookmark?.toJson(),
  };
  c.expectThat(
    afterBookmark != null &&
        afterBookmark.section == _kBookmarkChapter &&
        afterBookmark.updatedAt > (beforeBookmark?.updatedAt ?? 0),
    'opening via a bookmark did not save the bookmark position: '
    '$beforeBookmark -> $afterBookmark',
  );
}

/// 双页（spread）排版：一屏两页时首字取左页；存档就是本排版落下的屏首，开即关应
/// 原样。另记一条刻画：同一份存档换成单页排版再开即关（等于换了窗口宽 / 换了设备
/// 的排版漂移，BUG-5630 备注里的已知残余），只记录、不判红。
Future<void> _runSpread(
  WidgetTester tester,
  AppModel appModel,
  _Check c,
) async {
  final FushiDatabase db = appModel.database;
  final ReaderFushiSource source = ReaderFushiSource.instance;
  await source.setReaderViewMode('paginated');
  await source.setReaderWritingMode('horizontal-tb');
  await source.setReaderPageSpread(ReaderPageSpread.double);
  await _pumpFor(tester, const Duration(milliseconds: 800));

  final String bookKey = await seedReaderBook(
    tester,
    fileName: 'rpus_spread.epub',
  );
  final String uid = await _uidOf(db, bookKey);
  c.expectThat(await _openEpub(tester, appModel, bookKey), 'spread open');
  c.expectThat(await _jumpSection(tester, _kLongChapter), 'spread jump');
  await _pageDown(tester, 3);
  await _pumpFor(tester, const Duration(seconds: 2));
  c.expectThat(await _close(tester), 'spread read close');
  final _Pos? read = await _readPos(db, uid);
  c.evidence['1-after-reading-double-spread'] = read?.toJson();

  c.expectThat(await _openEpub(tester, appModel, bookKey), 'spread peek open');
  await _pumpFor(tester, _kPeek);
  try {
    final ObserveShot s = await captureReaderWebView('rpus-spread-peek-reader');
    c.evidence['shot-rpus-spread-peek-reader'] = s.path;
  } catch (e) {
    c.evidence['shot-rpus-spread-peek-reader'] = 'capture failed: $e';
  }
  c.expectThat(await _close(tester), 'spread peek close');
  final _Pos? afterPeek = await _readPos(db, uid);
  c.evidence['2-peek-double-spread'] = <String, Object?>{
    'before': read?.toJson(),
    'after': afterPeek?.toJson(),
  };
  c.expectThat(
    read != null && afterPeek != null && read.sameColumns(afterPeek),
    'double-spread open + close without paging rewrote the row: '
    '$read -> $afterPeek',
  );

  // 刻画（不判红）：同一存档换成单页排版再开即关。
  await source.setReaderPageSpread(ReaderPageSpread.single);
  await _pumpFor(tester, const Duration(milliseconds: 800));
  c.expectThat(await _openEpub(tester, appModel, bookKey), 'single peek open');
  await _pumpFor(tester, _kPeek);
  c.expectThat(await _close(tester), 'single peek close');
  final _Pos? afterLayoutChange = await _readPos(db, uid);
  c.evidence['3-characterize-peek-after-switch-to-single-page'] =
      <String, Object?>{
        'before': afterPeek?.toJson(),
        'after': afterLayoutChange?.toJson(),
        'restamped':
            afterPeek != null &&
            afterLayoutChange != null &&
            afterLayoutChange.updatedAt != afterPeek.updatedAt,
      };
}

/// 最小合法多页 PDF（Helvetica 写「Page N」），xref 偏移按字节算。
Uint8List _buildPdf(int pages) {
  final List<String> objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${<String>[for (int i = 0; i < pages; i++) '${4 + 2 * i} 0 R'].join(' ')}] /Count $pages >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  for (int i = 0; i < pages; i++) {
    final String stream = 'BT /F1 48 Tf 100 700 Td (Page ${i + 1}) Tj ET';
    objects
      ..add(
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
        '/Resources << /Font << /F1 3 0 R >> >> /Contents ${5 + 2 * i} 0 R >>',
      )
      ..add('<< /Length ${stream.length} >>\nstream\n$stream\nendstream');
  }
  final StringBuffer out = StringBuffer('%PDF-1.4\n');
  final List<int> offsets = <int>[];
  for (int i = 0; i < objects.length; i++) {
    offsets.add(latin1.encode(out.toString()).length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final int xref = latin1.encode(out.toString()).length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final int o in offsets) {
    out.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(latin1.encode(out.toString()));
}

ReaderSessionSnapshot? _pdfSnapshot() {
  final ReaderSessionSnapshot? s = readerSessionRemotes.current.value
      ?.snapshot();
  return s != null && s.kind == ReaderSessionKind.pdf ? s : null;
}

bool _pdfReady() => (_pdfSnapshot()?.pageCount ?? 0) > 0;

Future<bool> _openPdf(
  WidgetTester tester,
  AppModel appModel,
  String bookKey,
) async {
  final MediaItem? item = await ReaderFushiSource.instance.mediaItemForBookKey(
    bookKey,
  );
  expect(item, isNotNull, reason: 'media item for pdf $bookKey');
  unawaited(
    appModel.openMedia(
      ref: _ref(tester),
      mediaSource: item!.getMediaSource(appModel: appModel),
      item: item,
    ),
  );
  final bool ready = await _waitFor(tester, _pdfReady);
  await _pumpFor(tester, const Duration(seconds: 1));
  return ready;
}

/// PDF 翻一页：先发 PageDown（焦点驱动），不动再退回阅读页遥控 turnPage。
Future<String> _pdfTurn(WidgetTester tester) async {
  final int before = _pdfSnapshot()?.pageIndex ?? -1;
  await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
  await _pumpFor(tester, const Duration(milliseconds: 1500));
  if ((_pdfSnapshot()?.pageIndex ?? -1) > before) return 'key';
  // 不 await：pdfrx 的 goToPage 等翻页动画走完，测试线程不 pump 时它可能一直不完成
  // （第一版探针卡死在这里直到 30 分钟超时）。
  final Future<void>? turn = readerSessionRemotes.current.value?.turnPage(
    forward: true,
  );
  if (turn != null) unawaited(turn);
  await _pumpFor(tester, const Duration(milliseconds: 2000));
  return (_pdfSnapshot()?.pageIndex ?? -1) > before
      ? 'remote.turnPage'
      : 'none';
}

Future<void> _runPdf(WidgetTester tester, AppModel appModel, _Check c) async {
  final FushiDatabase db = appModel.database;
  final File pdf = File(p.join(Directory.systemTemp.path, 'rpus_probe.pdf'))
    ..writeAsBytesSync(_buildPdf(6));
  final String bookKey = await PdfImporter.importFromPath(
    db: db,
    filePath: pdf.path,
    fileName: 'rpus_probe.pdf',
    title: 'RPUS probe PDF',
  );
  final String uid = await _uidOf(db, bookKey);

  c.expectThat(await _readPos(db, uid) == null, 'fresh pdf already has a row');
  c.expectThat(await _openPdf(tester, appModel, bookKey), 'pdf first open');
  await _pumpFor(tester, _kPeek);
  c.expectThat(await _close(tester), 'pdf first close');
  final _Pos? created = await _readPos(db, uid);
  c.evidence['1-after-first-open-close'] = created?.toJson();

  c.expectThat(await _openPdf(tester, appModel, bookKey), 'pdf read open');
  final List<String> turnPaths = <String>[];
  for (int i = 0; i < 2; i++) {
    turnPaths.add(await _pdfTurn(tester));
  }
  await _pumpFor(tester, const Duration(seconds: 2));
  c.expectThat(await _close(tester), 'pdf read close');
  final _Pos? read = await _readPos(db, uid);
  c.evidence['2-after-turning-to-page-3'] = <String, Object?>{
    'row': read?.toJson(),
    'turnPaths': turnPaths,
  };
  c.expectThat(
    read != null && read.section == 2,
    'pdf reading did not land on page index 2: $read',
  );

  final _Pos? beforePeek = await _readPos(db, uid);
  c.expectThat(await _openPdf(tester, appModel, bookKey), 'pdf peek open');
  await _pumpFor(tester, _kPeek);
  c.evidence['3-peek-snapshot-page'] = _pdfSnapshot()?.pageIndex;
  c.expectThat(await _close(tester), 'pdf peek close');
  final _Pos? afterPeek = await _readPos(db, uid);
  c.evidence['3-peek'] = <String, Object?>{
    'before': beforePeek?.toJson(),
    'after': afterPeek?.toJson(),
  };
  c.expectThat(
    beforePeek != null &&
        afterPeek != null &&
        beforePeek.sameColumns(afterPeek),
    'pdf open + close without paging rewrote the row: '
    '$beforePeek -> $afterPeek',
  );

  c.expectThat(await _openPdf(tester, appModel, bookKey), 'pdf page open');
  final String path = await _pdfTurn(tester);
  await _pumpFor(tester, const Duration(seconds: 2));
  c.expectThat(await _close(tester), 'pdf page close');
  final _Pos? afterPage = await _readPos(db, uid);
  c.evidence['4-turn-one-page'] = <String, Object?>{
    'before': afterPeek?.toJson(),
    'after': afterPage?.toJson(),
    'turnPath': path,
  };
  c.expectThat(
    afterPeek != null &&
        afterPage != null &&
        afterPage.section == afterPeek.section + 1 &&
        afterPage.updatedAt > afterPeek.updatedAt,
    'pdf page turn did not move the row with a newer stamp: '
    '$afterPeek -> $afterPage',
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'BUG-5630: opening a book and closing it without paging keeps '
    'reader_positions.updatedAt (paginated / continuous / vn + pdf)',
    timeout: const Timeout(Duration(minutes: 30)),
    (WidgetTester tester) async {
      await runFushiItest(
        label: 'rpus',
        body: () async {
          await launchFushiTestApp();
          expect(await waitForHome(tester), isTrue);
          await _pumpFor(tester, const Duration(seconds: 2));
          final AppModel appModel = await readyAppModel(tester);
          final ReaderFushiSource source = ReaderFushiSource.instance;
          final String baseViewMode = source.readerViewMode;
          final String baseWritingMode = source.readerWritingMode;
          final ReaderPageSpread baseSpread = source.readerPageSpread;
          final List<_Check> checks = <_Check>[];
          try {
            debugPrint(
              '[rpus] writingMode=${source.readerWritingMode} '
              'baseViewMode=$baseViewMode',
            );
            final String decoyKey = await seedReaderBook(
              tester,
              fileName: 'rpus_decoy.epub',
            );
            final String decoyUid = await _uidOf(appModel.database, decoyKey);
            for (final String mode in _kViewModes) {
              final _Check c = _Check('epub/$mode');
              checks.add(c);
              try {
                await _runViewMode(
                  tester,
                  appModel,
                  mode,
                  decoyKey,
                  decoyUid,
                  c,
                );
              } catch (e, st) {
                c.failures.add('${c.label}: threw $e\n$st');
                await _close(tester);
              }
            }
            final _Check spread = _Check('epub/paginated-double-spread');
            checks.add(spread);
            try {
              await _runSpread(
                tester,
                appModel,
                spread,
              ).timeout(const Duration(minutes: 6));
            } catch (e, st) {
              spread.failures.add('${spread.label}: threw $e\n$st');
              await _close(tester);
            }
            final _Check pdf = _Check('pdf');
            checks.add(pdf);
            try {
              await _runPdf(
                tester,
                appModel,
                pdf,
              ).timeout(const Duration(minutes: 6));
            } catch (e, st) {
              pdf.failures.add('pdf: threw $e\n$st');
              await _close(tester);
            }
          } finally {
            await _close(tester);
            await source.setReaderViewMode(baseViewMode);
            await source.setReaderWritingMode(baseWritingMode);
            await source.setReaderPageSpread(baseSpread);
          }
          for (final _Check c in checks) {
            debugPrint(
              '[rpus] ${c.label} ${c.failures.isEmpty ? 'PASS' : 'FAIL'} '
              'evidence=${jsonEncode(c.evidence)}',
            );
            for (final String f in c.failures) {
              debugPrint('[rpus]   x $f');
            }
          }
          final List<String> all = <String>[
            for (final _Check c in checks) ...c.failures,
          ];
          debugPrint(
            '[rpus] summary: '
            '${checks.where((_Check c) => c.failures.isEmpty).length}'
            '/${checks.length} checks passed',
          );
          expect(all, isEmpty, reason: all.join('\n'));
        },
      );
    },
  );
}
