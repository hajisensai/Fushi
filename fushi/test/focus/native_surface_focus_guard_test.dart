// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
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
/// 2. 持有 `PageFocusOwnership` 的页面模块——页面库连同它的 part，以及 part
///    所在目录（页面的私有模块目录，如 `video_fushi/`、`reader_fushi/`，
///    以及登记在 [_ownerOwnDirModules] 的 `manga/reader/`——漫画页已无 part，整目录含 `page/`）
///    下的全部库——不得绕过它裸调 `requestFocus`；页面内两个 Flutter 节点之间
///    的搬运按**接收者节点 + 处数**逐个登记
///    （[_intraPageFocusTransfer]），不整份文件豁免；
/// 3. 原生表面宿主按**传递闭包**推导：直接构造原生表面的类，以及（经登记的原生
///    表面组件 [_surfaceComponents]）构造 / 混入 / 继承 / 引用它们的类，一路推到
///    不动点。闭包里每个库都必须归类：持焦页面、原生表面组件（义务继续上推给它的
///    使用方），或登记在 [_nonOwnerSurfaceHosts] 并写明理由。新页面经组件挂上
///    WebView 而没有归类就红——组件不能用一句「宿主负责」替使用方豁免。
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

  test('裸 requestFocus 扫描：只放行登记的接收者节点', () {
    const String code = '''
      _queryFocus.requestFocus();
      _focusNode.requestFocus();
      FocusScope.of(context).requestFocus(_queryFocus);
      final FocusNode n = _queryFocus; n.requestFocus();
      widget.node?.requestFocus();
      _queryFocus.requestFocus(_other);
    ''';
    final List<String> hits = _bareRequestFocus(code, <String, int>{
      '_queryFocus': 1,
    });
    expect(hits, hasLength(5), reason: '$hits');
    expect(hits.first, contains('_focusNode.requestFocus'));
    // 登记的是处数，不是接收者：同一接收者多写一处，所有处都判红。
    final List<String> extra = _bareRequestFocus(
      '_queryFocus.requestFocus(); _queryFocus.requestFocus();',
      <String, int>{'_queryFocus': 1},
    );
    expect(extra, hasLength(2), reason: '$extra');
    expect(extra.first, contains('登记 1 处'));
  });

  test('持焦页面模块目录只取 part 的专属子目录', () {
    const String owner =
        'final PageFocusOwnership o = PageFocusOwnership(node);\n';
    final _Model model = _Model(<_Source>[
      _Source('lib/p/a_page.dart', "part 'a_page/x.part.dart';\n$owner"),
      _Source('lib/p/a_page/x.part.dart', "part of '../a_page.dart';\n"),
      _Source('lib/p/b_page.dart', "part 'b_page_y.part.dart';\n$owner"),
      _Source('lib/p/b_page_y.part.dart', "part of 'b_page.dart';\n"),
      _Source('lib/p/other_page.dart', 'void f(FocusNode n) {}\n'),
    ]);
    expect(model.ownerModuleDirs, <String>{'lib/p/a_page'});
    expect(
      model.inOwnerModule(model.byPath['lib/p/other_page.dart']!),
      isFalse,
    );
  });

  test('持焦页面不得绕过 PageFocusOwnership 裸调 requestFocus', () {
    final _Model model = _Model(
      sources,
      registeredModuleDirs: _ownerOwnDirModules.keys.toSet(),
    );
    expect(
      model.ownerLibraries,
      containsAll(_requiredOwners),
      reason: '这些原生表面页必须用统一的焦点所有者（PageFocusOwnership）',
    );
    final List<String> violations = <String>[];
    final List<String> stale = <String>[];
    for (final String owner in model.ownerLibraries) {
      expect(
        model.byPath[owner]!.code,
        contains('FocusReclaimCause'),
        reason: '$owner 的回收必须自证原因（cause），判据按 cause 分流',
      );
    }
    expect(
      model.ownerModuleDirs,
      containsAll(<String>[
        'lib/src/pages/implementations/video_fushi',
        'lib/src/pages/implementations/reader_fushi',
      ]),
      reason: '持焦页面的模块目录（part 所在目录）必须纳入扫描',
    );
    for (final String dir in model.ownerModuleDirs) {
      for (final String owner in model.ownerLibraries) {
        expect(
          '${_dirOf(owner)}/'.startsWith('$dir/'),
          isFalse,
          reason: '模块目录 $dir 是持焦库 $owner 所在（或上级）目录，会把整个共享目录当成页面模块',
        );
      }
    }
    for (final String dir in _ownerOwnDirModules.keys) {
      final List<String> owners = <String>[
        for (final String owner in model.ownerLibraries)
          if (_dirOf(owner) == dir) owner,
      ];
      expect(
        owners,
        hasLength(1),
        reason:
            '_ownerOwnDirModules 登记的 $dir 必须正好直接含一个持焦库'
            '（实际 $owners：0 个是登记过期，2 个以上是共享目录）',
      );
    }
    for (final _Source s in sources) {
      if (!model.inOwnerModule(s)) continue;
      final Map<String, ({int count, String why})> allowed =
          _intraPageFocusTransfer[s.path] ??
          const <String, ({int count, String why})>{};
      for (final String hit in _bareRequestFocus(s.code, <String, int>{
        for (final MapEntry<String, ({int count, String why})> e
            in allowed.entries)
          e.key: e.value.count,
      })) {
        violations.add('${s.path}: $hit');
      }
      for (final String receiver in allowed.keys) {
        if (!_receiverCall(receiver).hasMatch(s.code)) {
          stale.add('${s.path}: $receiver');
        }
      }
    }
    for (final String path in _intraPageFocusTransfer.keys) {
      final _Source? s = model.byPath[path];
      if (s == null || !model.inOwnerModule(s)) {
        stale.add('$path（不在持焦页面模块里）');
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
          '把**接收者节点**登记进 _intraPageFocusTransfer 并写明理由（不整份文件豁免）。'
          '命中：$violations',
    );
    expect(stale, isEmpty, reason: '_intraPageFocusTransfer 登记已过期，删掉：$stale');
  });

  test('原生表面宿主闭包：组件的使用方未归类就红', () {
    final _Model model = _Model(<_Source>[
      _Source('lib/a/comp.dart', '''
class Comp extends StatefulWidget {
  const Comp();
  static int helper() => 0;
  State<Comp> createState() => _CompState();
}
class _CompState extends State<Comp> {
  Widget build(BuildContext c) => InAppWebView();
}
final Provider<Builder> compBuilderProvider = Provider<Builder>(
  (Ref ref) => (BuildContext c) => Comp(),
);
'''),
      _Source('lib/a/page.dart', '''
class Page extends StatelessWidget {
  Widget build(BuildContext c) => const Comp();
}
'''),
      _Source('lib/a/via_provider.dart', '''
class Other extends StatelessWidget {
  Widget build(BuildContext c) => ref.watch(compBuilderProvider)(c);
}
'''),
      _Source('lib/a/static_only.dart', '''
class Third extends StatelessWidget {
  Widget build(BuildContext c) => Gap(Comp.helper());
}
'''),
    ]);
    final Map<String, String> hosts = model.surfaceHostLibraries(
      components: <String>{'lib/a/comp.dart'},
      stops: const <String>{},
    );
    expect(hosts.keys.toSet(), <String>{
      'lib/a/comp.dart',
      'lib/a/page.dart',
      'lib/a/via_provider.dart',
    }, reason: '静态方法调用不是构造，不该算宿主：$hosts');
    final Map<String, String> unregistered = model.surfaceHostLibraries(
      components: const <String>{},
      stops: const <String>{},
    );
    expect(unregistered.keys.toSet(), <String>{
      'lib/a/comp.dart',
    }, reason: '没登记成组件时义务停在组件本身（它自己就必须归类）');
  });

  test('每个原生表面宿主都已归类（持焦页面 / 组件 / 登记的非持焦宿主）', () {
    final _Model model = _Model(sources);
    final Map<String, String> hosts = model.surfaceHostLibraries(
      components: _surfaceComponents.keys.toSet(),
      stops: <String>{...model.ownerLibraries, ..._nonOwnerSurfaceHosts.keys},
    );
    final List<String> unclassified = <String>[
      for (final MapEntry<String, String> h in hosts.entries)
        if (!model.ownerLibraries.contains(h.key) &&
            !_surfaceComponents.containsKey(h.key) &&
            !_nonOwnerSurfaceHosts.containsKey(h.key))
          '${h.key}（${h.value}）',
    ]..sort();
    expect(
      unclassified,
      isEmpty,
      reason:
          '这些库会把原生表面（WebView / media_kit Video / 平台视图）挂进自己的界面'
          '（括号里是推导链），但既不是持 PageFocusOwnership 的页面，也没登记。'
          '页面有键盘快捷键就接 PageFocusOwnership；只是转手给使用方的组件登记进 '
          '_surfaceComponents（义务继续上推）；没有页面级键盘（登录页、预览、装饰'
          '背景、触屏页）就登记进 _nonOwnerSurfaceHosts 并写明理由。命中：$unclassified',
    );
    final List<String> stale = <String>[
      for (final String h in <String>[
        ..._nonOwnerSurfaceHosts.keys,
        ..._surfaceComponents.keys,
      ])
        if (!hosts.containsKey(h) || model.ownerLibraries.contains(h)) h,
    ];
    expect(
      stale,
      isEmpty,
      reason: '登记已过期（不再挂原生表面，或已接入 PageFocusOwnership），删掉：$stale',
    );
    final Set<String> both = _surfaceComponents.keys.toSet().intersection(
      _nonOwnerSurfaceHosts.keys.toSet(),
    );
    expect(both, isEmpty, reason: '一个库只能归一类：$both');
  });
}

const String _arbiterPath = 'lib/src/focus/native_surface_focus_arbiter.dart';

/// 屏上原生表面的构造（Headless WebView 不在屏上、不抢焦点，不算）。
const Set<String> _surfaceNames = <String>{
  'InAppWebView',
  'Video',
  'AppKitView',
  'UiKitView',
  'AndroidView',
  'PlatformViewLink',
};

/// 必须持有 PageFocusOwnership 的原生表面页（防止有人把整套回收删掉还绿）。
const Set<String> _requiredOwners = <String>{
  'lib/src/pages/implementations/video_fushi_page.dart',
  'lib/src/pages/implementations/reader_fushi_page.dart',
  'lib/src/media/manga/reader/manga_fushi_page.dart',
  'lib/src/pages/implementations/web_video_fushi_page.dart',
  'lib/src/pages/implementations/srs/srs_review_page.dart',
  'lib/src/pages/implementations/srs/srs_browse_page.dart',
};

/// 持焦库**自己所在**、整个目录都属于这一个页面的模块目录（目录 → 理由）。part 的
/// 专属子目录由 [_Model.ownerModuleDirs] 自动推导；持焦库所在目录一般是共享目录
/// （`pages/implementations/`），推导规则不收，确属页面私有的在这里登记。登记的
/// 目录必须正好直接含一个持焦库（含两个以上即共享目录，一个都没有即过期）。
const Map<String, String> _ownerOwnDirModules = <String, String>{
  'lib/src/media/manga/reader':
      '漫画阅读器的私有组件（manga_reader_chrome、页网格、设置面板、朗读条等）'
      '与页面库 manga_fushi_page.dart 同在此目录，整目录只服务漫画阅读器',
};

/// 持焦页面模块里允许裸 `<接收者>.requestFocus()` 的**节点**（按文件 → 接收者 →
/// 允许处数与理由登记，处数精确比对）：在两个都由 Flutter 拥有的节点之间搬运焦点
/// （不是从原生控件手里夺回），套 cause 模型是硬凑。只放行 `<接收者>.requestFocus()`
/// 这一种写法且只放行登记的处数——同一接收者再多写一处、同文件里别的接收者、
/// `FocusScope.of(context).requestFocus(x)`、经局部变量中转一律照样判红。
const Map<String, Map<String, ({int count, String why})>>
_intraPageFocusTransfer = <String, Map<String, ({int count, String why})>>{
  'lib/src/pages/implementations/reader_fushi/caret.part.dart':
      <String, ({int count, String why})>{
        '_popupHeaderScope': (
          count: 1,
          why: '_focusPopupHeader：光标在弹窗顶部按上，焦点从正文搬到查词浮层顶栏（Flutter 按钮）',
        ),
        '_focusNode': (
          count: 2,
          why:
              '_focusPopupHeader 顶栏无可聚焦按钮时撤销、_returnToPopupContent 从顶栏'
              '搬回正文：光标正忙（caretBusy），PageFocusOwnership 的判据按设计拒绝'
              '回收；这是 caret 域内的 Flutter 节点切换，不是从原生控件夺回',
        ),
      },
  'lib/src/pages/implementations/srs/srs_browse_page.dart':
      <String, ({int count, String why})>{
        '_queryFocus': (count: 1, why: 'Ctrl+F 聚焦顶部搜索框（页面内 Flutter 输入框）'),
      },
};

/// 原生表面组件：自己不持焦，把原生表面转手交给使用方——**义务继续上推**，使用方
/// （构造 / 混入 / 继承 / 经 provider 取用它的库）同样必须归类。
const Map<String, String> _surfaceComponents = <String, String>{
  'lib/src/media/video/web_video_session.dart': '网页视频的 WebView 表面',
  'lib/src/pages/implementations/dictionary_popup_webview.dart': '查词弹窗 WebView',
  'lib/src/pages/implementations/dictionary_popup_layer.dart': '查词弹窗栈',
  'lib/src/pages/implementations/dictionary_page_mixin.dart': '查词宿主 mixin',
  'lib/src/pages/base_source_page.dart': '媒体页基类（挂查词弹窗栈）',
  'lib/src/pages/implementations/srs/srs_card_face.dart': '复习卡面 WebView',
  'lib/src/pages/implementations/srs/srs_card_video_clip.dart': '卡面视频片段',
  'lib/src/pages/implementations/srs/srs_fushi_card_view.dart': 'Fushi 卡片视图',
  'lib/src/pages/implementations/srs/srs_browse_preview.dart': '浏览页卡面预览',
  'lib/src/pages/implementations/srs/srs_card_lookup.dart': '卡面 / 浏览器查词宿主',
  'lib/src/pages/implementations/srs/srs_note_preview.dart': '笔记预览卡面',
  'lib/src/pages/implementations/video_subtitle_mine_preview.dart':
      '字幕浏览器制卡卡片的词条预览（IgnorePointer），焦点由视频页持有',
};

/// 挂原生表面、但不持 PageFocusOwnership 的库，以及为什么不需要回收。
const Map<String, String> _nonOwnerSurfaceHosts = <String, String>{
  // —— 网页本身需要 OS 键盘焦点（用户要在网页里打字）——
  'lib/src/web_browser/tab_view/web_browser_tab_view.dart':
      '浏览器：网页输入框必须拿到 OS 焦点，不能一律交还 FlutterView',
  'lib/src/pages/implementations/fushi_web_browser_page.dart':
      '浏览器壳：标签页 WebView 归 web_browser_tab_view，网页输入框要 OS 焦点',
  'lib/src/media/discovery/download_gateway_challenge_page.dart':
      '网页验证页，用户在网页里操作',
  'lib/src/media/manga/cookie/cloudflare_challenge_page.dart': '网页验证页，用户在网页里操作',
  'lib/src/media/manga/cookie/source_web_login_page.dart': '网页登录页，用户在网页里输入账号',
  'lib/src/media/music/apple_music/apple_music_web_login_page.dart':
      '网页登录页，用户在网页里输入账号',
  'lib/src/media/music/plugin/music_plugin_login.dart': '网页登录页，用户在网页里输入账号',
  // —— 只做预览 / 装饰，键盘归页面里的编辑框（点一下 Flutter 编辑框即取回 OS 焦点）——
  'lib/src/anki/anki_video_template_page.dart': '模板预览，键盘归页面里的编辑框',
  'lib/src/anki/lapis_style_editor_page.dart': '样式预览，键盘归页面里的编辑框',
  'lib/src/anki/anki_field_value_view.dart':
      '「选择要更新的字段」弹窗里的字段值 HTML 只读预览：禁脚本外链、不接页面级键盘，键盘归弹窗里的 Flutter 控件',
  'lib/src/pages/implementations/dict_style_preview.dart': '词典样式预览，无键盘交互',
  'lib/src/pages/implementations/srs/srs_card_appearance_page.dart':
      '卡面外观页：预览卡面只读，键盘归左侧控件',
  'lib/src/pages/implementations/srs/srs_field_editors.dart':
      '字段编辑器：预览卡面只读，键盘归字段输入框',
  'lib/src/pages/implementations/srs/srs_field_info_page.dart':
      '字段说明页：预览卡面只读，键盘归说明输入框',
  'lib/src/pages/implementations/srs/srs_note_editor_page.dart':
      '笔记编辑页：预览卡面只读，键盘归字段输入框',
  'lib/src/pages/implementations/srs/srs_template_editor_page.dart':
      '模板编辑器：预览卡面只读，键盘归源码编辑框',
  'lib/src/pages/implementations/feedback/feedback_dev_video_page.dart':
      '开发者反馈视频预览，无页面级快捷键',
  'lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart':
      '歌词页背景 MV，纯装饰、不接指针',
  'lib/src/pages/implementations/music/music_mv_page.dart': 'MV 播放页，无页面级键盘处理',
  'lib/src/utils/components/glass/fushi_native_material.dart':
      'AppKit / UIKit 原生材质背景，不可聚焦、不接键盘',
  // —— 触屏 / 无页面级键盘的查词弹窗宿主 ——
  'lib/src/pages/implementations/game_stream_companion_page.dart':
      '游戏串流副屏的触屏查词面板，无页面级键盘处理',
  'lib/src/pages/implementations/video_remote_page.dart':
      '手机字幕遥控器（触屏），无页面级键盘处理',
  'lib/src/media/favorites/favorite_batch_mining.dart':
      '收藏夹批量制卡进度页：弹窗只用来渲染取字段，无键盘交互',
  'lib/src/media/audiobook/floating_lyric_lookup_host.dart':
      '悬浮字幕点词查词的宿主（请求来自独立 native 悬浮窗），本身无页面级键盘',
  // —— 有页面级键盘、尚未接入 PageFocusOwnership 的查词弹窗宿主（BUG-5695）——
  'lib/src/pages/implementations/game_stream_page.dart':
      'BUG-5695：弹窗关闭后 OS 焦点未交回，接入 PageFocusOwnership 后删登记',
  'lib/src/pages/implementations/home_dictionary_page.dart':
      'BUG-5695：弹窗关闭后 OS 焦点未交回，接入 PageFocusOwnership 后删登记',
  'lib/src/pages/implementations/music/music_lyrics_page.dart':
      'BUG-5695：弹窗关闭后 OS 焦点未交回，接入 PageFocusOwnership 后删登记',
  'lib/src/pages/implementations/reader_pdf_page.dart':
      'BUG-5695：弹窗关闭后 OS 焦点未交回，接入 PageFocusOwnership 后删登记',
  'lib/src/pages/implementations/texthooker_page.dart':
      'BUG-5695：弹窗关闭后 OS 焦点未交回，接入 PageFocusOwnership 后删登记',
  'lib/src/pages/implementations/popup_dictionary_page.dart':
      'BUG-5695：弹窗关闭后 OS 焦点未交回，接入 PageFocusOwnership 后删登记',
};

class _Source {
  _Source(this.path, this.raw, {String? maskedCode})
    : code = maskedCode ?? maskCommentsAndStrings(raw) {
    String? partOfUri;
    for (final Directive d in ast.directives) {
      if (d is PartOfDirective) {
        partOfUri = d.uri?.stringValue;
        break;
      }
    }
    library = partOfUri == null
        ? path
        : Uri.parse(
            '${path.substring(0, path.lastIndexOf('/'))}/',
          ).resolve(partOfUri).toString();
  }

  final String path;
  final String raw;
  final String code;

  late final CompilationUnit ast = parseString(
    content: raw,
    throwIfDiagnostics: false,
  ).unit;

  /// 所属库的主文件（part 文件取 `part of` 指向的文件）。
  late final String library;
}

List<_Source> _libSources() => <_Source>[
  for (final SourceFile e in dartSourcesUnder('lib'))
    _Source(e.path, e.text, maskedCode: e.maskedCode),
];

final RegExp _requestFocusWord = RegExp(r'\brequestFocus\b');

RegExp _receiverCall(String receiver) => RegExp(
  r'(?<![\w$.?])' + RegExp.escape(receiver) + r'\s*\.\s*requestFocus\s*\(\s*\)',
);

/// [code]（已掩码）里每一处 `requestFocus`，除了登记的 `<接收者>.requestFocus()`。
///
/// [allowed] 是接收者 → 允许处数：实际处数与登记不等时，该接收者的**每一处**都
/// 判红（多写一处不能借已登记的豁免混过去，少了说明登记过期）。
List<String> _bareRequestFocus(String code, Map<String, int> allowed) {
  final Set<int> exemptAt = <int>{};
  final List<String> mismatched = <String>[];
  for (final MapEntry<String, int> e in allowed.entries) {
    final List<int> at = <int>[
      for (final RegExpMatch m in _receiverCall(e.key).allMatches(code))
        m.start + code.substring(m.start, m.end).indexOf('requestFocus'),
    ];
    if (at.length == e.value) {
      exemptAt.addAll(at);
    } else if (at.isNotEmpty) {
      for (final int offset in at) {
        mismatched.add(
          '${_lineAt(code, offset)}（${e.key} 登记 ${e.value} 处，实际 '
          '${at.length} 处）',
        );
        exemptAt.add(offset);
      }
    }
  }
  return <String>[
    for (final RegExpMatch m in _requestFocusWord.allMatches(code))
      if (!exemptAt.contains(m.start)) _lineAt(code, m.start),
    ...mismatched,
  ];
}

String _lineAt(String code, int offset) {
  final int start = code.lastIndexOf('\n', offset) + 1;
  final int end = code.indexOf('\n', offset);
  return code.substring(start, end < 0 ? code.length : end).trim();
}

/// 一个顶层声明（类 / mixin / extension，或顶层函数 / 变量），按 AST 提取。
class _Unit {
  _Unit({
    required this.source,
    required this.name,
    required this.isType,
    required this.namedConstructors,
    required this.headerTypes,
    required this.constructedTypes,
    required this.qualifiedCalls,
    required this.referencedIdentifiers,
    required this.directSurface,
  });

  final _Source source;
  final String name;
  final bool isType;

  /// 类型声明里的具名构造器名（静态方法不在此列）。
  final Set<String> namedConstructors;

  /// `extends / with / implements / on` 与泛型约束子句里的类型名。
  final Set<String> headerTypes;

  /// 声明体里直接构造的类型名（`Foo(...)` / `const Foo(...)` / `Foo.new`）。
  final Set<String> constructedTypes;

  /// 声明体里按 `<类名>.<成员名>(...)` 调用的对（用于匹配具名构造器）。
  final Set<(String, String)> qualifiedCalls;

  /// 声明体里引用的非成员位置标识符（用于匹配顶层函数 / 变量）。
  final Set<String> referencedIdentifiers;

  /// 声明体里直接构造的第一个原生表面名（如 `InAppWebView(`）；没有则为 null。
  final String? directSurface;

  bool get isPrivate => name.startsWith('_');

  /// 本声明是否用到 [other]：类型只认构造（含具名构造与 `.new`）及超类型子句，
  /// 静态方法调用不算；顶层函数 / 变量认任何标识符引用。
  bool uses(_Unit other) {
    if (other.isType) {
      if (headerTypes.contains(other.name) ||
          constructedTypes.contains(other.name) ||
          qualifiedCalls.contains((other.name, 'new'))) {
        return true;
      }
      for (final String ctor in other.namedConstructors) {
        if (qualifiedCalls.contains((other.name, ctor))) return true;
      }
      return false;
    }
    return referencedIdentifiers.contains(other.name) ||
        headerTypes.contains(other.name);
  }

  @override
  String toString() => name;
}

/// [path]（`/` 分隔）所在目录。
String _dirOf(String path) => path.substring(0, path.lastIndexOf('/'));

class _Model {
  _Model(this.sources, {this.registeredModuleDirs = const <String>{}})
    : byPath = <String, _Source>{for (final _Source s in sources) s.path: s};

  final List<_Source> sources;
  final Map<String, _Source> byPath;

  /// 登记的、持焦库自己所在的模块目录（[_ownerOwnDirModules]）。
  final Set<String> registeredModuleDirs;

  /// 构造 PageFocusOwnership 的库（类本身所在文件除外）。
  late final Set<String> ownerLibraries = <String>{
    for (final _Source s in sources)
      if (s.path != 'lib/src/focus/page_focus_ownership.dart' &&
          s.code.contains('PageFocusOwnership('))
        s.library,
  };

  /// 持焦页面的模块目录：它的 part 文件所在的**专属子目录**（`video_fushi/`、
  /// `reader_fushi/`、`manga_fushi/`）。目录下的独立库（如 `video_fushi/` 里的非
  /// part 组件）是页面的私有组成部分，同样不得绕过所有者裸调 requestFocus。part 与持焦库同目录（或在它
  /// 的上级目录）时那是共享目录、不是页面模块，不算——否则整个
  /// `pages/implementations/` 都会被当成页面模块扫描。
  late final Set<String> ownerModuleDirs = <String>{
    for (final _Source s in sources)
      if (s.library != s.path &&
          ownerLibraries.contains(s.library) &&
          !'${_dirOf(s.library)}/'.startsWith('${_dirOf(s.path)}/'))
        _dirOf(s.path),
  };

  /// [s] 属于某个持焦页面模块：本身是持焦库（或其 part），或位于模块目录下。
  bool inOwnerModule(_Source s) =>
      ownerLibraries.contains(s.library) ||
      <String>{
        ...ownerModuleDirs,
        ...registeredModuleDirs,
      }.any((String d) => s.path.startsWith('$d/'));

  late final List<_Unit> units = <_Unit>[
    for (final _Source s in sources) ..._unitsOf(s),
  ];

  static _Unit _buildUnit({
    required _Source source,
    required String name,
    required bool isType,
    required AstNode bodyNode,
    List<AstNode> headerNodes = const <AstNode>[],
    Set<String> namedConstructors = const <String>{},
  }) {
    final Set<String> headerTypes = <String>{};
    for (final AstNode clause in headerNodes) {
      for (final NamedType t in nodesOf<NamedType>(clause)) {
        if (t.thisOrAncestorOfType<Comment>() != null) continue;
        headerTypes.add(t.name.lexeme);
      }
    }
    final Set<String> constructedTypes = <String>{};
    final Set<(String, String)> qualifiedCalls = <(String, String)>{};
    final Set<String> referencedIdentifiers = <String>{};
    String? directSurface;

    for (final MethodInvocation call in nodesOf<MethodInvocation>(bodyNode)) {
      if (call.thisOrAncestorOfType<Comment>() != null) continue;
      final String methodName = call.methodName.name;
      // 带 import 前缀的构造（`mkv.Video(...)`）未解析时是带接收者的调用，同样算。
      if (directSurface == null && _surfaceNames.contains(methodName)) {
        directSurface = '$methodName(';
      }
      if (isBareCall(call)) {
        constructedTypes.add(methodName);
      } else if (receiverOf(call) case SimpleIdentifier(
        name: final String cls,
      )) {
        qualifiedCalls.add((cls, methodName));
        if (directSurface == null &&
            methodName == 'new' &&
            _surfaceNames.contains(cls)) {
          directSurface = '$cls(';
        }
      }
    }

    for (final InstanceCreationExpression call
        in nodesOf<InstanceCreationExpression>(bodyNode)) {
      if (call.thisOrAncestorOfType<Comment>() != null) continue;
      final (type: String typeName, constructor: String? ctorName) =
          constructedNameOf(call);
      if (ctorName == null || ctorName == 'new') {
        constructedTypes.add(typeName);
        if (directSurface == null && _surfaceNames.contains(typeName)) {
          directSurface = '$typeName(';
        }
      } else {
        qualifiedCalls.add((typeName, ctorName));
      }
    }

    for (final PrefixedIdentifier p in nodesOf<PrefixedIdentifier>(bodyNode)) {
      if (p.thisOrAncestorOfType<Comment>() != null) continue;
      if (p.identifier.name == 'new') {
        constructedTypes.add(p.prefix.name);
      }
    }

    for (final PropertyAccess p in nodesOf<PropertyAccess>(bodyNode)) {
      if (p.thisOrAncestorOfType<Comment>() != null) continue;
      if (p.propertyName.name == 'new') {
        if (receiverOf(p) case SimpleIdentifier(name: final String cls)) {
          constructedTypes.add(cls);
        }
      }
    }

    for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(bodyNode)) {
      if (id.thisOrAncestorOfType<Comment>() != null) continue;
      final AstNode? parent = id.parent;
      final bool isMemberAccess =
          (parent is PropertyAccess && identical(parent.propertyName, id)) ||
          (parent is PrefixedIdentifier && identical(parent.identifier, id)) ||
          (parent is MethodInvocation &&
              identical(parent.methodName, id) &&
              !isBareCall(parent));
      if (!isMemberAccess) {
        referencedIdentifiers.add(id.name);
      }
    }

    return _Unit(
      source: source,
      name: name,
      isType: isType,
      namedConstructors: namedConstructors,
      headerTypes: headerTypes,
      constructedTypes: constructedTypes,
      qualifiedCalls: qualifiedCalls,
      referencedIdentifiers: referencedIdentifiers,
      directSurface: directSurface,
    );
  }

  static List<_Unit> _unitsOf(_Source s) {
    final List<_Unit> out = <_Unit>[];
    for (final CompilationUnitMember decl in s.ast.declarations) {
      switch (decl) {
        case ClassDeclaration():
          final Set<String> namedCtors = <String>{
            if (decl.namePart case PrimaryConstructorDeclaration(
              constructorName: final PrimaryConstructorName primary,
            ))
              primary.name.lexeme,
            for (final ClassMember m in decl.body.members)
              if (m is ConstructorDeclaration && m.name != null) m.name!.lexeme,
          };
          out.add(
            _buildUnit(
              source: s,
              name: decl.namePart.typeName.lexeme,
              isType: true,
              bodyNode: decl.body,
              headerNodes: <AstNode>[
                ?decl.namePart.typeParameters,
                ?decl.extendsClause,
                ?decl.withClause,
                ?decl.implementsClause,
              ],
              namedConstructors: namedCtors,
            ),
          );
        case MixinDeclaration():
          out.add(
            _buildUnit(
              source: s,
              name: decl.name.lexeme,
              isType: true,
              bodyNode: decl.body,
              headerNodes: <AstNode>[
                ?decl.typeParameters,
                ?decl.onClause,
                ?decl.implementsClause,
              ],
            ),
          );
        case ExtensionDeclaration():
          out.add(
            _buildUnit(
              source: s,
              name: decl.name?.lexeme ?? '_extension_${decl.offset}',
              isType: true,
              bodyNode: decl.body,
              headerNodes: <AstNode>[?decl.typeParameters, ?decl.onClause],
            ),
          );
        case ExtensionTypeDeclaration():
          out.add(
            _buildUnit(
              source: s,
              name: decl.namePart.typeName.lexeme,
              isType: true,
              bodyNode: decl.body,
              headerNodes: <AstNode>[
                ?decl.namePart.typeParameters,
                ?decl.implementsClause,
              ],
              namedConstructors: <String>{
                for (final ClassMember m in decl.body.members)
                  if (m is ConstructorDeclaration && m.name != null)
                    m.name!.lexeme,
              },
            ),
          );
        case ClassTypeAlias():
          out.add(
            _buildUnit(
              source: s,
              name: decl.name.lexeme,
              isType: true,
              bodyNode: decl.withClause,
              headerNodes: <AstNode>[
                ?decl.typeParameters,
                decl.superclass,
                decl.withClause,
                ?decl.implementsClause,
              ],
            ),
          );
        case EnumDeclaration():
          final Set<String> namedCtors = <String>{
            for (final ClassMember m in decl.body.members)
              if (m is ConstructorDeclaration && m.name != null) m.name!.lexeme,
          };
          out.add(
            _buildUnit(
              source: s,
              name: decl.namePart.typeName.lexeme,
              isType: true,
              bodyNode: decl.body,
              headerNodes: <AstNode>[
                ?decl.namePart.typeParameters,
                ?decl.withClause,
                ?decl.implementsClause,
              ],
              namedConstructors: namedCtors,
            ),
          );
        case FunctionDeclaration():
          out.add(
            _buildUnit(
              source: s,
              name: decl.name.lexeme,
              isType: false,
              bodyNode: decl.functionExpression,
            ),
          );
        case TopLevelVariableDeclaration():
          for (final VariableDeclaration v in decl.variables.variables) {
            out.add(
              _buildUnit(
                source: s,
                name: v.name.lexeme,
                isType: false,
                bodyNode: v,
              ),
            );
          }
        default:
          break;
      }
    }
    return out;
  }

  /// 把原生表面挂进界面的库 → 推导链（`A <- B <- InAppWebView(`）。
  ///
  /// 直接构造原生表面的声明是起点；之后迭代到不动点：声明 u 用到（构造 / 混入 /
  /// 继承 / 经 provider 引用）已在闭包里的声明 v，且 v 在**同一个库**里或 v 的库是
  /// [components]，则 u 也进闭包。[stops] 里的库（持焦页、登记的非持焦宿主）自己
  /// 进闭包但不再上推——它们已经对这块原生表面负责。
  Map<String, String> surfaceHostLibraries({
    required Set<String> components,
    required Set<String> stops,
  }) {
    final Map<_Unit, String> chain = <_Unit, String>{
      for (final _Unit u in units)
        if (u.directSurface != null) u: '$u <- ${u.directSurface}',
    };
    bool changed = true;
    while (changed) {
      changed = false;
      for (final _Unit u in units) {
        if (chain.containsKey(u)) continue;
        for (final MapEntry<_Unit, String> e in chain.entries.toList()) {
          final _Unit v = e.key;
          final bool sameLibrary = v.source.library == u.source.library;
          if (!sameLibrary &&
              (v.isPrivate ||
                  stops.contains(v.source.library) ||
                  !components.contains(v.source.library))) {
            continue;
          }
          if (u.uses(v)) {
            chain[u] = '$u <- ${e.value}';
            changed = true;
            break;
          }
        }
      }
    }
    final Map<String, String> hosts = <String, String>{};
    for (final MapEntry<_Unit, String> e in chain.entries) {
      hosts.putIfAbsent(e.key.source.library, () => e.value);
    }
    return hosts;
  }
}
