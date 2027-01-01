/// 外部 AI 操作 Fushi 时，用到 AI 的那部分由谁做：决定的存储形状、唯一的解析，以及每个
/// AI 功能交给外部 AI 时走哪些操作（`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。
///
/// 调用侧（声明、入口核对、调用上下文）在 `fushi_cli` 的 `ops/op_ai_route.dart`；发请求的
/// 出口核对在 `AiChatClient`，用本文件的 [aiRequestHandedToAgent]。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_chat_wire_types.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:meta/meta.dart';

/// 「全部功能」那一项的键（不与任何 [AiFeature.storageKey] 相同）。
const String _kDefaultKey = '_default';

/// 用户记住的决定：每个功能各一份，没单独定过的跟随「全部」；两处都没有 = 每次询问。
class AiAgentRoutes {
  const AiAgentRoutes({
    this.fallback,
    this.byFeature = const <AiFeature, AiRoute>{},
  });

  factory AiAgentRoutes.fromJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const AiAgentRoutes();
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const AiAgentRoutes();
    }
    if (decoded is! Map) return const AiAgentRoutes();
    final Map<AiFeature, AiRoute> map = <AiFeature, AiRoute>{};
    decoded.forEach((Object? key, Object? value) {
      final AiFeature? feature = AiFeature.fromStorageKey(
        key is String ? key : null,
      );
      final AiRoute? route = AiRoute.fromWire(value);
      if (feature != null && route != null) map[feature] = route;
    });
    return AiAgentRoutes(
      fallback: AiRoute.fromWire(decoded[_kDefaultKey]),
      byFeature: Map<AiFeature, AiRoute>.unmodifiable(map),
    );
  }

  /// 「全部功能都这样」；null = 没决定过。
  final AiRoute? fallback;

  /// 单独定过的功能。
  final Map<AiFeature, AiRoute> byFeature;

  bool get isEmpty => fallback == null && byFeature.isEmpty;

  /// 一个都没定时是空串（偏好回到默认值）。
  String toJson() => isEmpty
      ? ''
      : jsonEncode(<String, String>{
          if (fallback != null) _kDefaultKey: fallback!.name,
          for (final AiFeature feature in AiFeature.values)
            if (byFeature[feature] case final AiRoute route)
              feature.storageKey: route.name,
        });

  /// 存储形状里的一项（「全部」或一个功能的键），撤销按项核对与放回。
  AiRoute? routeAt(String key) =>
      key == _kDefaultKey ? fallback : byFeature[AiFeature.fromStorageKey(key)];

  AiAgentRoutes withRouteAt(String key, AiRoute? route) {
    if (key == _kDefaultKey) return withFallback(route);
    final AiFeature? feature = AiFeature.fromStorageKey(key);
    return feature == null ? this : withFeature(feature, route);
  }

  /// 与 [before] 不同的项。
  List<String> changedKeys(AiAgentRoutes before) => <String>[
    for (final String key in <String>[
      _kDefaultKey,
      for (final AiFeature feature in AiFeature.values) feature.storageKey,
    ])
      if (routeAt(key) != before.routeAt(key)) key,
  ];

  /// 记住的决定：这个功能的 > 全部的 > 未决定（null）。
  AiRoute? resolve(AiFeature feature) => byFeature[feature] ?? fallback;

  /// [route] 为 null = 这个功能回到跟随「全部」。
  AiAgentRoutes withFeature(AiFeature feature, AiRoute? route) {
    final Map<AiFeature, AiRoute> next = Map<AiFeature, AiRoute>.of(byFeature);
    if (route == null) {
      next.remove(feature);
    } else {
      next[feature] = route;
    }
    return AiAgentRoutes(
      fallback: fallback,
      byFeature: Map<AiFeature, AiRoute>.unmodifiable(next),
    );
  }

  /// 只改「全部」那一项，单独定过的功能不动；null = 回到每次询问。
  AiAgentRoutes withFallback(AiRoute? route) =>
      AiAgentRoutes(fallback: route, byFeature: byFeature);
}

/// 一次改动里会长期用起 API 的部分：存下的决定变成 `api`，或某个功能因此改为跟着「全部」走
/// `api`。空 = 这次改动不会让以后多用 API。
class AiRouteApiGrant {
  factory AiRouteApiGrant.of(AiAgentRoutes before, AiAgentRoutes after) {
    const AiRoute api = AiRoute.api;
    final bool all = after.fallback == api && before.fallback != api;
    return AiRouteApiGrant._(
      all: all,
      features: <AiFeature>[
        for (final AiFeature feature in AiFeature.values)
          if ((after.byFeature[feature] == api &&
                  before.byFeature[feature] != api) ||
              // 单独定的「外部 AI 自己做」被清掉，跟上了早就是 api 的「全部」。
              (!all &&
                  after.resolve(feature) == api &&
                  before.resolve(feature) != api))
            feature,
      ],
    );
  }

  const AiRouteApiGrant._({required this.all, required this.features});

  /// 「全部功能」改成用 API。
  final bool all;

  /// 单独改成用 API 的功能（[all] 时只列另外单独定下的）。
  final List<AiFeature> features;

  bool get isEmpty => !all && features.isEmpty;
}

/// 请用户在 app 里点头的一次「以后都用 API」。
class AiRouteApiRequest {
  const AiRouteApiRequest({
    required this.origin,
    required this.grant,
    required this.stillNeeded,
  });

  final CtlCallOrigin origin;
  final AiRouteApiGrant grant;

  /// 排队等弹窗的时候，同一件事可能已经由前一个弹窗或设置页定下了：不再是新的决定就不用再问。
  final bool Function() stillNeeded;
}

/// 用户的回答。只有 [approved] 才写入。
enum AiRouteApiAnswer {
  approved,
  declined,

  /// 到时间没人回答。
  expired,

  /// 弹不出来（没有窗口）。
  unavailable,

  /// 发起方在用户回答前放弃了这次调用。
  cancelled,
}

/// 在 app 自己的界面上问用户。发起方拿不到这个入口，也没有参数可以代答。
typedef AiRouteApiConfirm =
    Future<AiRouteApiAnswer> Function(AiRouteApiRequest request);

/// 一次写入的结果；[userConfirmed]：这次弹过确认，用户点了同意。
typedef AiRouteSaved = ({
  AiAgentRoutes before,
  AiAgentRoutes after,
  bool userConfirmed,
});

/// 一个功能交给外部 AI 时怎么做。
class AiFeatureAgentPath {
  /// 用 [ops] 读输入、写结果；[note] 补充参数怎么填。
  const AiFeatureAgentPath.ops(this.ops, {this.note})
    : unavailableReason = null;

  /// 外部 AI 做不了，或读写操作还没接上。[ops] 是不经 AI 的替代做法（可空）。
  const AiFeatureAgentPath.unavailable(
    String this.unavailableReason, {
    this.ops = const <String>[],
  }) : note = null;

  final List<String> ops;
  final String? note;
  final String? unavailableReason;

  bool get isAvailable => unavailableReason == null;
}

/// 每个功能的外部 AI 路径。**不写默认分支**：新增功能必须在这里选一种。
AiFeatureAgentPath aiFeatureAgentPathOf(AiFeature feature) => switch (feature) {
  AiFeature.mangaAudio => const AiFeatureAgentPath.ops(<String>[
    'tts.manga.annotation.input',
    'tts.manga.annotation.submit',
  ]),
  AiFeature.mangaOcr => const AiFeatureAgentPath.ops(<String>[
    'library.ocr.blocks.get',
    'library.ocr.blocks.set',
    'video.subtitle.transcript.get',
    'video.subtitle.transcript.set',
  ], note: '漫画读写文字块；视频的图形字幕读写识别稿（transcriptId 在识别任务的结果里）'),
  AiFeature.subtitleProofread => const AiFeatureAgentPath.ops(<String>[
    'video.subtitle.glossary.get',
    'video.subtitle.glossary.set',
    'video.subtitle.transcript.get',
    'video.subtitle.transcript.set',
  ], note: '先出不带校对的转录稿，再逐句改'),
  AiFeature.audiobookCast => const AiFeatureAgentPath.ops(
    <String>[
      'tts.studio.cast',
      'tts.studio.cast.lines',
      'tts.studio.cast.lines.set',
    ],
    note:
        '先看角色表，再逐章读句子（all=true）；写回时带 annotation=true 和每句的 rev，角色写进 '
        'characters，读完的章写进 finishedSections',
  ),
  AiFeature.libraryOrganize => const AiFeatureAgentPath.ops(<String>[
    'library.map',
    'library.changes.apply',
  ]),
  AiFeature.collectionOrder => const AiFeatureAgentPath.ops(<String>[
    'library.collection.get',
    'library.collection.order',
  ]),
  AiFeature.mediaLinks => const AiFeatureAgentPath.ops(<String>[
    'links.candidates',
    'links.add',
    'links.accept',
    'links.reject',
  ]),
  AiFeature.videoIdentify => const AiFeatureAgentPath.ops(<String>[
    'video.work.candidates',
    'video.work.identify',
  ]),
  AiFeature.videoSearch => const AiFeatureAgentPath.ops(<String>[
    'video.subtitle.search',
    'video.subtitle.download',
  ]),
  AiFeature.acquire => const AiFeatureAgentPath.ops(<String>[
    'video.discovery.search',
    'video.discovery.resources',
    'video.discovery.acquire',
    'online.discovery.search',
    'online.discovery.acquire',
    'online.discovery.stream',
  ]),
  AiFeature.srsTemplate => const AiFeatureAgentPath.ops(<String>[
    'srs.model.layout',
    'srs.model.layout.update',
  ]),
  AiFeature.srsNoteField => const AiFeatureAgentPath.ops(<String>[
    'srs.note.get',
    'srs.notes.set-field',
  ]),
  AiFeature.dictStyle => const AiFeatureAgentPath.ops(<String>[
    'settings.get',
    'settings.set',
  ], note: '设置项 lookup.custom_css'),
  AiFeature.lapisStyle => const AiFeatureAgentPath.ops(<String>[
    'settings.run',
  ], note: '设置动作 lapis_visual_editor'),
  AiFeature.customTheme => const AiFeatureAgentPath.ops(<String>[
    'settings.item.list',
    'settings.item.add',
    'settings.item.update',
  ], note: '设置 › 外观的自定义主题条目'),
  AiFeature.galgameTextProcess => const AiFeatureAgentPath.ops(<String>[
    'game.textproc.get',
    'game.textproc.set',
  ]),
  AiFeature.musicVisualizerTheme => const AiFeatureAgentPath.ops(<String>[
    'music.lyrics.theme.get',
    'music.lyrics.theme.set',
  ]),
  AiFeature.cloudTranscription => const AiFeatureAgentPath.unavailable(
    '外部 AI 处理不了音频；可以改用本机识别',
    ops: <String>[
      'video.player.subtitle.transcribe',
      'library.audiobook.transcribe',
    ],
  ),
  AiFeature.agent => const AiFeatureAgentPath.unavailable(
    '外部 AI 自己就是助手，直接调用要用的操作即可；用户明说要内置助手时选 api',
  ),
};

/// 选 API 时会把什么发给提供商。
String aiFeatureSends(AiFeature feature) => switch (feature) {
  AiFeature.galgameTextProcess => '要处理的游戏文本样例和你的描述',
  AiFeature.dictStyle => '样式描述和当前词典样式',
  AiFeature.lapisStyle => '样式描述和当前卡片样式',
  AiFeature.srsTemplate => '模板描述、字段名和当前布局',
  AiFeature.srsNoteField => '这张笔记的字段内容',
  AiFeature.videoIdentify => '文件名、目录名和候选作品',
  AiFeature.videoSearch => '作品名和候选字幕的文件名',
  AiFeature.customTheme => '主题描述',
  AiFeature.acquire => '你的要求和搜到的候选',
  AiFeature.mangaOcr => '页图和本机识别出的文字',
  AiFeature.audiobookCast => '有声书的句子',
  AiFeature.mangaAudio => '页图和 OCR 文字',
  AiFeature.collectionOrder => '合集里各部的标题和简介',
  AiFeature.libraryOrganize => '库里作品的标题和目录',
  AiFeature.subtitleProofread => '识别出的字幕文本和作品信息',
  AiFeature.cloudTranscription => '音频',
  AiFeature.mediaLinks => '库里作品的标题和候选',
  AiFeature.musicVisualizerTheme => '歌名和歌词',
  AiFeature.agent => '你说的话和操作结果',
};

/// [OpAiRouteHost] 的唯一实现：宿主（app 偏好 / 服务端的库）只给读写口。
///
/// 操作这一侧写决定只有 [save] 一个口（设置页由用户亲手点，直接写偏好）：「用 API」要长期
/// 存下来的，都在那里等用户点头。
class AiAgentRouteHost implements OpAiRouteHost {
  const AiAgentRouteHost({
    required this.read,
    required Future<void> Function(AiAgentRoutes routes) write,
    required this.confirmApi,
    required this.providerOf,
    required this.isAiEnabled,
    required this.ops,
    this.pathOf = aiFeatureAgentPathOf,
    this.onChoice,
  }) : _write = write;

  final AiAgentRoutes Function() read;
  final Future<void> Function(AiAgentRoutes routes) _write;

  /// 不是用户亲手点的改动要长期用 API 时先问用户。null = 这个宿主没有用户能点的界面
  /// （无头服务端），照命令行给的写。
  final AiRouteApiConfirm? confirmApi;

  /// 当前指派给 [AiFeature] 的提供商。
  final AiProviderConfig? Function(AiFeature feature) providerOf;
  final bool Function() isAiEnabled;

  /// 这个宿主操作目录里全部操作的 id（现取：建目录要用到本宿主）。
  final Set<String> Function() ops;

  /// 这个宿主上每个功能交给外部 AI 时走哪些操作：服务端没有 app 的那些操作，给自己的一张。
  final AiFeatureAgentPath Function(AiFeature feature) pathOf;

  /// 每次选择记进操作记录：[saved] 是存下的决定（只管这一次时前后相同）。
  final Future<void> Function(AiRouteChoice choice, AiRouteSaved saved)?
  onChoice;

  /// 改存下的决定。[change] 从现状算出新的（null = 放弃，返回 null）；等用户回答期间别处可能
  /// 改过，所以点头之后按那时的现状重算一遍再写，读、算、写之间不让出。
  ///
  /// [origin]：谁要改的，缺省看当前调用（[AiCallContext.caller]）。不是用户亲手点的、又会长期
  /// 用 API 的，用户没同意就抛 [kAiRouteNotConfirmedCode]，什么都不写。
  Future<AiRouteSaved?> save(
    AiAgentRoutes? Function(AiAgentRoutes now) change, {
    CtlCallOrigin? origin,
  }) async {
    final CtlCallOrigin from = origin ?? AiCallContext.caller;
    final AiRouteApiConfirm? confirm = confirmApi;
    AiRouteApiGrant? pending() {
      final AiAgentRoutes now = read();
      final AiAgentRoutes? next = change(now);
      if (next == null) return null;
      final AiRouteApiGrant grant = AiRouteApiGrant.of(now, next);
      return grant.isEmpty ? null : grant;
    }

    bool confirmed = false;
    if (confirm != null && from != CtlCallOrigin.app) {
      if (pending() case final AiRouteApiGrant grant) {
        final AiRouteApiAnswer answer = await confirm(
          AiRouteApiRequest(
            origin: from,
            grant: grant,
            stillNeeded: () => pending() != null,
          ),
        );
        if (answer != AiRouteApiAnswer.approved) throw _notConfirmed(answer);
        confirmed = true;
      }
    }
    final AiAgentRoutes before = read();
    final AiAgentRoutes? after = change(before);
    if (after == null) return null;
    if (after.toJson() != before.toJson()) await _write(after);
    return (
      before: before,
      after: after,
      // 轮到时别处已经定下、没真弹出来的不算。
      userConfirmed: confirmed && !AiRouteApiGrant.of(before, after).isEmpty,
    );
  }

  static CtlFailure _notConfirmed(AiRouteApiAnswer answer) => CtlFailure(
    422,
    kAiRouteNotConfirmedCode,
    '${switch (answer) {
      AiRouteApiAnswer.expired => '没有人在 Fushi 里回答「以后都用 API」的确认',
      AiRouteApiAnswer.unavailable => 'Fushi 现在弹不出「以后都用 API」的确认',
      AiRouteApiAnswer.cancelled => '这次调用在用户确认「以后都用 API」之前取消了',
      AiRouteApiAnswer.declined || AiRouteApiAnswer.approved => '用户在 Fushi 里没有同意「以后都用 API」',
    }}。没有记住，也没有执行。先问用户，不要自己换个范围重试',
    <String, Object?>{'reason': answer.name},
  );

  static AiFeature _featureOf(String key) =>
      AiFeature.fromStorageKey(key) ??
      (throw ArgumentError.value(key, 'feature', '不是 AiFeature 的键'));

  @override
  bool hasOp(String op) => ops().contains(op);

  @override
  bool get aiEnabled => isAiEnabled();

  @override
  AiRoute? resolve(String feature) => read().resolve(_featureOf(feature));

  @override
  void settleFailed(Object error, StackTrace stack) =>
      engineLog.log('AiRoute.settle', error, stack);

  @override
  AiFeatureRouteInfo describe(String feature) {
    final AiFeature value = _featureOf(feature);
    final AiFeatureAgentPath path = pathOf(value);
    return AiFeatureRouteInfo(
      sends: aiFeatureSends(value),
      provider: providerOf(value)?.name,
      agentPath: path.ops,
      agentNote: path.note,
      unavailableReason: path.unavailableReason,
    );
  }

  @override
  Future<void> remember(AiRouteChoice choice) async {
    final AiRouteSaved? saved = await save(
      (AiAgentRoutes now) => switch (choice.scope) {
        AiRouteScope.once => now,
        AiRouteScope.feature => choice.features.fold<AiAgentRoutes>(
          now,
          (AiAgentRoutes routes, String feature) =>
              routes.withFeature(_featureOf(feature), choice.route),
        ),
        AiRouteScope.all => now.withFallback(choice.route),
      },
      origin: choice.origin,
    );
    await onChoice?.call(choice, saved!);
  }
}

/// 外部 AI 自己做时，流程走到「问 AI」那一步用的占位提供商：没配任何提供商也走得到，
/// 从而把要问的内容交出来。它发不出请求（[aiRequestHandedToAgent] 先拦下）。
final AiProviderConfig kExternalAiPlaceholderProvider = AiProviderConfig(
  id: '_external_ai',
  presetId: '_external_ai',
  name: '外部 AI',
  baseUrl: Uri.parse('https://external-ai.invalid'),
  apiKey: 'unused',
  model: 'external',
  acceptsImages: true,
);

/// 当前这次调用里，[feature] 交给了外部 AI 自己做。
bool aiFeatureHandedToAgent(AiFeature feature) =>
    AiCallContext.permissionFor(feature.storageKey) == AiPermission.agent;

/// 失败码：这一问交给了外部 AI（已记进 `aiPending`），没有发请求。流程照「AI 没给答案」
/// 走规则结果；不是提供商的故障，批量里后面的项继续。
const String kAiHandedToAgentCode = 'ai_route_agent';

/// 正在问的是哪一项、答案写回哪里。批量流程逐项问 AI 时用 [run] 包住那一问，交给外部 AI
/// 时随 `aiPending` 给出；不包也有问题与输入，只是写回操作只列功能的 [AiFeatureAgentPath]。
class AiAskTarget {
  const AiAskTarget({
    required this.subject,
    required this.writeBack,
    this.note,
    this.keys = const <String>{},
    this.answeredBy,
  });

  static final Object _zoneKey = Object();
  static AiAskTarget? get current => switch (Zone.current[_zoneKey]) {
    final AiAskTarget target => target,
    _ => null,
  };

  /// 目标的 id 与名字（与写回操作的参数同名）。
  final Map<String, Object?> subject;

  /// `{op, args}`；args 里要判断的写成 `<...>`。操作 id 与参数名按真实的操作声明核对
  /// （`fushi/test/ops/ai_write_back_contract_test.dart`），新的构造点要在那里登记。
  final List<Map<String, Object?>> writeBack;

  /// 照 [writeBack] 做时要注意的事；宿主没有那些操作时一起去掉。
  final String? note;

  /// 这一问问的是哪几项，以及哪次写回答掉了哪几项（[AiPendingItem.keys] /
  /// [AiPendingItem.answeredBy]）。
  final Set<String> keys;
  final AiAnsweredBy? answeredBy;

  T run<T>(T Function() body) =>
      runZoned<T>(body, zoneValues: <Object, Object?>{_zoneKey: this});
}

/// `video.work.identify` 真正认定了的那部作品；`wait=false` 只是排进队里，还没生效，不算。
Iterable<String> aiVideoIdentityAnswered(AiWriteBack write) =>
    write.op == 'video.work.identify' && write.result['queued'] != true
    ? <String>['${write.args['id']}']
    : const <String>[];

/// 视频作品识别的 [AiAskTarget]：[workId] 是 `video.work.*` 认的作品 id。整源刮削与库管家
/// 共用这一份写法。
AiAskTarget aiVideoIdentityAskTarget({
  required String workId,
  required String title,
}) => AiAskTarget(
  subject: <String, Object?>{'id': workId, 'title': title},
  keys: <String>{workId},
  answeredBy: aiVideoIdentityAnswered,
  writeBack: <Map<String, Object?>>[
    <String, Object?>{
      'op': 'video.work.candidates',
      'args': <String, Object?>{'id': workId, 'q': '<search title>'},
    },
    <String, Object?>{
      'op': 'video.work.identify',
      'args': <String, Object?>{
        'id': workId,
        'provider': '<provider>',
        'externalId': '<external id>',
      },
    },
  ],
);

/// 守卫测试用：外部 AI 发起的调用每走到一次「要问 AI」就告诉它，不论结论如何。
/// `ai_route_end_to_end_test.dart` 据此把操作实际用到的功能与它声明的逐一比对。
@visibleForTesting
void Function(AiCallContext context, AiFeature? feature)?
debugOnExternalAiRequest;

/// 发请求之前的核对。返回 = 可以发；交给外部 AI 的记进待判断清单并返回 true
/// （调用方据此抛 [kAiHandedToAgentCode]）；没获许可抛 [AiRouteUndeclaredException]，它同时
/// 记在调用上下文里，由路由入口重新抛出（[AiCallContext.refuseUndeclared]）。
bool aiRequestHandedToAgent(AiFeature? feature, List<AiChatMessage> messages) {
  final AiCallContext? context = AiCallContext.current;
  if (context == null || !context.origin.isExternalAi) return false;
  debugOnExternalAiRequest?.call(context, feature);
  if (feature == null) return _refuse(context, null);
  switch (context.permissionOf(feature.storageKey)) {
    case AiPermission.unrestricted:
    case AiPermission.api:
      return false;
    case AiPermission.undecided:
      return _refuse(context, feature.storageKey);
    case AiPermission.agent:
      context.handOver(_pendingOf(feature, messages));
      return true;
  }
}

Never _refuse(AiCallContext context, String? feature) {
  // 路由已经返回之后才走到这里的（任务在后台跑）没有入口可以重新抛出：一律先记日志。
  engineLog.log(
    'AiRoute.undeclared',
    AiRouteUndeclaredException(feature, context.op),
    StackTrace.current,
  );
  context.refuseUndeclared(feature);
}

AiPendingItem _pendingOf(AiFeature feature, List<AiChatMessage> messages) {
  final AiAskTarget? target = AiAskTarget.current;
  return AiPendingItem(
    feature: feature.storageKey,
    question: <String>[
      for (final AiChatMessage m in messages)
        if (m.role == 'system') m.content,
    ].join('\n\n'),
    input: <String, Object?>{
      if (target != null) 'subject': target.subject,
      'data': <Object?>[
        for (final AiChatMessage m in messages)
          if (m.role != 'system') _jsonOrText(m.content),
      ],
      if (messages.any((AiChatMessage m) => m.images.isNotEmpty))
        'omittedImages': messages.fold<int>(
          0,
          (int n, AiChatMessage m) => n + m.images.length,
        ),
    },
    // 没有目标的只列功能的操作，由 [AiCallContext.handOver] 按宿主填。
    writeBack: target?.writeBack ?? const <Map<String, Object?>>[],
    note: target?.note,
    keys: target?.keys ?? const <String>{},
    answeredBy: target?.answeredBy,
  );
}

/// 提示词里多数输入本身就是 JSON：解开交出去，不让外部 AI 再解一层转义。
Object? _jsonOrText(String content) {
  final String text = content.trim();
  if (!text.startsWith('{') && !text.startsWith('[')) return content;
  try {
    return jsonDecode(text);
  } on FormatException {
    return content;
  }
}
