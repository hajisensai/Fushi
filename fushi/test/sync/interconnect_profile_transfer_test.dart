import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_denial.dart';
import 'package:fushi_engine/sync/interconnect_profile_transfer.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;

import '../helpers/source_guard.dart';
import 'fushi_sync_server_source_corpus.dart';
import '../support/app_host_test_assembly.dart';

/// 互联「配置文件」（Profile）搬运的端点与门控测试。
///
/// 三道门必须**同时**成立才允许：TLS 会话、已配对 peer token、host 侧用户开关。
/// 这里覆盖不需要真 TLS 也能判定的两类不变式：
///   * 明文会话上端点恒 403（整份配置不允许降级到明文，与 service-config 同规矩）；
///   * host 能力位与「开关默认关 / 依赖未接线即不可用」的判据。
/// 只为让配置搬运「已装配」：端点表的门先看装没装（404 `not_available`），再看 HTTPS（403）。
/// 明文会话过不了门，方法一个都不会被调到。
class _ProfileCapableLibrary
    implements FushiLibraryHostService, InterconnectProfileHost {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('端点安全门（明文会话）', () {
    late Directory tempDir;
    late FushiSyncServer server;
    const String token = 'shared-token';

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('hbk_profile_xfer');
      server = partialSyncServer(
        syncDataDir: tempDir.path,
        port: 0,
        token: token,
        allowLan: false,
        libraryService: _ProfileCapableLibrary(),
      );
      await server.start();
    });

    tearDown(() async {
      await server.stop();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    Uri profileUri() =>
        Uri.parse('http://127.0.0.1:${server.port}$kInterconnectProfilePath');

    Map<String, String> authHeaders() => <String, String>{
      'Authorization': 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
    };

    test('GET 在明文会话上被拒（403 https_required）', () async {
      final http.Response res = await http.get(
        profileUri(),
        headers: authHeaders(),
      );
      expect(res.statusCode, 403);
      expect(
        parseInterconnectProfileDenialBody(res.body),
        InterconnectProfileDenial.httpsRequired,
        reason: '拒绝回结构化码，不回英文自由文本（反馈 G-ebgSnoK8）',
      );
    });

    test('PUT 在明文会话上同样被拒（入站写不得走明文）', () async {
      final http.Response res = await http.put(
        profileUri(),
        headers: authHeaders(),
        body: '{}',
      );
      expect(res.statusCode, 403);
      expect(
        parseInterconnectProfileDenialBody(res.body),
        InterconnectProfileDenial.httpsRequired,
        reason: '拒绝回结构化码，不回英文自由文本（反馈 G-ebgSnoK8）',
      );
    });

    test('没装配配置搬运的 host：404 not_available，先于 HTTPS 那道门', () async {
      final FushiSyncServer bare = partialSyncServer(
        syncDataDir: '${tempDir.path}/bare',
        port: 0,
        token: token,
        allowLan: false,
      );
      await bare.start();
      addTearDown(bare.stop);
      final http.Response res = await http.get(
        Uri.parse('http://127.0.0.1:${bare.port}$kInterconnectProfilePath'),
        headers: authHeaders(),
      );
      expect(res.statusCode, 404);
      expect(
        InterconnectDenial.parseBody(res.body),
        InterconnectDenial.notAvailable,
      );
    });

    test('其它方法一律 405（端点只认 GET/PUT）', () async {
      final http.Response res = await http.delete(
        profileUri(),
        headers: authHeaders(),
      );
      expect(res.statusCode, 405);
    });

    test('capabilities 广播 profileTransfer，明文 host 上为 false', () async {
      final http.Response res = await http.get(
        Uri.parse('http://127.0.0.1:${server.port}/api/capabilities'),
        headers: authHeaders(),
      );
      expect(res.statusCode, 200);
      final Map<String, dynamic> json =
          jsonDecode(res.body) as Map<String, dynamic>;
      final Map<String, dynamic> live = (json['liveLibrary'] as Map)
          .cast<String, dynamic>();
      expect(
        live.containsKey('profileTransfer'),
        isTrue,
        reason: 'client 靠这个字段决定要不要显示配置传输入口',
      );
      expect(
        live['profileTransfer'],
        false,
        reason: '无 TLS 时能力位必须为 false（与端点的 403 一致，别让 UI 给出假承诺）',
      );
    });
  });

  group('host 侧开关判据', () {
    late FushiDatabase db;
    late Directory tempDir;

    LocalLibraryHostService buildHost({required bool wireProfileCallbacks}) {
      return partialLibraryHost(
        database: () => db,
        dictionaryResourceRoot: tempDir,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
        isProfileTransferEnabled: wireProfileCallbacks
            ? () => SyncRepository(db).isInterconnectProfileTransferEnabled()
            : null,
        exportActiveProfileJson: wireProfileCallbacks
            ? () async => '{"type":"hibiki.profile"}'
            : null,
        importProfileJson: wireProfileCallbacks
            ? (String _) async => 'p'
            : null,
      );
    }

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      tempDir = Directory.systemTemp.createTempSync('hbk_profile_host');
    });

    tearDown(() async {
      await db.close();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('默认关：接线了回调但用户没开，仍然不可用', () async {
      final LocalLibraryHostService host = buildHost(
        wireProfileCallbacks: true,
      );
      expect(
        await host.profile.isInterconnectProfileTransferEnabled(),
        isFalse,
        reason: '整份配置的读写必须是用户显式 opt-in（BUG-988 的规矩）',
      );
    });

    test('用户开启后可用', () async {
      await SyncRepository(db).setInterconnectProfileTransferEnabled(true);
      final LocalLibraryHostService host = buildHost(
        wireProfileCallbacks: true,
      );
      expect(await host.profile.isInterconnectProfileTransferEnabled(), isTrue);
    });

    test('依赖未接线时即使开关为真也不可用（不会抛给对端 500）', () async {
      await SyncRepository(db).setInterconnectProfileTransferEnabled(true);
      final LocalLibraryHostService host = buildHost(
        wireProfileCallbacks: false,
      );
      expect(
        await host.profile.isInterconnectProfileTransferEnabled(),
        isFalse,
      );
      // 端点在开关判据为假时就 403 了，永远走不到这两个方法；真被调到也要如实抛，
      // 不能静默返回空串让对端导入一份空配置。
      expect(host.profile.exportInterconnectProfile(), throwsUnsupportedError);
      expect(
        host.profile.importInterconnectProfile('{}'),
        throwsUnsupportedError,
      );
    });

    test('开关是设备本地的持久化偏好，读回与写入一致', () async {
      final SyncRepository repo = SyncRepository(db);
      expect(await repo.isInterconnectProfileTransferEnabled(), isFalse);
      await repo.setInterconnectProfileTransferEnabled(true);
      expect(await repo.isInterconnectProfileTransferEnabled(), isTrue);
      await repo.setInterconnectProfileTransferEnabled(false);
      expect(await repo.isInterconnectProfileTransferEnabled(), isFalse);
    });
  });

  group('端点源码守卫：三道门的顺序不得被抽掉', () {
    late String src;

    setUpAll(() {
      // B3 拆分后 handler 在 sync_state.part.dart；读合并语料。
      src = readFushiSyncServerSource();
    });

    test('门声明在端点表上（TLS + 已配对 + 已装配），handler 里只剩用户开关', () {
      // 判门的顺序与拒绝回包由端点表统一执行（引擎侧 interconnect_module_layer_test 的「判门」组与
      // 门的声明快照钉住）；这里钉这条路由用的确实是那个功能声明 + 那扇门，以及用户开关还在 handler 里。
      final int decl = src.indexOf(
        'late final InterconnectFeature<InterconnectProfileHost> profile =',
      );
      expect(decl, greaterThan(0), reason: '找不到配置传输的功能声明');
      final String featureDecl = compactCode(src.substring(decl, decl + 400));
      expect(
        featureDecl,
        contains(
          compactCode(
            "InterconnectFeature<InterconnectProfileHost>('profileTransfer',"
            '() => _m?.profile.valueOrNull,'
            'tlsRequired: true,)',
          ),
        ),
        reason: '功能声明必须要求 TLS，且「没装配」由同一个声明决定（先于 TLS / 配对回 404）',
      );
      expect(
        compactCode(src),
        contains(
          compactCode(
            '_on(const InterconnectPath.exact(kInterconnectProfilePath),'
            'f.profile, InterconnectGate.pairedPeer(),',
          ),
        ),
        reason: '配置传输路由必须挂在 profile 功能上、只收已配对 peer token',
      );
      final int at = src.indexOf(
        'Future<shelf.Response> _handleInterconnectProfile(',
      );
      expect(at, greaterThan(0), reason: '找不到配置传输端点 handler');
      final String body = src.substring(at, at + 2400);
      final int gate = body.indexOf('isInterconnectProfileTransferEnabled()');
      expect(gate, greaterThan(0), reason: 'host 侧用户开关是 handler 的第一件事');
      // 开关关着必须是 403（明确拒绝），不能是 404（会被 client 当成「不支持」而静默）。
      final String gateTail = body.substring(gate, gate + 240);
      expect(
        gateTail,
        contains('InterconnectProfileDenial.disabled'),
        reason:
            '开关关着要 403 + profile_transfer_disabled，让 client 能把「关着」与「不支持」分开报',
      );
      expect(InterconnectProfileDenial.disabled.httpStatus, 403);
    });

    test('入站导入永不覆盖 host 既有配置（契约写在接口文档里）', () {
      final String iface = File(
        '../packages/fushi_engine/lib/sync/interconnect_profile_transfer.dart',
      ).readAsStringSync();
      expect(
        iface,
        contains('createNew'),
        reason: '入站一律新建 Profile 的契约必须留在接口文档里',
      );
    });
  });
}
