import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_builder.dart'
    show SubtitleGlossaryReview;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/text/setting_map.dart';

import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service_entry.dart'
    show appVideoSubtitleService;
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_choice_routes.dart'
    show requireSubtitleRecognizeAllowed;
import 'package:fushi/src/ops/ctl_video_player_support.dart'
    show ctlVideoJobJson;
import 'package:fushi/src/ops/op_context.dart';

/// 「生成日语字幕」的控制通道路由（CLI：`fushi_cli video subtitle-gen` /
/// `video subtitle-glossary`，见 `packages/fushi_cli/lib/src/commands/video_subtitle_commands.dart`）。
///
/// 与视频页面板、合集页整季走**同一个** [AppVideoSubtitleService]（同一张任务表、
/// 同一把「同时只跑一个」的门、同一个专名表存储）。提交即返回任务号，进度 / 取消
/// 用现有的 `video job <id> [--wait]` / `video job-cancel <id>`（任务登记在
/// [videoRemoteJobs]，种类 `subtitleGenerate`）。
List<CtlRoute> buildVideoSubtitleCtlRoutes(OpContext context) {
  PreferencesRepository prefs() =>
      context.ref.read(preferencesRepositoryProvider);
  final CtlVideoSubtitleHandlers handlers = CtlVideoSubtitleHandlers(
    service: () => appVideoSubtitleService(context.appModel),
    consented: () => prefs().videoSubtitleAiConsented,
    acceptConsent: () async {
      await prefs().setVideoSubtitleAiConsented(true);
      // 同意说明里写明了画面：画面的知情一并记下。
      await prefs().setVideoSubtitleAiFramesConsented(true);
    },
    defaultFrames: () => prefs().videoSubtitleAiFrames,
    defaultOtherSubtitles: () => prefs().videoSubtitleAiOtherSubtitles,
    defaultGlossary: () => prefs().videoSubtitleAiGlossary,
    framesConsented: () => prefs().videoSubtitleAiFramesConsented,
    missingChoice: () => SubtitleUserChoices.read(prefs()).missing,
    defaultSegmenter: () => prefs().videoSubtitleSegmenter,
    defaultMossBackend: () => prefs().videoSubtitleMossBackend,
  );
  final OpGate video = context.gates.video;
  return <CtlRoute>[
    CtlRoute.post(
      kCtlVideoSubtitleGenPath,
      handlers.generate,
      availability: video,
    ),
    CtlRoute.get(
      kCtlVideoSubtitleGlossaryPath,
      handlers.glossary,
      availability: video,
    ),
    CtlRoute.put(
      kCtlVideoSubtitleGlossaryPath,
      handlers.setGlossary,
      availability: video,
    ),
  ];
}

const String kCtlVideoSubtitleGenPath = '/api/admin/video/subtitle-gen';
const String kCtlVideoSubtitleGlossaryPath =
    '/api/admin/video/subtitle-glossary';

/// 路由处理器（依赖全部注入，测试不需要 AppModel）。
class CtlVideoSubtitleHandlers {
  CtlVideoSubtitleHandlers({
    required this.service,
    required this.consented,
    required this.acceptConsent,
    this.defaultFrames,
    this.defaultOtherSubtitles,
    this.defaultGlossary,
    this.framesConsented,
    required this.defaultSegmenter,
    required this.defaultMossBackend,
    required this.missingChoice,
    this.asrSupported,
  });

  final AppVideoSubtitleService Function() service;
  final bool Function() consented;
  final Future<void> Function() acceptConsent;

  /// 「参考画面」偏好（缺省开）与「看过写明会发画面的说明」；不注入 = 不带画面。
  final bool Function()? defaultFrames;

  /// 「其它语言字幕」/「专名表」偏好（`otherSubtitles` / `glossary` 缺省时取它）。
  final bool Function()? defaultOtherSubtitles;
  final bool Function()? defaultGlossary;
  final bool Function()? framesConsented;
  final VideoSubtitleSegmenterMode Function() defaultSegmenter;
  final MossBackendPreference Function() defaultMossBackend;

  /// 用户固定的「找不到现成字幕时怎么办」。
  final SubtitleMissingChoice? Function() missingChoice;

  /// 测试注入；null = 读本平台的 [isAsrSupported]。
  final bool Function()? asrSupported;

  /// `bookUid` 与 `collectionId` 恰好给一个。
  Future<AppVideoSubtitleTarget> _target(CtlCall call) async {
    final String? bookUid = call.optString('bookUid');
    final int? collectionId = call.optInt('collectionId');
    if ((bookUid == null) == (collectionId == null)) {
      throw const CtlFailure.badRequest('bookUid 与 collectionId 必须且只能给一个');
    }
    try {
      final CtlLibraryLookup lookup = CtlLibraryLookup(service().database);
      if (bookUid != null && await lookup.video(bookUid) == null) {
        throw AppVideoSubtitleTargetNotFound('book $bookUid');
      }
      if (collectionId != null &&
          await lookup.collection(collectionId) == null) {
        throw AppVideoSubtitleTargetNotFound('collection $collectionId');
      }
      return bookUid != null
          ? await service().resolveBook(bookUid)
          : await service().resolveCollection(
              collectionId!,
              // 合集里上锁（未解锁）的成员当作不在这个合集里：不处理，也不列出来。
              hides: (await lookup.visibility()).hidesVideo,
            );
    } on AppVideoSubtitleTargetNotFound catch (e) {
      throw CtlFailure.notFound('没有${e.what}（library ls / collection ls 查 id）');
    }
  }

  static T _parseEnum<T extends Enum>(
    List<T> values,
    String? raw,
    String name,
    T fallback,
  ) {
    if (raw == null) return fallback;
    for (final T v in values) {
      if (v.name == raw.toLowerCase()) return v;
    }
    throw CtlFailure.badRequest(
      '$name 取 ${values.map((T v) => v.name).join(' | ')}',
    );
  }

  /// `video subtitle-gen`：提交生成任务（缺省 AI 校对开；`proofread=false` 只做
  /// 识别 + 拆分 + 导出）。
  Future<Object?> generate(CtlCall call) async {
    if (!(asrSupported?.call() ?? isAsrSupported)) {
      throw const CtlFailure.unsupported('本平台构建没有设备端语音转录');
    }
    final AppVideoSubtitleTarget target = await _target(call);
    final bool wantsProofread = call.optBool('proofread') ?? true;
    // 用户选了由外部 AI 自己校对：照出不带校对的转录稿，逐句怎么改交给它。
    final bool agentProofreads =
        wantsProofread && aiFeatureHandedToAgent(AiFeature.subtitleProofread);
    final bool proofread = wantsProofread && !agentProofreads;
    final VideoSubtitleLanguage language = _language(call);
    final AppVideoSubtitleService svc = service();
    // 整季里已有字幕、管线会跳过的集不识别，也就不要求先搜。
    final Set<String> skipped = await svc.existingSubtitleEpisodes(
      target,
      language: language,
    );
    requireSubtitleRecognizeAllowed(
      <String>[
        for (final AppVideoSubtitleEpisode e in target.episodes)
          if (!skipped.contains(e.videoPath)) ?e.bookUid,
      ],
      language: language.tag,
      remembered: missingChoice(),
    );
    // 画面参考：`frames` 缺省取「参考画面」偏好。只在提供商能收图时才谈得上；用户
    // 没看过写明「会发画面」的说明时，缺省不带（不打断老脚本），明说 frames=true
    // 则要求 consentAi。
    final bool? framesArg = call.optBool('frames');
    bool frames =
        proofread &&
        (framesArg ?? defaultFrames?.call() ?? false) &&
        svc.proofreadAcceptsImages;
    if (proofread) {
      if (svc.proofreadProvider == null) {
        throw const CtlFailure.rejected(
          '没有为「字幕校对」指派 AI 提供商：在 设置 › 模型 › LLM 指派（fushi_cli ai assign），'
          '或加 --no-ai 只做识别',
        );
      }
      if (!consented()) {
        if (call.optBool('consentAi') != true) {
          throw const CtlFailure.rejected(
            'AI 校对会把 ASR 识别出的文本、视频已带字幕里的台词与本作专名表发给所选'
            '提供商；提供商能收图时还会发视频的静态画面（--no-frames 不发）。不发音频，'
            '按提供商计费。同意请加 --consent-ai（只需一次），或加 --no-ai',
          );
        }
        await acceptConsent();
      }
      if (frames && !(framesConsented?.call() ?? false)) {
        if (call.optBool('consentAi') == true) {
          await acceptConsent();
        } else if (framesArg == true) {
          throw const CtlFailure.rejected(
            '画面参考会把视频的静态画面发给所选提供商。同意请加 --consent-ai（只需一次），'
            '或加 --no-frames',
          );
        } else {
          frames = false;
        }
      }
    }
    final AppVideoSubtitleOptions options = AppVideoSubtitleOptions(
      proofread: proofread,
      segmenter: _parseEnum(
        VideoSubtitleSegmenterMode.values,
        call.optString('segmenter'),
        'segmenter',
        defaultSegmenter(),
      ),
      mossBackend: _parseEnum(
        MossBackendPreference.values,
        call.optString('mossBackend'),
        'mossBackend',
        defaultMossBackend(),
      ),
      regenerateGlossary: call.optBool('regenerateGlossary') ?? false,
      language: language,
      frames: frames,
      otherSubtitles:
          call.optBool('otherSubtitles') ??
          defaultOtherSubtitles?.call() ??
          true,
      useGlossary: call.optBool('glossary') ?? defaultGlossary?.call() ?? true,
    );
    final AppVideoSubtitleJob job;
    try {
      job = svc.start(target, options);
    } on AppVideoSubtitleStartRefused catch (refused) {
      throw switch (refused.problem) {
        AppVideoSubtitleStartProblem.busy => CtlFailure.conflict(
          '已有生成任务在跑：${refused.activeJob?.mirror.id} '
          '${refused.activeJob?.target.title}（video job <id> 看进度）',
        ),
        AppVideoSubtitleStartProblem.noProvider => const CtlFailure.rejected(
          '没有为「字幕校对」指派 AI 提供商',
        ),
        AppVideoSubtitleStartProblem.noLocalEpisodes => CtlFailure.rejected(
          '没有本机可处理的视频文件'
          '${target.unavailable.isEmpty ? '' : '：${target.unavailable.map((AppVideoSubtitleUnavailable u) => '${u.title}（${u.reason.name}）').join('、')}'}',
        ),
        AppVideoSubtitleStartProblem.nothingToRerun =>
          const CtlFailure.rejected('还没有任何一集跑过校对'),
        AppVideoSubtitleStartProblem.glossaryRegenerating =>
          const CtlFailure.conflict('这部作品的专名表正在重新生成，完成后再开校对任务'),
      };
    }
    if (agentProofreads) {
      AiCallContext.current!.handOver(
        subtitleProofreadAiPendingItem(
          target: target,
          jobId: job.mirror.id.value,
          language: language,
          collectionId: call.optInt('collectionId'),
        ),
      );
    }
    if (call.optBool('wait') == true) {
      await job.done;
      if (job.status != AppVideoSubtitleJobStatus.succeeded) {
        final VideoRemoteJob mirror = job.mirror;
        throw CtlFailure(
          job.status == AppVideoSubtitleJobStatus.cancelled ? 409 : 422,
          mirror.errorCode ?? job.status.name,
          '${mirror.id} ${mirror.error ?? job.status.name}',
        );
      }
    }
    return <String, Object?>{
      ...ctlVideoJobJson(job.mirror),
      'title': target.title,
      'episodes': target.episodes.length,
      if (proofread) 'frames': frames,
      if (target.missingScrapedData) 'scrapeHint': true,
    };
  }

  /// `language`（`ja` / `zh`，缺省日语）：生成任务的识别语言，也选专名表——日语与
  /// 普通话各一张（[VideoSubtitleLanguage.glossaryKey]）。
  VideoSubtitleLanguage _language(CtlCall call) {
    final String? tag = call.optString('language');
    if (tag == null) return VideoSubtitleLanguage.japanese;
    return VideoSubtitleLanguage.fromTag(tag) ??
        (throw CtlFailure.badRequest(
          'language 只能是 '
          '${VideoSubtitleLanguage.values.map((VideoSubtitleLanguage l) => l.tag).join(' / ')}',
        ));
  }

  Map<String, Object?> _glossaryJson(
    AppVideoSubtitleTarget target,
    SubtitleGlossary? glossary,
    VideoSubtitleLanguage language,
    SettingMap settings,
  ) => <String, Object?>{
    // 表的存储键（不含语言后缀）：合集 / 单集另选了专名表时是选中的那张。
    'workKey': target.work.effectiveGlossaryKey,
    'language': language.tag,
    'title': settings.mask(target.title),
    'japaneseTitle': settings.maskJson(target.work.japaneseTitle),
    'hasScrapedData': target.work.hasScrapedData,
    // 表里存的是原词，给出去要遮住；写回时还原（[_restoreMarkers]）。
    'entries': <Object?>[
      for (final SubtitleGlossaryEntry e
          in glossary?.entries ?? const <SubtitleGlossaryEntry>[])
        settings.maskJson(e.toJson()),
    ],
    if (glossary?.generatedAt != null) 'generatedAt': glossary!.generatedAt,
    if (glossary?.userEditedAt != null) 'userEditedAt': glossary!.userEditedAt,
  };

  /// 本机校验结论（与内置 S0 同一份判据）。只报告、不拦：表是用户的，写成什么样由用户定。
  static Map<String, Object?> _glossaryChecksJson(
    SubtitleGlossaryReview review,
    SettingMap settings,
  ) => <String, Object?>{
    'conflicts': review.conflicts.map(settings.mask).toList(),
    'heardNames': review.heardNames.map(settings.mask).toList(),
    'missingNames': review.missingNames.map(settings.mask).toList(),
    if (review.identityPassed != null) 'identityPassed': review.identityPassed,
  };

  /// `video subtitle-glossary <bookUid|--collection id>`：读作品专名表。
  Future<Object?> glossary(CtlCall call) async {
    final AppVideoSubtitleTarget target = await _target(call);
    final VideoSubtitleLanguage language = _language(call);
    final SettingMap settings = await SettingMap.load();
    final AppVideoSubtitleService svc = service();
    final SubtitleGlossary? stored = await svc.loadGlossary(
      target.work,
      language: language,
    );
    final SubtitleGlossaryReview review = await svc.reviewGlossary(
      target,
      stored?.entries ?? const <SubtitleGlossaryEntry>[],
      language: language,
    );
    return <String, Object?>{
      ..._glossaryJson(target, stored, language, settings),
      // 外部 AI 自己建表要的资料：与内置 S0 发给提供商的同源（联网百科页除外）。
      // 换词表的占位标记同样先盖上，写回时还原（[_restoreMarkers]）。
      'sources': settings.mask(review.sources),
      'identitySample': review.identitySample.map(settings.mask).toList(),
      if (review.frequentKatakana.isNotEmpty)
        'frequentKatakana': review.frequentKatakana.map(settings.mask).toList(),
      'checks': _glossaryChecksJson(review, settings),
    };
  }

  /// 外部 AI 照读取结果填的占位标记换回原词（与内置 S0 收回复时同一口径：表里存原词）。
  static Object? _restoreMarkers(SettingMap settings, Object? value) {
    Object? visit(Object? v) => switch (v) {
      final String text => settings.restore(text, original: true),
      final List<Object?> list => list.map(visit).toList(),
      final Map<Object?, Object?> map => <String, Object?>{
        for (final MapEntry<Object?, Object?> e in map.entries)
          '${e.key}': visit(e.value),
      },
      _ => v,
    };
    try {
      if (!settings.restoresCleanly(value)) {
        throw const FormatException('Marker merges with the text around it');
      }
      return visit(value);
    } on FormatException catch (e) {
      throw CtlFailure.badRequest('entries 里的占位标记不对：${e.message}');
    }
  }

  /// `video subtitle-glossary … --set <json>`：整表替换（改过 / 新增的条目标
  /// `userEdited`，重新生成时保留）。
  Future<Object?> setGlossary(CtlCall call) async {
    final AppVideoSubtitleTarget target = await _target(call);
    final VideoSubtitleLanguage language = _language(call);
    final Object? raw = call.body['entries'];
    if (raw is! List) {
      throw const CtlFailure.badRequest('entries 必须是条目数组');
    }
    final SettingMap settings = await SettingMap.load();
    final List<SubtitleGlossaryEntry> entries = <SubtitleGlossaryEntry>[];
    for (final Object? item in raw) {
      if (item is! Map) {
        throw const CtlFailure.badRequest('entries 的每一项必须是对象');
      }
      final SubtitleGlossaryEntry entry = SubtitleGlossaryEntry.fromJson(
        _restoreMarkers(settings, item)! as Map<String, Object?>,
      );
      if (entry.ja.isEmpty) {
        throw const CtlFailure.badRequest('条目缺正式写法 ja');
      }
      entries.add(entry);
    }
    final Set<String> seen = <String>{};
    for (final (int i, SubtitleGlossaryEntry e) in entries.indexed) {
      if (!seen.add(e.ja)) {
        // 只回交来的写法：[e] 里已经是还原出来的原词。
        throw CtlFailure.badRequest('正式写法重复：${(raw[i] as Map)['ja']}');
      }
    }
    final AppVideoSubtitleService svc = service();
    final SubtitleGlossary saved;
    try {
      saved = await svc.saveGlossary(
        target.work,
        entries,
        previous: await svc.loadGlossary(target.work, language: language),
        language: language,
      );
    } on AppVideoSubtitleStartRefused catch (refused) {
      // 这张表还有别的写方在飞，现在存会被它盖掉。
      throw refused.problem == AppVideoSubtitleStartProblem.glossaryRegenerating
          ? const CtlFailure.conflict('这张专名表正在重新生成，完成后再保存')
          : CtlFailure.conflict(
              '生成任务 ${refused.activeJob?.mirror.id} 还在生成这张专名表，'
              '等它进入校对阶段后再保存（video job <id> 看进度）',
            );
    }
    return <String, Object?>{
      ..._glossaryJson(target, saved, language, settings),
      'checks': _glossaryChecksJson(
        await svc.reviewGlossary(target, saved.entries, language: language),
        settings,
      ),
    };
  }
}

/// 校对交给外部 AI 时的那一条：等转录稿出来，定好专名，再逐集逐句读、改、写回。
AiPendingItem subtitleProofreadAiPendingItem({
  required AppVideoSubtitleTarget target,
  required String jobId,
  required VideoSubtitleLanguage language,
  required int? collectionId,
}) {
  final List<Map<String, Object?>> episodes = _transcriptEpisodes(target);
  // 只有一集时直接填好；多集的逐集换着填。
  final Map<String, Object?>? single = episodes.length == 1
      ? episodes.single
      : null;
  final Map<String, Object?> glossaryTarget = <String, Object?>{
    if (collectionId != null)
      'collectionId': collectionId
    else
      'bookUid': episodes.firstOrNull?['bookUid'],
    'language': language.tag,
  };
  final Map<String, Object?> transcript = <String, Object?>{
    VideoSubtitleTranscriptOps.bookUid.name:
        single?['bookUid'] ?? '<bookUid of one of the episodes>',
    if (episodes.any((Map<String, Object?> e) => e.containsKey('episode')))
      VideoSubtitleTranscriptOps.episode.name:
          '<episode of the same item, when it has one>',
    VideoSubtitleTranscriptOps.language.name: language.tag,
  };
  return AiPendingItem(
    feature: AiFeature.subtitleProofread.storageKey,
    question:
        'Wait for this job to finish, then proofread the transcript line by '
        'line: fix misheard words and names, keep the timing.',
    input: <String, Object?>{
      'subject': <String, Object?>{'jobId': jobId, 'title': target.title},
      'episodes': episodes,
    },
    writeBack: <Map<String, Object?>>[
      <String, Object?>{
        'op': 'video.job.get',
        'args': <String, Object?>{'id': jobId, 'wait': true},
      },
      <String, Object?>{
        'op': 'video.subtitle.glossary.get',
        'args': glossaryTarget,
      },
      <String, Object?>{
        'op': 'video.subtitle.glossary.set',
        'args': <String, Object?>{
          ...glossaryTarget,
          'glossary': '<{entries: [...]}, the full new table>',
        },
      },
      <String, Object?>{
        'op': VideoSubtitleTranscriptOps.read.id,
        'args': transcript,
      },
      <String, Object?>{
        'op': VideoSubtitleTranscriptOps.write.id,
        'args': <String, Object?>{
          ...transcript,
          VideoSubtitleTranscriptOps.revision.name: '<revision as read>',
          VideoSubtitleTranscriptOps.lines.name: '<list of {id, text, rev}>',
        },
      },
    ],
  );
}

/// 每一集怎么在字幕稿操作里点名：条目 id；一个条目有多集时另给第几集（从 1 起）。
List<Map<String, Object?>> _transcriptEpisodes(AppVideoSubtitleTarget target) {
  final Map<String, int> totals = <String, int>{};
  for (final AppVideoSubtitleEpisode e in target.episodes) {
    if (e.bookUid case final String uid) totals[uid] = (totals[uid] ?? 0) + 1;
  }
  final Map<String, int> seen = <String, int>{};
  return <Map<String, Object?>>[
    for (final AppVideoSubtitleEpisode e in target.episodes)
      if (e.bookUid case final String uid)
        <String, Object?>{
          'bookUid': uid,
          if (totals[uid]! > 1)
            'episode': seen.update(uid, (int n) => n + 1, ifAbsent: () => 1),
          'title': e.title,
        },
  ];
}
