// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_anki/lib/**
// tests-for-changes: packages/fushi_engine/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show AwaitExpression;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';

import 'reader_fushi_page_source_corpus.dart';
import 'video_fushi_page_source_corpus.dart';
import '../helpers/dart_decl_ast.dart'
    show DartSource, callsNamed, namedArgumentOf, nodesOf, singleStatement;
import '../helpers/source_corpus.dart';

/// 源码守卫（TODO-115）：制卡默认标签接线。
///
/// 行为本体（`fushi` + `book`/`video` 分类标签的拼装、两后端对称、去重保序）由
/// `packages/fushi_anki/test/mining_tag_and_parallel_test.dart` 的真制卡行为测试咬住。
/// 本守卫补两块行为测试照不到的接线：
///   1. AnkiDroid 原生 `addNote` 不再硬编码注入旧 fork 的 `"Yuuna"` 默认 tag
///      （那是 Android 原生 Java，Dart 行为测试到不了的层）。
///   2. reader / video 两条覆写制卡路径，以及共享 mixin，确实把来源透传进
///      `AnkiMiningContext.source`（这两条路径的页面在 headless 无法实例化，真制卡又
///      依赖真 Anki，端到端不可落地，故用结构化源码守卫）。
void main() {
  test('AnkiDroid native addNote 不再硬编码注入 Yuuna 默认 tag', () {
    final String src = File(
      'android/app/src/main/java/app/fushi/reader/AnkiChannelHandler.java',
    ).readAsStringSync();
    // 旧 fork 曾 `new HashSet<>(Arrays.asList("Yuuna"))`，给每张卡硬塞 Yuuna。
    expect(
      src.contains('"Yuuna"'),
      isFalse,
      reason: 'AnkiDroid 不得再注入旧 Yuuna 默认 tag；标签统一由 Dart buildNoteTags 计算',
    );
    // addNote 仍透传 Dart 传入的 tags（含 fushi + 分类标签）。
    expect(
      src,
      contains('allTags.addAll(tags)'),
      reason: 'AnkiDroid 必须透传 Dart 传入的 tags',
    );
  });

  test('buildNoteTags 把来源映射成 book/video 分类标签（追加不覆盖）', () {
    // 渲染与标签在 AnkiNoteComposer（BaseAnkiRepository 混入它）。
    final String src = File(
      '../packages/fushi_anki/lib/src/anki_note_composer.dart',
    ).readAsStringSync();
    expect(
      src,
      allOf(
        contains('List<String> buildNoteTags('),
        contains('AnkiMiningSource? source'),
      ),
      reason: 'buildNoteTags 必须接受来源参数',
    );
    expect(src, contains("static const String bookTag = 'book';"));
    expect(src, contains("static const String videoTag = 'video';"));
    expect(
      src,
      contains("static const String gameTag = 'game';"),
      reason: 'BUG-1137：gal Hook 来源必须有自己的 game 分类标签',
    );
    expect(
      src,
      contains("static const String fushiTag = 'fushi';"),
      reason:
          'fushi 固定标签不得丢（TODO-062；W7 起新卡默认 tag 为 fushi，'
          '存量卡上的字面 hibiki tag 属用户 Anki 库外部数据不迁移）',
    );
  });

  test('每个制卡目标新建时都走 newNoteTags，不自己拼标签（BUG-6976）', () {
    // 目录枚举：凡混入 AnkiNoteComposer / 继承 BaseAnkiRepository、并自己拼标签的文件都在内，
    // 新加的制卡目标不用登记也会被查到。
    final List<String> composing = <String>[];
    for (final String root in <String>[
      '../packages/fushi_anki/lib',
      '../packages/fushi_engine/lib',
      'lib',
    ]) {
      for (final SourceFile file in dartSourcesUnder(root)) {
        final String path = file.path;
        if (path.endsWith('/anki_note_composer.dart')) continue;
        final String code = file.maskedCode;
        expect(
          code,
          isNot(contains(RegExp(r'\bbuildNoteTags\('))),
          reason: '$path 不得绕过共用入口自己拼标签（会漏作品标签 / 来源分类）',
        );
        if (code.contains('newNoteTags(')) composing.add(path.split('/').last);
      }
    }
    expect(
      composing,
      unorderedEquals(<String>[
        'anki_repository.dart',
        'ankiconnect_repository.dart',
        'ankimobile_repository.dart',
        'anki_sync_miner.dart',
        'srs_miner.dart',
      ]),
      reason: '新建卡片的标签入口清单',
    );
    expect(
      DartSource.library(
        '../packages/fushi_anki/lib/src/anki_note_composer.dart',
      ).declarationCode('buildNoteTagsForContext'),
      allOf(contains('buildNoteTags('), contains('source: context.source')),
      reason: '必须把来源透传给 buildNoteTags（否则分类标签不生效）',
    );
  });

  test('reader 制卡入口指定 book 来源', () {
    final String src = readReaderPageSource();
    expect(
      src,
      contains('source: AnkiMiningSource.book'),
      reason: 'reader 制卡应标记书籍来源 → book 分类标签',
    );
  });

  test('video 制卡入口指定 video 来源', () {
    // TODO-590 batch14: `_mineVideoCard`（含 source: AnkiMiningSource.video）已搬进
    // lookup_mining.part.dart，读合并语料才能命中。
    final String src = readVideoFushiSource();
    expect(
      src,
      contains('source: AnkiMiningSource.video'),
      reason: 'video 制卡应标记视频来源 → video 分类标签',
    );
  });

  test('mixin 把 dictionarySourceType 映射进 AnkiMiningContext.source', () {
    final DartSource mixin = DartSource.library(
      'lib/src/pages/implementations/dictionary_page_mixin.dart',
    );
    final String src = mixin.declarationCode('miningSource');
    expect(
      src,
      contains('AnkiMiningSource get miningSource'),
      reason: 'mixin 应把统计来源映射成制卡来源（可被 texthooker 页覆写成 game）',
    );
    final write = mixin.body('_writePopupNote');
    final capture = singleStatement(write, 'final source = miningSource;');
    expect(
      capture.end,
      lessThan(nodesOf<AwaitExpression>(write).first.offset),
      reason: '等待框选或媒体准备前必须固定本次查词的来源',
    );
    final context = callsNamed(write, 'AnkiMiningContext').single;
    expect(
      namedArgumentOf(context, 'source')?.toSource(),
      'source',
      reason: '新建和覆写必须把已固定的来源传进 context',
    );
    expect(src, contains('AnkiMiningSource.video'));
    expect(src, contains('AnkiMiningSource.book'));
  });

  // BUG-1137：gal Hook 制卡曾吃 buildExternalWindowRequest 的 video 默认值被误标。
  // 三道守卫：① 请求构造的 source 不再有默认值（漏传=编译错，不是静默 video）；
  // ② gal 场景卡协调器显式声明 game 来源；③ texthooker 页 fallback 纯文本卡覆写
  // mixin 来源为 game（统计口径不动，标签与统计两个维度）。
  test('gal 制卡链路显式声明 game 来源，source 无静默默认值', () {
    final String requestSrc = File(
      '../packages/fushi_engine/lib/mining/immersion_mining_request.dart',
    ).readAsStringSync();
    expect(
      requestSrc,
      contains('required this.source'),
      reason: 'ImmersionMiningRequest.source 必须必填，禁止恢复 video 默认值',
    );
    expect(
      requestSrc,
      isNot(contains('this.source = AnkiMiningSource')),
      reason: 'source 默认值是 BUG-1137 根因，不得回归',
    );

    final String builderSrc = File(
      'lib/src/mining/external_window_mining.dart',
    ).readAsStringSync();
    expect(
      builderSrc,
      contains('required AnkiMiningSource source'),
      reason: 'buildExternalWindowRequest 的来源必须由调用点显式声明',
    );

    final String coordinatorSrc = File(
      'lib/src/mining/gal_hook_mining_coordinator.dart',
    ).readAsStringSync();
    expect(
      coordinatorSrc,
      contains('source: AnkiMiningSource.game'),
      reason: 'gal 场景卡应标记游戏来源 → game 分类标签',
    );

    final String texthookerSrc = File(
      'lib/src/pages/implementations/texthooker_page.dart',
    ).readAsStringSync();
    expect(
      texthookerSrc,
      contains('AnkiMiningSource get miningSource => AnkiMiningSource.game'),
      reason: 'texthooker fallback 纯文本卡同样归 game，不得吃默认 book',
    );
  });

  // TODO-295 / BUG-242：设置页「添加来源分类标签」开关的提示文案，必须如实描述
  // 视频卡片得到的标签字面量是 `video`（见 base_anki_repository.dart 的
  // `videoTag = 'video'`），不得再写成 `anime`/「动漫」误导用户。
  // 行为本体（写进 Anki 的 tag 确实是 video）由 fushi_anki 的真制卡行为测试咬住；
  // 本守卫只盯用户可见的提示文案别再漂回旧名。
  test('分类标签提示文案描述视频标签为 video，而非 anime/动漫', () {
    final String enHint =
        AppLocale.en.translations.anki_tag_include_category_hint;
    final String zhHint =
        AppLocale.zhCn.translations.anki_tag_include_category_hint;

    expect(
      enHint.contains('video'),
      isTrue,
      reason: 'EN 提示应说明视频卡片得到 "video" 标签',
    );
    expect(
      enHint.toLowerCase().contains('anime'),
      isFalse,
      reason: 'EN 提示不得再把视频标签写成 "anime"（实际写入的是 video）',
    );
    expect(
      enHint.contains('game'),
      isTrue,
      reason: 'BUG-1137：EN 提示应说明游戏卡片得到 "game" 标签',
    );

    expect(
      zhHint.contains('video'),
      isTrue,
      reason: 'zh-CN 提示应说明视频卡片得到「video」标签',
    );
    expect(zhHint.contains('anime'), isFalse, reason: 'zh-CN 提示不得再出现 "anime"');
    expect(
      zhHint.contains('动漫'),
      isFalse,
      reason: 'zh-CN 提示不得把视频写成「动漫」（视频≠动画）',
    );
    expect(
      zhHint.contains('game'),
      isTrue,
      reason: 'BUG-1137：zh-CN 提示应说明游戏卡片得到「game」标签',
    );
  });
}
