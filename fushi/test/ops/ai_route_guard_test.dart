// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';

import '../helpers/ai_client_construction_scan.dart';
import '../helpers/ai_route_test_kit.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 守卫：外部 AI 操作 Fushi 时，用到 AI 的部分一律先问用户「用 API，还是外部 AI 自己做」
/// （`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。
///
/// 运行时的兜底在 `AiChatClient`（没声明就走到发请求的抛错，
/// `packages/fushi_engine/test/ai/ai_agent_route_test.dart`）；这里守声明本身。
void main() {
  final List<CtlRoute> routes = buildAppOpDeclarations().routes;
  final List<FushiOp> ops = buildAppOpDeclarations().ops;
  final Set<String> ids = <String>{for (final FushiOp op in ops) op.id};
  final List<FushiOp> aiOps = <FushiOp>[
    for (final FushiOp op in ops)
      if (op.decl.aiUses.isNotEmpty) op,
  ];

  test('外部 AI 路径里的操作都真实存在', () {
    final Set<String> missing = <String>{
      for (final AiFeature feature in AiFeature.values)
        for (final String op in aiFeatureAgentPathOf(feature).ops)
          if (!ids.contains(op)) op,
    };
    expect(missing, isEmpty);
  });

  test('用到 AI 的操作逐条登记，功能键真实存在', () {
    expect(
      <String, List<String>>{
        for (final FushiOp op in aiOps)
          op.id: <String>[
            for (final OpAiUse use in op.decl.aiUses)
              '${use.role.name}:${use.feature}',
          ],
      },
      <String, List<String>>{
        'downloads.ai-session.start': <String>['primary:videoAcquire'],
        'library.collection.sort': <String>['primary:collectionOrder'],
        'library.curate.links.infer': <String>['assist:mediaLinks'],
        'library.curate.links.music': <String>['assist:mediaLinks'],
        'library.curate.run': <String>[
          'assist:libraryOrganize',
          'assist:videoIdentify',
          'assist:mediaLinks',
        ],
        'library.curate.scrape.retry': <String>['assist:videoIdentify'],
        'library.ocr.start': <String>['assist:mangaOcr'],
        'library.organize.run': <String>['assist:libraryOrganize'],
        'links.infer': <String>['assist:mediaLinks'],
        'tts.manga.annotate': <String>['primary:mangaAudio'],
        'tts.studio.cast.annotate': <String>['primary:audiobookCast'],
        'video.player.subtitle.ocr': <String>['assist:mangaOcr'],
        'video.scrape.start': <String>['assist:videoIdentify'],
        'video.subtitle.fetch': <String>['assist:videoSearch'],
        'video.subtitle.fill': <String>['assist:videoSearch'],
        'video.subtitle.generate': <String>['assist:subtitleProofread'],
      },
    );
    for (final FushiOp op in aiOps) {
      for (final OpAiUse use in op.decl.aiUses) {
        expect(
          AiFeature.fromStorageKey(use.feature),
          isNotNull,
          reason: '${op.id}: ${use.feature}',
        );
      }
      expect(
        <String>[for (final OpParam p in op.params) p.name],
        containsAll(<String>['aiRoute', 'aiRouteScope']),
        reason: op.id,
      );
    }
  });

  // 能让各条声明判为「这次会用到 AI」的参数。
  const Map<String, Map<String, Object?>> bodies =
      <String, Map<String, Object?>>{
        'library.collection.sort': <String, Object?>{'by': 'ai'},
      };
  const Map<String, List<Map<String, Object?>>> notNeeded =
      <String, List<Map<String, Object?>>>{
        'library.collection.sort': <Map<String, Object?>>[
          <String, Object?>{'by': 'name'},
        ],
        'library.organize.run': <Map<String, Object?>>[
          <String, Object?>{'rulesOnly': true},
        ],
        'library.curate.links.music': <Map<String, Object?>>[
          <String, Object?>{'useAi': false},
        ],
        'video.subtitle.generate': <Map<String, Object?>>[
          <String, Object?>{'proofread': false},
        ],
        'video.subtitle.fill': <Map<String, Object?>>[
          <String, Object?>{'download': false},
          <String, Object?>{'dryRun': true},
        ],
      };

  for (final FushiOp op in aiOps) {
    test('${op.id}：没决定不放行；三种范围各自记忆；用不到 AI 时不问', () async {
      final MemoryAiRoutes memory = MemoryAiRoutes();
      // 看 app 状态的那部分（OCR 档位、是否已识别）各由自己的测试管，这里只看声明。
      final OpAiGate gate = OpAiGate(op: op.id, uses: op.decl.aiUses);
      Future<Map<String, AiRoute>> resolve(Map<String, Object?> body) =>
          gate.resolve(
            CtlCall(
              method: op.decl.method,
              path: op.decl.pattern,
              body: body,
              origin: CtlCallOrigin.mcp,
            ),
            origin: CtlCallOrigin.mcp,
            host: memory.host,
          );
      final Map<String, Object?> body =
          bodies[op.id] ?? const <String, Object?>{};
      Matcher fails(String code) => throwsA(
        isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', code),
      );
      Map<String, Object?> choose(String route, String scope) =>
          <String, Object?>{...body, 'aiRoute': route, 'aiRouteScope': scope};
      final Iterable<String> features = op.decl.aiUses.map(
        (OpAiUse u) => u.feature,
      );

      await expectLater(resolve(body), fails(kAiRouteRequiredCode));
      // 只这一次。
      expect((await resolve(choose('api', 'once'))).keys, features);
      await expectLater(resolve(body), fails(kAiRouteRequiredCode));
      // 这个功能。
      await resolve(choose('api', 'feature'));
      expect((await resolve(body)).values.toSet(), <AiRoute>{AiRoute.api});
      expect(
        memory.routes.byFeature.keys.map((AiFeature f) => f.storageKey).toSet(),
        features.toSet(),
      );
      expect(memory.routes.fallback, isNull);
      // 全部。
      memory.routes = const AiAgentRoutes();
      final bool primary = op.decl.aiUses.first.role == OpAiRole.primary;
      final Future<Map<String, AiRoute>> agent = resolve(
        choose('agent', 'all'),
      );
      if (primary) {
        await expectLater(agent, fails(kAiRouteAgentCode));
        await expectLater(resolve(body), fails(kAiRouteAgentCode));
      } else {
        await agent;
        expect((await resolve(body)).values.toSet(), <AiRoute>{AiRoute.agent});
      }
      expect(memory.routes.fallback, AiRoute.agent);
      expect(memory.choices, hasLength(3));

      memory.routes = const AiAgentRoutes();
      for (final Map<String, Object?> b
          in notNeeded[op.id] ?? const <Map<String, Object?>>[]) {
        expect(await resolve(b), isEmpty, reason: '$b');
      }
    });
  }

  test('命令行：打到这些端点的命令都声明了，声明的也都真有', () {
    final Set<String> declared = <String>{
      for (final CtlRoute route in routes)
        if (route.aiGate != null) '${route.method} ${route.pattern}',
    };
    final Set<String> fromCli = <String>{
      for (final CtlCommandGroup group in kCtlCommandGroups)
        for (final CtlCommandSpec spec in group.commands) ...<String>[
          ...spec.aiEndpoints,
          if (spec.op case final OpSpec op? when op.aiUses.isNotEmpty)
            '${op.method} ${op.pattern}',
        ],
    };
    expect(fromCli, declared);
  });

  test('绕过选择的两个口只在登记过的地方用', () {
    Map<String, int> count(RegExp pattern) => <String, int>{
      for (final SourceFile f in productDartSources())
        if (!f.path.endsWith('ai/ai_provider_config.dart') &&
            !f.path.endsWith('ai/ai_feature.dart') &&
            !f.path.endsWith('ai/ai_chat_client.dart') &&
            pattern.hasMatch(f.text))
          f.path.replaceFirst('../', ''): pattern.allMatches(f.text).length,
    };
    // 真实指派（不看当前调用的选择）：只给人看「现在用哪家」、比对配置有没有换过。
    expect(count(RegExp(r'\.\s*configuredAiFeatureProvider\(')).keys, <String>[
      'lib/src/media/library_curate/library_curate_auto.dart',
    ]);
    // 不绑功能的客户端：测试连接、互联主机替配对设备代发。
    expect(count(RegExp(r'\bAiChatClient\.unbound\b')).keys.toSet(), <String>{
      'lib/src/ops/ctl_settings_ai_routes.dart',
      'lib/src/pages/implementations/ai_provider_settings_section.dart',
      'packages/fushi_engine/lib/ai/ai_relay.dart',
    });
  });

  test('提供商只经唯一的解析口取，不自己拿指派表去解', () {
    // `x.aiFeatureAssignments.resolve(`、`assignments.configured(` 之类。
    final RegExp direct = RegExp(
      r'\b\w*[aA]ssignments\s*[!?]?\s*\.\s*(?:resolve|configured)\s*\(',
    );
    expect(
      <String>[
        for (final SourceFile f in productDartSources())
          if (direct.hasMatch(f.masked)) f.path.replaceFirst('../', ''),
      ],
      <String>[
        // 带缓存的那一份实现。
        'lib/src/models/preferences_repository.dart',
        // 列 / 说明的是用户存下的指派本身，AI 模块关着也要列出来。
        'lib/src/ops/ctl_ai_route_routes.dart',
        'lib/src/ops/ctl_settings_ai_routes.dart',
        'packages/fushi_engine/lib/ai/ai_settings.dart',
      ],
    );
  });

  /// 每个建 [AiChatClient] 的地方，外部 AI 从哪些操作走得到；走不到的写理由。新增一处
  /// 会红：先弄清外部 AI 走不走得到，走得到就给那条操作声明 `aiUses`。
  ///
  /// 这张表只提醒新增的地方；声明与实际用到的功能对不对得上，由
  /// `ai_route_end_to_end_test.dart` 真跑操作、在 `AiChatClient` 出口记下来比对。
  const String ui = '只有界面里的人能点到';
  const Map<String, Object> clientSites = <String, Object>{
    'lib/src/ai/ai_manga_audio_assistant.dart#mangaAudio': <String>[
      'tts.manga.annotate',
    ],
    'lib/src/ai/ai_media_acquisition_assistant.dart#acquire': <String>[
      'downloads.ai-session.start',
    ],
    'lib/src/anki/lapis_style_editor_page.dart#lapisStyle': ui,
    'lib/src/asr_host/asr_ai_hosts.dart#subtitleProofread': ui,
    'lib/src/media/audiobook/tts/studio/tts_cast_annotator.dart#audiobookCast':
        <String>['tts.studio.cast.annotate'],
    'lib/src/media/audiobook/tts/studio/tts_cast_name_referents.dart#audiobookCast':
        ui,
    'lib/src/media/collections/collection_ai_order.dart#collectionOrder':
        <String>['library.collection.sort'],
    'lib/src/media/library_curate/library_curate_link_ops.dart#mediaLinks':
        <String>['library.curate.links.infer', 'library.curate.links.music'],
    'lib/src/media/links/media_link_inference_host.dart#mediaLinks': <String>[
      'links.infer',
    ],
    'lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart#musicVisualizerTheme':
        '界面里的人点，或放歌时 app 自己的自动生成（以 app 身份跑）',
    'lib/src/media/video/subtitle/app_video_subtitle_service.dart#subtitleProofread':
        <String>['video.subtitle.generate'],
    'lib/src/pages/implementations/custom_theme_page.dart#customTheme': ui,
    'lib/src/pages/implementations/dictionary_settings_dialog_page.dart#dictStyle':
        ui,
    'lib/src/pages/implementations/gal_text_process_editor_page.dart#galgameTextProcess':
        ui,
    'lib/src/pages/implementations/srs/srs_field_ai_action.dart#srsNoteField':
        ui,
    'lib/src/pages/implementations/srs/srs_field_info_page.dart#srsTemplate':
        ui,
    'lib/src/pages/implementations/srs/srs_template_editor_page.dart#srsTemplate':
        ui,
    'packages/fushi_engine/lib/ai/agent/agent_session.dart#agent': <String>[
      'ai.agent.ask',
    ],
    'packages/fushi_engine/lib/ai/ai_media_identity_assistant.dart#videoIdentify':
        <String>['library.curate.run'],
    'packages/fushi_engine/lib/ai/ai_video_acquisition_assistant.dart#acquire':
        <String>['downloads.ai-session.start'],
    'packages/fushi_engine/lib/ai/ai_video_franchise_assistant.dart#acquire':
        <String>['downloads.ai-session.start'],
    'packages/fushi_engine/lib/ai/ai_video_identity_assistant.dart#videoIdentify':
        <String>[
          'library.curate.run',
          'library.curate.scrape.retry',
          'video.scrape.start',
        ],
    'packages/fushi_engine/lib/ai/ai_video_placement_assistant.dart#videoIdentify':
        <String>['library.curate.run'],
    'packages/fushi_engine/lib/asr/cloud_whisper_transcription_service.dart#cloudTranscription':
        '只有界面里的人能选云端识别；操作只用本机识别',
    'packages/fushi_engine/lib/media/collections/library_organize/library_organize_service.dart#libraryOrganize':
        <String>['library.organize.run'],
    'packages/fushi_engine/lib/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart#subtitleProofread':
        '互联主机的任务：app 里只有配对设备能建；服务端在 server_ai_route 里核对',
    'packages/fushi_engine/lib/media/video/subtitle/video_subtitle_backfill.dart#videoSearch':
        <String>['video.subtitle.fetch', 'video.subtitle.fill'],
    'packages/fushi_engine/lib/ocr/manga_ai_ocr_refiner.dart#mangaOcr':
        <String>['library.ocr.start'],
    'packages/fushi_server/lib/src/commands/subgen_commands.dart#subtitleProofread':
        '服务端命令行：命令自己在开跑前核对（server_ai_route）',
  };

  /// 操作文件直接引用了 [clientSites] 里的文件：那个文件里的 AI 功能由谁声明。
  ///
  /// 上面那张表只在「新增一处发请求的地方」时提醒；新操作引用**已有**的那处不会让它变红，
  /// 漏声明要等外部 AI 真的调到才在运行时拦下。这里按引用逐条对：一个操作文件新引用了
  /// 其中之一就红，先弄清新操作会不会走到那次请求——会就声明 `aiUses` 并把 id 写进来，
  /// 不会就写理由。
  const Map<String, Object> opImports = <String, Object>{
    'ctl_ai_agent_routes.dart -> packages/fushi_engine/lib/ai/agent/agent_session.dart':
        <String>['ai.agent.ask'],
    'ctl_ai_download_routes.dart -> lib/src/ai/ai_media_acquisition_assistant.dart':
        <String>['downloads.ai-session.start'],
    'ctl_ai_download_session.dart -> lib/src/ai/ai_media_acquisition_assistant.dart':
        <String>['downloads.ai-session.start'],
    'ctl_audiobook_export_routes.dart -> lib/src/asr_host/asr_ai_hosts.dart':
        '导出转录结果时只列出各引擎转完的字幕（finished_transcript_lookup），不识别、不校对',
    'ctl_collection_routes.dart -> lib/src/media/collections/collection_ai_order.dart':
        <String>['library.collection.sort'],
    'ctl_library_curate_routes.dart -> lib/src/media/library_curate/library_curate_link_ops.dart':
        <String>['library.curate.links.infer', 'library.curate.links.music'],
    'ctl_library_organize_routes.dart -> packages/fushi_engine/lib/media/collections/library_organize/library_organize_service.dart':
        <String>['library.organize.run'],
    'ctl_manga_annotation_routes.dart -> lib/src/ai/ai_manga_audio_assistant.dart':
        '外部 AI 自己标注时读写用：只取标注的指令与缩图，不发请求',
    'ctl_media_links_routes.dart -> lib/src/media/links/media_link_inference_host.dart':
        <String>['links.infer'],
    'ctl_settings_body_anki.dart -> lib/src/anki/lapis_style_editor_page.dart':
        '只套用交来的样式结果，编辑页里的 AI 只有界面里的人能点到',
    'ctl_tts_studio_routes.dart -> lib/src/media/audiobook/tts/studio/tts_cast_annotator.dart':
        <String>['tts.studio.cast.annotate'],
    'ctl_tts_support.dart -> lib/src/ai/ai_manga_audio_assistant.dart':
        <String>['tts.manga.annotate'],
    'ctl_video_subtitle_fetch_routes.dart -> packages/fushi_engine/lib/media/video/subtitle/video_subtitle_backfill.dart':
        <String>['video.subtitle.fetch'],
    'ctl_video_subtitle_routes.dart -> lib/src/media/video/subtitle/app_video_subtitle_service.dart':
        <String>['video.subtitle.generate'],
    'op_descriptions_library.dart -> packages/fushi_engine/lib/ocr/manga_ai_ocr_refiner.dart':
        <String>['library.ocr.start'],
    'op_descriptions_library_curate.dart -> lib/src/media/library_curate/library_curate_link_ops.dart':
        <String>['library.curate.links.infer', 'library.curate.links.music'],
    'tts_cast_submission.dart -> lib/src/media/audiobook/tts/studio/tts_cast_annotator.dart':
        '外部 AI 写回选角用：与内置选角共用校验，不发请求',
  };

  test('操作文件引用到会发 AI 请求的文件，都登记了由哪个操作声明', () {
    // `package:<包>/<路径>` → [clientSites] 里的路径 → 它的功能。
    final Map<String, (String, Set<String>)> sites =
        <String, (String, Set<String>)>{};
    for (final String key in clientSites.keys) {
      final int hash = key.lastIndexOf('#');
      final String path = key.substring(0, hash);
      final List<String> parts = path.split('/');
      final String uri = parts.first == 'lib'
          ? 'package:fushi/${parts.skip(1).join('/')}'
          : 'package:${parts[1]}/${parts.skip(3).join('/')}';
      (sites[uri] ??= (
        path,
        <String>{},
      )).$2.add(AiFeature.values.byName(key.substring(hash + 1)).storageKey);
    }
    final Map<String, Set<String>> found = <String, Set<String>>{
      for (final SourceFile f in dartSourcesUnder('lib/src/ops'))
        for (final ImportDirective d in DartSource.file(
          f.path,
        ).unit.directives.whereType<ImportDirective>())
          if (sites[d.uri.stringValue] case (
            final String path,
            final Set<String> features,
          ))
            '${f.path.split('/').last} -> $path': features,
    };
    expect(found.keys.toSet(), opImports.keys.toSet());

    final Map<String, OpAiGate> gates = <String, OpAiGate>{
      for (final CtlRoute route in routes)
        if (route.aiGate case final OpAiGate gate) gate.op: gate,
    };
    opImports.forEach((String key, Object by) {
      if (by is! List<String>) return;
      for (final String id in by) {
        expect(
          gates[id]?.uses.map((OpAiUse u) => u.feature).toSet() ?? <String>{},
          predicate<Set<String>>(
            (Set<String> declared) =>
                declared.intersection(found[key]!).isNotEmpty,
            '声明了 ${found[key]} 之一',
          ),
          reason: '$key：$id',
        );
      }
    });
  });

  test('每个发 AI 请求的地方都登记了从哪些操作走得到，操作都声明了', () {
    expect(<String>{
      for (final SourceFile f in productDartSources())
        if (!f.path.endsWith('ai/ai_chat_client.dart') &&
            f.text.contains(kAiChatClientClass))
          for (final AiClientConstructionSite site in scanAiClientConstructions(
            f.text,
          ))
            // 不绑功能的那种由上一条用例登记。
            if (!site.unbound)
              '${f.path.replaceFirst('../', '')}#'
                  '${site.feature?.replaceFirst('AiFeature.', '')}',
    }, clientSites.keys.toSet());

    // 从路由上取：`ai.agent.ask` 不进操作目录，声明只在路由上。
    final Map<String, OpAiGate> gates = <String, OpAiGate>{
      for (final CtlRoute route in routes)
        if (route.aiGate case final OpAiGate gate) gate.op: gate,
    };
    clientSites.forEach((String key, Object reach) {
      if (reach is! List<String>) return;
      final String feature = AiFeature.values
          .byName(key.split('#').last)
          .storageKey;
      for (final String id in reach) {
        expect(
          gates[id]?.uses.map((OpAiUse u) => u.feature),
          contains(feature),
          reason: '$id 走得到 $key，要声明 $feature',
        );
      }
    });
  });
}
