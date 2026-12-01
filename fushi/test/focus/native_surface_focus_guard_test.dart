import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/scan_scale.dart';
import '../helpers/source_guard.dart';

/// 架构守卫：原生表面（WebView / media_kit 画面 / 平台视图）抢走键盘焦点这一类
/// 问题只有一套回收机制。
///
/// 根因只有一个：原生控件在指针手势上捕获 **OS** 键盘焦点，Flutter 焦点树对此
/// 一无所知。统一之前它被拆成每页 × 每种 cause 的逐点补丁（视频页 29 处、阅读器
/// 页 28 处），而且只回收 Flutter 这一层的修复会再漏一次（BUG-3704）。现在：
///
/// 1. OS 视图焦点只在 `native_surface_focus_arbiter.dart` 一处请求，由
///    `PageFocusOwnership.reclaim` 在判据放行后与 Flutter 焦点一起恢复；
/// 2. 持有 `PageFocusOwnership` 的页面（连同它的 part 文件）不得绕过它裸调
///    `requestFocus`；
/// 3. lib/ 下每个挂原生表面的文件都必须归类：要么属于某个持焦页面，要么登记在
///    [_nonOwnerSurfaceHosts] 并写明为什么不需要回收。新增一个原生表面而没有
///    归类就红——不会再出现「新页面挂了 WebView、键盘一点就死」却没人发现。
///
/// 只扫原生表面宿主，不扫全 lib：对话框、输入框之间的页面内焦点转移是正常的
/// `requestFocus`，不属于这个根因。
void main() {
  final List<_Source> sources = _libSources();

  test('扫描规模哨兵', () {
    expectScanScale(
      sources.length,
      what: 'native surface focus lib Dart sources',
      atLeast: 1200,
      measured: 1547,
    );
  });

  test('OS 视图焦点只经 NativeSurfaceFocusArbiter 请求', () {
    final List<String> hits = <String>[
      for (final _Source s in sources)
        if (s.path != _arbiterPath && s.code.contains('requestViewFocusChange'))
          s.path,
    ];
    expect(
      hits,
      isEmpty,
      reason:
          '把 OS 键盘焦点交回 FlutterView 必须走 '
          'NativeSurfaceFocusArbiter.reclaimViewFocus（经 PageFocusOwnership.reclaim），'
          '它守着 BUG-1619 的主窗前台不变量；页面自己调 requestViewFocusChange 就是'
          '统一前逐页补丁的老路。命中：$hits',
    );
    final String ownership = File(
      'lib/src/focus/page_focus_ownership.dart',
    ).readAsStringSync();
    expect(
      maskComments(ownership),
      contains('NativeSurfaceFocusArbiter.reclaimViewFocus('),
      reason: 'PageFocusOwnership.reclaim 必须把 OS 视图焦点与 Flutter 焦点一起恢复',
    );
  });

  test('持焦页面不得绕过 PageFocusOwnership 裸调 requestFocus', () {
    final Set<String> owners = _ownerLibraries(sources);
    expect(
      owners,
      containsAll(_requiredOwners),
      reason: '这些原生表面页必须用统一的焦点所有者（PageFocusOwnership）',
    );
    final Map<String, _Source> byPath = <String, _Source>{
      for (final _Source s in sources) s.path: s,
    };
    final List<String> violations = <String>[];
    for (final String owner in owners) {
      final _Source lib = byPath[owner]!;
      expect(
        lib.code,
        contains('FocusReclaimCause'),
        reason: '$owner 的回收必须自证原因（cause），判据按 cause 分流',
      );
      for (final String path in <String>[owner, ..._partsOf(lib)]) {
        if (_intraPageFocusTransfer.containsKey(path)) continue;
        final _Source? s = byPath[path];
        if (s == null) continue;
        for (final String line in s.code.split('\n')) {
          if (line.contains('requestFocus')) {
            violations.add('$path: ${line.trim()}');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '焦点请求必须经 _focusOwnership.reclaim / reclaimAfterFrame / '
          'guardOverlay —— 任何形式的 requestFocus（含 FocusScope.of(context)'
          '.requestFocus(node) 与经局部变量中转）都会绕过该页按 cause 分流的判据，'
          '也拿不到 OS 视图焦点的恢复。确属页面内两个 Flutter 节点之间的搬运，'
          '登记进 _intraPageFocusTransfer 并写明理由。命中：$violations',
    );
  });

  test('每个原生表面宿主都已归类（持焦页面或登记的非持焦宿主）', () {
    final Set<String> owners = _ownerLibraries(sources);
    final Map<String, _Source> byPath = <String, _Source>{
      for (final _Source s in sources) s.path: s,
    };
    final Set<String> owned = <String>{
      for (final String o in owners) ...<String>[o, ..._partsOf(byPath[o]!)],
    };
    final Set<String> hosts = <String>{
      for (final _Source s in sources)
        if (_surface.hasMatch(s.code)) s.path,
    };
    final List<String> unclassified = <String>[
      for (final String h in hosts)
        if (!owned.contains(h) && !_nonOwnerSurfaceHosts.containsKey(h)) h,
    ]..sort();
    expect(
      unclassified,
      isEmpty,
      reason:
          '这些文件挂了原生表面（WebView / media_kit Video / 平台视图），但既不属于'
          '持 PageFocusOwnership 的页面，也没登记进 _nonOwnerSurfaceHosts。页面有'
          '键盘快捷键就接 PageFocusOwnership；没有（登录页、预览、装饰背景）就登记'
          '并写明理由。命中：$unclassified',
    );
    final List<String> stale = <String>[
      for (final String h in _nonOwnerSurfaceHosts.keys)
        if (!hosts.contains(h) || owned.contains(h)) h,
    ];
    expect(
      stale,
      isEmpty,
      reason: '登记已过期（文件不再挂原生表面，或已接入 PageFocusOwnership），删掉：$stale',
    );
  });
}

const String _arbiterPath = 'lib/src/focus/native_surface_focus_arbiter.dart';

/// 屏上原生表面的构造（Headless WebView 不在屏上、不抢焦点，不算）。
final RegExp _surface = RegExp(
  r'\b(?:InAppWebView|Video|AppKitView|UiKitView|AndroidView|PlatformViewLink)\(',
);

/// 必须持有 PageFocusOwnership 的原生表面页（防止有人把整套回收删掉还绿）。
const Set<String> _requiredOwners = <String>{
  'lib/src/pages/implementations/video_fushi_page.dart',
  'lib/src/pages/implementations/reader_fushi_page.dart',
  'lib/src/media/manga/reader/manga_fushi_page.dart',
  'lib/src/pages/implementations/web_video_fushi_page.dart',
  'lib/src/pages/implementations/srs/srs_review_page.dart',
  'lib/src/pages/implementations/srs/srs_browse_page.dart',
};

/// 持焦页面里允许裸 `requestFocus` 的文件：在两个都由 Flutter 拥有的节点之间搬运
/// 焦点（不是从原生控件手里夺回），套 cause 模型是硬凑。
const Map<String, String> _intraPageFocusTransfer = <String, String>{
  'lib/src/pages/implementations/reader_fushi/caret.part.dart':
      '查词浮层顶栏 ↔ 正文之间的焦点来回，留在 caret 域内',
  'lib/src/pages/implementations/srs/srs_browse_page.dart':
      '快捷键聚焦顶部搜索框（页面内 Flutter 输入框之间的转移）',
};

/// 挂原生表面、但不持 PageFocusOwnership 的文件，以及为什么不需要回收。
const Map<String, String> _nonOwnerSurfaceHosts = <String, String>{
  // —— 原生表面组件：宿主页持焦并负责回收 ——
  'lib/src/media/video/web_video_session.dart':
      '网页视频的 WebView 组件，宿主 web_video_fushi_page 持 PageFocusOwnership',
  'lib/src/pages/implementations/dictionary_popup_webview.dart':
      '查词浮层组件，宿主页经 FocusReclaimCause.popupRendered / popupDismissed 回收',
  'lib/src/pages/implementations/srs/srs_card_face.dart':
      '卡面组件，宿主 srs_review_page / srs_browse_page 持 PageFocusOwnership',
  'lib/src/pages/implementations/srs/srs_card_video_clip.dart':
      '卡面视频片段组件，宿主同 srs_card_face',
  // —— 网页本身需要 OS 键盘焦点（用户要在网页里打字）——
  'lib/src/web_browser/tab_view/web_browser_tab_view.dart':
      '浏览器：网页输入框必须拿到 OS 焦点，不能一律交还 FlutterView',
  'lib/src/media/discovery/download_gateway_challenge_page.dart':
      '网页验证页，用户在网页里操作',
  'lib/src/media/manga/cookie/cloudflare_challenge_page.dart': '网页验证页，用户在网页里操作',
  'lib/src/media/manga/mihon/mihon_web_login_page.dart': '网页登录页，用户在网页里输入账号',
  'lib/src/media/music/apple_music/apple_music_web_login_page.dart':
      '网页登录页，用户在网页里输入账号',
  'lib/src/pages/implementations/music/music_plugin_login.dart':
      '网页登录页，用户在网页里输入账号',
  // —— 只做预览 / 装饰，页面没有键盘快捷键 ——
  'lib/src/anki/anki_video_template_page.dart': '模板预览，键盘归页面里的编辑框',
  'lib/src/anki/lapis_style_editor_page.dart': '样式预览，键盘归页面里的编辑框',
  'lib/src/pages/implementations/dict_style_preview.dart': '词典样式预览，无键盘交互',
  'lib/src/pages/implementations/feedback/feedback_dev_video_page.dart':
      '开发者反馈视频预览，无页面级快捷键',
  'lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart':
      '歌词页背景 MV，纯装饰、不接指针',
  'lib/src/pages/implementations/music/music_mv_page.dart': 'MV 播放页，无页面级键盘处理',
  'lib/src/utils/components/glass/fushi_native_material.dart':
      'AppKit / UIKit 原生材质背景，不可聚焦、不接键盘',
};

class _Source {
  _Source(this.path, this.raw) : code = maskCommentsAndStrings(raw);

  final String path;
  final String raw;
  final String code;
}

List<_Source> _libSources() => <_Source>[
  for (final FileSystemEntity e in Directory('lib').listSync(recursive: true))
    if (e is File &&
        e.path.endsWith('.dart') &&
        !e.path.endsWith('.g.dart') &&
        !e.path.endsWith('.freezed.dart'))
      _Source(e.path.replaceAll(r'\', '/'), e.readAsStringSync()),
];

/// 构造 PageFocusOwnership 的库（类本身所在文件除外）。
Set<String> _ownerLibraries(List<_Source> sources) => <String>{
  for (final _Source s in sources)
    if (s.path != 'lib/src/focus/page_focus_ownership.dart' &&
        s.code.contains('PageFocusOwnership(') &&
        !RegExp(r'^part of ', multiLine: true).hasMatch(s.code))
      s.path,
};

final RegExp _partDirective = RegExp(r"^part '([^']+)';", multiLine: true);

/// [lib] 的 part 文件（仓库相对路径）。路径从原文取（掩码会抹掉字符串）。
List<String> _partsOf(_Source lib) {
  final String dir = lib.path.substring(0, lib.path.lastIndexOf('/'));
  return <String>[
    for (final RegExpMatch m in _partDirective.allMatches(lib.raw))
      Uri.parse('$dir/').resolve(m.group(1)!).toString(),
  ];
}
