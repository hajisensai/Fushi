import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource;
import 'sync_settings_schema_source_corpus.dart';

/// TODO-963: 手动输入 IP 的「先探测再配对」闭环源码守卫。
///
/// 用户诉求：直接输入 IP 时应先发探测请求；网段不同 / 公网时 mDNS 发现不到对方，
/// 手动输入的 IP 也必须有 UI 路径发起配对（拿 token，免手粘）。M2 已在
/// `interconnect.part.dart` 落地：`_FushiServerConfigWidget._addOrEditUrl` 新增地址后
/// 调 `_attemptManualPair`（reachability 探测 + 配对），配对编排 `_runPairingV2` 与
/// mDNS 发现解耦（host-agnostic，只吃 baseUrl/指纹/展示名，不依赖 `FushiDevice`）。
///
/// 这些是**纯客户端 UI 接线**，没有对应的 widget/unit 测试守着——一旦有人把
/// `_addOrEditUrl` 回退成「只存地址不探测」，或把配对重新耦合回 mDNS 设备行，
/// analyze / 现有 sync 单测都不会红。此守卫在最强可落地层（源码）钉住闭环：
/// 手动 add → 探测 → 配对入口存在，且配对编排不吃 mDNS 的 `FushiDevice`。
void main() {
  final DartSource schema = DartSource.files(syncSettingsSchemaFiles());
  const String client = '_FushiServerConfigWidgetState';
  const String flow = '_PairingV2FlowMixin';

  test('手动新增地址后触发探测 + 配对（_addOrEditUrl → _attemptManualPair）', () {
    final String source = schema.declarationCode(
      '_addOrEditUrl',
      owner: client,
    );
    // 手动加/编辑地址的入口方法存在。
    expect(
      source.contains('Future<void> _addOrEditUrl({int? index}) async {'),
      isTrue,
      reason: '手动输入 IP 的 add/edit 入口方法丢失',
    );
    // 新增地址后必须调用手动配对编排（探测 + 配对），否则手输 IP 只是死存地址。
    expect(
      source.contains(
        'await _attemptManualPair(FushiClientUrl(url: normalizedResult));',
      ),
      isTrue,
      reason: '_addOrEditUrl 新增地址后未触发 _attemptManualPair（探测+配对闭环断裂）',
    );
  });

  test('手动配对先跑 reachability 探测（scope ①：probeFushiPing）', () {
    final String source = schema.declarationCode(
      '_attemptManualPair',
      owner: client,
    );
    expect(
      source.contains(
        'Future<void> _attemptManualPair(FushiClientUrl row) async {',
      ),
      isTrue,
      reason: '手动 IP 配对编排方法 _attemptManualPair 丢失',
    );
    // 探测走 /api/ping 客户端——配对前先确认可达 + 是 Fushi。BUG-1741 起必须用
    // 带失败分型的 probeFushiPing：丢原因的封装会让 UI 只能说一句「此地址未找到
    // Fushi 设备」，把证书不符/超时/端口没人全说成同一件事。
    //
    // PR#912 审查：原先这里还钉了一条「不得退回 fetchFushiPing」。那个丢原因的
    // 入口已被**删除**（`fushi_ping_client.dart`），错误用法连编译都过不了——
    // 「需要守卫来查每个调用点有没有用对」本身就是错误入口还开着的证据，入口没了
    // 守卫就该跟着走，而不是留在这里假装还在防守。
    expect(
      source.contains('await probeFushiPing('),
      isTrue,
      reason: '手动 IP 配对未先跑 reachability 探测（probeFushiPing）',
    );
    // 探测失败 / 非 Fushi 必须有 UI 反馈（向后兼容：仍保留地址供手粘 token）。
    expect(
      RegExp(
        r'\bt\.sync_pair_not_fushi\b',
      ).hasMatch(schema.declarationCode('_pingFailureMessage', owner: flow)),
      isTrue,
      reason: '探测不可达 / 非 Fushi 时缺少 UI 反馈（手动路径的「已保存该地址」文案）',
    );
  });

  test('配对编排与 mDNS 发现解耦（scope ②：_runPairingV2 host-agnostic）', () {
    final String source = schema.declarationCode('_runPairingV2', owner: flow);
    // 共享的配对编排只吃 baseUrl / 指纹 / 展示名，不依赖 mDNS 的 FushiDevice。
    expect(
      source.contains('Future<void> _runPairingV2({'),
      isTrue,
      reason: '共享配对编排 _runPairingV2 丢失',
    );
    // _attemptManualPair 必须把手动 baseUrl 喂进共享编排（而非只有 mDNS 行能配对）。
    expect(
      schema
          .bodyCode('_attemptManualPair', owner: client)
          .contains('await _runPairingV2('),
      isTrue,
      reason: '手动 IP 未接入共享配对编排 _runPairingV2',
    );
    // 配对成功后自动落 token（免用户手粘）。53NT7G_tSO 起还带上 ping 回报的
    // hostId，让新 token 同步到这台 host 的全部地址。
    expect(
      RegExp(
        r'await _onPairSuccess\(\s*baseUrl,\s*token,\s*fingerprint,',
      ).hasMatch(source),
      isTrue,
      reason: '配对成功后未自动落 token（_onPairSuccess）',
    );

    // 共享编排的辅助方法也不能依赖发现设备，不能只查入口方法。
    expect(
      schema.typeCode(flow).contains('FushiDevice'),
      isFalse,
      reason: '_runPairingV2 依赖了 mDNS 的 FushiDevice，破坏手动 IP / mDNS 解耦',
    );
  });
}
