// 进度归属的不变量（PR #5796 复审）：用固定种子生成操作序列，断言
//
// 1. 别的设备写上去、本机没见过的进度，没经用户裁决不会被本机覆盖；
// 2. 本机独有的进度（服务器上没有、也不是两侧上次一致的那一页）不会被静默盖掉或删除；
// 3. 用户没选、或选了 Kavita 而阅读器跳不过去的，本会话什么都不推；
// 4. 本机自己发出去、没得到答复的旧页，不会被静默采用回来，应用重启过也一样；
// 5. 采用了服务器的章、有声书没能跟过来（那一章没有句子）时，音频带出来的旧章没经用户裁决
//    不会盖掉它。
//
// 阅读器也在模型里：它有自己停着的页，关书时会把那一页补报上来，命令它跳时可能拒绝或拖延。
//
// 只会拒推的实现也能满足上面两条，所以另有一组：只有本机一台设备、写入的答复没丢过，
// 从不弹冲突，最后本机读到哪服务器就停在哪。
//
// 判定由测试自己的账（[_Oracle]）做，不读实现里的任何基线。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_service.dart';
import 'package:fushi/src/media/kavita/kavita_epub_sync.dart';
import 'package:fushi/src/media/kavita/kavita_manga_sync.dart';
import 'package:fushi/src/media/kavita/kavita_manual_mark.dart';
import 'package:fushi/src/media/kavita/kavita_progress_refresher.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/manga/kavita/kavita_library_adapter.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/kavita_progress_dto.dart';

enum _Net { online, offline, losesReply }

/// 记账照上游 `ReaderService`：标已读 = 总页数，标未读 = 0，加页不动进度。
class _Kavita {
  _Kavita(this.pages);

  int pages;
  int raw = 0;
  int? modifiedAt;
  _Net net = _Net.online;

  /// 本机的写入落到服务器之前调用，参数是要写的原始页。
  void Function(int raw)? beforeDeviceWrite;

  /// 本机读到了服务器的进度。
  void Function()? deviceRead;

  /// 本机的写入落了、答复也送到了。
  void Function(int raw)? deviceWriteConfirmed;

  /// 本机推的页落了、答复丢了（标已读 / 未读不算：采用回来正是用户要的结果）。
  void Function(int raw)? deviceReplyLost;

  int _clock = DateTime.utc(2026, 12).millisecondsSinceEpoch;

  /// 换算成页下标（停在末页 = 总页数 - 1）。
  int get index => indexOf(raw);
  int indexOf(int raw) => raw >= pages ? pages - 1 : raw;

  /// 同真 Kavita：写同一页直接返回（时刻不动）；没有记录时写 0 也不建记录。
  void write(int value) {
    if (value == raw) return;
    raw = value;
    modifiedAt = _clock += 1000;
  }

  /// 给了时，本机推的下一页照样落库，答复扣住不发，直到 [releaseReply]。
  Completer<void>? _held;
  bool holdNext = false;
  bool get replyPending => _held != null;
  bool get holding => holdNext || replyPending;

  /// 下一次「标已读」请求失败一次。
  bool failNextMarkRead = false;

  void releaseReply() {
    holdNext = false;
    _held?.complete();
    _held = null;
  }

  KavitaApi _api = _dead;
  static final KavitaApi _dead = KavitaApi(
    serverUrl: 'https://kavita.example.com',
    apiKey: 'K',
    client: MockClient((_) async => http.Response('', 500)),
  );
  KavitaApi get api => identical(_api, _dead) ? _api = _newApi() : _api;

  /// 应用重启：协议层实例换新，只在内存里的东西都没了。
  void restartApp() => _api = _dead;

  KavitaApi _newApi() => KavitaApi(
    serverUrl: 'https://kavita.example.com',
    apiKey: 'K',
    client: MockClient((http.Request r) async {
      if (net == _Net.offline) throw http.ClientException('offline');
      http.Response json(Object? body) => http.Response(jsonEncode(body), 200);
      switch (r.url.path) {
        case '/api/Plugin/authenticate':
          return json(<String, Object?>{'token': 'jwt'});
        case '/api/Reader/get-progress':
          deviceRead?.call();
          return json(
            kavitaProgressDto(
              chapterId: 9,
              pageNum: raw,
              modifiedAt: switch (modifiedAt) {
                final int at => DateTime.fromMillisecondsSinceEpoch(
                  at,
                  isUtc: true,
                ),
                null => null,
              },
            ),
          );
        case '/api/Reader/chapter-info':
          return json(<String, Object?>{
            'pages': pages,
            'seriesId': 42,
            'volumeId': 11,
            'libraryId': 1,
          });
        case '/api/Reader/progress':
          final Map<String, Object?> body =
              jsonDecode(r.body) as Map<String, Object?>;
          await _deviceWrite(body['pageNum']! as int, page: true);
        case '/api/Reader/mark-multiple-read':
          if (failNextMarkRead) {
            failNextMarkRead = false;
            return http.Response('', 500);
          }
          await _deviceWrite(pages);
        case '/api/Reader/mark-multiple-unread':
          await _deviceWrite(0);
      }
      return http.Response('', 200);
    }),
  );

  Future<void> _deviceWrite(int value, {bool page = false}) async {
    beforeDeviceWrite?.call(value);
    write(value);
    if (net == _Net.losesReply) {
      if (page) deviceReplyLost?.call(value);
      throw http.ClientException('reply lost');
    }
    if (holdNext) {
      holdNext = false;
      await (_held = Completer<void>()).future;
    }
    deviceWriteConfirmed?.call(value);
  }
}

/// 测试自己的账。页一律是页下标。
class _Oracle {
  _Oracle(this.server) {
    server
      ..beforeDeviceWrite = _beforeDeviceWrite
      ..deviceRead = () {
        // 看到服务器与本机停在同一页：两侧一致。
        if (server.modifiedAt != null && server.index == local) {
          agreed = <int>{server.index};
          foreign = null;
          unanswered.clear();
        }
      }
      ..deviceReplyLost = (int raw) {
        unanswered.add(server.indexOf(raw));
      }
      ..deviceWriteConfirmed = (int raw) {
        // 推完末页接着标已读是同一次读完：推的那一页与末页都算一致。
        agreed = <int>{if (raw == server.pages) ...agreed, server.indexOf(raw)};
        // 答复迟到时别的设备可能已经又写过。
        if (server.index == server.indexOf(raw)) foreign = null;
        unanswered.clear();
      };
  }

  final _Kavita server;
  final List<String> log = <String>[];

  /// 两侧上次一致的页（空 = 从没一致过）。
  Set<int> agreed = <int>{};

  /// 本机写到服务器上、没得到答复的页。
  final Set<int> unanswered = <int>{};

  /// 刚从服务器采用（或亲手标记）来的页，有声书还没过来；没有为 null。
  int? behind;

  /// 有声书把正文带离了 [behind]。
  bool led = false;

  void audioSettled() {
    behind = null;
    led = false;
  }

  /// 本地停在 [page] 时没有独有的进度：两侧一致过的页，或从没一致过又停在书首。
  bool nothingToLose(int page) =>
      agreed.contains(page) || (agreed.isEmpty && page == 0);

  /// 写入发生在 HTTP 桩里，抛出去会被实现当成推送失败吞掉：先记下，操作做完再报。
  String? _violation;

  void check() {
    if (_violation case final String v) fail('$v\n$this');
  }

  /// 本机此刻停着的页。
  int? local;

  /// 别的设备写上去、本机还没见过的原始页。
  int? foreign;

  /// 本会话里用户对着哪一页做过裁决（允许覆盖它）。
  int? ruled;

  /// 弹窗没选就关掉了，或选了 Kavita 却没跳成：本会话不许再推。
  bool declined = false;

  /// 选 Kavita 之前 [foreign] 的值：没跳成就不算选过。
  int? _foreignBeforeRuling;

  /// 用户在作品页亲手标已读 / 未读：就是裁决。
  bool marking = false;

  void _beforeDeviceWrite(int raw) {
    log.add('    device writes $raw over ${server.raw}/${server.pages}');
    // 同一页（停在末页接着标已读也是）：没有盖掉任何进度。
    final int page = raw >= server.pages ? server.pages - 1 : raw;
    if (marking) foreign = null; // 用户亲手标的，就是裁决。
    if (declined && !marking) _violation ??= '用户没选，本会话却还在推';
    if (led && !marking && page != server.index) {
      _violation ??= '没问用户，音频带出来的旧章就盖掉了刚采用的第 $behind 页';
    }
    if (foreign == null || page == server.index) return;
    log.add('    ^ violation');
    _violation ??= '没问用户就盖掉了别的设备写的 $foreign（共 ${server.pages} 页）';
  }

  void foreignWrite(int raw) {
    if (raw == server.raw) return;
    server.write(raw);
    // 与一致页 / 刚裁决过的页同值的，不带新进度。
    // （停在末页与标已读是同一页）。
    final int? seen = ruled;
    foreign =
        agreed.contains(server.index) ||
            (seen != null && server.indexOf(seen) == server.index)
        ? null
        : raw;
  }

  void userRules() {
    _foreignBeforeRuling = foreign;
    ruled = server.raw;
    foreign = null;
  }

  void jumpRefused() {
    foreign = _foreignBeforeRuling;
    ruled = null;
    declined = true;
  }

  /// 打开 / 对账之后：本地从 [before] 变成 [after]，有声书此刻在 [audioAt]。
  void localReplaced(
    int? before,
    int? after, {
    required bool asked,
    int? audioAt,
  }) {
    local = after;
    if (after != before && after == server.index) {
      behind = audioAt == null || audioAt == after ? null : after;
      led = false;
    }
    if (after != before && !asked && before != null && !nothingToLose(before)) {
      fail('没问用户就把本机独有的第 $before 页换成了 $after\n$this');
    }
    if (after != before &&
        !asked &&
        before != null &&
        unanswered.contains(after)) {
      fail('没问用户就把本机自己发的旧页 $after 采用了回来\n$this');
    }
    // 没变的不在这里认：两侧是否同页由本机读服务器那一刻（deviceRead）定。
    if (after != null && after != before && after == server.index) {
      // 又一致了：之前没答复的那次推送早有了结果，之后再出现那一页就是别的设备写的。
      unanswered.clear();
      agreed = <int>{after};
      foreign = null;
    }
  }

  void sessionEnded() {
    ruled = null;
    declined = false;
  }

  @override
  String toString() => log.join('\n');
}

KavitaServerConfig _config() => KavitaServerConfig(
  id: 'srv',
  name: 'n',
  serverUrl: Uri.parse('https://kavita.example.com'),
  apiKey: 'K',
);

/// 命令阅读器跳页时它的反应。
enum _Jump { lands, refuses, lags }

/// 一种书的接线：两种书走同一套操作。
abstract class _Device {
  _Device(this.server);

  final _Kavita server;
  KavitaReachability reach = KavitaReachability();
  bool get isOpen;
  Future<int?> local();
  Future<void> open(Future<KavitaSyncAction> Function() prompt);
  Future<void> turn(int page);

  /// 阅读器屏上的页（不开着时无意义）；本地存的是另一回事。
  int shown = 0;

  /// 阅读器把自己停着的页报给会话（跟读念到下一句、关书补报）。
  void report();

  /// 下一次命令跳页时的反应，以及拒绝时告诉账本。
  _Jump Function() nextJump = () => _Jump.lands;
  void Function() onRefused = () {};

  /// 有声书念到的章，没有有声书为 null；[cueless] 里的章没有句子，音频去不了。
  int? audioAt;
  Set<int> cueless = <int>{};
  void Function() onAudioSettled = () {};

  /// 音频把正文带到它念着的那一章。
  Future<void> followAudio() async {}

  Future<bool> jump(int page) async {
    switch (nextJump()) {
      case _Jump.refuses:
        onRefused();
        return false;
      case _Jump.lags:
        // 路上还在报旧位置。
        report();
        await pumpEventQueue(times: 5);
        report();
      case _Jump.lands:
    }
    shown = page;
    return true;
  }

  /// 关书：先补报屏上的页。答复扣着时只是放手，此刻就能重开。
  Future<void> close();
  Future<void> mark({required bool read});

  /// 书不开着时的后台动作；返回本地副本是否还在。
  Future<bool> housekeep(Random random) async => true;
  int get localPages;
  Future<void> refreshList() async {}
}

const String _uid = 'uid-manga';

/// 只有答复扣着时才真的等满。
const Duration _pullTimeout = Duration(milliseconds: 20);

class _Manga extends _Device {
  _Manga(super.server, this.db, this._pages) : _known = null;

  final FushiDatabase db;
  int _pages;
  int? _known;
  final InMemoryKavitaMangaSyncStampStore stamps =
      InMemoryKavitaMangaSyncStampStore();
  KavitaMangaSyncSession? session;

  static Future<_Manga> create(_Kavita server, FushiDatabase db) async {
    final _Manga device = _Manga(server, db, server.pages);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'kavita-series-42',
        uid: const Value<String>(_uid),
        title: 'Series',
        epubPath: '',
        extractDir: null,
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
        sourceMetadata: Value<String?>(device._entry().encode()),
      ),
    );
    return device;
  }

  OnlineMangaLibraryEntry _entry() => OnlineMangaLibraryEntry(
    runtime: OnlineMangaRuntimeKind.kavita,
    extensionPackage: kKavitaMangaPackage,
    sourceId: 'srv',
    series: OnlineMangaSeries(
      key: '42',
      title: 'Series',
      raw: const <String, Object?>{'seriesId': 42, 'libraryId': 1},
    ),
    chapters: <OnlineMangaChapter>[
      OnlineMangaChapter(
        key: '201',
        name: 'c',
        raw: <String, Object?>{
          'chapterId': 201,
          'volumeId': 11,
          'pages': _pages,
        },
      ),
    ],
  );

  @override
  bool get isOpen => session != null;
  @override
  int get localPages => _pages;
  @override
  Future<void> refreshList() async {
    if (server.net == _Net.offline) return;
    _pages = server.pages;
    _known = server.index;
    server.deviceRead?.call();
    await reconcile(
      server.raw,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 作品页刷新：取章表时服务器停在 [pagesRead]。
  Future<void> reconcile(int pagesRead, {required int fetchedAt}) =>
      reconcileKavitaChapterStates(
        db: db,
        bookUid: _uid,
        chapters: <OnlineMangaChapter>[
          OnlineMangaChapter(
            key: '201',
            name: 'c',
            raw: <String, Object?>{'pages': _pages, 'pagesRead': pagesRead},
          ),
        ],
        stamps: stamps,
        fetchedAt: fetchedAt,
      );

  @override
  Future<int?> local() async => (await db.getMangaChapterState(
    bookUid: _uid,
    chapterKey: '201',
  ))?.lastPage;

  @override
  Future<void> open(Future<KavitaSyncAction> Function() prompt) async {
    final OnlineMangaLibraryEntry entry = _entry();
    session = await KavitaMangaSyncSession.attach(
      db: db,
      bookUid: _uid,
      entry: entry,
      chapter: entry.chapters.single,
      servers: <KavitaServerConfig>[_config()],
      apiFor: (_) => server.api,
      stamps: stamps,
      promptConflict: (_, _) => prompt(),
      reachability: reach,
      debounce: Duration.zero,
      pullTimeout: _pullTimeout,
    );
    shown = await local() ?? 0;
    session!
      ..onRuledAdopt = jump
      ..onLateAdopt = (int page) async {
        shown = page;
        return true;
      };
    // 答复扣着时探针也在等它。
    if (!server.replyPending) await session!.lateReconcileDone;
  }

  @override
  Future<void> turn(int page) async {
    await db.saveMangaChapterState(
      bookUid: _uid,
      chapterKey: '201',
      lastPage: page,
      pageCount: _pages,
    );
    shown = page;
    report();
  }

  @override
  void report() => session?.onPageSaved('201', shown);

  @override
  Future<void> close() async {
    report();
    final Future<void> closed = session!.close();
    session = null; // 答复扣着时关书只是放手，此刻就能重开。
    await closed;
  }

  @override
  Future<void> mark({required bool read}) async {
    await markKavitaChapters(
      api: server.api,
      seriesId: 42,
      chapterIds: <int>[201],
      read: read,
      align: ({required bool confirmed}) async =>
          (await alignKavitaMangaChapterMarks(
            db: db,
            stamps: stamps,
            bookUid: _uid,
            chapters: <KavitaChapterMarkTarget>[
              (chapterKey: '201', totalPages: _pages, knownServerPage: _known),
            ],
            read: read,
            serverConfirmed: confirmed,
          )).map((String _, int page) => MapEntry<int, int>(201, page)),
    );
  }
}

class _Epub extends _Device {
  _Epub(super.server, this.db, this.tmp);

  final FushiDatabase db;
  final Directory tmp;
  KavitaEpubSyncSession? session;
  int _clock = 1;

  static Future<_Epub> create(
    _Kavita server,
    FushiDatabase db,
    Directory tmp,
  ) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'Book',
        title: 'Book',
        epubPath: '/x/Book.epub',
        extractDir: rootRegistry.toStored('/x/Book'),
        chapterCount: server.pages,
        chaptersJson: '["c"]',
        importedAt: 0,
        sourceMetadata: Value<String?>(
          const KavitaBookBinding(
            serverConfigId: 'srv',
            seriesId: 1,
            volumeId: 1,
            chapterId: 9,
            libraryId: 1,
            cachedOnly: true,
          ).encode(),
        ),
      ),
    );
    return _Epub(server, db, tmp);
  }

  Future<EpubBookRow> _row() async => (await db.getEpubBook('Book'))!;

  @override
  bool get isOpen => session != null;
  @override
  int get localPages => server.pages;

  @override
  Future<int?> local() async =>
      (await db.getReaderPosition((await _row()).uid))?.sectionIndex;

  @override
  Future<bool> jump(int page) async {
    if (!await super.jump(page)) return false;
    if (audioAt != null && !cueless.contains(page)) audioAt = page;
    return true;
  }

  bool get audioLands => audioAt == null || audioAt == shown;

  @override
  Future<void> followAudio() async {
    final int page = audioAt!;
    session?.onAudioLed(page);
    await _save(page);
  }

  @override
  Future<void> open(Future<KavitaSyncAction> Function() prompt) async {
    session = await KavitaEpubSyncSession.attach(
      db: db,
      row: await _row(),
      servers: <KavitaServerConfig>[_config()],
      apiFor: (_) => server.api,
      promptConflict: (_, _) => prompt(),
      jumpTo: (int page) async => await jump(page)
          ? (audioLands
                ? KavitaReaderLanding.landed
                : KavitaReaderLanding.landedWithoutAudio)
          : KavitaReaderLanding.refused,
      reachability: reach,
      debounce: Duration.zero,
      pullTimeout: _pullTimeout,
    );
    shown = await local() ?? 0;
    // 阅读器开书时把没跟过来的音频定到正文那一章，那一章没有句子就定不过去。
    if (session?.audioBehindSection case final int section) {
      if (audioAt != null && !cueless.contains(section)) audioAt = section;
      if (audioAt == null || audioAt == section) {
        onAudioSettled();
        await session!.settleLanding();
      }
    }
  }

  @override
  Future<void> turn(int page) => _save(page);

  Future<void> _save(int page) async {
    await db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: Value<String>((await _row()).uid),
        sectionIndex: Value<int>(page),
        normCharOffset: const Value<int>(10),
        charOffset: const Value<int>(1),
        updatedAt: Value<int>(DateTime.now().millisecondsSinceEpoch + _clock++),
      ),
    );
    shown = page;
    report();
  }

  @override
  void report() => session?.onPositionSaved(shown);

  @override
  Future<void> close() async {
    report();
    final Future<void> closed = session!.close();
    session = null; // 答复扣着时关书只是放手，此刻就能重开。
    await closed;
  }

  KavitaBookService _service() => KavitaBookService(
    db: db,
    tempRoot: tmp,
    deleteBook: (String key) async => await db.deleteEpubBook(key) > 0,
    hasCustomization: (String _) => false,
    compactDatabase: () async => 0,
    apiFor: (String _) => server.api,
  );

  @override
  Future<void> mark({required bool read}) async {
    await markKavitaChapters(
      api: server.api,
      seriesId: 1,
      chapterIds: <int>[9],
      read: read,
      align: ({required bool confirmed}) async => <int, int>{
        // 系列页上标失败：本地不动。
        if (confirmed)
          9: ?await _service().alignLocalWithServerMark(
            serverConfigId: 'srv',
            chapterId: 9,
            read: read,
            totalPages: server.pages,
          ),
      },
    );
  }

  @override
  Future<bool> housekeep(Random random) async {
    if (random.nextInt(4) != 0) {
      await KavitaProgressRefresher().refresh(
        db: db,
        servers: <KavitaServerConfig>[_config()],
        apiFor: (_) => server.api,
        force: true,
      );
      return true;
    }
    await _service().clearCache();
    return await db.getEpubBook('Book') != null;
  }
}

/// [alone]：只有本机一台设备、答复最多迟到、不会丢。
Future<void> _run(
  _Device device,
  Random random, {
  required bool grows,
  bool alone = false,
}) async {
  final _Kavita server = device.server;
  final _Oracle oracle = _Oracle(server);
  Future<void> idle() => pumpEventQueue(times: 30);
  bool asked = false;
  bool refused = false;
  device
    ..cueless = <int>{
      for (int i = 0; i < 20; i++)
        if (random.nextBool()) i,
    }
    ..audioAt = random.nextInt(server.pages);
  device.cueless.remove(device.audioAt);
  device
    ..onAudioSettled = oracle.audioSettled
    ..nextJump = (() => _Jump.values[random.nextInt(_Jump.values.length)])
    ..onRefused = () {
      oracle.log.add('    reader refuses to jump');
      refused = true;
      oracle.jumpRefused();
    };

  Future<void> open(int answer) async {
    final int? before = await device.local();
    asked = false;
    oracle.log.add('open (local $before, answer $answer)');
    await device.open(() async {
      asked = true;
      oracle.log.add('    asked about ${server.raw}/${server.pages}');
      if (alone) {
        oracle._violation ??= '只有本机一台设备、答复没丢过，却弹了冲突';
      }
      switch (answer) {
        case 0:
          oracle.userRules();
          return KavitaSyncAction.adoptServer;
        case 1:
          oracle.userRules();
          oracle.audioSettled();
          return KavitaSyncAction.pushLocal;
        case 2:
          oracle.declined = true;
          return KavitaSyncAction.none;
        default:
          throw StateError('dialog failed');
      }
    });
    await idle();
    oracle.localReplaced(
      before,
      await device.local(),
      asked: asked,
      audioAt: device.audioAt,
    );
  }

  Future<void> close() async {
    oracle.log.add('close');
    final Future<void> closed = device.close();
    // 答复扣着时关书只是放手，不等它。
    if (server.holding) {
      unawaited(closed);
    } else {
      await closed;
    }
    await idle();
    oracle.sessionEnded();
  }

  Future<void> release() async {
    if (!server.holding) return;
    oracle.log.add('reply arrives');
    final int? before = await device.local();
    asked = false;
    server.releaseReply();
    await idle();
    oracle.localReplaced(
      before,
      await device.local(),
      asked: asked,
      audioAt: device.audioAt,
    );
  }

  for (int step = 0; step < 40; step++) {
    oracle.check();
    // 单设备时答复一扣住就只翻页、关书、重开、放行：这正是要测的重叠。
    final int op = switch (alone && server.replyPending) {
      false => random.nextInt(100),
      true when device.isOpen => 36 + random.nextInt(46),
      true => random.nextInt(6) == 0 ? 36 : 72,
    };
    if (op < 14) {
      server.net = alone
          ? (random.nextInt(4) == 0 ? _Net.offline : _Net.online)
          : _Net.values[random.nextInt(_Net.values.length)];
      oracle.log.add('net ${server.net.name}');
    } else if (op < 32) {
      if (alone) continue;
      // 偏向少数几页：同值相撞才是难的情形。
      final int raw = random.nextBool()
          ? <int>[0, 2, 3, device.localPages, server.pages][random.nextInt(5)]
          : random.nextInt(server.pages + 1);
      oracle.log.add('other device -> $raw/${server.pages}');
      oracle.foreignWrite(raw);
    } else if (op < 36 && grows) {
      if (server.pages < 14) server.pages += 2;
      oracle.log.add('server grows to ${server.pages}');
    } else if (op < 42) {
      if (server.holding) {
        await release();
      } else {
        oracle.log.add('next reply is held');
        server.holdNext = true;
      }
    } else if (device.isOpen && op < 72) {
      final bool byAudio =
          device is _Epub && device.audioAt != null && random.nextInt(3) == 0;
      if (byAudio && random.nextBool()) {
        // 念进后面有句子的一章。
        device.audioAt = <int>[
          for (int i = device.audioAt!; i < device.localPages; i++)
            if (!device.cueless.contains(i)) i,
          device.audioAt!,
        ].elementAt(1);
      }
      final int page = byAudio
          ? device.audioAt!
          : random.nextBool()
          ? <int>[2, 3, device.localPages - 1][random.nextInt(3)]
          : random.nextInt(device.localPages);
      if (page == await device.local()) continue;
      oracle.log.add(byAudio ? 'audio leads to $page' : 'turn $page');
      oracle.local = page;
      asked = refused = false;
      if (byAudio) {
        oracle.led = oracle.behind != null;
        await device.followAudio();
      } else {
        oracle.audioSettled();
        await device.turn(page);
      }
      await idle();
      if (refused && await device.local() != page) {
        fail('阅读器没跳过去，本地进度却被换掉了\n$oracle');
      }
      if (random.nextBool()) {
        device.report();
        await idle();
      }
      // 推送被挡下时当场问，选了采用服务器本地就会变。
      oracle.localReplaced(
        page,
        await device.local(),
        asked: asked,
        audioAt: device.audioAt,
      );
      if (server.net == _Net.online && server.index == page) {
        oracle.localReplaced(page, page, asked: false);
      }
    } else if (device.isOpen) {
      await close();
      if (random.nextInt(4) == 0) {
        await release();
        oracle.log.add('restart');
        server.restartApp();
        device.reach = KavitaReachability();
      }
    } else if (op < 78) {
      await open(random.nextInt(4));
    } else if (op < 82) {
      // 单设备那组断言从不弹窗；手动标记后按播放本来就要问，不混在一起。
      if (alone) continue;
      final bool read = random.nextBool();
      oracle.log.add('user marks ${read ? 'read' : 'unread'}');
      oracle.marking = true;
      // 关书时挂着的推送可能还没答复：标记照样能点。
      final Future<void> marked = device.mark(read: read);
      await idle();
      if (server.holding) {
        oracle.log.add('reply arrives');
        server.releaseReply();
      }
      await marked;
      await idle();
      oracle.marking = false;
      oracle.local = await device.local();
      if (server.net == _Net.online) {
        // 服务器加过页时标已读的两侧末页不同，都是这次标记的结果。
        oracle.agreed = <int>{server.index, ?oracle.local};
        oracle.behind = oracle.local == device.audioAt ? null : oracle.local;
        oracle.led = false;
        oracle.foreign = null;
      }
    } else if (op < 89) {
      oracle.log.add('list refreshed');
      final int? before = await device.local();
      await device.refreshList();
      oracle.localReplaced(
        before,
        await device.local(),
        asked: false,
        audioAt: device.audioAt,
      );
    } else {
      await release();
      oracle.log.add('housekeeping');
      final int? before = await device.local();
      final bool kept = await device.housekeep(random);
      await idle();
      if (!kept) {
        oracle.check();
        if (before != null &&
            !oracle.nothingToLose(before) &&
            before != server.index) {
          fail('本机独有的第 $before 页随缓存一起删了\n$oracle');
        }
        return;
      }
      oracle.localReplaced(
        before,
        await device.local(),
        asked: false,
        audioAt: device.audioAt,
      );
    }
  }
  await release();
  if (device.isOpen) await close();
  oracle.check();
  if (!alone) return;
  // 联网后再开关一次：本机读到哪，服务器就停在哪。
  server.net = _Net.online;
  device.reach = KavitaReachability();
  await open(3);
  await close();
  oracle.check();
  expect(server.index, await device.local() ?? 0, reason: '$oracle');
}

/// 随机序列三组各跑几十个种子、各四十多秒，分成几个测试文件跑，能分到不同机器。
enum KavitaInvariantPart {
  /// 漫画的任意操作序列，连同复审给出的具体序列。
  manga,

  /// EPUB 的任意操作序列。
  epub,

  /// 只有本机一台设备时从不弹冲突。
  alone,
}

/// 漫画的任意操作序列，连同复审给出的具体序列。
void main() => kavitaProgressInvariantTests(KavitaInvariantPart.manga);

void kavitaProgressInvariantTests(KavitaInvariantPart part) {
  // 改动归属规则时加种子跑：--dart-define=KAVITA_SEEDS=1000。
  const int seeds = int.fromEnvironment('KAVITA_SEEDS', defaultValue: 300);

  Future<void> sweep(
    Future<void> Function(FushiDatabase db, Random random) body,
  ) async {
    final List<String> broken = <String>[];
    for (int seed = 0; seed < seeds; seed++) {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      try {
        await body(db, Random(seed));
      } on TestFailure catch (e) {
        broken.add('seed $seed: ${e.message}');
      } finally {
        await pumpEventQueue(times: 100); // 迟到的记账落完再关库。
        await db.close();
      }
    }
    expect(
      broken.length,
      0,
      reason:
          '${broken.length}/$seeds 条序列破坏不变量，最短的一条：\n${broken.isEmpty ? '' : (broken..sort((String a, String b) => a.length.compareTo(b.length))).first}',
    );
  }

  if (part == KavitaInvariantPart.manga) {
    test('漫画：任意操作序列都不静默丢任何一侧的进度', () async {
      await sweep((FushiDatabase db, Random random) async {
        final _Manga device = await _Manga.create(_Kavita(6), db);
        await _run(device, random, grows: true);
      });
    }, timeout: const Timeout(Duration(minutes: 10)));
  }

  if (part == KavitaInvariantPart.epub) {
    test('EPUB：任意操作序列（含后台对账、清理）都不静默丢任何一侧的进度', () async {
      final Directory tmp = Directory.systemTemp.createTempSync('kavita_inv_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      await sweep((FushiDatabase db, Random random) async {
        final _Epub device = await _Epub.create(_Kavita(6), db, tmp);
        await _run(device, random, grows: false);
      });
    }, timeout: const Timeout(Duration(minutes: 10)));
  }

  if (part == KavitaInvariantPart.alone) {
    test('只有本机一台设备、答复不丢：从不弹冲突，进度最终推上去', () async {
      final Directory tmp = Directory.systemTemp.createTempSync('kavita_inv_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      await sweep((FushiDatabase db, Random random) async {
        final _Device device = random.nextBool()
            ? await _Manga.create(_Kavita(6), db)
            : await _Epub.create(_Kavita(6), db, tmp);
        await _run(device, random, grows: false, alone: true);
      });
    }, timeout: const Timeout(Duration(minutes: 10)));
  }

  if (part == KavitaInvariantPart.manga) {
    group('复审给出的具体序列', () {
      late FushiDatabase db;
      setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
      tearDown(() => db.close());

      test('断网时推送失败过的页，别的设备真读到了：重开要问，不能当成本机写的', () async {
        final _Kavita server = _Kavita(40)..write(5);
        final _Manga device = await _Manga.create(server, db);
        Future<KavitaSyncAction> none() async => KavitaSyncAction.none;
        await device.open(none);
        await pumpEventQueue();
        server.net = _Net.offline;
        for (final int page in <int>[18, 30, 10]) {
          await device.turn(page);
          await pumpEventQueue();
        }
        await device.close();
        server
          ..net = _Net.online
          ..write(18);
        device.reach = KavitaReachability();
        bool asked = false;
        await device.open(() async {
          asked = true;
          return KavitaSyncAction.none;
        });
        await pumpEventQueue();
        await device.close();
        expect(server.raw, 18);
        expect(asked, isTrue);
      });

      for (final int other in <int>[22, 20]) {
        test('服务器加到 25 页、别的设备读到第 $other 页，本机描述符还是 20 页：要问', () async {
          final _Kavita server = _Kavita(20);
          final _Manga device = await _Manga.create(server, db);
          await device.open(() async => KavitaSyncAction.none);
          await device.turn(19);
          await pumpEventQueue();
          await device.close();
          expect(server.raw, 20, reason: '读完已标已读');
          // 离线重读到第 10 页。
          server.net = _Net.offline;
          await device.open(() async => KavitaSyncAction.none);
          await device.turn(10);
          await pumpEventQueue();
          await device.close();
          server
            ..pages = 25
            ..net = _Net.online
            ..write(other);
          device.reach = KavitaReachability();
          bool asked = false;
          await device.open(() async {
            asked = true;
            return KavitaSyncAction.none;
          });
          await pumpEventQueue();
          await device.close();
          expect(server.raw, other);
          expect(asked, isTrue);
        });
      }

      test('刷新作品页写进来的服务器页就是一致的页：网页端标未读要问，不会被推回', () async {
        final _Kavita server = _Kavita(40)..write(15);
        final _Manga device = await _Manga.create(server, db);
        await device.refreshList();
        expect(await device.local(), 15);
        server.write(0);
        bool asked = false;
        await device.open(() async {
          asked = true;
          return KavitaSyncAction.none;
        });
        await pumpEventQueue();
        await device.close();
        expect(server.raw, 0);
        expect(asked, isTrue);
      });

      test('刷新作品页写进来的页本机没读过：别的设备读得更远时直接采用，不弹冲突', () async {
        final _Kavita server = _Kavita(40)..write(15);
        final _Manga device = await _Manga.create(server, db);
        await device.refreshList();
        server.write(30);
        bool asked = false;
        await device.open(() async {
          asked = true;
          return KavitaSyncAction.none;
        });
        await device.close();
        expect(await device.local(), 30);
        expect(asked, isFalse);
      });

      test('取章表之后本机又推过：迟到的章表是旧的，不当成一致', () async {
        final _Kavita server = _Kavita(40);
        final _Manga device = await _Manga.create(server, db);
        await device.open(() async => KavitaSyncAction.none);
        await device.turn(5);
        await pumpEventQueue();
        final int fetchedAt = DateTime.now().millisecondsSinceEpoch;
        await device.turn(9);
        await pumpEventQueue();
        await device.close();
        expect(server.raw, 9);
        // 章表是停在第 5 页时取的；本机此刻又离线翻回第 5 页。
        server.net = _Net.offline;
        await device.open(() async => KavitaSyncAction.none);
        await device.turn(5);
        await device.close();
        await device.reconcile(5, fetchedAt: fetchedAt);
        expect(device.stamps.stampOf(_uid, '201')?.page, 9);
      });

      test('用户选了 Kavita 那一页时正有一次推送在核对：不能再把选之前的页推上去', () async {
        final _Kavita server = _Kavita(6);
        final _Manga device = await _Manga.create(server, db);
        int asks = 0;
        await device.open(() async {
          asks++;
          return KavitaSyncAction.adoptServer;
        });
        server.holdNext = true;
        await device.turn(5); // 末页：答复到了还要标已读。
        await pumpEventQueue();
        await device.turn(2);
        await pumpEventQueue();
        server
          ..write(3)
          ..releaseReply();
        await pumpEventQueue();
        expect((asks, server.raw, await device.local()), (1, 3, 3));
        await device.close();
        expect(server.raw, 3);
      });

      test('后台对账看到两侧同页就记成一致（EPUB 第 542 条种子）', () async {
        final Directory tmp = Directory.systemTemp.createTempSync(
          'kavita_inv_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));
        final _Kavita server = _Kavita(6);
        final _Epub device = await _Epub.create(server, db, tmp);
        await device.open(() async => KavitaSyncAction.none);
        await device.turn(2);
        await pumpEventQueue();
        server.net = _Net.offline;
        await device.turn(5);
        await pumpEventQueue();
        await device.close();
        server
          ..net = _Net.online
          ..write(5);
        await KavitaProgressRefresher().refresh(
          db: db,
          servers: <KavitaServerConfig>[_config()],
          apiFor: (_) => server.api,
          force: true,
        );
        server.write(2);
        device.reach = KavitaReachability();
        await device.open(() async => KavitaSyncAction.none);
        await pumpEventQueue();
        await device.close();
        expect(server.raw, 2, reason: '别的设备翻回第 2 页，本机没再动过');
        expect(await device.local(), 2);
      });

      for (final bool manga in <bool>[true, false]) {
        final String kind = manga ? '漫画' : 'EPUB';
        Future<_Device> create(_Kavita server) async {
          if (manga) return _Manga.create(server, db);
          final Directory tmp = Directory.systemTemp.createTempSync(
            'kavita_inv_',
          );
          addTearDown(() => tmp.deleteSync(recursive: true));
          return _Epub.create(server, db, tmp);
        }

        test('$kind：推送的答复丢了、又翻了页：当场问一次，选本机后本会话接着推', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          await device.open(() async {
            asks++;
            return KavitaSyncAction.pushLocal;
          });
          server.net = _Net.losesReply;
          await device.turn(5);
          await pumpEventQueue();
          server.net = _Net.online;
          await device.turn(7);
          await pumpEventQueue();
          expect(asks, 1);
          expect(server.raw, 7);
          await device.turn(9);
          await pumpEventQueue();
          await device.close();
          expect(asks, 1);
          expect(server.raw, 9);
        });

        test('$kind：读书期间别的设备写了进度：当场问，选 Kavita 就落到那一页', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          await device.open(() async {
            asks++;
            return KavitaSyncAction.adoptServer;
          });
          await device.turn(3);
          await pumpEventQueue();
          server.write(12);
          await device.turn(4);
          await pumpEventQueue();
          expect(asks, 1);
          expect(await device.local(), 12);
          await device.turn(13);
          await pumpEventQueue();
          await device.close();
          expect(asks, 1);
          expect(server.raw, 13);
        });

        test('$kind：当场弹窗关掉不选：两边不动，接着翻页也不推，下次再问', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          await device.open(() async {
            asks++;
            return KavitaSyncAction.none;
          });
          await device.turn(3);
          await pumpEventQueue();
          server.write(12);
          await device.turn(4);
          await pumpEventQueue();
          expect((asks, server.raw, await device.local()), (1, 12, 4));
          await device.turn(6);
          await pumpEventQueue();
          await device.close();
          expect(
            (asks, server.raw, await device.local()),
            (1, 12, 6),
            reason: '翻页不是选择：本机进度照常保存，不推',
          );
          await device.open(() async {
            asks++;
            return KavitaSyncAction.pushLocal;
          });
          await pumpEventQueue();
          await device.close();
          expect((asks, server.raw), (2, 6), reason: '下次打开再问');
        });

        test('$kind：选了 Kavita 而阅读器跳不过去：不算采用，旧位置也不会推回去', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          await device.open(() async {
            asks++;
            return KavitaSyncAction.adoptServer;
          });
          await device.turn(3);
          await pumpEventQueue();
          server.write(12);
          device.nextJump = () => _Jump.refuses;
          await device.turn(4);
          await pumpEventQueue();
          expect((asks, await device.local()), (1, 4));
          // 跟读念到下一章、关书补报。
          await device.turn(5);
          await pumpEventQueue();
          await device.close();
          expect((asks, server.raw), (1, 12));
          await device.open(() async {
            asks++;
            return KavitaSyncAction.adoptServer;
          });
          await device.close();
          expect((asks, server.raw, await device.local()), (2, 12, 12));
        });

        test('$kind：阅读器跳到位之前不落库，路上报的旧位置不推', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          await device.open(() async => KavitaSyncAction.adoptServer);
          await device.turn(3);
          await pumpEventQueue();
          server.write(12);
          final Completer<void> jumping = Completer<void>();
          device.nextJump = () {
            unawaited(device.local().then(jumping.complete));
            return _Jump.lags;
          };
          int? during;
          unawaited(
            jumping.future.then((_) async {
              during = await device.local();
            }),
          );
          await device.turn(4);
          await pumpEventQueue(times: 60);
          await device.close();
          expect(during, 4);
          expect((server.raw, await device.local()), (12, 12));
        });

        test('$kind：答复丢了又翻回原来那一页：重开要问，不把自己发的旧页采用回来', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          Future<KavitaSyncAction> dismiss() async {
            asks++;
            return KavitaSyncAction.none;
          }

          await device.open(dismiss);
          await device.turn(5);
          await pumpEventQueue();
          server.net = _Net.losesReply;
          await device.turn(9);
          await pumpEventQueue();
          server.net = _Net.offline;
          await device.turn(5);
          await pumpEventQueue();
          await device.close();
          expect((asks, server.raw), (0, 9));
          server.net = _Net.online;
          device.reach = KavitaReachability();
          await device.open(dismiss);
          await pumpEventQueue();
          await device.close();
          expect((asks, await device.local()), (1, 5));
        });

        test('$kind：没送到的推送翻回原页：重开不多问', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          Future<KavitaSyncAction> dismiss() async {
            asks++;
            return KavitaSyncAction.none;
          }

          await device.open(dismiss);
          await device.turn(5);
          await pumpEventQueue();
          server.net = _Net.offline;
          await device.turn(9);
          await pumpEventQueue();
          await device.turn(5);
          await pumpEventQueue();
          await device.close();
          server.net = _Net.online;
          device.reach = KavitaReachability();
          await device.open(dismiss);
          await pumpEventQueue();
          await device.close();
          expect((asks, server.raw), (0, 5));
        });

        test('$kind：全新的第一次翻页：服务器没有记录，不弹，推 1 次', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          final List<int> pushed = <int>[];
          server.beforeDeviceWrite = pushed.add;
          await device.open(() async {
            asks++;
            return KavitaSyncAction.none;
          });
          await device.turn(1);
          await pumpEventQueue();
          await device.close();
          expect(asks, 0);
          expect(pushed, <int>[1]);
        });

        test('$kind：离线读过、服务器没有记录，再联网打开：不弹，推上去', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          int asks = 0;
          Future<KavitaSyncAction> prompt() async {
            asks++;
            return KavitaSyncAction.none;
          }

          server.net = _Net.offline;
          await device.open(prompt);
          await device.turn(4);
          await pumpEventQueue();
          await device.close();
          server.net = _Net.online;
          device.reach = KavitaReachability();
          await device.open(prompt);
          await pumpEventQueue();
          await device.close();
          expect((asks, server.raw), (0, 4));
        });

        for (final bool read in <bool>[true, false]) {
          test('$kind：推送还没答复就关书、手动标${read ? '已' : '未'}读：'
              '迟到的答复不把一致的页记回去，没发出去的页作废', () async {
            final _Kavita server = _Kavita(20);
            final _Device device = await create(server);
            Future<KavitaSyncAction> prompt() async => KavitaSyncAction.none;
            await device.open(prompt);
            server.holdNext = true;
            await device.turn(5);
            await pumpEventQueue();
            expect(server.replyPending, isTrue);
            await device.turn(6);
            final Future<void> closed = device.close();
            await pumpEventQueue();
            final Future<void> marked = device.mark(read: read);
            await pumpEventQueue();
            server.releaseReply();
            await marked;
            await closed;
            await pumpEventQueue();
            final int end = read ? 19 : 0;
            expect((await device.local(), server.index), (end, end));

            // 别的设备读到那一页：本机标记之后没动过，采用它。
            server.write(5);
            await device.open(prompt);
            await pumpEventQueue();
            await device.close();
            expect((await device.local(), server.index), (5, 5));
          });
        }

        test('$kind：读到末页、标已读没成就关书，用户接着标未读：旧会话不再去标已读', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          await device.open(() async => KavitaSyncAction.none);
          server
            ..holdNext = true
            ..failNextMarkRead = true;
          await device.turn(19);
          await pumpEventQueue();
          final Future<void> closed = device.close();
          final Future<void> marked = device.mark(read: false);
          await pumpEventQueue();
          server.releaseReply();
          await marked;
          await closed;
          await pumpEventQueue();
          expect((await device.local(), server.raw), (0, 0));
        });

        test('$kind：推送的答复丢了、翻回原来那一页，应用重启后再打开：要问，不采用自己发的旧页', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          await device.open(() async => KavitaSyncAction.none);
          await device.turn(5);
          await pumpEventQueue();
          server.net = _Net.losesReply;
          await device.turn(9);
          await pumpEventQueue();
          server.net = _Net.offline;
          await device.turn(5);
          await pumpEventQueue();
          await device.close();
          expect((await device.local(), server.raw), (5, 9));

          server
            ..restartApp()
            ..net = _Net.online;
          device.reach = KavitaReachability();
          int asks = 0;
          await device.open(() async {
            asks++;
            return KavitaSyncAction.pushLocal;
          });
          await pumpEventQueue();
          await device.close();
          expect((asks, await device.local(), server.raw), (1, 5, 5));

          // 答复收到了，那一页的账就清了：别的设备真读到第 9 页，照常采用。
          server
            ..restartApp()
            ..write(9);
          await device.open(() async {
            asks++;
            return KavitaSyncAction.none;
          });
          await device.close();
          expect((asks, await device.local()), (1, 9));
        });

        test('$kind：从没一致过、服务器有第 0 页的记录：那是有人标了未读，要问', () async {
          final _Kavita server = _Kavita(20)
            ..write(6)
            ..write(0);
          final _Device device = await create(server);
          int asks = 0;
          server.net = _Net.offline;
          await device.open(() async => KavitaSyncAction.none);
          await device.turn(4);
          await pumpEventQueue();
          await device.close();
          server.net = _Net.online;
          device.reach = KavitaReachability();
          await device.open(() async {
            asks++;
            return KavitaSyncAction.none;
          });
          await pumpEventQueue();
          await device.close();
          expect((asks, server.raw), (1, 0));
        });

        test('$kind：关书时推送还没答复就重开：等它落定再读，不误弹', () async {
          final _Kavita server = _Kavita(20);
          final _Device device = await create(server);
          bool asked = false;
          Future<KavitaSyncAction> prompt() async {
            asked = true;
            return KavitaSyncAction.none;
          }

          await device.open(prompt);
          server.holdNext = true;
          await device.turn(5);
          await pumpEventQueue();
          await device.turn(7);
          await pumpEventQueue();
          unawaited(device.close());
          final Future<void> reopened = device.open(prompt);
          await pumpEventQueue();
          server.releaseReply();
          await reopened;
          await pumpEventQueue();
          await device.close();
          expect(asked, isFalse);
          expect(server.raw, 7);
        });
      }
    });

    test('EPUB：标未读还没得到答复时清理缓存：不把标记之前的第 5 章推回去', () async {
      final Directory tmp = Directory.systemTemp.createTempSync('kavita_inv_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final _Kavita server = _Kavita(20);
      final _Epub device = await _Epub.create(server, db, tmp);
      server.net = _Net.offline;
      await device.open(() async => KavitaSyncAction.none);
      await device.turn(5);
      await pumpEventQueue();
      await device.close();
      server
        ..net = _Net.online
        ..holdNext = true;
      final List<int> pushed = <int>[];
      server.beforeDeviceWrite = pushed.add;
      final Future<void> marked = device.mark(read: false);
      await pumpEventQueue();
      expect(server.replyPending, isTrue, reason: '前提：标记还没得到答复');
      final Future<KavitaCacheCleanup> cleanup = device._service().clearCache();
      await pumpEventQueue();
      server.releaseReply();
      await marked;
      await cleanup;
      expect((await device.local(), server.raw), (0, 0));
      expect(pushed, <int>[0], reason: '只有标未读那一次写入');
    });

    // 本机读到第 4 章，别的设备读到第 9 章；第 9 章没有句子，有声书留在第 4 章。
    group('EPUB：采用了服务器的章、有声书没能跟过来', () {
      late FushiDatabase db;
      late _Kavita server;
      late _Epub device;
      int asks = 0;
      KavitaSyncAction answer = KavitaSyncAction.none;

      Future<void> open() async {
        await device.open(() async {
          asks++;
          return answer;
        });
        await pumpEventQueue();
      }

      /// 按播放：音频把正文带回第 4 章。
      Future<void> play() async {
        await device.followAudio();
        await pumpEventQueue();
      }

      void restart({_Net net = _Net.online}) {
        server
          ..restartApp()
          ..net = net;
        device.reach = KavitaReachability();
      }

      setUp(() async {
        final Directory tmp = Directory.systemTemp.createTempSync(
          'kavita_inv_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));
        db = FushiDatabase.forTesting(NativeDatabase.memory());
        server = _Kavita(20);
        device = await _Epub.create(server, db, tmp)
          ..audioAt = 4
          ..cueless = <int>{9};
        asks = 0;
        answer = KavitaSyncAction.none;
        await open();
        await device.turn(4);
        await pumpEventQueue();
        await device.close();
        expect(server.raw, 4);
        server.write(9);
      });
      tearDown(() async {
        if (device.isOpen) await device.close();
        await db.close();
      });

      Future<void> expectAskedNotPushed() async {
        expect((asks, server.raw), (1, 9));
        await device.close();
        expect(server.raw, 9);
      }

      test('在那一章读过、关书重开好几次（两侧同页）再按播放：先问', () async {
        for (int i = 0; i < 3; i++) {
          await open();
          await device.turn(9); // 章内往下读：存下的位置带字符锚。
          await device.close();
          restart();
        }
        await open();
        await play();
        await expectAskedNotPushed();
      });

      test('采用后离线重开，联网后再按播放：先问', () async {
        await open();
        await device.close();
        restart(net: _Net.offline);
        await open();
        expect(device.session!.audioBehindSection, 9);
        server.net = _Net.online;
        await play();
        await expectAskedNotPushed();
      });

      test('离线时按播放、关书，联网重开：先问', () async {
        await open();
        await device.close();
        restart(net: _Net.offline);
        await open();
        await play();
        await device.close();
        restart();
        await open();
        await expectAskedNotPushed();
      });

      test('后台对账采用的，反复重开后再按播放：先问', () async {
        Future<void> refresh() => KavitaProgressRefresher().refresh(
          db: db,
          servers: <KavitaServerConfig>[_config()],
          apiFor: (_) => server.api,
          force: true,
        );
        await refresh();
        expect(await device.local(), 9);
        for (int i = 0; i < 2; i++) {
          await open();
          await device.turn(9);
          await device.close();
          await refresh();
          restart();
        }
        await open();
        await play();
        await expectAskedNotPushed();
      });

      test('音频带回旧章就关书，清理缓存：不推，书留着', () async {
        await open();
        await play();
        answer = KavitaSyncAction.none;
        await device.close();
        restart();
        await device._service().clearCache();
        expect(server.raw, 9);
        expect(await db.getEpubBook('Book'), isNotNull);
        expect(await device.local(), 4);
      });

      for (final int other in <int>[2, 11]) {
        final String moved = other < 9 ? '翻回第 2 章' : '读到第 11 章';
        for (final bool hasCues in <bool>[false, true]) {
          test('标记还在时关书，别的设备$moved（${hasCues ? '有' : '没有'}句子），重开采用后按播放：'
              '${hasCues ? '音频已经过去，不问' : '先问'}', () async {
            device.cueless = <int>{9, if (!hasCues) other};
            await open();
            expect(device.session!.audioBehindSection, 9, reason: '前提：标记还在');
            await device.close();
            server.write(other);
            restart();
            await open();
            expect((asks, await device.local()), (0, other));
            if (hasCues) {
              expect(device.audioAt, other);
              expect(device.session!.audioBehindSection, isNull);
              return;
            }
            expect(device.session!.audioBehindSection, other);
            await play();
            expect((asks, server.raw), (1, other));
            await device.close();
            expect(server.raw, other);
          });
        }

        test('音频离线带回旧章后关书，别的设备$moved，重开：先问，旧章不推', () async {
          await open();
          await device.close();
          restart(net: _Net.offline);
          await open();
          await play();
          await device.close();
          server.write(other);
          restart();
          await open();
          await device.close();
          expect((asks, server.raw, await device.local()), (1, other, 4));
        });
      }

      test('音频把正文带走后，用户自己跳去别的章（跳章、点「下一句」跨章）：照常推，不问', () async {
        server.net = _Net.online;
        await open();
        server.net = _Net.offline;
        await play();
        server.net = _Net.online;
        device.session!.onUserJumped(5, recordingSettled: true);
        device.audioAt = 5;
        await play();
        expect((asks, server.raw), (0, 5));
      });

      test('音频刚把正文带走、旧章还没推，用户就跳去别的章：不拿旧章来问', () async {
        server.net = _Net.online;
        await open();
        await device.followAudio();
        device.session!.onUserJumped(5, recordingSettled: true);
        await pumpEventQueue();
        expect((asks, server.raw), (0, 9));
        device.audioAt = 5;
        await play();
        expect((asks, server.raw), (0, 5));
      });

      test('只把正文跳回采用的那一章：有声书仍没跟过来，再按播放照样先问', () async {
        await open();
        device.session!.onUserJumped(9);
        await device.turn(9);
        await play();
        await expectAskedNotPushed();
      });

      test('当场选了本机：推上去，之后音频接着走不再问', () async {
        answer = KavitaSyncAction.pushLocal;
        await open();
        await play();
        await pumpEventQueue();
        expect((asks, server.raw), (1, 4));
        device.audioAt = 5;
        await play();
        expect((asks, server.raw), (1, 5));
      });

      test('用户自己从那一章翻走：照常推，重开后音频再带走也不问', () async {
        await open();
        await device.turn(10);
        await pumpEventQueue();
        expect((asks, server.raw), (0, 10));
        await device.close();
        restart();
        await open();
        await play();
        expect((asks, server.raw), (0, 4));
      });

      test('那一章有句子：音频一起过去，接着念下一章照常推', () async {
        device.cueless = <int>{};
        await open();
        expect((device.audioAt, device.session!.audioBehindSection), (9, null));
        device.audioAt = 10;
        await play();
        expect((asks, server.raw), (0, 10));
      });
    });
  }
}
