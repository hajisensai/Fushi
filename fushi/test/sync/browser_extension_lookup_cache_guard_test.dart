// BUG-1525：浏览器扩展查词的 popupOnly 快路径不得先物化完整 DictionaryEntry。
//
// FFI 原始结果缓存命中后，useCache:false 仍会重新构造全部 DictionaryEntry 并再次
// 序列化弹窗 JSON；复杂词首查后每次仍有可感知延迟。词典与排序设置的变更路径
// 已统一 clearDictionaryResultsCache，因此扩展专用本机 HTTP 查询应保持 useCache:true。
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

void main() {
  test(
    'browser extension remote lookup reuses the materialized result cache',
    () {
      final String source = File(
        'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
      ).readAsStringSync();
      // 原写法用一条只允许空白的正则串联四个参数，而实现里这四行中间夹着三行
      // 中文注释，`\s` 匹配不到 `//` —— 断言恒为假，既永久红又零防护。改成与下方
      // 第二条同形的「先取方法切片再逐项 contains」，注释怎么改都不影响判据。
      expect(
        methodBody(
          source,
          'Future<DictionarySearchResult?> _searchDictionary(LookupQuery query)',
        ),
        contains('.lookupForRequester('),
        reason: '扩展本机查词必须走 DictionaryLookupService.lookupForRequester',
      );
      // 缓存 / 远端开关固定在 lookupForRequester 这一个入口里（F7 第二轮从 AppModel 拆出）。
      final String service = File(
        'lib/src/models/dictionary_lookup_service.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final String remoteSearch = methodBody(
        service,
        'Future<DictionarySearchResult> lookupForRequester(',
      );
      for (final String needle in const <String>[
        'searchWithWildcards: query.wildcards,',
        'maximumTerms: query.maxTerms,',
        'useCache: true,',
        'allowRemoteLookup: false,',
      ]) {
        expect(
          remoteSearch,
          contains(needle),
          reason: '扩展本机查词不得绕过 AppModel 的已物化结果缓存（缺 $needle）',
        );
      }
      expect(
        source,
        contains('scrollPosition: 0,'),
        reason: '远端快照必须重置唯一可变的滚动位置，不能泄漏缓存对象别名',
      );
      expect(
        source,
        contains('document: source.document,'),
        reason: '浅快照必须复用缓存结果的那一份文档（弹窗 JSON 记在文档上），不能重新物化弹框内容',
      );
    },
  );

  test('popupOnly fast path builds popup JSON only, in the background', () {
    final String source = File(
      'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
    ).readAsStringSync();
    final String fastPath = methodBody(
      source,
      'Future<RemoteDictionaryPopupLookup?> _searchDictionaryPopup(',
    );
    expect(fastPath, contains('getCachedPopupSearch'));
    // 原始结果缓存与构建都在后台查词 isolate：请求必须声明 popupOnly，后台据此
    // 只投影弹窗 JSON（background_lookup.dart 的 popupOnly 分支），不物化词条。
    expect(fastPath, contains('runLocalLookup('));
    expect(fastPath, contains('popupOnly: true,'));
    final String worker = File(
      '../packages/fushi_dictionary/lib/src/engine/background_lookup.dart',
    ).readAsStringSync();
    final String branch = balancedBlockFrom(
      worker,
      anchorIndex(worker, 'if (request.popupOnly) {'),
      what: 'popupOnly 分支',
    );
    expect(branch, contains('toPopupJson()'));
    expect(
      branch,
      isNot(contains('.entries')),
      reason: 'popupOnly 分支不能物化 DictionaryEntry',
    );
  });
}
