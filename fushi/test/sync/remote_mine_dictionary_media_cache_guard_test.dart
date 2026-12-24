// BUG-2190 源码守卫：远程制卡（浏览器扩展 /api/mine）的外字嵌入链路两端都得在场。
//
// 用户卡片（AnkiDroid 截图）释义里「［参考］」「［参照］」压住正文——外字退化成 alt 文本
// 的两层根因：
//   ① 扩展 content.js 从不设 `window.embedMedia`，popup.js 只能把外字导出成 alt 文本；
//   ② 就算导出了 `<img src="fushi_dict_N.ext">`，服务端 `_HostRemoteLookupService`
//      的 mineEntry / mineImmersion 也从不 `writeDictionaryMediaCache`，repo 读不到字节。
// 两端任一漏掉，卡片上就没有外字。app 内入口（dictionary_popup_webview /
// overlay_bridge_handlers）都是「制卡前先落缓存」，远程入口必须同一步骤。
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

void main() {
  test('远程 mineEntry / mineImmersion 制卡前先落词典媒体缓存（BUG-2190）', () {
    final String src = File(
      'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
    ).readAsStringSync();
    final int cls = src.indexOf('class _HostRemoteLookupService');
    expect(cls, greaterThan(0), reason: '远程查词/制卡 service 类应在互联域装配的 part 里');
    final String body = src.substring(cls);

    final String entryBody = methodBody(
      body,
      'Future<RemoteMineResult> mineEntry({',
    );
    final String immersionDispatch = methodBody(
      body,
      'Future<RemoteMineResult> mineImmersion(',
    );
    expect(
      immersionDispatch,
      contains('_mineImmersion(payload)'),
      reason: 'mineImmersion 必须转调 _mineImmersion',
    );
    final String immersionBody = methodBody(
      body,
      'Future<RemoteMineResult> _mineImmersion(',
    );
    expect(
      entryBody,
      contains("writeDictionaryMediaCache(fields['dictionaryMedia']"),
      reason: 'mineEntry 制卡前必须把 fields.dictionaryMedia 落进 Anki 媒体缓存',
    );
    // mineImmersion 把落卡交给沉浸制卡的唯一媒体管线 mineImmersionPayload（主机 / app 内
    // 浏览器弹窗共用）：落缓存在管线入口，先于任何一条分支把卡交给 repo。
    expect(
      immersionBody,
      contains('mineImmersionPayload('),
      reason: '主机沉浸制卡必须经唯一媒体管线',
    );
    final String pipeline = File(
      'lib/src/mining/immersion_payload_mining.dart',
    ).readAsStringSync();
    final int pipelineStart = pipeline.indexOf(
      'Future<ImmersionMineAttempt> mineImmersionPayload(',
    );
    expect(pipelineStart, greaterThan(0));
    final int cacheAt = pipeline.indexOf(
      "writeDictionaryMediaCache(payload.fields['dictionaryMedia']",
      pipelineStart,
    );
    expect(
      cacheAt,
      greaterThan(pipelineStart),
      reason: '沉浸制卡三条分支最终都走 repo 渲染，同样要先落缓存',
    );
    expect(
      cacheAt,
      lessThan(pipeline.indexOf('repo: repo', pipelineStart)),
      reason: '落缓存必须在把卡交给 repo 之前',
    );
    // 落缓存必须在拿 repo / 制卡之前（顺序守卫：缓存在前，repo 才读得到）。
    // #2477 起远程制卡改走宿主的 `hostMiningAnkiRepository`（遵守本机挖词目标），
    // 不再直接 `createAnkiRepository()`；锚点随之换，并先断言锚点存在，免得 -1
    // 让顺序比较失去意义。
    // 反馈 biLEesNqWb：再改走 `_miningRepository`——无配置视图时就是
    // hostMiningAnkiRepository，扩展所选配置时按视图的 Anki 设置建。
    expect(
      RegExp(
        r'BaseAnkiRepository get _miningRepository \{[^}]*'
        r'_host\.hostMiningAnkiRepository',
      ).hasMatch(body),
      isTrue,
      reason: '无配置视图时制卡仓库仍须是 hostMiningAnkiRepository',
    );
    const String repoAnchor = '_miningRepository';
    expect(
      immersionBody,
      contains('repo: _miningRepository'),
      reason: '主机沉浸制卡的落卡仓库同样经 _miningRepository 取得',
    );
    for (final String methodBody in <String>[entryBody]) {
      final int repoAt = methodBody.indexOf(repoAnchor);
      expect(repoAt, greaterThan(0), reason: '制卡仓库应经 $repoAnchor 取得');
      expect(methodBody.indexOf('writeDictionaryMediaCache'), lessThan(repoAt));
    }
  });

  test('扩展 content.js 渲染弹窗前置 window.embedMedia = true（三镜像）', () {
    for (final String path in <String>[
      'assets/browser_extension/content.js',
      '../tools/browser-extension/content.js',
    ]) {
      final String src = File(path).readAsStringSync();
      final String renderFn = methodBody(
        src,
        'function fushiRenderEntries(',
        lexicon: SourceLexicon.js,
      );
      final int renderPopup = renderFn.indexOf('window.renderPopup()');
      expect(renderPopup, greaterThanOrEqualTo(0));
      final int embedMedia = renderFn.indexOf('window.embedMedia = true;');
      expect(
        embedMedia,
        greaterThanOrEqualTo(0),
        reason:
            '$path 必须在 renderPopup 之前把 embedMedia 设真，'
            '否则 popup.js 把外字导出成 alt 文本（BUG-2190）',
      );
      expect(
        embedMedia,
        lessThan(renderPopup),
        reason:
            '$path 必须在 renderPopup 之前把 embedMedia 设真，'
            '否则 popup.js 把外字导出成 alt 文本（BUG-2190）',
      );
    }
  });
}
