// 服务器远程复习的导入卡面探针（Windows 离屏 runner，手动跑；BUG-5949 / BUG-5950）：本机导入给定的 .apkg，
// 与一台测试 fushi_server 配对、把复习库同步过去、让服务器提供这份 profile，再在远程复习（[SrsRemoteCollectionScope]，
// 卡面媒体经 [SrsRemoteMediaStore] 按名字从服务器补拉）里打开导入出的每个顶层牌组，问题面 / 答案面各记一次卡面
// DOM 状态并截图（与 srs_apkg_card_media_itest.dart 同一套状态脚本）。另外把每个笔记类型的媒体别名目标（卡面
// 脚本运行时才拼出名字、没有笔记引用的 `_` 文件）逐个向服务器要一次，证明它们经同步到了服务器。
//
//   .\tool\run_windows_itest.ps1 integration_test/srs_server_card_media_itest.dart `
//     -DartDefine @('FUSHI_PROBE_APKG=<dir>', 'FUSHI_PROBE_PAIR_LINK_FILE=<file>',
//                   'FUSHI_PROBE_SERVER_ADMIN=https://<host>:<webui-port>',
//                   'FUSHI_PROBE_SERVER_TOKEN_FILE=<file>')
//
// 环境相关的值一律由 dart-define 给，没有本机缺省值：
// - FUSHI_PROBE_APKG：放 .apkg 的目录（按文件名顺序导入）或分号分隔的包路径。
// - FUSHI_PROBE_PAIR_LINK / FUSHI_PROBE_PAIR_LINK_FILE：可选，服务器的配对链接（`fushi://pair?...`）或存着它的文本
//   文件（runner 经 cmd.exe 转发命令行，链接里的 & 会被截断，走文件绕开）。票据 5 分钟过期、大牌组导入可能更久，
//   所以不给时探针在导入之后经 admin API（`POST /api/admin/pairing/link`）现开一张。
// - FUSHI_PROBE_SERVER_ADMIN：服务器 WebUI / admin API 的地址（自签证书，探针不校验）。
// - FUSHI_PROBE_SERVER_TOKEN / FUSHI_PROBE_SERVER_TOKEN_FILE：admin_token（`fushi_server.yaml`）或存着它的文件。
// 证据：每面一行 `[srs-server-media] …` + `srs-server-media-<n>-<deck>-<side>.png`，同时写进隔离根的
// srs_server_media_probe.txt。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_remote_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/srs/srs_app_runtime.dart';
import 'package:fushi/src/srs/srs_import_entry.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_sync_scheduler.dart' show SrsSyncNowResult;
import 'package:fushi/src/startup/test_environment.dart';
import 'package:fushi/src/sync/interconnect_link_pairing.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_targets.dart';
import 'package:fushi_engine/srs/apkg/srs_import_report.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/sync/interconnect_device_name.dart'
    show resolveInterconnectDeviceName;
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _kTag = '[srs-server-media]';

const String _apkgs = String.fromEnvironment('FUSHI_PROBE_APKG');
const String _kPairLink = String.fromEnvironment('FUSHI_PROBE_PAIR_LINK');
const String _kPairLinkFile = String.fromEnvironment(
  'FUSHI_PROBE_PAIR_LINK_FILE',
);
const String _kAdmin = String.fromEnvironment('FUSHI_PROBE_SERVER_ADMIN');
const String _kToken = String.fromEnvironment('FUSHI_PROBE_SERVER_TOKEN');
const String _kTokenFile = String.fromEnvironment(
  'FUSHI_PROBE_SERVER_TOKEN_FILE',
);

/// 直接给的 dart-define 优先，否则读 [file]（去掉首尾空白）；都没给为空串。
String _valueOrFile(String value, String file) => value.isNotEmpty
    ? value
    : file.isEmpty
    ? ''
    : File(file).readAsStringSync().trim();

/// 卡面状态（与 srs_apkg_card_media_itest.dart 相同）：通用字段 + 合成陷阱牌组的 `__trap` / `#fallback`。
const String _stateScript = '''
(function(){
  var qa = document.getElementById('qa') || document.getElementById('fushi-card-root') || document.body;
  var imgs = [].slice.call(document.images).map(function(i){
    return { s: (i.getAttribute('src') || '').slice(-48), c: i.complete, w: i.naturalWidth };
  });
  function vis(id){
    var e = document.getElementById(id);
    if (!e) return null;
    var cs = getComputedStyle(e);
    return cs.display + '/' + cs.visibility;
  }
  var base = document.querySelector('base');
  return JSON.stringify({
    trap: window.__trap || null,
    fallback: vis('fallback'),
    text: (qa.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 160),
    nimg: imgs.length,
    loaded: imgs.filter(function(i){ return i.c && i.w > 0; }).length,
    broken: imgs.filter(function(i){ return i.c && i.w === 0; }).map(function(i){ return i.s; }),
    base: base ? base.href : null,
    url: location.href.slice(0, 40),
  });
})()
''';

/// 探针行同时写进隔离根里的文件：runner 卡住被杀时 stdout 会丢。
void _log(String line) {
  debugPrint(line);
  final Directory? docs = fushiTestDirectory('app-documents');
  if (docs == null) return;
  File(
    p.join(docs.path, 'srs_server_media_probe.txt'),
  ).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
}

/// [_apkgs] 是目录时取其中全部 .apkg（按文件名排序），否则按分号拆成路径。
List<String> _packagePaths() {
  final Directory dir = Directory(_apkgs);
  if (dir.existsSync()) {
    return dir
        .listSync()
        .whereType<File>()
        .map((File f) => f.path)
        .where((String path) => path.toLowerCase().endsWith('.apkg'))
        .toList()
      ..sort();
  }
  return _apkgs.split(';').where((String s) => s.isNotEmpty).toList();
}

String _slug(String s) =>
    s.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').replaceAll(RegExp(r'_+$'), '');

/// 测试服务器的 admin API（`Authorization: Bearer <admin_token>`；自签证书不校验，只给本机测试服务器用）。
class _Admin {
  _Admin(this.base, this.token)
    : _http = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15)
        ..badCertificateCallback = ((X509Certificate _, String _, int _) =>
            true);

  final Uri base;
  final String token;
  final HttpClient _http;

  /// 一次调用：连接与整个往返各有时限，回包超过 [_maxBody] 字节就放弃（测试服务器 / 端口转发坏掉时不挂住、不吃内存）。
  /// [limit]：整个往返的时限（`srs/sync` 要等服务器一整轮同步，含媒体对账，给得长）。
  Future<Object?> call(
    String method,
    String path, [
    Object? body,
    Duration limit = const Duration(seconds: 60),
  ]) async {
    _log('$_kTag admin $method $path');
    return _call(method, path, body).timeout(limit);
  }

  static const int _maxBody = 4 << 20;

  Future<Object?> _call(String method, String path, Object? body) async {
    final HttpClientRequest req = await _http.openUrl(
      method,
      base.resolve(path),
    );
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final HttpClientResponse res = await req.close();
    final List<int> bytes = <int>[];
    await for (final List<int> chunk in res) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBody) {
        throw StateError('$method $path: reply over $_maxBody bytes');
      }
    }
    final String text = utf8.decode(bytes);
    if (res.statusCode >= 400) {
      throw StateError('$method $path -> ${res.statusCode}: $text');
    }
    return text.isEmpty ? null : jsonDecode(text);
  }

  void close() => _http.close(force: true);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '服务器远程复习：导入卡的脚本 / 运行时媒体经同步到服务器后照常可用',
    (WidgetTester tester) async {
      final String givenPairLink = _valueOrFile(_kPairLink, _kPairLinkFile);
      final String token = _valueOrFile(_kToken, _kTokenFile);
      final List<String> missing = <String>[
        if (_kAdmin.isEmpty) 'FUSHI_PROBE_SERVER_ADMIN',
        if (token.isEmpty)
          'FUSHI_PROBE_SERVER_TOKEN / FUSHI_PROBE_SERVER_TOKEN_FILE',
      ];
      if (missing.isNotEmpty) {
        fail('缺少必需的 --dart-define（探针没有本机缺省值）：${missing.join(', ')}');
      }
      final _Admin admin = _Admin(Uri.parse(_kAdmin), token);
      addTearDown(admin.close);

      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
      final AppModel appModel = await readyAppModel(tester);
      await appModel.setModuleEnabled(ModuleId.srs, true);
      await tester.pump(const Duration(seconds: 1));
      final ProviderContainer container = ProviderScope.containerOf(
        appModel.navigatorKey.currentContext!,
      );
      final SrsDbStore store = (await container.read(srsStoreProvider.future))!;
      final SrsMediaStore media = (await container.read(
        srsMediaStoreProvider.future,
      ))!;

      // 1. 本机导入，记下各笔记类型的媒体别名目标（服务器那边要有的 `_` 运行时文件）。
      for (final String path in _packagePaths()) {
        final Stopwatch clock = Stopwatch()..start();
        final SrsImportReport report = await runSrsAnkiImport(
          store: store,
          media: media,
          file: File(path),
        );
        _log(
          '$_kTag imported ${p.basename(path)} in ${clock.elapsedMilliseconds} ms: '
          'notes+${report.notesAdded} cards+${report.cardsAdded} '
          'media=${report.mediaStored} missing=${report.mediaMissing.length}',
        );
      }
      container.invalidate(srsRevisionProvider);
      await tester.pump(const Duration(seconds: 1));
      final Set<String> aliasTargets = <String>{};
      for (final SrsNoteTypeView t in await store.noteTypes()) {
        if (t.mediaAliases.isEmpty) continue;
        aliasTargets.addAll(t.mediaAliases.storedNames);
        _log(
          '$_kTag local note type "${t.name}": ${t.mediaAliases.length} aliases',
        );
      }
      final int localHave = <String>[
        for (final String n in aliasTargets)
          if (media.resolve(n)?.existsSync() ?? false) n,
      ].length;
      _log(
        '$_kTag local alias targets: ${aliasTargets.length}, on disk: $localHave',
      );
      final Set<String> importedDecks = <String>{
        for (final SrsDeckSummary d in await store.deckSummaries())
          if (d.depth == 0 && d.totalCards > 0) d.fullName,
      };
      _log('$_kTag imported decks: $importedDecks');

      // 2. 配对（没给链接就现开一张，见文件头）。
      final String pairLink = givenPairLink.isNotEmpty
          ? givenPairLink
          : ((await admin.call('POST', '/api/admin/pairing/link'))!
                    as Map<String, Object?>)['uri']!
                as String;
      final FushiPairLink? link = FushiPairLink.tryParse(pairLink);
      expect(link, isNotNull, reason: '配对链接应能解析');
      _log('$_kTag pairing with ${link!.hostId}');
      final SyncRepository repo = SyncRepository(appModel.database);
      final InterconnectLinkPairingResult pairing =
          await pairWithInterconnectLink(
            repo: repo,
            link: link,
            localDeviceName: await resolveInterconnectDeviceName(
              appModel.platformServices.deviceInfo,
            ),
            pinProvider: () async => null,
          );
      _log('$_kTag pairing: $pairing');
      expect(
        pairing,
        isA<InterconnectLinkPaired>(),
        reason: pairing is InterconnectLinkPairingFailed
            ? pairing.reason
            : '$pairing',
      );
      if (!await repo.isInterconnectEnabled()) {
        await repo.setInterconnectEnabled(true);
      }

      // 3. 复习库经互联同步到服务器（首次同步确认 = 用户在复习页点了「开始同步」）。
      await container
          .read(preferencesRepositoryProvider)
          .setSrsSync2MergeConfirmed(true);
      final SrsAppRuntime runtime = container.read(srsAppRuntimeProvider)!;
      Future<void> syncOnce(String label) async {
        final Stopwatch clock = Stopwatch()..start();
        final SrsSyncNowResult r = await runtime.syncNow();
        _log(
          '$_kTag app sync $label in ${clock.elapsedMilliseconds} ms: '
          'ran=${r.ran} errors=${r.errors} peersNotJoined=${r.peersNotJoined}',
        );
      }

      await syncOnce('1');
      final String uid = await appModel.database.profileUidOf(
        await appModel.database.resolveActiveProfileId(),
      );

      // 4. 让服务器提供这份 profile 并同步，等它就绪。
      _log(
        '$_kTag server profiles: ${await admin.call('GET', '/api/admin/srs/profiles')}',
      );
      await admin.call('PUT', '/api/admin/srs', <String, Object?>{
        'addProfiles': <String>[uid],
        'defaultProfile': uid,
      });
      Map<String, Object?>? served;
      final Stopwatch wait = Stopwatch()..start();
      while (wait.elapsed < const Duration(minutes: 5)) {
        await admin.call('POST', '/api/admin/srs/sync', <String, Object?>{
          'profile': uid,
        }, const Duration(minutes: 20));
        final Map<String, Object?> status =
            (await admin.call('GET', '/api/admin/srs'))!
                as Map<String, Object?>;
        final Object? profiles = status['profiles'];
        served = profiles is List
            ? profiles
                  .cast<Map<String, Object?>>()
                  .where((Map<String, Object?> m) => m['uid'] == uid)
                  .firstOrNull
            : null;
        if (served != null &&
            served['state'] == 'ready' &&
            ((served['notes'] as num?) ?? 0) > 0) {
          break;
        }
        await tester.pump(const Duration(seconds: 3));
      }
      _log('$_kTag server profile after ${wait.elapsed.inSeconds} s: $served');
      expect(served?['state'], 'ready', reason: '服务器应提供这份 profile');
      // 服务器加入后再同步一轮（媒体对账拿到服务器的那份发布）。
      await syncOnce('2');
      await admin.call('POST', '/api/admin/srs/sync', <String, Object?>{
        'profile': uid,
      }, const Duration(minutes: 20));
      await tester.pump(const Duration(seconds: 5));

      // 5. 远程复习会话。
      final SrsRemoteHostConnector connector = container.read(
        srsRemoteHostConnectorProvider,
      );
      final List<InterconnectHostTarget> targets = await connector.configured();
      _log(
        '$_kTag hosts: ${targets.map((InterconnectHostTarget t) => t.displayName).toList()}',
      );
      expect(targets, isNotEmpty, reason: '应有已配对的服务器');
      final SrsRemoteSession session = await connector.open(targets.single);

      final Set<String> remoteTargets = <String>{};
      for (final SrsNoteTypeView t in await session.store.noteTypes()) {
        remoteTargets.addAll(t.mediaAliases.storedNames);
      }
      final List<String> fetched = <String>[];
      final List<String> notServed = <String>[];
      for (final String n in aliasTargets) {
        (await session.media.fetch(n) ? fetched : notServed).add(n);
      }
      _log(
        '$_kTag remote alias targets in note types: ${remoteTargets.length} '
        '(same as local: ${remoteTargets.containsAll(aliasTargets) && aliasTargets.containsAll(remoteTargets)}); '
        'served by server: ${fetched.length}/${aliasTargets.length} '
        'not served: ${notServed.take(20).toList()}',
      );

      // 6. 远程复习里打开导入出的牌组。
      final List<SrsDeckSummary> decks = (await session.store.deckSummaries())
          .where(
            (SrsDeckSummary d) =>
                d.depth == 0 &&
                d.totalCards > 0 &&
                importedDecks.contains(d.fullName),
          )
          .toList();
      _log(
        '$_kTag remote decks: ${decks.map((SrsDeckSummary d) => d.fullName)}',
      );
      int shotNo = 0;
      int rendered = 0;
      for (final SrsDeckSummary d in decks) {
        final String tag = '${++shotNo}-${_slug(d.fullName)}';
        SrsWebCardFace.debugController = null;
        int servedMedia = 0;
        final List<String> misses = <String>[];
        SrsWebCardFace.debugMediaServed = (Uri url, int bytes, int ms) {
          final String name = url.pathSegments.isEmpty
              ? '$url'
              : url.pathSegments.last;
          if (bytes > 0) {
            servedMedia++;
          } else {
            misses.add(name);
          }
        };
        unawaited(
          appModel.navigatorKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (BuildContext _) => SrsRemoteCollectionScope(
                store: session.store,
                media: session.media,
                child: SrsReviewPage(deckId: d.deck.id, deckName: d.fullName),
              ),
            ),
          ),
        );
        final Stopwatch clock = Stopwatch()..start();
        InAppWebViewController? controller;
        String state = '';
        while (clock.elapsed < const Duration(seconds: 90)) {
          await tester.pump(const Duration(milliseconds: 100));
          controller ??= SrsWebCardFace.debugController;
          if (controller == null) continue;
          try {
            state =
                '${await controller.evaluateJavascript(source: _stateScript).timeout(const Duration(seconds: 2))}';
          } catch (_) {
            continue;
          }
          if (state.contains('"text":"') && !state.contains('"text":""')) break;
        }

        Future<void> capture(String side) async {
          // 留 6 s 让卡片脚本把运行时媒体请求发完（远程要先从服务器补拉）。
          final Stopwatch tail = Stopwatch()..start();
          while (tail.elapsed < const Duration(seconds: 6)) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          String s = '';
          try {
            s = '${await controller?.evaluateJavascript(source: _stateScript)}';
          } catch (e) {
            s = 'eval error: $e';
          }
          final Uint8List? png = await controller?.takeScreenshot();
          if (png != null) {
            await File(
              '${observeScreenshotDir().path}/srs-server-media-$tag-$side.png',
            ).writeAsBytes(png, flush: true);
          }
          _log('$_kTag $tag $side state=$s served=$servedMedia misses=$misses');
        }

        if (controller == null) {
          _log('$_kTag $tag no card face within 90 s (last state: $state)');
        } else {
          rendered++;
          await capture('front');
          // 显示答案：复习页的主操作键（Enter），焦点驱动，不点坐标。
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await capture('back');
        }
        SrsWebCardFace.debugMediaServed = null;
        appModel.navigatorKey.currentState!.pop();
        for (int i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }
      _log('$_kTag rendered $rendered/${decks.length}');
      expect(notServed, isEmpty, reason: '媒体别名目标都应已同步到服务器');
      expect(decks, isNotEmpty, reason: '服务器上应有导入的牌组');
      expect(rendered, decks.length, reason: '远程复习的牌组都应出卡面');
    },
    skip: _apkgs.isEmpty,
    timeout: const Timeout(Duration(minutes: 45)),
  );
}
