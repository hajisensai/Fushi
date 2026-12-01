// BUG-1053：Hibiki 桌面版一启动就无条件创建 libtorrent session（绑 6881 TCP+UDP、
// DHT 默认开），哪怕用户一个下载任务都没有、也没配过 qBittorrent。持续的全球 DHT
// 小包把家用路由器 NAT/conntrack 表撑爆 → 整机网络周期性高延迟，关掉 Hibiki 即恢复。
//
// 实测取证（2026-07-24，用户机上运行中的 hibiki.exe）：
//   TCP Listen  0.0.0.0:6881 / 192.168.1.30:6881 / 127.0.0.1:6881
//   UDP Listen  同上（UDP 6881 = DHT）
//
// 修复把「能力探测」与「真实会话」拆开：探测只加载 DLL 不碰网络，session 留到第一次
// 真的要用下载后端时才懒建。本测试用源码守卫锁死这条不变量——真会话的行为层验证需要
// 本地做种夹具 + DLL（见 embedded_torrent_host_test.dart，CI 上多半 skip），守不住
// 「启动时不许开 session」这件事，故必须在源码层守。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

String _read(String relPath) => File(relPath).readAsStringSync();

/// 取以 `=>` 表达式体收尾的成员声明（如 `bool get isEmbeddedTorrentReady => …;`）。
///
/// 右边界是终止该表达式的**顶层分号**（括号/方括号/花括号深度归零处），与行数无关。
/// 不能用 [methodBody]：表达式体成员根本没有花括号体，配对扫描会一路配到后面某个
/// 真方法上去，窗口静默指向错误对象。
String _expressionBodyMember(String src, String signature) {
  final String structural = maskCommentsAndStrings(src);
  final int start = structural.indexOf(signature);
  expect(start, greaterThanOrEqualTo(0), reason: '找不到成员声明：$signature');
  int depth = 0;
  for (int i = start; i < structural.length; i++) {
    final String c = structural[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    if (c == ';' && depth == 0) return src.substring(start, i + 1);
  }
  fail('表达式体成员没有收尾分号：$signature');
}

void main() {
  group('BUG-1053 内置 torrent 会话必须懒建（空闲用户不得跑 DHT）', () {
    late String appModel;
    late String host;

    setUpAll(() {
      appModel = _read('lib/src/models/app_model.dart');
      host = _read(
        '../packages/fushi_engine/lib/media/torrent/embedded_torrent_host.dart',
      );
    });

    test('startAnimeDownloadService 不得创建 libtorrent session', () {
      // 窗口=方法体（花括号配对）。原 `_memberBody` 是「找下一个 `\n  }`，找不到就退
      // 定长 2500」：`\n  }` 这半赌的是方法体里不出现同样 2 空格缩进的闭合行，退定长
      // 那半更是假绿温床——本方法体实测 3605 字符，一旦 `\n  }` 匹配失败，下面这条
      // isFalse 断言就只扫前 2500 字符、后面 1100 字符里出现 open() 也照样绿。
      final String body = methodBody(
        appModel,
        'Future<void> startAnimeDownloadService()',
      );
      expect(
        body.contains('EmbeddedTorrentHostClient.open('),
        isFalse,
        reason: 'BUG-1053 回归：启动即建 session = 空闲也在跑 DHT/占 6881',
      );
      expect(
        maskCommentsAndStrings(body).contains('_ensureEmbeddedTorrentHost('),
        isFalse,
        reason: 'BUG-1053 回归：启动即懒建 = 空闲也在跑 DHT/占 6881',
      );
      // 只记保存路径（TODO-1961 起是活动根 + 历史根集合），真会话交给懒建入口。
      expect(body.contains('_embeddedTorrentSaveRoots'), isTrue);
    });

    test('后端工厂在真要用时才懒建（且仅内置后端路径）', () {
      // BUG-3577：工厂同步交出代理，代理里再等懒建出的工作 isolate。N4 起「造哪个
      // 后端」收进引擎 TorrentBackendFactory（torrent_backend_selection.dart），app
      // 只交来源：内置来源的 ensure 必须是懒建入口，不能是已开好的 session。
      final String factory = _expressionBodyMember(
        appModel,
        'TorrentBackendFactory get _torrentBackends',
      );
      expect(
        maskCommentsAndStrings(
          factory,
        ).contains('ensure: _ensureEmbeddedTorrentHost,'),
        isTrue,
        reason: 'BUG-1053：内置后端路径必须走懒建入口',
      );
      final String selection = _read(
        '../packages/fushi_engine/lib/media/torrent/torrent_backend_selection.dart',
      );
      expect(
        maskCommentsAndStrings(selection).contains('host: embedded.ensure(),'),
        isTrue,
        reason: 'BUG-1053：工厂只在真造内置后端时才调懒建入口',
      );
      expect(
        appModel.contains(
          'Future<EmbeddedTorrentHostClient?> _ensureEmbeddedTorrentHost()',
        ),
        isTrue,
      );
    });

    test('就绪判定走能力探测，不再等价于「已开 session」', () {
      // 窗口=该表达式体成员的完整声明（顶层分号收口），不是 `+400` 定长窗口：
      // getter 一旦多包一层三元或换行，探测调用就漂出窗口、断言凭空变假。
      final String ready = _expressionBodyMember(
        appModel,
        'bool get isEmbeddedTorrentReady',
      );
      // 就绪判定只有一个来源：后端工厂的能力快照（落点 / 就绪 / 可借出共用），快照读
      // _embeddedTorrentHostCapabilities，后者走运行库探测、不要求 session。
      expect(
        ready.contains('_torrentBackends.availability'),
        isTrue,
        reason: '就绪判定不再手搭能力快照，与落点规则读同一份',
      );
      // 以下全部在去掉注释与字符串字面量的代码上判：注释里写一句调用名不能让断言变绿。
      final String capabilities = maskCommentsAndStrings(
        methodBody(
          appModel,
          'EmbeddedTorrentHostCapabilities? _embeddedTorrentHostCapabilities()',
        ),
      );
      expect(
        capabilities.contains('probeEmbeddedTorrentCapabilities()'),
        isTrue,
        reason: 'BUG-1053：就绪判定若仍要求 session 存在，启动就又得开 session',
      );
      // 运行库判据与能力快照同出一处探测（可覆写的那一个）：测试替换探测时两者不会
      // 一真一假。
      final String runtime = maskCommentsAndStrings(
        _expressionBodyMember(
          appModel,
          'bool get isEmbeddedTorrentRuntimeAvailable',
        ),
      );
      expect(runtime.contains('probeEmbeddedTorrentCapabilities()'), isTrue);
      final String probe = maskCommentsAndStrings(
        _expressionBodyMember(
          appModel,
          'EmbeddedTorrentHostCapabilities? probeEmbeddedTorrentCapabilities()',
        ),
      );
      expect(probe.contains('EmbeddedTorrentHost.probeCapabilities('), isTrue);
      // 带不带参数、中间有没有空白、调用还是 tear-off（`final f = ...; f()`）都算
      // 直接问静态宿主：只要成员体里出现这个静态成员名就判红。
      final RegExp staticProbe = RegExp(
        r'EmbeddedTorrentHost\s*\.\s*probeCapabilities\b',
      );
      for (final MapEntry<String, String> body in <String, String>{
        '_embeddedTorrentHostCapabilities': capabilities,
        'isEmbeddedTorrentRuntimeAvailable': runtime,
      }.entries) {
        expect(
          staticProbe.hasMatch(body.value),
          isFalse,
          reason: '${body.key} 不得绕过可覆写的探测直接问静态宿主',
        );
      }
    });

    test('运行库判据只看 DLL，不掺下载服务是否已备好路径', () {
      // 反馈 cliIUL82nf：两者用 `&&` 合在一起时，服务没起就短路、不探测 DLL，
      // 下载后端引导把「服务未启动」误报成「本次安装缺少内置引擎运行库」。
      final String runtime = _expressionBodyMember(
        appModel,
        'bool get isEmbeddedTorrentRuntimeAvailable',
      );
      for (final String serviceState in <String>[
        '_embeddedTorrentSaveRoots',
        '_embeddedTorrentResumeDir',
        'isEmbeddedTorrentHostPrepared',
      ]) {
        expect(
          runtime.contains(serviceState),
          isFalse,
          reason: '运行库判据不得依赖下载服务状态：$serviceState',
        );
      }
    });

    test('probeAvailable 只加载引擎，绝不创建 session', () {
      // 窗口=方法体（花括号配对）。原写法是「找下一个 `\n  }`，找不到就退定长 1200」：
      // 前半赌方法体里不出现同缩进闭合行，后半的静默兜底更是假绿温床——探测体一长，
      // 下面两条 isFalse 就只扫前 1200 字符，后面真写了 session.open( 也照样绿。
      // BUG-3577：probeAvailable 委托给 probeCapabilities（顺带读出 DLL 能力位），
      // 真正加载引擎的是后者，窗口跟着它走。
      final String probe = methodBody(host, 'static bool probeAvailable(');
      expect(probe.contains('probeCapabilities('), isTrue);
      final String body = methodBody(
        host,
        'static EmbeddedTorrentHostCapabilities? probeCapabilities(',
      );
      expect(body.contains('EmbeddedTorrentEngine.open('), isTrue);
      expect(
        body.contains('EmbeddedTorrentSession.open('),
        isFalse,
        reason: 'BUG-1053：探测里建 session 就等于没修',
      );
      // 探测不该需要保存路径（不落盘、不下载）。
      expect(body.contains('baseSavePath'), isFalse);
    });

    test('只有 open() 建 session，且它只被懒建入口调用', () {
      // AppModel 里起工作 isolate（= 建 session）的调用点只剩懒建入口一处。
      final Iterable<Match> hits = RegExp(
        r'EmbeddedTorrentHostClient\.open\(',
      ).allMatches(maskCommentsAndStrings(appModel));
      expect(hits.length, 1, reason: 'BUG-1053：AppModel 里 open() 只应出现在懒建入口');
      final String open = methodBody(
        appModel,
        'Future<EmbeddedTorrentHostClient?> _openEmbeddedTorrentHost(',
      );
      expect(open.contains('EmbeddedTorrentHostClient.open('), isTrue);
      final String ensure = methodBody(
        appModel,
        'Future<EmbeddedTorrentHostClient?> _ensureEmbeddedTorrentHost()',
      );
      expect(ensure.contains('_openEmbeddedTorrentHost('), isTrue);
    });

    test('懒建 host 时 session 初始 DHT 必须显式关闭', () {
      final String ensure = methodBody(
        appModel,
        'Future<EmbeddedTorrentHostClient?> _ensureEmbeddedTorrentHost()',
      );
      final String structural = maskCommentsAndStrings(ensure);
      expect(
        RegExp(
          r'EmbeddedTorrentHostOpenArgs\([\s\S]*?enableDht\s*:\s*false',
        ).hasMatch(structural),
        isTrue,
        reason: 'BUG-1648：resume 恢复阶段若先开 DHT，门控接管前仍会产生空闲流量',
      );
    });
  });
}
