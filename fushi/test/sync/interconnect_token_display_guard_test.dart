import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import 'fushi_sync_server_source_corpus.dart';
import 'sync_settings_schema_source_corpus.dart';

/// TODO-1330 ④ 源码守卫：互联「访问令牌」两端显示不再摆出两个对不上的数字。
///
/// 根因是 UI 呈现困惑，不是功能 bug：host 端显示的是共享服务器令牌
/// (getServerPassword / sync_server_password)；client 端存的是配对时 host 按设备铸造的
/// per-peer token (配对行上的行内凭据)。二者天生不同、且 _validateAuth 同时受理——过去
/// 把 client 令牌当成一个显眼数字摆出来 + 加说明解释「为何两端不一样」，反而更困惑。
///
/// 现在的修复：client 令牌配对后自动填入，已连接就只显示「已连接」状态，原始令牌收进
/// 「手动填写」折叠项（ExpansionTile），不再和 host 端令牌摆成两个数字。两条解释性说明
/// (sync_client_token_hint / sync_server_token_self_hint) 一并删除。令牌取值来源与后端
/// 鉴权双接受一概不动（Never break userspace）。本守卫钉住：
///  (1) client 令牌框收进「手动填写」折叠 (ExpansionTile + sync_client_token_manual)，
///      已连接显示 sync_client_connected 状态，且不再带 sync_client_token_hint 说明；
///  (2) server 令牌显示保留 sync_server_token，且不再带 sync_server_token_self_hint 说明；
///  (3) 令牌取值来源不被对调：client 读配对行的共同凭据（interconnectSharedToken）、server 读 getServerPassword；
///  (4) server _validateAuth 仍「共享令牌 + 任一 per-peer token」双接受（澄清 UI 不得
///      连带砍掉双接受，Never break userspace）。
void main() {
  // 切片先经 [compactCode]（掩注释 + 折叠空白），needle 同样折叠空白：守卫钉语义而非
  // `dart format` 的换行布局（`Text(` 与 `t.sync_server_token` 被拆到两行仍须命中）。
  bool has(String compacted, String needle) =>
      compacted.contains(needle.replaceAll(RegExp(r'\s+'), ''));

  String clientWidgetSlice(String corpus) {
    final int start = corpus.indexOf('class _FushiServerConfigWidgetState');
    expect(start, greaterThanOrEqualTo(0), reason: '客户端配置 widget 丢失');
    final int end = corpus.indexOf('class _ServerModeWidget', start);
    expect(end, greaterThan(start));
    return compactCode(corpus.substring(start, end));
  }

  String serverWidgetSlice(String corpus) {
    final int start = corpus.indexOf('class _ServerModeWidgetState');
    expect(start, greaterThanOrEqualTo(0), reason: '服务器模式 widget 丢失');
    final int end = corpus.indexOf('class _LanDiscoveryWidget', start);
    expect(end, greaterThan(start));
    return compactCode(corpus.substring(start, end));
  }

  test('client 令牌收进「手动填写」折叠 + 已连接只显示状态，不再带 per-peer 说明文案', () {
    final String corpus = readSyncSettingsSchemaSource();
    final String client = clientWidgetSlice(corpus);
    // 令牌输入框仍在（手动粘贴对端令牌的回退路径），但收进 ExpansionTile 折叠项。
    expect(
      has(client, 'ExpansionTile('),
      isTrue,
      reason: 'client 令牌框未收进折叠项——原始令牌又被摆成显眼数字会重现困惑。',
    );
    expect(
      has(client, 't.sync_client_token_manual'),
      isTrue,
      reason: '「手动填写令牌」折叠标题丢失。',
    );
    expect(
      has(client, 't.sync_client_connected'),
      isTrue,
      reason: '已连接状态提示丢失——应以状态代替摆出原始令牌数字。',
    );
    expect(
      has(client, 'labelText: t.sync_client_token'),
      isTrue,
      reason: '折叠项内的令牌输入框标签丢失（手填回退路径必须保留）。',
    );
    // 解释「两端为何不一样」的说明已删除——改用隐藏令牌而非加说明。
    expect(
      has(client, 't.sync_client_token_hint'),
      isFalse,
      reason: 'client 不应再带解释性说明——隐藏令牌后无需解释差异。',
    );
    expect(
      has(client, 'labelText: t.sync_server_token'),
      isFalse,
      reason: 'client 令牌框不得用 sync_server_token 标签。',
    );
  });

  test(
    'server 令牌显示保留 sync_server_token，且不再带 sync_server_token_self_hint 说明',
    () {
      final String corpus = readSyncSettingsSchemaSource();
      final String server = serverWidgetSlice(corpus);
      expect(
        has(server, 'Text(t.sync_server_token'),
        isTrue,
        reason: 'server 共享令牌显示标签丢失。',
      );
      expect(
        has(server, 't.sync_server_token_self_hint'),
        isFalse,
        reason: 'server 令牌不应再带解释性说明——隐藏 client 令牌后无需解释差异。',
      );
    },
  );

  test(
    '令牌取值来源不被对调：client 读配对行的共同凭据（interconnectSharedToken）、server 读 getServerPassword',
    () {
      final String corpus = readSyncSettingsSchemaSource();
      final String client = clientWidgetSlice(corpus);
      final String server = serverWidgetSlice(corpus);
      expect(
        has(client, 'interconnectSharedToken('),
        isTrue,
        reason: 'client 必须读配对行上的 per-peer 客户端令牌（interconnectSharedToken）。',
      );
      expect(
        has(client, 'getServerPassword()'),
        isFalse,
        reason: 'client 不得读 host 共享令牌。',
      );
      expect(
        has(server, 'getServerPassword()'),
        isTrue,
        reason: 'server 必须显示共享服务器令牌（getServerPassword）。',
      );
      expect(
        has(server, 'interconnectSharedToken('),
        isFalse,
        reason: 'server 不得显示客户端 per-peer 令牌。',
      );
    },
  );

  test('server 认凭据（_identifyCredential）仍双接受：共享 _token + 任一 per-peer token', () {
    // B3 拆分后认凭据 / _credentialSnapshot 在 auth.part.dart；读合并语料（已归一成 LF）。A2 起认凭据
    // 同时回「这枚凭据归谁」（共享口令 / 某一台设备），函数叫 _identifyCredential。
    final String s = readFushiSyncServerSource();
    final int start = s.indexOf(
      'Future<_CredentialOwner?> _identifyCredential(String password) async {',
    );
    expect(start, greaterThanOrEqualTo(0), reason: '_identifyCredential 丢失');
    final int end = s.indexOf('Future<String?> _pairedPeerIdentity(', start);
    expect(end, greaterThan(start));
    final String body = compactCode(s.substring(start, end));
    expect(
      has(body, 'utf8.encode(_token)'),
      isTrue,
      reason: '_identifyCredential 丢了共享令牌兼容路径（Never break userspace）。',
    );
    expect(
      has(body, '_credentialSnapshot()'),
      isTrue,
      reason: '_identifyCredential 丢了 per-peer token 受理——UI 澄清不得连带砍掉双接受。',
    );
  });
}
