// BUG-1525：浏览器扩展查词的 popupOnly 快路径不得先物化完整 DictionaryEntry。
//
// FFI 原始结果缓存命中后，useCache:false 仍会重新构造全部 DictionaryEntry 并再次
// 序列化弹窗 JSON；复杂词首查后每次仍有可感知延迟。词典与排序设置的变更路径
// 已统一 clearDictionaryResultsCache，因此扩展专用本机 HTTP 查询应保持 useCache:true。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show IfStatement;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf, sameCode;

void main() {
  test(
    'browser extension remote lookup reuses the materialized result cache',
    () {
      final String source = File(
        'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
      ).readAsStringSync();
      expect(
        DartSource(source).bodyCode('_searchDictionary'),
        contains('.lookupForRequester('),
        reason: '扩展本机查词必须走 DictionaryLookupService.lookupForRequester',
      );
      // 缓存 / 远端开关固定在 lookupForRequester 这一个入口里（F7 第二轮从 AppModel 拆出）。
      final String remoteSearch = DartSource.file(
        'lib/src/models/dictionary_lookup_service.dart',
      ).bodyCode('lookupForRequester');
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
    final String fastPath = DartSource.file(
      'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
    ).bodyCode('_searchDictionaryPopup');
    expect(fastPath, contains('getCachedPopupSearch'));
    // 原始结果缓存与构建都在后台查词 isolate：请求必须声明 popupOnly，后台据此
    // 只投影弹窗 JSON（background_lookup.dart 的 popupOnly 分支），不物化词条。
    expect(fastPath, contains('runLocalLookup('));
    expect(fastPath, contains('popupOnly: true,'));
    final DartSource worker = DartSource.file(
      '../packages/fushi_dictionary/lib/src/engine/background_lookup.dart',
    );
    final IfStatement popup = nodesOf<IfStatement>(worker.unit).singleWhere(
      (IfStatement node) =>
          sameCode(node.expression.toSource(), 'request.popupOnly'),
    );
    final String branch = worker.code(popup.thenStatement);
    expect(branch, contains('toPopupJson()'));
    expect(
      branch,
      isNot(contains('.entries')),
      reason: 'popupOnly 分支不能物化 DictionaryEntry',
    );
  });
}
