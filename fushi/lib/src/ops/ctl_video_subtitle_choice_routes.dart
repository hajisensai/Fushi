import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/subtitle/library_subtitle_fill.dart'
    show subtitleFileLanguage;
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show normalizeSubtitleLanguageCode;
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoPathFileExists;
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show listSidecarSubtitles;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show SubtitleTrackEmbedded, SubtitleTrackRef;
import 'package:path/path.dart' as p;

import 'package:fushi/src/ai/mcp/subtitle_choice_confirm.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_check_report.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 用户对配字幕的固定选项、在 app 里问用户、核对字幕（声明见 [VideoSubtitleChoiceOps]）。
List<FushiOp> buildVideoSubtitleChoiceOps(OpContext context) =>
    buildVideoSubtitleChoiceOpsFor(
      database: () => context.appModel.database,
      prefs: () => context.preferences,
      gates: context.gates,
      confirm: (SubtitleChoiceQuestion question, CtlCallOrigin origin) =>
          confirmSubtitleChoice(context, question, origin),
    );

typedef SubtitleChoiceConfirm =
    Future<SubtitleChoiceAnswer> Function(
      SubtitleChoiceQuestion question,
      CtlCallOrigin origin,
    );

/// 还不能识别这几集时拒绝，并说清下一步；都可以就什么都不做。只管外部 AI 与命令行，界面上
/// 的按钮不经这里。
void requireSubtitleRecognizeAllowed(
  Iterable<String> bookUids, {
  required String? language,
  required SubtitleMissingChoice? remembered,
  SubtitleSearchLedger? ledger,
}) {
  final List<String> unsearched = <String>[], unanswered = <String>[];
  for (final String uid in bookUids) {
    switch ((ledger ?? subtitleSearchLedger).recognizeBlock(
      uid,
      language,
      remembered: remembered,
    )) {
      case SubtitleRecognizeBlock.notSearched:
        unsearched.add(uid);
      case SubtitleRecognizeBlock.needsAnswer:
        unanswered.add(uid);
      case null:
    }
  }
  if (unsearched.isNotEmpty) {
    throw CtlFailure(
      409,
      kSubtitleSearchRequiredCode,
      '还没搜过现成的字幕，不能直接识别：先 video sub-fill 或 video sub-search，都没有合适的再识别',
      <String, Object?>{'bookUids': unsearched},
    );
  }
  if (unanswered.isNotEmpty) {
    throw CtlFailure(
      409,
      kSubtitleChoiceRequiredCode,
      '要不要识别由用户在 Fushi 窗口里选：先 video sub-ask missing <bookUid>',
      <String, Object?>{'bookUids': unanswered},
    );
  }
}

List<FushiOp> buildVideoSubtitleChoiceOpsFor({
  required FushiDatabase Function() database,
  required PreferencesRepository Function() prefs,
  required OpGates gates,
  required SubtitleChoiceConfirm confirm,
  SubtitleSearchLedger? ledger,
  SubtitleCheckRunner check = checkVideoSubtitle,
}) {
  final SubtitleSearchLedger searches = ledger ?? subtitleSearchLedger;
  final OpGate video = gates.module(ModuleId.video, '视频模块已在设置里关闭（video）');
  SubtitleUserChoices choices() => SubtitleUserChoices.read(prefs());

  Future<SubtitleChoiceQuestion> questionOf(OpArgs args) async {
    if (args.requiredText(VideoSubtitleChoiceOps.question) ==
        VideoSubtitleChoiceOps.formatQuestion) {
      return const SubtitleFormatQuestion();
    }
    final List<String> uids = args
        .strings(VideoSubtitleChoiceOps.bookUids)
        .toSet()
        .toList();
    if (uids.isEmpty) {
      throw const CtlFailure.badRequest('question=missing 要给 bookUids');
    }
    final CtlLibraryLookup lookup = CtlLibraryLookup(database());
    final List<SubtitleMissingItem> items = <SubtitleMissingItem>[];
    final List<String> unsearched = <String>[];
    for (final String uid in uids) {
      if (await lookup.hides(LibraryCtlKey(LibraryCtlStore.video, uid))) {
        throw CtlFailure.notFound('视频不存在：$uid');
      }
      final SubtitleSearchFinding? finding = searches.finding(uid, null);
      if (finding == null) {
        unsearched.add(uid);
        continue;
      }
      items.add((
        bookUid: uid,
        title: (await lookup.video(uid))?.title ?? uid,
        finding: finding,
      ));
    }
    if (unsearched.isNotEmpty) {
      throw CtlFailure(
        409,
        kSubtitleSearchRequiredCode,
        '这几个视频还没搜过现成的字幕，先 video sub-fill 或 video sub-search',
        <String, Object?>{'bookUids': unsearched},
      );
    }
    return SubtitleMissingQuestion(items);
  }

  return <FushiOp>[
    VideoSubtitleChoiceOps.read.bind(
      availability: video,
      handler: (OpArgs args) async => choices().toJson(),
    ),
    VideoSubtitleChoiceOps.ask.bind(
      availability: video,
      handler: (OpArgs args) async {
        final SubtitleChoiceQuestion question = await questionOf(args);
        final String? fixed = question.fixedAnswer(choices());
        if (fixed != null) {
          return <String, Object?>{'choice': fixed, 'permanent': true};
        }
        final SubtitleChoiceAnswer answer = await confirm(
          question,
          args.origin,
        );
        final String? choice = answer.choice;
        if (choice == null) {
          throw CtlFailure(
            409,
            kSubtitleChoiceNotAnsweredCode,
            '用户没有选（${answer.outcome.name}）：不要自己决定，先停下来',
          );
        }
        if (question is SubtitleMissingQuestion) {
          searches.recordAnswer(
            question.items.map((SubtitleMissingItem i) => i.bookUid),
            SubtitleMissingChoice.fromWire(choice)!,
          );
        }
        if (answer.always) {
          args.undoReceipt?.data.addAll(<String, Object?>{
            'pref': question.pref.name,
            'before': prefs().get(question.pref),
            'after': choice,
          });
          await prefs().set(question.pref, choice);
        }
        return <String, Object?>{'choice': choice, 'permanent': answer.always};
      },
      undo: opCustomUndo(
        ownedFields: const <String>{'choice'},
        affectedFields: opUndoFieldsWhen(
          (Map<String, Object?> payload) => payload['pref'] != null,
          const <String>{'choice'},
        ),
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{...?call.undoReceipt?.data},
        describe: (Map<String, Object?> payload) => '${payload['pref']}',
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> fields,
        ) async {
          final PrefKey<String>? pref = <PrefKey<String>>[
            kSubtitleFormatChoicePref,
            kSubtitleMissingChoicePref,
          ].where((PrefKey<String> k) => k.name == payload['pref']).firstOrNull;
          if (pref == null || prefs().get(pref) != payload['after']) {
            return const OpUndoOutcome.superseded('这个选项之后又改过，没有动它');
          }
          await prefs().set(pref, '${payload['before'] ?? ''}');
          return const OpUndoOutcome.done();
        }),
      ),
    ),
    VideoSubtitleChoiceOps.skipSearch.bind(
      availability: video,
      handler: (OpArgs args) async {
        final CtlLibraryLookup lookup = CtlLibraryLookup(database());
        final List<String> uids = args
            .strings(VideoSubtitleChoiceOps.skipBookUids)
            .toSet()
            .toList();
        if (uids.isEmpty) throw const CtlFailure.badRequest('bookUids 缺失');
        for (final String uid in uids) {
          // 正在放的视频可能不在库里（远端 / 流），只挡上锁的。
          if (await lookup.hides(LibraryCtlKey(LibraryCtlStore.video, uid))) {
            throw CtlFailure.notFound('视频不存在：$uid');
          }
        }
        args.undoReceipt?.data['added'] = <String>[
          for (final String uid in uids)
            if (!searches.skipsSearch(uid)) uid,
        ];
        searches.skipSearch(uids);
        return <String, Object?>{'count': uids.length, 'bookUids': uids};
      },
      undo: opCustomUndo(
        ownedFields: const <String>{'skipSearch'},
        affectedFields: opUndoFieldsWhen(
          (Map<String, Object?> payload) =>
              _strings(payload['added']).isNotEmpty,
          const <String>{'skipSearch'},
        ),
        payloadOf:
            (CtlCall call, Map<String, Object?> before, Object? result) =>
                <String, Object?>{...?call.undoReceipt?.data},
        describe: (Map<String, Object?> payload) =>
            _strings(payload['added']).join(', '),
        restore: ConditionalRestore((
          Map<String, Object?> payload,
          Set<String> fields,
        ) async {
          searches.undoSkipSearch(_strings(payload['added']));
          return const OpUndoOutcome.done();
        }),
      ),
    ),
    VideoSubtitleChoiceOps.check.bind(
      availability: video,
      handler: (OpArgs args) async {
        final String? uid = args.text(VideoSubtitleChoiceOps.bookUid);
        final int? collectionId = args.integer(
          VideoSubtitleChoiceOps.collectionId,
        );
        if ((uid == null) == (collectionId == null)) {
          throw const CtlFailure.badRequest('bookUid 与 collectionId 必须且只能给一个');
        }
        final List<VideoBookRow> rows = uid != null
            ? <VideoBookRow>[
                await CtlLibraryLookup(database()).video(uid) ??
                    (throw CtlFailure.notFound('视频不存在：$uid')),
              ]
            : await _collectionVideos(database(), collectionId!);
        final List<Map<String, Object?>> videos = <Map<String, Object?>>[
          for (final VideoBookRow row in rows)
            <String, Object?>{
              'bookUid': row.bookUid,
              'title': row.title,
              ...await _checkRow(
                row,
                language: args.text(VideoSubtitleChoiceOps.language),
                withAudio: uid != null,
                check: check,
              ),
            },
        ];
        return <String, Object?>{
          'total': videos.length,
          'withSubtitle': videos
              .where(
                (Map<String, Object?> v) =>
                    v['status'] == 'ok' || v['status'] == 'embedded',
              )
              .length,
          'videos': videos,
        };
      },
    ),
  ];
}

List<String> _strings(Object? raw) => <String>[
  if (raw is List)
    for (final Object? v in raw) '$v',
];

Future<List<VideoBookRow>> _collectionVideos(FushiDatabase db, int id) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  if (visibility.hidesCollection(id) ||
      await db.getMediaCollectionById(id) == null) {
    throw CtlFailure.notFound('没有这个合集：$id');
  }
  return <VideoBookRow>[
    for (final MediaCollectionItemRow item in await db.getCollectionItems(id))
      if (item.mediaType == 'video' && !visibility.hidesVideo(item.entryKey))
        if (await db.getVideoBookByBookUid(item.entryKey)
            case final VideoBookRow row)
          row,
  ];
}

Future<Map<String, Object?>> _checkRow(
  VideoBookRow row, {
  required String? language,
  required bool withAudio,
  required SubtitleCheckRunner check,
}) async {
  final String videoPath = rootRegistry.localPathOrEmpty(row.videoPath);
  if (videoPath.isEmpty || !await videoPathFileExists(videoPath)) {
    return const <String, Object?>{'status': 'unavailable'};
  }
  final String? file = await _subtitleFileOf(row, videoPath, language);
  if (file == null) {
    return <String, Object?>{
      'status': language == null && _isEmbedded(row) ? 'embedded' : 'missing',
    };
  }
  return check(
    bookUid: row.bookUid,
    videoPath: videoPath,
    subtitlePath: file,
    withAudio: withAudio,
  );
}

bool _isEmbedded(VideoBookRow row) => switch (row.subtitleSource) {
  StoredSubtitleNonPath(:final SubtitleTrackRef ref) =>
    ref is SubtitleTrackEmbedded,
  _ => false,
};

/// 选着的外挂字幕优先，其次视频旁边的；限定了语言就只认那种语言。
Future<String?> _subtitleFileOf(
  VideoBookRow row,
  String videoPath,
  String? language,
) async {
  final String? wanted = normalizeSubtitleLanguageCode(language);
  final String? selected = localSubtitleFileOf(row.subtitleSource);
  final bool embedded = _isEmbedded(row);
  final Directory dir = File(videoPath).parent;
  final List<String> names = <String>[];
  try {
    await for (final FileSystemEntity e in dir.list()) {
      if (e is File) names.add(p.basename(e.path));
    }
  } on FileSystemException {
    // 目录列不出来：只看选着的那份。
  }
  for (final String path in <String>[
    if (selected != null && await File(selected).exists()) selected,
    if (!embedded || wanted != null)
      for (final String name in listSidecarSubtitles(
        p.basenameWithoutExtension(videoPath),
        names,
      ))
        p.join(dir.path, name),
  ]) {
    if (wanted == null ||
        await subtitleFileLanguage(path, videoPath: videoPath) == wanted) {
      return path;
    }
  }
  return null;
}
