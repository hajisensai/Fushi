import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';

import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show StreamVideoSpecUpdate, StreamVideoUrlImport, StreamVideoUrlImporter;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// URL 视频导入（YouTube 等）的操作实现（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
/// §2.2 / §8 P2）。声明（id、路径、参数、风险）在
/// `packages/fushi_cli/lib/src/ops/specs/url_import_ops.dart`（[UrlImportOps]），这里只
/// `bind` 实现、模块门与撤销。每个实现调用 UI 按钮背后的同一个方法，不另写业务逻辑：
///
/// - 导入 = 视频导入对话框粘贴 URL 的「导入」（[StreamVideoUrlImporter.importUrl]）：
///   把 URL 当作一种视频源落进视频库（像本地视频一样进库、可重开，重开时 YouTube
///   现解析），**不下载视频字节**——这不是下载中心的能力，不受
///   `StoreRestrictedCapability.downloads` 管，iOS 上对话框同样有这个入口，只认视频模块门；
///   新建条目只在能核实本次创建且仍未播放、未改动时撤销登记。复用已有条目时仅按条件还原
///   本次合并的流规格，行已删或规格之后被改过时保留用户现状。
/// - 探测 = 播放页对 YouTube 用的同一组解析：[resolveYoutubeMetadata]（导入取标题 /
///   封面）、[resolveYoutubeVideoVariants]（画质菜单）、[resolveYoutubeCaptionTracks]
///   （字幕轨选择器）。只读，什么都不落库。
///
/// CLI 侧是 `fushi_cli url probe / import`
/// （`packages/fushi_cli/lib/src/commands/url_import_commands.dart`）。
List<FushiOp> buildUrlImportOps(OpDescribeKit kit) => buildUrlImportOpsFor(
  kit: kit,
  importer: () => StreamVideoUrlImporter(
    VideoBookRepository(kit.context.appModel.database),
  ),
  gates: kit.context.gates,
);

/// YouTube 探测用到的三段解析（测试注入假件，生产走引擎的同名函数）。
class UrlImportYoutubeProbe {
  const UrlImportYoutubeProbe({
    this.metadata = resolveYoutubeMetadata,
    this.variants = _defaultVariants,
    this.captions = _defaultCaptions,
  });

  final Future<YoutubeMetadata> Function(String url) metadata;
  final Future<YoutubeVariantSet> Function(String url) variants;
  final Future<List<YoutubeCaptionTrack>> Function(String url, String lang)
  captions;

  static Future<YoutubeVariantSet> _defaultVariants(String url) =>
      resolveYoutubeVideoVariants(url);

  static Future<List<YoutubeCaptionTrack>> _defaultCaptions(
    String url,
    String lang,
  ) => resolveYoutubeCaptionTracks(url, preferLang: lang);
}

/// 操作本体：导入门面、模块门、只读闸门按回调注入，测试不必起 AppModel。
///
/// 参数（必填、http(s)、类型、未知参数）在进实现之前由 [OpArgs.parse] 按
/// [UrlImportOps] 的声明校验完，这里不再手写——参数错误的 400 先于下面的模块门 /
/// 只读门。
List<FushiOp> buildUrlImportOpsFor({
  required OpDescribeKit kit,
  required StreamVideoUrlImporter Function() importer,
  required OpGates gates,
  UrlImportYoutubeProbe youtube = const UrlImportYoutubeProbe(),
}) {
  final OpGate video = gates.module(ModuleId.video, '视频模块已在设置里关闭（video）');
  return <FushiOp>[
    UrlImportOps.probe.bind(
      availability: video,
      handler: (OpArgs args) async {
        return probeImportUrl(
          args.requiredText(UrlImportOps.probeUrl),
          youtube: youtube,
          lang:
              args.text(UrlImportOps.probeLang) ??
              JapaneseLanguage.instance.locale.languageCode,
        );
      },
    ),
    UrlImportOps.importVideo.bind(
      availability: video,
      availabilityFor: gates.writes,
      handler: (OpArgs args) async {
        final String url = args.requiredText(UrlImportOps.importUrl);
        Map<String, Object?>? creation;
        final StreamVideoUrlImport imported = await importer().importUrl(
          url,
          onCreated: (Map<String, Object?> receipt) => creation = receipt,
          subtitleUrl: args.text(UrlImportOps.importSubtitleUrl),
          referer: args.text(UrlImportOps.importReferer),
          userAgent: args.text(UrlImportOps.importUserAgent),
        );
        final StreamVideoSpecUpdate? update = imported.specUpdate;
        return <String, Object?>{
          'bookUid': imported.bookUid,
          'key': 'video:${imported.bookUid}',
          'title': imported.title,
          'url': url,
          'kind': importUrlKind(url),
          // 同一视频已在库时复用已有条目：false，撤销不删它。
          'created': imported.created,
          'creation': ?creation,
          // 复用时这次填的字幕 / 请求头并进了那一行的流规格（与原值不同才为 true）。
          'specUpdated': update != null,
          // 撤销用：并进前后的流规格（只在 specUpdated 时出现）。
          if (update != null) 'specBefore': update.before,
          if (update != null) 'specAfter': update.after,
        };
      },
      undo: opCustomUndo(
        ownedFields: const <String>{'bookUid', 'streamSpecJson'},
        affectedFields: (Map<String, Object?> payload) => <String>{
          if (payload['key'] is String) 'bookUid',
          if (payload['specBookUid'] is String) 'streamSpecJson',
        },
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                result is Map && result['created'] == true
                ? <String, Object?>{
                    'key': result['key'],
                    'creation': result['creation'],
                  }
                : result is Map && result['specUpdated'] == true
                ? <String, Object?>{
                    'specBookUid': result['bookUid'],
                    'specBefore': result['specBefore'],
                    'specAfter': result['specAfter'],
                  }
                : const <String, Object?>{'key': null},
        describe: (Map<String, Object?> p) => '${p['key'] ?? p['specBookUid']}',
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> ownedFields,
        ) async {
          final Object? key = payload['key'];
          if (key is String && key.isNotEmpty) {
            const String prefix = 'video:';
            if (!key.startsWith(prefix) || !ownedFields.contains('bookUid')) {
              return const OpUndoOutcome.superseded('无效的视频登记凭据');
            }
            final bool restored = await importer().revertCreationIfCurrent(
              key.substring(prefix.length),
              payload['creation'],
            );
            return restored
                ? const OpUndoOutcome.done()
                : OpUndoOutcome.superseded(
                    '无法确认该视频仍是本次新建且未观看、未改动的条目，请在视频库核对 $key',
                  );
          }
          final Object? specUid = payload['specBookUid'];
          if (specUid is! String || specUid.isEmpty) {
            return const OpUndoOutcome.done();
          }
          if (!ownedFields.contains('streamSpecJson') ||
              !payload.containsKey('specBefore') ||
              !payload.containsKey('specAfter')) {
            return const OpUndoOutcome.superseded('缺少流规格快照');
          }
          final bool reverted = await importer().revertSpecUpdate(specUid, (
            before: payload['specBefore'] as String?,
            after: payload['specAfter'] as String?,
          ));
          if (!reverted) {
            // 与「条目已被删掉」同一口径：交给撤销记 superseded。
            throw CtlFailure.notFound('流规格已被删除或之后又被改过：$specUid');
          }
          return const OpUndoOutcome.done();
        }),
      ),
    ),
  ];
}

/// URL 的种类：`youtube`（导入后由播放页现解析）/ `webPage`（已知网页视频站，导入后
/// 由网页播放器打开、无自动封面）/ `stream`（直链 / HLS，ffmpeg 抽封面）。与导入的封面
/// 策略同一个判据（[streamImportCoverStrategy]）。
String importUrlKind(String url) => switch (streamImportCoverStrategy(url)) {
  StreamImportCoverStrategy.youtubeThumbnail => 'youtube',
  StreamImportCoverStrategy.noAutomaticCover => 'webPage',
  StreamImportCoverStrategy.ffmpegFrame => 'stream',
};

/// 探测一个 URL：种类、导入后的条目身份；YouTube 再取标题 / 封面、可选画质、字幕轨。
/// 三段解析各自 best-effort：哪段失败记进 `errors`，其余照常返回（与播放页一致——
/// 字幕轨取不到视频照播）。
Future<Map<String, Object?>> probeImportUrl(
  String url, {
  required UrlImportYoutubeProbe youtube,
  required String lang,
}) async {
  final String kind = importUrlKind(url);
  final Map<String, Object?> out = <String, Object?>{
    'url': url,
    'kind': kind,
    'bookUid': streamVideoBookUid(url),
  };
  if (kind != 'youtube') return out;
  final Map<String, String> errors = <String, String>{};
  try {
    final YoutubeMetadata meta = await youtube.metadata(url);
    out['title'] = meta.title;
    out['thumbnail'] = meta.thumbnailUrl;
  } on Object catch (e) {
    errors['metadata'] = _shortError(e);
  }
  try {
    final YoutubeVariantSet set = await youtube.variants(url);
    out['qualities'] = <Map<String, Object?>>[
      for (int i = 0; i < set.variants.length; i++)
        <String, Object?>{
          'label': set.variants[i].label,
          'height': set.variants[i].height,
          'codec': set.variants[i].codec,
          if (i == set.defaultIndex) 'default': true,
        },
    ];
    // 没有分离流：只有 muxed ≤360p（YouTube 侧限制，播放页同样不显示画质档）。
    if (set.isEmpty) out['muxedOnly'] = true;
  } on Object catch (e) {
    errors['qualities'] = _shortError(e);
  }
  try {
    final List<YoutubeCaptionTrack> tracks = await youtube.captions(url, lang);
    out['captions'] = <Map<String, Object?>>[
      for (final YoutubeCaptionTrack t in tracks)
        <String, Object?>{
          'key': t.trackKey,
          'language': t.languageCode,
          'label': youtubeCaptionLanguageLabel(t),
          if (t.isAutoGenerated) 'auto': true,
          if (t.translateToCode != null) 'translatedTo': t.translateToCode,
        },
    ];
  } on Object catch (e) {
    errors['captions'] = _shortError(e);
  }
  if (errors.isNotEmpty) out['errors'] = errors;
  return out;
}

String _shortError(Object e) {
  final String text = '$e'.replaceAll('\n', ' ');
  return text.length > 200 ? '${text.substring(0, 200)}…' : text;
}
