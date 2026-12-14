// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/ai_client_construction_scan.dart';

/// 守卫：可取消的工作给 AI 请求建客户端，一律经 `AiChatClient(cancelled: …)` 把取消
/// 信号接上（取消 = 关客户端 = 在途请求立刻以 `cancelled` 收场）。
///
/// 起因（PR #5263 复审）：一次 AI 请求的时限按输出上限算（`aiChatRequestDeadline`，
/// 8192 token 约十五分钟）。取消只在请求之间轮询的调用方——漫画演出稿标注、视频字幕
/// 校对、AI 助手的停止——点了取消要等在途那次请求自己结束。这一类问题的机制是「客户端
/// 的寿命和这件工作的取消各管各的」，所以收成一处：`AiChatClient` 的 `cancelled`
/// 构造参数（工厂注入用 `AiCancellableClientFactory`）。
///
/// 判据（语法树，`test/helpers/ai_client_construction_scan.dart`）：`fushi/lib` 与
/// `packages/*/lib` 里每个 `AiChatClient` 构造点（调用、`new`、tear-off
/// `AiChatClient.new`）要么已接上信号（带非 null 的 `cancelled:`，或是
/// `AiCancellableClientFactory` 型形参的 `??` 默认值），要么登记在下面两张表之一：
///
/// - [_notCancellable]：这件工作没有取消入口（一次性按钮、CLI、主机代执行…），写明为什么；
///   外层函数的形参里带着取消（名字或类型含 `cancel`）的不许登记在这里，照红。
/// - [_pendingBinding]：能取消、还没接上的存量（取消仍只在请求之间生效或由各自的
///   `close()` 接），只减不增；接上了就从表里删掉。
///
/// 两张表都按「文件 :: 声明」记，与现状逐条相等：多出来的构造点红，表里有、代码里
/// 已没有（或已接上）的条目也红，表不会悄悄烂掉。
void main() {
  test('可取消的 AiChatClient 构造点都接上了取消信号；其余逐条登记', () {
    final Map<String, int> unbound = <String, int>{};
    final List<String> wronglyNotCancellable = <String>[];
    for (final (String key, AiClientConstructionSite site) in _allSites()) {
      if (site.bound) continue;
      unbound[key] = (unbound[key] ?? 0) + 1;
      if (_notCancellable.containsKey(key) && site.takesCancelSignal) {
        wronglyNotCancellable.add('$key（第 ${site.line} 行）');
      }
    }

    final List<String> unregistered = <String>[
      for (final String key in unbound.keys)
        if (!_notCancellable.containsKey(key) &&
            !_pendingBinding.containsKey(key))
          key,
    ]..sort();
    expect(
      unregistered,
      isEmpty,
      reason:
          '这些构造点没接取消信号：工作能取消就写 `AiChatClient(cancelled: <取消信号>)`'
          '（工厂注入用 AiCancellableClientFactory），确实没有取消入口才登记进 '
          '_notCancellable 并写明原因',
    );
    expect(
      wronglyNotCancellable,
      isEmpty,
      reason: '外层函数带着取消参数，却登记成「不可取消」：把那个取消接到客户端上',
    );

    final List<String> stale = <String>[
      for (final String key in <String>[
        ..._notCancellable.keys,
        ..._pendingBinding.keys,
      ])
        if (!unbound.containsKey(key)) key,
    ]..sort();
    expect(stale, isEmpty, reason: '这些登记已没有对应的未接构造点（接上了或删掉了）：从表里删掉');
    final List<String> both = <String>[
      for (final String key in _pendingBinding.keys)
        if (_notCancellable.containsKey(key)) key,
    ];
    expect(both, isEmpty, reason: '同一构造点不能两张表都登记');
  });

  test('判据自检：接上 / 工厂默认值 / 注释里的字样 / 带取消形参', () {
    const String source = '''
/// 文档里提到 [AiChatClient.new] 不算构造点。
typedef F = AiChatClient Function();
class A {
  A({AiCancellableClientFactory? factory, AiChatClient Function()? plain})
    : _f = factory ?? AiChatClient.new,
      _g = plain ?? AiChatClient.new;
  final Object _f;
  final Object _g;
  void run(Future<void> cancelled) {
    final AiChatClient a = AiChatClient(cancelled: cancelled);
    final AiChatClient b = AiChatClient(cancelled: null);
    final AiChatClient c = new AiChatClient();
  }
}
Future<void> top({required bool Function() isCancelled}) async {
  final AiChatClient d = AiChatClient();
}
''';
    final List<(String, int, bool, bool)> sites = <(String, int, bool, bool)>[
      for (final AiClientConstructionSite s in scanAiClientConstructions(
        source,
      ))
        (s.declaration, s.line, s.bound, s.takesCancelSignal),
    ];
    expect(sites, <(String, int, bool, bool)>[
      // 形参类型 AiCancellableClientFactory 本身就是取消入口。
      ('A.new', 5, true, true),
      ('A.new', 6, false, true),
      ('A.run', 10, true, true),
      ('A.run', 11, false, true),
      ('A.run', 12, false, true),
      ('top', 16, false, true),
    ]);
  });
}

/// 被扫的树（相对 fushi/）与登记键里用的仓库相对前缀。
List<(String root, String keyPrefix)> _scanRoots() => <(String, String)>[
  ('lib', 'fushi/lib'),
  for (final Directory pkg in Directory(
    '../packages',
  ).listSync().whereType<Directory>())
    if (Directory(p.join(pkg.path, 'lib')).existsSync())
      (p.join(pkg.path, 'lib'), 'packages/${p.basename(pkg.path)}/lib'),
];

Iterable<(String, AiClientConstructionSite)> _allSites() sync* {
  for (final (String root, String prefix) in _scanRoots()) {
    for (final File f in Directory(
      root,
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final String source = f.readAsStringSync();
      // 预筛：没出现这个类名的文件不必解析（判据本身在语法树上）。
      if (!source.contains(kAiChatClientClass)) continue;
      final String rel = p.relative(f.path, from: root).replaceAll(r'\', '/');
      for (final AiClientConstructionSite site in scanAiClientConstructions(
        source,
      )) {
        yield ('$prefix/$rel::${site.declaration}', site);
      }
    }
  }
}

/// 没有取消入口的构造点 → 为什么。
const Map<String, String> _notCancellable = <String, String>{
  'fushi/lib/src/ai/ai_manga_audio_assistant.dart::findMangaNameReadings':
      '用词替换页「查人名读法」一次性按钮，没有取消入口',
  'fushi/lib/src/ai/ai_media_acquisition_assistant.dart::createPreferencesAiMediaAcquisitionAi':
      '下载助手的一问一答，界面没有取消入口',
  'fushi/lib/src/anki/lapis_style_editor_page.dart::_LapisStyleEditorPageState._runAi':
      '样式编辑页「AI 生成」一次性请求，没有取消入口',
  'fushi/lib/src/media/audiobook/tts/studio/tts_cast_name_referents.dart::castNameReferentAskOn':
      '人名指代判定（有声书工作室「判定人名指代」、漫画有声配同名操作）一次性请求，'
      '两处入口都没有取消入口',
  'fushi/lib/src/media/collections/collection_ai_order.dart::runCollectionAiOrder':
      '合集「AI 排序」一次性请求，没有取消入口',
  'fushi/lib/src/media/collections/collection_ai_order.dart::_runAutomaticBatch':
      '合集自动排序的后台批，没有取消入口',
  'fushi/lib/src/media/links/media_link_inference_host.dart::mediaLinkInferCallback':
      '作品关联「推断」一次性请求，没有取消入口',
  'fushi/lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart::LyricVisualizerAiThemeController._defaultGenerator':
      '歌词可视化主题生成，没有取消入口',
  'fushi/lib/src/ops/ctl_settings_ai_routes.dart::_probeProvider':
      'ctl 测试连接（ping），没有取消入口',
  'fushi/lib/src/pages/implementations/ai_provider_settings_section.dart::_AiProviderSettingsSectionState._probe':
      '设置页「测试连接」（ping），没有取消入口',
  'fushi/lib/src/pages/implementations/custom_theme_page.dart::_CustomThemePageState._runAi':
      '主题编辑页「AI 生成」一次性请求，没有取消入口',
  'fushi/lib/src/pages/implementations/dictionary_settings_dialog_page.dart::_DictCssEditorDialogState._runAi':
      '词典样式编辑「AI 生成」一次性请求，没有取消入口',
  'fushi/lib/src/pages/implementations/gal_text_process_editor_page.dart::_GalTextProcessEditorPageState._runAi':
      '文本处理规则「AI 生成」一次性请求，没有取消入口',
  'fushi/lib/src/pages/implementations/srs/srs_field_ai_action.dart::showSrsFieldAiFor':
      '字段 AI 抽屉的一次请求，没有取消入口',
  'fushi/lib/src/pages/implementations/srs/srs_field_info_page.dart::_SrsFieldInfoPageState._aiDescribe':
      '字段说明「AI 描述」一次性请求，没有取消入口',
  'fushi/lib/src/pages/implementations/srs/srs_template_editor_page.dart::_SrsTemplateEditorPageState._runAi':
      '模板编辑「AI 生成」一次性请求，没有取消入口',
  'packages/fushi_engine/lib/ai/ai_relay.dart::AiRelayHostService.new':
      '主机代对端执行转发来的请求：对端放弃时只是断开连接，这一层没有取消信号；'
      '时限仍按转发来的输出上限算',
  'packages/fushi_engine/lib/ai/ai_video_acquisition_assistant.dart::createPreferencesVideoAcquisitionAliasResolver':
      '视频获取助手的别名解析，一次性请求，没有取消入口',
  'packages/fushi_engine/lib/ai/ai_video_acquisition_assistant.dart::createPreferencesVideoAcquisitionIntentParser':
      '视频获取助手的意图解析，一次性请求，没有取消入口',
  'packages/fushi_engine/lib/ai/ai_video_acquisition_assistant.dart::createPreferencesVideoAcquisitionIdentityDecider':
      '视频获取助手的身份判定，一次性请求，没有取消入口',
  'packages/fushi_engine/lib/ai/ai_video_franchise_assistant.dart::createPreferencesVideoFranchiseLoader':
      '系列作品加载，一次性请求，没有取消入口',
  'packages/fushi_server/lib/src/commands/subgen_commands.dart::runSubgen':
      'CLI 一次性运行：没有取消信号，Ctrl-C 结束整个进程',
};

/// 能取消、还没接上 `AiChatClient(cancelled:)` 的存量 → 现状。只减不增。
const Map<String, String> _pendingBinding = <String, String>{
  'fushi/lib/src/media/library_curate/library_curate_link_ops.dart::libraryCurateLinkDeps':
      '库管家（LibraryCurator）的取消是贯穿各阶段的 `bool Function() isCancelled`，'
      '要先把它换成信号才能接；现状：只在请求之间生效',
  'packages/fushi_engine/lib/media/collections/library_organize/library_organize_service.dart::LibraryOrganizeService.new':
      '整理的取消是 `isCancelled` 轮询，且由库管家传入（同上）；现状：只在块之间生效',
  'packages/fushi_engine/lib/ai/ai_media_identity_assistant.dart::PreferencesAiMediaIdentityAdvisor.decide':
      '由库管家 / 刮削协调器调用，两边的取消都是轮询，没有信号传到这里；现状：只在请求之间生效',
  'packages/fushi_engine/lib/ai/ai_video_identity_assistant.dart::PreferencesAiVideoIdentityAdvisor._ask':
      '同上（库管家与视频刮削协调器）；现状：只在请求之间生效',
  'packages/fushi_engine/lib/ai/ai_video_placement_assistant.dart::PreferencesAiVideoPlacementAdvisor.judge':
      '由库管家调用（同上）；现状：只在请求之间生效',
  'packages/fushi_engine/lib/media/video/subtitle/video_subtitle_backfill.dart::aiSubtitleBackfillReorder':
      '补字幕任务可取消，但重排闭包的签名不带取消；现状：重排请求跑完才看取消',
  'packages/fushi_engine/lib/ocr/manga_ai_ocr_refiner.dart::MangaAiOcrRefiner.new':
      '已即时：实例自己的 cancel() 关掉共享客户端；待改成同一机制（工厂换成 '
      'AiCancellableClientFactory，测试里约 27 处注入点要跟着改）',
  'packages/fushi_engine/lib/asr/cloud_whisper_transcription_service.dart::CloudWhisperTranscriptionService.new':
      '已即时：requestPause 关掉客户端；待改成同一机制',
};
