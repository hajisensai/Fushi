import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// PR#1172 复审前置 ②：`mineImmersion` 的 **bilibili 段**（通用可裁流路径）此前
/// 零覆盖——实测把 `requireAudio` 翻成 false（允许出无声卡）、把封面名换成
/// `netflix_shot.jpg`（把 B 站卡标成 Netflix 来源）在全量 4374 条测试下都全绿放过。
///
/// 这段代码没有可注入的缝（`mineImmersion` 内部 `new` 引擎、读真 `AppModel`、
/// 真 `_bilibiliClipMiner`），源码扫描是能落地的最强层，与
/// `remote_mining_image_mode_test.dart` 的源码守卫同形。
///
/// 钉死五条不变式：
/// 1. `requireAudio: true` —— 这条路有真实音轨（DASH 音频流），缺音频必须中止，
///    不出只有一张图的无声卡；
/// 2. 零/负长度窗在**进引擎之前**就以 `ImmersionMineAborted` 返回（主机映成 `remoteMineError`） —— 引擎的
///    `requireAudio` 在 `hasRange == false` 时不会中止（见
///    `immersion_mining_engine.dart` 的 `viaProvidedBytes` 分支），少了这道前置门
///    就会静默降级成无声卡；
/// 3. 封面文件名前缀是 `web_shot.jpg` 而不是任何 netflix 前缀 —— 媒体库里要一眼
///    看得出这张图来自网页解码帧那条路，不是 Netflix 录制片段；
/// 4. `mediaSource: null` —— 封面走扩展给的原始解码帧，不再解析一路视频轨
///    （未登录只拿得到 480P 视频轨，且会带上弹幕/UI 层）；
/// 5. 本段**不得**出现动图格式 / 「动图 vs 静态帧」两个参数。它们在这条路上恒不
///    生效（`mediaSource` 为 null ⇒ 抽动图与抽起点帧的前置守卫都失败；服务端路径
///    无 `stillFallback` ⇒ 抽当前帧也失败；且 `providedCoverBytes` 非空时封面在
///    `if (coverPath == null)` 之前就已写好，整段阶梯不被求值）。
///    按 B 站分支自身的请求断言，防止 YouTube / Netflix 的同名参数代过。
void main() {
  final DartSource source = DartSource.library(
    'lib/src/mining/immersion_payload_mining.dart',
  );
  final FunctionBody body = source.body('mineImmersionPayload');
  final IfStatement branch = nodesOf<IfStatement>(body).singleWhere(
    (IfStatement s) =>
        countExpressions(
          s.expression,
          "payload.clipSourceKind == 'bilibili'",
        ) ==
        1,
  );
  final Statement segment = branch.thenStatement;
  final Expression engine = callsNamed(segment, 'mine').single;
  final Expression request = callsNamed(
    engine,
    'ImmersionMiningRequest',
  ).single;
  final Map<String, Expression> arguments = namedArgumentsOf(request);

  group('源码扫描守卫：mineImmersion 的 bilibili 段（PR#1172 前置 ②）', () {
    test('requireAudio: true —— 缺音频即失败，不出无声卡', () {
      expect(
        arguments['requireAudio']?.toSource(),
        'true',
        reason:
            'bilibili 这条路有真实 DASH 音轨，缺音频必须中止；翻成 false 就是'
            '允许出「只有一张图」的无声卡（实测存活变异 D5）。',
      );
    });

    test('零/负长度窗在进引擎之前就中止返回', () {
      final IfStatement guard = nodesOf<IfStatement>(segment).singleWhere(
        (IfStatement s) => sameCode(
          s.expression.toSource(),
          'payload.clipEndMs! <= payload.clipStartMs!',
        ),
      );
      expect(guard.end, lessThan(engine.offset), reason: '零/负长度窗必须在进引擎前中止');
      final ReturnStatement abort = nodesOf<ReturnStatement>(
        guard.thenStatement,
      ).single;
      expect(
        callsNamed(abort, 'ImmersionMineAborted').single,
        same(abort.expression),
      );
      expect(source.code(abort), contains("'Anki.mineImmersion.bilibili'"));
    });

    test('封面名前缀是 web_shot.jpg，不得冒充 netflix 来源', () {
      expect(
        source.code(arguments['providedCoverName']!),
        contains("'web_shot.jpg'"),
        reason:
            '媒体库里要一眼看得出这张图来自网页解码帧那条路。'
            '换成 netflix 前缀会把 B 站卡标成 Netflix 来源（实测存活变异 D7）。',
      );
      expect(
        source.code(segment).contains('netflix'),
        isFalse,
        reason: 'bilibili 段不该出现任何 netflix 字样 —— 那是另一条捕获链路。',
      );
    });

    test('mediaSource: null —— 封面走扩展的原始解码帧，不解析视频轨', () {
      expect(
        arguments['mediaSource']?.toSource(),
        'null',
        reason:
            '解析视频轨既慢又错（未登录只拿得到 480P、且带弹幕/UI 层）；'
            '封面由扩展的 providedCoverBytes 给。',
      );
    });

    test('B 站防盗链头随请求下发给 ffmpeg（BUG-2730）', () {
      expect(
        arguments['mediaSourceHttpHeaders']?.toSource(),
        'bi.httpHeaders',
        reason:
            'upos / PCDN 节点不带 Referer 一律 403；按 host 白名单猜 Referer '
            '追不上 PCDN 域名轮换，必须由流解析层声明、随请求下发。',
      );
    });

    test('番剧（bilibili-pgc）与稿件同走这一段，只是音轨来路不同', () {
      // 番剧的音轨由扩展在页面主世界里解析后回传（要带 SESSDATA，服务端匿名请求拿不到）。
      // 它必须复用**同一段**实现：拆成另一段就会把 requireAudio / 零窗前置门 / web_shot.jpg
      // 这几条不变式各抄一份，然后慢慢走偏（本文件正是为这类漂移存在的）。
      expect(
        countExpressions(branch.expression, 'isBilibiliPgc'),
        isPositive,
        reason:
            'bilibili-pgc 这个 kind 不再接在这段上了：要么被拆成独立分支（不变式被'
            '复制一份），要么整条番剧链路被删掉了。',
      );
      expect(
        callsNamed(segment, 'buildPgcRequest'),
        isNotEmpty,
        reason:
            '番剧只挑流、不打网络（音轨响应体随请求一起来），退回 buildRequest 会去'
            '匿名打 playurl —— 大会员内容必然解析失败。',
      );
    });

    test('页面带来的音轨走一次性中继：引擎不管成败都要收掉它（BUG-6809）', () {
      final TryStatement guarded = nodesOf<TryStatement>(segment).singleWhere(
        (TryStatement s) => callsNamed(s.body, 'mine').contains(engine),
      );
      expect(
        hasStatement(guarded.finallyBlock!, 'await bi.release();'),
        isTrue,
      );
    });

    test('稿件带了页面内 playurl 就用它（反馈 Atbl_kOuZK：服务端匿名请求被 412）', () {
      final Expression usePage = variableInitializerIn(body, 'usePagePlayurl');
      expect(
        countExpressions(usePage, "payload.clipSourceKind == 'bilibili'"),
        1,
      );
      expect(
        countExpressions(usePage, 'payload.clipSourcePlayurlBody != null'),
        1,
      );
      final AssignmentExpression assign = nodesOf<AssignmentExpression>(segment)
          .singleWhere(
            (AssignmentExpression a) => a.leftHandSide.toSource() == 'bi',
          );
      final ConditionalExpression choose =
          assign.rightHandSide as ConditionalExpression;
      expect(choose.condition.toSource(), 'usePagePlayurl');
      expect(callsNamed(choose.thenExpression, 'buildPgcRequest'), isNotEmpty);
      expect(
        callsNamed(choose.elseExpression, 'buildRequest').single.toSource(),
        startsWith('_bilibiliClipMiner.buildRequest('),
      );
      expect(engine.toSource(), startsWith('ImmersionMiningEngine().mine('));
      final String bg = File(
        '../tools/browser-extension/background.js',
      ).readAsStringSync();
      expect(bg, contains('async function fushiResolveBilibiliUgcPlayurl('));
      expect(
        bg,
        contains("msg.clipSourceKind === 'bilibili' && msg.clipSourceId"),
        reason: '扩展没给稿件（kind=bilibili）在页面主世界里取 playurl',
      );
      expect(
        File('assets/browser_extension/background.js').readAsStringSync(),
        bg,
        reason: 'app 内置的扩展副本必须与 tools/browser-extension 同步',
      );
    });

    test('本段不得下发动图格式 / 静态帧模式两个恒不生效的参数', () {
      expect(
        arguments.containsKey('imageMode'),
        isFalse,
        reason:
            '这条路 mediaSource 为 null 且封面已由 providedCoverBytes 写好，'
            '引擎的封面提取阶梯不执行，不应该传入 imageMode。',
      );
      expect(
        arguments.containsKey('animatedFormat'),
        isFalse,
        reason:
            '同上：抽动图的前置守卫要求 mediaSource 非空，这里恒为 null。'
            '多一份同名字面量会稀释 remote_mining_animated_format_test.dart 的判据。',
      );
      // 反面：真正生效的那个必须留着 —— providedCoverBytes 短路会按它归一化编码
      // （immersion_mining_engine.dart 的 cardScreenshotEncodingFor）。
      expect(
        arguments['stillFormat']?.toSource(),
        'settings.stillFormat',
        reason:
            '静图格式在这条路上是**真生效**的（provided 字节按它重编码），'
            '不能连它一起删掉。',
      );
    });
  });
}
