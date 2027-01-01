// tests-for-changes: fushi/lib/src/**

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';

/// 查词弹窗挂在根 Overlay、不是路由：宿主页不拦返回，按返回就连页带弹窗一起退出
/// （反馈 wJmcCQBVn1 / _yYvjauS98 / xUdDPkrFbX，一页一页报上来）。
///
/// 每个弹窗宿主（自己挂根 Overlay 浮层、或接入共用宿主）要么套 `LookupPopupPopScope`，
/// 要么在下表登记：它自己的返回阶梯在哪个文件、用哪一句先退查词弹窗。
void main() {
  const String pages = 'lib/src/pages/implementations/';
  const Map<String, (String, String)> ownLadder = <String, (String, String)>{
    '${pages}video_fushi_page.dart': (
      '${pages}video_fushi_page.dart',
      'await _handleBackOrExit()',
    ),
    '${pages}video_remote_page.dart': (
      '${pages}video_remote_page.dart',
      'canPop: !lookupOpen',
    ),
    '${pages}home_dictionary_page.dart': (
      '${pages}home_dictionary_page.dart',
      '_popNestedPopupAt(_popup.lastVisibleIndex)',
    ),
  };
  // 共用宿主对象本身不是页面，接入它的页面各自算（SharedLookupPopupOwnerState）。
  const String sharedHost = '${pages}shared_lookup_popup_host.dart';
  const String navigator = 'lib/src/lookup/lookup_overlay_navigator.dart';

  final List<SourceFile> sources = dartSourcesUnder('lib/src');

  test('每个查词弹窗宿主都先关弹窗再离开页面', () {
    final List<String> hosts = <String>[
      for (final SourceFile f in sources)
        if (f.path != sharedHost &&
            f.path != navigator &&
            (f.masked.contains('LookupOverlayNavigator(') ||
                f.masked.contains('SharedLookupPopupOwnerState<')))
          f.path,
    ];
    expect(hosts.length, greaterThanOrEqualTo(6), reason: '扫描面没落空');
    final Map<String, SourceFile> byPath = <String, SourceFile>{
      for (final SourceFile f in sources) f.path: f,
    };
    expect(
      <String>[
        for (final String host in hosts)
          if (!byPath[host]!.masked.contains('LookupPopupPopScope(') &&
              !ownLadder.containsKey(host))
            host,
      ],
      isEmpty,
      reason: '宿主页要套 LookupPopupPopScope，或登记自己的返回阶梯',
    );
    for (final MapEntry<String, (String, String)> e in ownLadder.entries) {
      expect(hosts, contains(e.key), reason: '不再是宿主就从表里删掉');
      expect(byPath[e.value.$1]!.masked, contains(e.value.$2));
    }
  });

  test('只有浏览器声明自己管返回，且弹窗排在阶梯最前', () {
    final List<SourceFile> owners = <SourceFile>[
      for (final SourceFile f in sources)
        if (f.masked.contains('pageOwnsBack: true')) f,
    ];
    expect(owners.map((SourceFile f) => f.path), <String>[
      '${pages}fushi_web_browser_page.dart',
    ]);
    expect(
      owners.single.masked,
      contains('case WebBrowserBackStep.closeLookup:'),
    );
  });
}
