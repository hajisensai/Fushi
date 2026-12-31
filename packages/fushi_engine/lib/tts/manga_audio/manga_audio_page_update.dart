/// 漫画卷就地换页表时，把按页号做的有声产物一起换过去（BUG-6339）：落盘、崩溃续做、与
/// 标注 / 生成互斥。怎么换是纯函数，在 `manga_audio_page_relocation.dart`。
///
/// 页表（书目录里的 `manga.json`）与有声产物（演出稿、两份账本、成品清单、几百个音频文件
/// 名、库里的 cue）不在一处，换不出一个原子操作来。所以先写一份日志，再照着它做：
///
/// 1. **换目录之前**写下日志（[_State.planned]：旧页 → 新页、两版 OCR 签名、内容变了的页的
///    原样），并在备好的新目录里放一个带更新 id 的标记文件。之后进程死在哪里都分得清：现在
///    的书目录带着这个标记 = 目录换成了，接着做；不带 = 没换成，日志作废，产物没动过。目录
///    落位可能退回逐文件拷贝，拷到一半的目录、等着还原的旧目录都不算数——先等导入残留的
///    清扫把它收拾好（[EpubImporter.ensureImportResidueSwept]），还没好就留着日志不下结论。
/// 2. **换目录之后**按旧产物算出新产物，全部先写进日志目录，日志记明这一轮做出了哪几份
///    （[_State.prepared]，[_Journal.outputs] / [_Journal.files]）；再拷走要留住的声音，挪
///    音频（先全部挪到一边 [_State.parked]，再落到新名——插一页会让后面整串互相占着对方的
///    旧名）；最后换清单、演出稿、账本与库里的登记。每一步重放一遍结果都一样。
/// 3. 做完删日志。日志还在的卷一律当成忙着（[isBlocked]），标注、生成、播放都不碰它；
///    启动时 [settleAll]、播放前 [settle]、下一次更新前都会接着做完。
///
/// 只改文字框里的字（`library.ocr.blocks.set`）时目录不换、页号不动，变的只有按内容算的
/// OCR 签名；[beginInPlace] 写同一种日志，写没写成看书目录里的 `manga.json` 是不是已经是新
/// 签名，其余步骤完全一样。
///
/// 外部导入的清单不在这份日志里：它在用户自己的目录里，可能在一块没接上、或者只读的盘上，
/// 不能让它拖住演出稿与 app 自己的成品。它单独记一份「欠着哪几次换页」（[_ExternalDebt]），
/// 补得上就补，补不上（读不到、写不进、断在中途）就继续欠着，只有播放这份清单要等它
/// （[owesExternal]）。用户目录里的文件只新增、不改名也不删：清单原子换掉的那一刻才生效。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_audio/fushi_audio_core.dart'
    show AudioCue, AudiobookRepository;
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_relocation.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_registration.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';

/// 这一卷正忙着，换页表要等。来源扫描据此把这一卷留到下一轮，不算失败。
class MangaAudioVolumeBusyException implements Exception {
  const MangaAudioVolumeBusyException(this.bookKey, this.reason);

  final String bookKey;

  /// 宿主给的短码（[MangaAudioVolumeGate.busyReason]）或 [kMangaAudioPagesUpdating]。
  final String reason;

  @override
  String toString() => 'MangaAudioVolumeBusyException($bookKey, $reason)';
}

/// 忙在「正在把有声内容对到新页号」上。
const String kMangaAudioPagesUpdating = 'manga_pages_updating';

/// 日志走到哪一步。
enum _State {
  /// 日志写下了，书目录换没换看标记。
  planned,

  /// 新产物都已写进日志目录，音频还没（全部）挪开。
  prepared,

  /// 音频全挪到一边了，还没（全部）落到新名。
  parked,
}

/// 按页号记的一份文件（清单以外的）；枚举名就是日志目录里新内容的文件名。
enum _Output { script, annotate, voicing }

/// 一份成品里要动的音频（见 [MangaManifestRelocation]）。
class _Files {
  const _Files({
    required this.renames,
    required this.retiring,
    required this.restoring,
  });

  final List<MangaAudioFileMove> renames;
  final List<MangaAudioFileMove> retiring;
  final List<MangaAudioFileMove> restoring;

  Map<String, Object?> toJson() => <String, Object?>{
    'rename': _encode(renames),
    'retire': _encode(retiring),
    'restore': _encode(restoring),
  };

  static List<Object?> _encode(List<MangaAudioFileMove> moves) => <Object?>[
    for (final MangaAudioFileMove m in moves) <String>[m.from, m.to],
  ];

  static _Files fromJson(Object? raw) {
    List<MangaAudioFileMove> moves(Object? list) => <MangaAudioFileMove>[
      for (final Object? m in list! as List<Object?>)
        if (m case [final String from, final String to])
          (from: checkedMangaAudioFile(from), to: checkedMangaAudioFile(to)),
    ];
    if (raw case {
      'rename': final Object rename,
      'retire': final Object retire,
      'restore': final Object restore,
    }) {
      return _Files(
        renames: moves(rename),
        retiring: moves(retire),
        restoring: moves(restore),
      );
    }
    throw const FormatException('not a manga audio file plan');
  }
}

class _Journal {
  const _Journal({
    required this.bookKey,
    required this.state,
    required this.change,
    this.outputs = const <_Output>{},
    this.files = const <MangaAudioProduct, _Files>{},
    this.registered,
    this.positionMs = 0,
    this.restored = const <String, int>{},
    this.inPlace = false,
  });

  final String bookKey;
  final _State state;

  /// 书目录原地改（[MangaAudioPageUpdates.beginInPlace]）：[_State.planned] 时按 `manga.json`
  /// 的签名而不是标记文件判断改没改成；之后的步骤用不到它。
  final bool inPlace;
  final MangaAudioPageChange change;

  /// 这一轮算出了哪几份新内容：换上去的只有它们（和 [files] 里的清单、退下来的那一份）。
  final Set<_Output> outputs;

  /// app 自己的成品里要动的音频；有条目 = 这一轮算出了那份成品的新清单。
  final Map<MangaAudioProduct, _Files> files;

  /// 库里登记着的是哪一份；null = 没登记、登记的是外部清单、或登记的那份这次没换。
  final MangaAudioProduct? registered;

  /// 换完以后的续听位置（算好存下：重放时旧 cue 已经不在了，不能再算）。
  final int positionMs;

  /// 这一轮放回去的页（[MangaScriptRelocation.restored]）。
  final Map<String, int> restored;

  _Journal parked() => _Journal(
    bookKey: bookKey,
    state: _State.parked,
    change: change,
    outputs: outputs,
    files: files,
    registered: registered,
    positionMs: positionMs,
    restored: restored,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 2,
    'book': bookKey,
    'state': state.name,
    'change': change.toJson(),
    'outputs': <String>[for (final _Output o in outputs) o.name],
    'files': <String, Object?>{
      for (final MapEntry<MangaAudioProduct, _Files> e in files.entries)
        e.key.name: e.value.toJson(),
    },
    if (registered != null) 'registered': registered!.name,
    'position': positionMs,
    'restored': restored,
    if (inPlace) 'inPlace': true,
  };

  static _Journal fromJson(Object? raw) {
    if (raw case {
      'book': final String book,
      'state': final String state,
      'change': final Object change,
      'outputs': final List<Object?> outputs,
      'files': final Map<Object?, Object?> files,
      'position': final int position,
      'restored': final Map<Object?, Object?> restored,
    }) {
      final Object? registered = raw['registered'];
      return _Journal(
        bookKey: book,
        state: _State.values.byName(state),
        change: MangaAudioPageChange.fromJson(change),
        outputs: <_Output>{
          for (final Object? o in outputs) _Output.values.byName('$o'),
        },
        files: <MangaAudioProduct, _Files>{
          for (final MapEntry<Object?, Object?> e in files.entries)
            MangaAudioProduct.values.byName('${e.key}'): _Files.fromJson(
              e.value,
            ),
        },
        registered: registered is String
            ? MangaAudioProduct.values.byName(registered)
            : null,
        positionMs: position,
        restored: _pageMap(restored),
        inPlace: raw['inPlace'] == true,
      );
    }
    throw const FormatException('not a manga audio page journal');
  }
}

Map<String, int> _pageMap(Map<Object?, Object?> raw) => <String, int>{
  for (final MapEntry<Object?, Object?> e in raw.entries)
    '${e.key}': e.value! as int,
};

/// 外部清单欠着的一次换页，连同那次放回去的页（[MangaScriptRelocation.restored]）。
typedef _OwedChange = ({
  MangaAudioPageChange change,
  Map<String, int> restored,
});

/// 外部清单正在补的一次换页。[id] 是哪一次；[positionMs] 是补完的续听位置——清单已经换了
/// （它自己带着那次换页的 id）、库里还没跟上时断电，重放时旧 cue 已经对不上清单，只能从这里
/// 取（那时登记的不是它就为 null，见 [MangaAudioPageUpdates.settleForImport]）；[created] 是这一次往用户目录里新增的文件名：清单没换成就全是没人用的，重来之前先删掉。
typedef _ExternalStep = ({String id, int? positionMs, List<String> created});

/// 一组句子的指纹：在哪一页哪几块、说什么、多长、用哪个文件。
@visibleForTesting
String mangaExternalContentOf(List<AudioCue> cues, List<String> files) => sha1
    .convert(
      utf8.encode(
        jsonEncode(<Object?>[
          for (final AudioCue c
              in <AudioCue>[...cues]..sort(
                (AudioCue a, AudioCue b) => a.sentenceIndex - b.sentenceIndex,
              ))
            <Object?>[
              c.chapterHref,
              c.textFragmentId,
              c.text,
              c.endMs - c.startMs,
              if (c.audioFileIndex case final int i
                  when i >= 0 && i < files.length)
                p.basename(files[i])
              else
                null,
            ],
        ]),
      ),
    )
    .toString();

/// 一份外部清单还没跟上的几次换页，按先后。
class _ExternalDebt {
  const _ExternalDebt({
    required this.bookKey,
    required this.manifest,
    required this.content,
    required this.owed,
    this.done,
  });

  final String bookKey;

  /// 外部清单的路径（库里的逻辑路径文本）。
  final String manifest;

  /// 开始欠的那一刻库里登记的整组句子（[mangaExternalContentOf]）。清单还是这些句子，才是「没跟上换页的
  /// 旧内容」；用户重做过一份放在同一个路径上，就不能再照旧账挪它的页号。
  final String content;

  final List<_OwedChange> owed;

  /// 正在补的那一次，动用户目录之前记下；见 [_ExternalStep]。
  final _ExternalStep? done;

  /// 外部清单顶层记着它已经换到哪一次换页的键。
  static const String _epochKey = 'pageEpoch';

  _ExternalDebt copyWith({List<_OwedChange>? owed, _ExternalStep? done}) =>
      _ExternalDebt(
        bookKey: bookKey,
        manifest: manifest,
        content: content,
        owed: owed ?? this.owed,
        done: done ?? this.done,
      );

  /// [current]（现在这个路径上的清单）已经换到欠着的第几次换页；一次都没换为 -1。
  int stepOf(MangaRenderManifest current) {
    final Object? epoch = current.extras[_epochKey];
    return done?.id == epoch
        ? owed.indexWhere((_OwedChange e) => e.change.id == epoch)
        : -1;
  }

  /// [current] 是不是账上记的那份内容（一次没换，或换到一半）。
  bool holds(MangaRenderManifest current) =>
      stepOf(current) >= 0 ||
      mangaExternalContentOf(mangaAudioCues(bookKey, current), <String>[
            for (final MangaRenderedLine l in current.lines) l.file,
          ]) ==
          content;

  /// 第 [index] 次换页之前的第 [page] 页，到欠着的最后一次之后在第几页（没了为 null）。
  int? slotSince(int index, int page) {
    int? now = page;
    for (int i = index; i < owed.length && now != null; i++) {
      now = owed[i].change.pages.slotOf(now);
    }
    return now;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'book': bookKey,
    'manifest': manifest,
    'content': content,
    'owed': <Object?>[
      for (final _OwedChange e in owed)
        <String, Object?>{'change': e.change.toJson(), 'restored': e.restored},
    ],
    if (done case final _ExternalStep d)
      'step': <String, Object?>{
        'id': d.id,
        'position': d.positionMs,
        'created': d.created,
      },
  };

  static _ExternalDebt fromJson(Object? raw) {
    if (raw case {
      'book': final String book,
      'manifest': final String manifest,
      'content': final String content,
      'owed': final List<Object?> owed,
    }) {
      return _ExternalDebt(
        bookKey: book,
        manifest: manifest,
        content: content,
        done: switch (raw['step']) {
          {
            'id': final String id,
            'position': final int? position,
            'created': final List<Object?> created,
          } =>
            (
              id: id,
              positionMs: position,
              created: <String>[
                for (final Object? name in created)
                  checkedMangaAudioFile(name! as String),
              ],
            ),
          _ => null,
        },
        owed: <_OwedChange>[
          for (final Object? e in owed)
            if (e case {
              'change': final Object change,
              'restored': final Map<Object?, Object?> restored,
            })
              (
                change: MangaAudioPageChange.fromJson(change),
                restored: _pageMap(restored),
              ),
        ],
      );
    }
    throw const FormatException('not a manga audio external debt');
  }
}

abstract final class MangaAudioPageUpdates {
  /// 日志目录：`<tts_cast>/<sha1(书键)>.manga-pages/`（日志 + 算好的新产物 + 欠着的外部清单）。
  static const String _workSuffix = '.manga-pages';
  static const String _journalName = 'journal.json';
  static const String _debtName = 'external.json';
  static const String _retiredName = 'retired.json';

  /// 新书目录里的标记文件：内容是更新 id。
  static const String _markerName = '.manga-audio-pages';

  /// 成品目录里音频改名途中暂放的子目录。
  static const String _parkingName = '_moving';

  /// app 自己的成品。
  static const List<MangaAudioProduct> _own = <MangaAudioProduct>[
    MangaAudioProduct.audio,
    MangaAudioProduct.drama,
  ];

  static final Set<String> _claimed = <String>{};
  static final Map<String, _Journal> _pending = <String, _Journal>{};
  static final Map<String, _ExternalDebt> _debts = <String, _ExternalDebt>{};

  /// 每走完一步叫一次（测试据此在任意一步「断电」）。
  @visibleForTesting
  static Future<void> Function(String step)? debugOnStep;

  /// 忘掉本进程记着的状态，像刚启动一样（之后 [settleAll] 从盘上重新认）。
  @visibleForTesting
  static void debugForgetPending() {
    _claimed.clear();
    _pending.clear();
    _debts.clear();
  }

  /// 这一卷的有声产物现在碰不得：正在换页号，或上一次没换完。
  static bool isBlocked(String bookKey) =>
      _claimed.contains(bookKey) || _pending.containsKey(bookKey);

  /// 演出稿正等着被换好页号的那一份替掉：这时写进去的改动会被盖掉，存盘一律拒绝。
  static bool holdsScript(String bookKey) => _pending.containsKey(bookKey);

  /// 库里登记的 [manifest]（`Audiobooks.alignmentPath`）是一份还没跟上换页的外部清单：它的
  /// 页号、cue 都是旧版本的，不能播也不能改。
  static bool owesExternal(String bookKey, StoredPath? manifest) {
    final _ExternalDebt? debt = _debts[bookKey];
    return debt != null && debt.manifest == manifest?.encode();
  }

  /// 以前退下来、可能随新版本原样回来的页（给 `carryMangaVolumeState`）。
  static Future<Map<String, MangaArchivedPage>> returnablePages(
    String bookKey,
  ) async => (await (await _retiredStore()).load(bookKey)).returnable;

  /// 占住 [bookKey] 这一卷跑 [body]（换页表的整段）：宿主说它在标注 / 生成 / 导入导出，或
  /// 别处正在换它，就抛 [MangaAudioVolumeBusyException]，什么都不做。上一次没换完的先补完，
  /// 补不完就抛——在没对齐的产物上再换一次，页号就彻底对不回来了。
  static Future<T> guarded<T>(
    FushiDatabase db,
    String bookKey,
    Future<T> Function() body,
  ) async {
    final MangaAudioVolumeGate gate = mangaAudioVolumeGate;
    if (_claimed.contains(bookKey)) {
      throw MangaAudioVolumeBusyException(bookKey, kMangaAudioPagesUpdating);
    }
    if (gate.busyReason(bookKey) case final String reason) {
      throw MangaAudioVolumeBusyException(bookKey, reason);
    }
    _claimed.add(bookKey);
    try {
      await gate.releaseFiles(bookKey);
      return await gate.serialize(bookKey, () async {
        await _settle(db, bookKey);
        return body();
      });
    } finally {
      _claimed.remove(bookKey);
    }
  }

  /// 换目录之前（[guarded] 里、[stagedDir] 备好之后）写下日志。这一卷没有任何有声产物，或
  /// 这次更新没动页，就什么都不写。
  static Future<void> begin(
    FushiDatabase db, {
    required String bookKey,
    required String stagedDir,
    required MangaVolumeCarry carry,
  }) async {
    if (carry.pages.isIdentity &&
        carry.oldOcrSignature == carry.newOcrSignature) {
      return;
    }
    if (!await _hasProducts(db, bookKey)) return;
    final String id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    await _write(
      _Journal(
        bookKey: bookKey,
        state: _State.planned,
        change: MangaAudioPageChange.of(id, carry),
      ),
    );
    await _step('planned');
    await File(p.join(stagedDir, _markerName)).writeAsString(id, flush: true);
  }

  /// 改书目录里 `manga.json` 的文字之前（[guarded] 里）写下日志：文字框与页都没动，按这一卷
  /// 当前内容做的演出稿与成品仍然有效，签名跟着换；本来就过期的仍然过期。签名不变（有引擎
  /// 签名的卷）或没有任何有声产物时什么都不写。改完（或没改成）之后照样调 [finish]。
  static Future<void> beginInPlace(
    FushiDatabase db, {
    required String bookKey,
    required int pageCount,
    required String oldOcrSignature,
    required String newOcrSignature,
  }) async {
    if (oldOcrSignature == newOcrSignature) return;
    if (!await _hasProducts(db, bookKey)) return;
    await _write(
      _Journal(
        bookKey: bookKey,
        state: _State.planned,
        inPlace: true,
        change: MangaAudioPageChange(
          id: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
          pages: MangaPageRelocation.identity(pageCount),
          oldOcrSignature: oldOcrSignature,
          newOcrSignature: newOcrSignature,
        ),
      ),
    );
    await _step('planned');
  }

  /// 目录换完（或没换成）之后照日志做完。做不完不抛：书已经是新版本了，有声产物留着日志、
  /// 当成忙着，之后再补；没换成的日志在这里作废。
  static Future<void> finish(FushiDatabase db, String bookKey) async {
    try {
      await _settle(db, bookKey);
    } on Object catch (e, stack) {
      engineLog.log('MangaAudioPageUpdates.finish', e, stack);
    }
  }

  /// 播放 / 读成品之前：这一卷没有没换完的页号，或当场补完了，返回 true。欠着的外部清单
  /// 顺便补一次，补不上不影响返回值（见 [owesExternal]）。
  static Future<bool> settle(FushiDatabase db, String bookKey) async {
    if (!isBlocked(bookKey)) {
      // 占住一卷会停掉正在播的它：没有真能补的就别占。
      final _ExternalDebt? debt = _debts[bookKey];
      if (debt == null || await _payableExternal(db, debt) == null) return true;
    }
    try {
      await guarded<void>(db, bookKey, () async {});
    } on MangaAudioVolumeBusyException {
      return !isBlocked(bookKey);
    } on Object catch (e, stack) {
      engineLog.log('MangaAudioPageUpdates.settle', e, stack);
      return false;
    }
    return !isBlocked(bookKey);
  }

  /// 用户正要（重新）导入 [manifest] 这份外部清单：欠着它的换页先补上，哪怕现在登记的是别的
  /// 成品。补不上不抛，之后 [isOutdatedExternal] 说得出它还是旧的。别在这一卷的读写闸里调。
  static Future<void> settleForImport(
    FushiDatabase db,
    String bookKey,
    StoredPath manifest,
  ) async {
    await settle(db, bookKey);
    final _ExternalDebt? debt = _debts[bookKey];
    if (debt == null || isBlocked(bookKey)) return;
    if (await _payableExternal(db, debt, importing: manifest) == null) return;
    try {
      await guarded<void>(db, bookKey, () async {
        if (_debts[bookKey] case final _ExternalDebt left) {
          await _settleExternal(db, left, importing: manifest);
        }
      });
    } on Object catch (e, stack) {
      engineLog.log('MangaAudioPageUpdates.settleForImport', e, stack);
    }
  }

  /// [manifest] 路径上读出来的 [content] 是不是还没跟上换页的旧内容：页数、OCR 签名都可能碰巧
  /// 对得上（两页对调、同名换图），但页号是旧的，不能登记。
  static bool isOutdatedExternal(
    String bookKey,
    StoredPath manifest,
    MangaRenderManifest content,
  ) {
    if (!owesExternal(bookKey, manifest)) return false;
    final _ExternalDebt debt = _debts[bookKey]!;
    return debt.holds(content) && debt.stepOf(content) != debt.owed.length - 1;
  }

  /// 进程启动时、任何标注 / 生成 / 播放 / 扫描之前：把盘上没做完的日志全部认下，从这一刻起
  /// 这些卷就当忙着。只列一次目录，不做换页。
  static Future<void> adoptAll() async {
    final Directory root = (await _workDir('')).parent;
    if (!await root.exists()) return;
    for (final FileSystemEntity e in await root.list().toList()) {
      if (e is! Directory || !e.path.endsWith(_workSuffix)) continue;
      try {
        await _adoptFrom(e);
        await _tidy(e);
      } on Object catch (err, stack) {
        engineLog.log('MangaAudioPageUpdates.adoptAll', err, stack);
      }
    }
  }

  /// 接着做完上次中断的（先 [adoptAll]）。要等导入残留清扫完，可能慢，界面启动不等它。
  /// 补不完的留到播放前 / 下一次更新 / 下次启动。
  static Future<void> settleAll(FushiDatabase db) async {
    await adoptAll();
    for (final String bookKey in <String>{..._pending.keys, ..._debts.keys}) {
      await settle(db, bookKey);
    }
  }

  // ── 照日志做 ──

  static Future<void> _settle(FushiDatabase db, String bookKey) async {
    if (!_pending.containsKey(bookKey) && !_debts.containsKey(bookKey)) {
      // 盘上有、本进程还不知道（[adoptAll] 还没扫到）：认下来，免得新的一次换页把它盖掉。
      await _adoptFrom(await _workDir(bookKey));
    }
    if (_pending[bookKey] case final _Journal journal) {
      await _settleJournal(db, journal);
    }
    if (_debts[bookKey] case final _ExternalDebt debt) {
      try {
        await _settleExternal(db, debt);
      } on Object catch (e, stack) {
        // 盘不在、只读、断在中途：继续欠着。用户目录里的清单还是换之前那一份，完整可用。
        engineLog.log('MangaAudioPageUpdates.external', e, stack);
      }
    }
  }

  static Future<void> _settleJournal(FushiDatabase db, _Journal journal) async {
    final String bookKey = journal.bookKey;
    await _step('settling');
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    if (row == null) {
      // 书删了：产物跟着书走，日志没有意义了。
      await _drop(bookKey);
      return;
    }
    final File marker = File(
      p.join(rootRegistry.localPathOrEmpty(row.extractDir), _markerName),
    );
    if (journal.state == _State.planned) {
      if (!await _bookChanged(db, row, marker, journal)) {
        // 书目录没换成（文字没写成）：产物一个都没动过。
        await _drop(bookKey);
        return;
      }
      journal = await _prepare(db, journal);
    }
    if (journal.state == _State.prepared) {
      await _retire(journal);
      await _step('retired');
      await _park(journal);
      journal = journal.parked();
      await _write(journal);
      await _step('parked');
    }
    await _land(journal);
    await _step('landed');
    await _replaceProducts(journal);
    await _step('replaced');
    await _register(db, journal);
    await _step('registered');
    await _owe(db, journal);
    await _step('owed');
    await _drop(bookKey);
    if (await marker.exists()) await marker.delete();
  }

  /// 书目录换成新版本（文字写成了）没有。目录拷到一半、或旧目录还等着还原（上次在落位途中
  /// 被杀）时先等清扫收拾好；收拾不了就抛，日志留着——这时下结论，等旧目录还原回来就是
  /// 「旧页表配新页号」。
  static Future<bool> _bookChanged(
    FushiDatabase db,
    EpubBookRow row,
    File marker,
    _Journal journal,
  ) async {
    await EpubImporter.ensureImportResidueSwept(db);
    final Directory bookDir = marker.parent;
    if (!await bookDir.exists() ||
        await File(
          p.join(bookDir.path, EpubStorage.kIncompleteMarkerFileName),
        ).exists()) {
      throw FileSystemException('manga volume is incomplete', bookDir.path);
    }
    if (journal.inPlace) {
      return mangaPayloadOcrSignature(
            await readMangaJsonInBackground(p.join(bookDir.path, row.epubPath)),
          ) ==
          journal.change.newOcrSignature;
    }
    return await marker.exists() &&
        await marker.readAsString() == journal.change.id;
  }

  /// 按旧产物算出新产物，全部写进日志目录；只读旧产物，中途死了重算一遍即可。
  static Future<_Journal> _prepare(FushiDatabase db, _Journal journal) async {
    final String bookKey = journal.bookKey;
    final MangaAudioPageChange change = journal.change;
    final Directory work = await _workDir(bookKey);
    final Directory cast = work.parent;
    final Set<_Output> outputs = <_Output>{};
    Future<void> output(_Output what, Map<String, Object?> json) async {
      await _writeJson(work, '${what.name}.json', json);
      outputs.add(what);
    }

    final MangaRetiredStore retiredStore = await _retiredStore();
    final MangaRetiredContent before = await retiredStore.load(bookKey);
    final MangaAudioScriptStore scripts = MangaAudioScriptStore(cast);
    // 演出稿与账本上次一起写断在中间的先做完，再看它们在不在。
    await scripts.settle(bookKey);
    final bool hasScript = await scripts.fileFor(bookKey).exists();
    final MangaAudioScript script = hasScript
        ? await scripts.load(bookKey)
        : MangaAudioScript();
    final MangaScriptRelocation relocated = relocateMangaScript(
      script,
      change,
      retired: before,
    );
    if (hasScript || relocated.restored.isNotEmpty) {
      await output(_Output.script, script.toJson());
    }
    final MangaAnnotationLedgerStore annotate = MangaAnnotationLedgerStore(
      cast,
    );
    if (await annotate.fileFor(bookKey).exists()) {
      await output(
        _Output.annotate,
        relocateMangaAnnotationLedger(
          await annotate.load(bookKey),
          change,
        ).toJson(),
      );
    }
    final CastVoicingStore voicing = CastVoicingStore(cast);
    if (await voicing.fileFor(bookKey).exists()) {
      await output(
        _Output.voicing,
        relocateMangaVoicingLedger(
          await voicing.load(bookKey),
          change,
        ).toJson(),
      );
    }

    final String active = rootRegistry.localPathOrEmpty(
      await _registeredManifest(db, bookKey),
    );
    MangaAudioProduct? registered;
    int position = 0;
    List<MangaRetiredAudio> audio = before.audio;
    final Map<MangaAudioProduct, _Files> files = <MangaAudioProduct, _Files>{};
    for (final MangaAudioProduct product in _own) {
      final File file = await _ownManifest(bookKey, product);
      final MangaRenderManifest? old = await MangaRenderManifest.load(file);
      if (old == null) continue;
      final MangaManifestRelocation r = relocateMangaManifest(
        old,
        change,
        product: product,
        returning: await _returning(
          bookKey,
          audio,
          relocated.restored,
          product,
        ),
      );
      final _Retiring leaving = await _existing(file.parent, r);
      await _writeJson(work, '${product.name}.json', r.manifest.toJson());
      files[product] = _Files(
        renames: r.renames,
        retiring: leaving.files,
        restoring: r.restoring,
      );
      audio = <MangaRetiredAudio>[
        for (final MangaRetiredAudio a in audio)
          if (!r.restoredFiles.contains(a.file)) a,
        ...leaving.audio,
      ];
      if (active.isNotEmpty && p.equals(file.path, active)) {
        registered = product;
        position = r.positionOf(
          await AudiobookRepository(db).readPositionMs(bookKey),
          old,
        );
      }
    }
    await _writeJson(
      work,
      _retiredName,
      relocated.retired.withAudio(audio, slotOf: change.pages.slotOf).toJson(),
    );
    final _Journal next = _Journal(
      bookKey: bookKey,
      state: _State.prepared,
      change: change,
      outputs: outputs,
      files: files,
      registered: registered,
      positionMs: position,
      restored: relocated.restored,
    );
    await _write(next);
    await _step('prepared');
    return next;
  }

  /// [audio] 里要跟着放回去的页（[restored]）回到 [product] 这一份的声音；文件没了的不算。
  static Future<List<(int, MangaRetiredAudio)>> _returning(
    String bookKey,
    List<MangaRetiredAudio> audio,
    Map<String, int> restored,
    MangaAudioProduct product, {
    String? manifest,
  }) async {
    final Directory kept = (await _retiredStore()).audioDirectoryFor(bookKey);
    return <(int, MangaRetiredAudio)>[
      for (final MangaRetiredAudio a in audio)
        if (a.belongsTo(product, manifest))
          if (restored[a.key] case final int page)
            if (await File(p.join(kept.path, a.file)).exists()) (page, a),
    ];
  }

  /// [r] 要留住的声音里，文件真的在 [from] 的那些。
  static Future<_Retiring> _existing(
    Directory from,
    MangaManifestRelocation r,
  ) async {
    final List<MangaAudioFileMove> files = <MangaAudioFileMove>[];
    final List<MangaRetiredAudio> audio = <MangaRetiredAudio>[];
    for (int i = 0; i < r.retiring.length; i++) {
      if (!await File(p.join(from.path, r.retiring[i].from)).exists()) continue;
      files.add(r.retiring[i]);
      audio.add(r.retired[i]);
    }
    return (files: files, audio: audio);
  }

  /// 要留住的声音拷进退下来的目录。
  static Future<void> _retire(_Journal journal) async {
    final Directory kept = (await _retiredStore()).audioDirectoryFor(
      journal.bookKey,
    );
    final MangaRetiredContent content = await _retiredOutput(journal);
    for (final MapEntry<MangaAudioProduct, _Files> e in journal.files.entries) {
      final Directory dir = (await _ownManifest(journal.bookKey, e.key)).parent;
      await _keep(dir, kept, e.value.retiring, content);
    }
  }

  /// [files] 从 [dir] 拷进退下来的目录 [kept]；用的是用户自己音频的句子，连原文件的副本一起。
  static Future<void> _keep(
    Directory dir,
    Directory kept,
    List<MangaAudioFileMove> files,
    MangaRetiredContent content,
  ) async {
    for (final MangaAudioFileMove m in files) {
      await _copy(
        File(p.join(dir.path, m.from)),
        File(p.join(kept.path, m.to)),
      );
      await _step('retire');
    }
    final Set<String> sources = <String>{
      for (final MangaRetiredAudio a in content.audio) ?a.localSig,
    };
    final Directory local = Directory(
      p.join(dir.path, kMangaLocalAudioDirName),
    );
    if (sources.isEmpty || !await local.exists()) return;
    for (final FileSystemEntity f in await local.list().toList()) {
      if (f is! File || !sources.contains(p.basenameWithoutExtension(f.path))) {
        continue;
      }
      await _copy(
        f,
        File(p.join(kept.path, mangaKeptLocalAudio(p.basename(f.path)))),
      );
    }
  }

  /// 要放回去的声音从退下来的目录 [kept] 拷回 [dir]，用户自己音频的副本也一起。
  static Future<void> _bringBack(
    Directory kept,
    Directory dir,
    List<MangaAudioFileMove> files,
    MangaRenderManifest manifest,
  ) async {
    if (files.isEmpty) return;
    for (final MangaAudioFileMove m in files) {
      await _copy(
        File(p.join(kept.path, m.from)),
        File(p.join(dir.path, m.to)),
        overwrite: true,
      );
      await _step('restore');
    }
    final Directory local = Directory(
      p.join(kept.path, mangaKeptLocalAudio('')),
    );
    if (!await local.exists()) return;
    final Set<String> sources = <String>{
      for (final MangaRenderedLine l in manifest.lines)
        ?mangaLocalSigOf(l.voice),
    };
    for (final FileSystemEntity f in await local.list().toList()) {
      if (f is! File || !sources.contains(p.basenameWithoutExtension(f.path))) {
        continue;
      }
      await _copy(
        f,
        File(p.join(dir.path, kMangaLocalAudioDirName, p.basename(f.path))),
      );
    }
  }

  /// 拷一份（先拷到旁边、落盘再改名，断在半路不留半个文件；拷完之后源会随旧产物一起
  /// 删掉）。源没了、或目标已经在了就不动。
  static Future<void> _copy(
    File from,
    File to, {
    bool overwrite = false,
  }) async {
    if (!await from.exists() || (!overwrite && await to.exists())) return;
    await to.parent.create(recursive: true);
    final File tmp = File('${to.path}.tmp');
    await copyFileToDisk(from, tmp.path);
    await tmp.rename(to.path);
  }

  /// 要改名的音频全部挪到一边。
  static Future<void> _park(_Journal journal) =>
      _eachRename(journal, (File from, File parked, File to) async {
        if (await parked.exists() || !await from.exists()) return;
        await parked.parent.create(recursive: true);
        await from.rename(parked.path);
      });

  /// 挪开的全部落到新名，再放回要放回去的。这里都是 app 自己的成品目录：新名上还有文件时
  /// 它已经不被清单引用（引用着的不是没动过、就是也挪开了、或已经拷进退下来的目录）。
  static Future<void> _land(_Journal journal) async {
    await _eachRename(journal, (File from, File parked, File to) async {
      if (!await parked.exists()) return;
      await to.parent.create(recursive: true);
      if (await to.exists()) await to.delete();
      await parked.rename(to.path);
    });
    final Directory kept = (await _retiredStore()).audioDirectoryFor(
      journal.bookKey,
    );
    for (final MapEntry<MangaAudioProduct, _Files> e in journal.files.entries) {
      await _bringBack(
        kept,
        (await _ownManifest(journal.bookKey, e.key)).parent,
        e.value.restoring,
        await _manifestOutput(journal, e.key),
      );
    }
  }

  static Future<void> _eachRename(
    _Journal journal,
    Future<void> Function(File from, File parked, File to) act,
  ) async {
    for (final MapEntry<MangaAudioProduct, _Files> e in journal.files.entries) {
      final String dir = (await _ownManifest(
        journal.bookKey,
        e.key,
      )).parent.path;
      final Directory parking = Directory(p.join(dir, _parkingName));
      final List<MangaAudioFileMove> renames = e.value.renames;
      for (int i = 0; i < renames.length; i++) {
        await act(
          File(p.join(dir, renames[i].from)),
          File(p.join(parking.path, '${journal.change.id}-$i')),
          File(p.join(dir, renames[i].to)),
        );
        await _step('move');
      }
      if (await parking.exists() && await parking.list().isEmpty) {
        await parking.delete();
      }
    }
  }

  static Future<void> _replaceProducts(_Journal journal) async {
    final String bookKey = journal.bookKey;
    final Directory work = await _workDir(bookKey);
    final Directory cast = work.parent;
    // 先认下退下来的内容：它们从别处消失之前，这里已经有了。
    final MangaRetiredStore retired = await _retiredStore();
    final MangaRetiredContent content = await _retiredOutput(journal);
    await retired.save(bookKey, content);
    for (final MapEntry<MangaAudioProduct, _Files> e in journal.files.entries) {
      final MangaRenderManifest manifest = await _manifestOutput(
        journal,
        e.key,
      );
      final File file = await _ownManifest(bookKey, e.key);
      await manifest.save(file);
      // 退下来的声音已经拷走了，成品目录里的那份不留。
      final Set<String> used = <String>{
        for (final MangaRenderedLine l in manifest.lines) l.file.toLowerCase(),
      };
      for (final MangaAudioFileMove m in e.value.retiring) {
        if (used.contains(m.from.toLowerCase())) continue;
        final File left = File(p.join(file.parent.path, m.from));
        if (await left.exists()) await left.delete();
      }
    }
    for (final _Output what in journal.outputs) {
      final Object json = await _requireJson(work, '${what.name}.json');
      switch (what) {
        case _Output.script:
          await MangaAudioScriptStore(
            cast,
          ).replaceRelocated(bookKey, MangaAudioScript.fromJson(json));
        case _Output.annotate:
          await MangaAnnotationLedgerStore(
            cast,
          ).save(bookKey, MangaAnnotationLedger.fromJson(json));
        case _Output.voicing:
          await CastVoicingStore(
            cast,
          ).save(bookKey, CastVoicingLedger.fromJson(json));
      }
    }
    await retired.prune(bookKey, content);
  }

  static Future<void> _register(FushiDatabase db, _Journal journal) async {
    final MangaAudioProduct? product = journal.registered;
    if (product == null) return;
    await _registerCues(
      db,
      journal.bookKey,
      await _ownManifest(journal.bookKey, product),
      await _manifestOutput(journal, product),
      journal.positionMs,
    );
  }

  static Future<void> _registerCues(
    FushiDatabase db,
    String bookKey,
    File file,
    MangaRenderManifest manifest,
    int positionMs,
  ) => AudiobookRepository(db).relocateCues(
    bookKey: bookKey,
    cues: mangaAudioCues(bookKey, manifest),
    audioPaths: <String>[
      for (final MangaRenderedLine line in manifest.lines)
        mangaAudioLinePath(file.absolute, line),
    ],
    positionMs: positionMs,
  );

  // ── 外部清单 ──

  /// 登记着外部清单的卷换完了自己的产物：把这次换页记到那份清单的账上。
  static Future<void> _owe(FushiDatabase db, _Journal journal) async {
    final String bookKey = journal.bookKey;
    final StoredPath? stored = await _registeredManifest(db, bookKey);
    final String active = rootRegistry.localPathOrEmpty(stored);
    bool external = stored != null;
    for (final MangaAudioProduct own in _own) {
      if (p.equals((await _ownManifest(bookKey, own)).path, active)) {
        external = false;
      }
    }
    if (stored == null || !external) {
      // 换过页之后，换页前的登记撤销不回来了：别的外部清单欠着的账没有用了。
      if (_debts.containsKey(bookKey)) await _dropDebt(bookKey);
      return;
    }
    final String manifest = stored.encode();
    final _ExternalDebt? debt = _debts[bookKey];
    final _ExternalDebt same = debt != null && debt.manifest == manifest
        ? debt
        : _ExternalDebt(
            bookKey: bookKey,
            manifest: manifest,
            content: await _registeredContent(db, bookKey),
            owed: const <_OwedChange>[],
          );
    if (same.owed.any((_OwedChange e) => e.change.id == journal.change.id)) {
      return;
    }
    await _writeDebt(
      same.copyWith(
        owed: <_OwedChange>[
          ...same.owed,
          (change: journal.change, restored: journal.restored),
        ],
      ),
    );
  }

  /// 库里现在登记的整组句子（[_ExternalDebt.content]）。
  static Future<String> _registeredContent(
    FushiDatabase db,
    String bookKey,
  ) async {
    final AudiobookRepository repo = AudiobookRepository(db);
    return mangaExternalContentOf(
      await repo.cuesForBook(bookKey),
      (await repo.registrationForBook(bookKey))?.audioPaths ?? const <String>[],
    );
  }

  /// 外部清单 [manifest] 刚重新登记了、内容不是旧的（[isOutdatedExternal]）：以前欠着它的
  /// 换页一笔勾销。
  static Future<void> externalRegistered(
    String bookKey,
    StoredPath manifest,
  ) async {
    if (!_debts.containsKey(bookKey)) return;
    if (owesExternal(bookKey, manifest)) await _dropDebt(bookKey);
  }

  /// 欠着的那份正登记着（或用户正要导入它：[importing]）、读得到、而且还是账上那份内容。
  /// 登记换成别的时账留着：撤销导入、重新关联都可能把它换回来，那时它的页号还是旧的。
  static Future<File?> _payableExternal(
    FushiDatabase db,
    _ExternalDebt debt, {
    StoredPath? importing,
  }) async {
    if (importing?.encode() != debt.manifest &&
        !await _isRegistered(db, debt)) {
      return null;
    }
    final String path = rootRegistry.localPathOrEmpty(
      StoredPath.parse(debt.manifest),
    );
    if (path.isEmpty) return null;
    final MangaRenderManifest? current = await MangaRenderManifest.load(
      File(path),
    );
    return current != null && debt.holds(current) ? File(path) : null;
  }

  static Future<bool> _isRegistered(
    FushiDatabase db,
    _ExternalDebt debt,
  ) async =>
      (await _registeredManifest(db, debt.bookKey))?.encode() == debt.manifest;

  /// 补欠着的外部清单：一次换页一次换页地补，每一次以清单原子换掉为界。
  static Future<void> _settleExternal(
    FushiDatabase db,
    _ExternalDebt debt, {
    StoredPath? importing,
  }) async {
    final String bookKey = debt.bookKey;
    if (await db.getEpubBook(bookKey) == null) {
      await _dropDebt(bookKey);
      return;
    }
    final File? file = await _payableExternal(db, debt, importing: importing);
    if (file == null) return;
    final bool registered = await _isRegistered(db, debt);
    MangaRenderManifest? manifest = await MangaRenderManifest.load(file);
    if (manifest == null) return;
    await _step('external');

    final MangaRetiredStore store = await _retiredStore();
    final Directory kept = store.audioDirectoryFor(bookKey);
    MangaRetiredContent retired = await store.load(bookKey);
    // 清单已经换到的那一次（上次断在它之后）。
    final int at = debt.stepOf(manifest);
    // 登记的是别的成品时，库里的续听位置与这份清单无关。
    int? position;
    if (at >= 0) {
      position = debt.done!.positionMs;
      retired = await _forgetRestored(store, debt, at, retired, manifest);
    } else {
      final Set<String> used = <String>{
        for (final MangaRenderedLine l in manifest.lines) l.file.toLowerCase(),
      };
      for (final String name in debt.done?.created ?? const <String>[]) {
        if (used.contains(name.toLowerCase())) continue;
        for (final String left in <String>[name, '$name.tmp']) {
          final File f = File(p.join(file.parent.path, left));
          if (await f.exists()) await f.delete();
        }
      }
      if (registered) {
        position = await AudiobookRepository(db).readPositionMs(bookKey);
      }
    }
    for (int i = at + 1; i < debt.owed.length; i++) {
      final MangaAudioPageChange change = debt.owed[i].change;
      final MangaRenderManifest old = manifest!;
      final MangaManifestRelocation r = relocateMangaManifest(
        old,
        change,
        product: MangaAudioProduct.external,
        external: debt.manifest,
        occupied: <String>{
          for (final FileSystemEntity e in await file.parent.list().toList())
            p.basename(e.path),
        },
        returning: await _returning(
          bookKey,
          retired.audio,
          debt.owed[i].restored,
          MangaAudioProduct.external,
          manifest: debt.manifest,
        ),
      );
      final _Retiring leaving = await _existing(file.parent, r);
      // 上次断在换清单之前的，这一次重新算出同样的几条：按身份换掉，不加第二遍。
      retired = retired.withAudio(<MangaRetiredAudio>[
        for (final MangaRetiredAudio a in retired.audio)
          if (a.updateId != change.id ||
              !a.belongsTo(MangaAudioProduct.external, debt.manifest))
            a,
        ...leaving.audio,
      ], slotOf: (int page) => debt.slotSince(i, page));
      await _keep(file.parent, kept, leaving.files, retired);
      await store.save(bookKey, retired);
      if (position != null) position = r.positionOf(position, old);
      debt = debt.copyWith(
        done: (
          id: change.id,
          positionMs: position,
          created: <String>[
            for (final MangaAudioFileMove m in <MangaAudioFileMove>[
              ...r.renames,
              ...r.restoring,
            ])
              m.to,
          ],
        ),
      );
      await _writeDebt(debt);
      for (final MangaAudioFileMove m in r.renames) {
        await _copy(
          File(p.join(file.parent.path, m.from)),
          File(p.join(file.parent.path, m.to)),
        );
        await _step('external-copy');
      }
      await _bringBack(kept, file.parent, r.restoring, r.manifest);
      await _step('external-ready');
      manifest = r.manifest.withExtra(_ExternalDebt._epochKey, change.id);
      await manifest.save(file);
      await _step('external-replaced');
      retired = await _forgetRestored(store, debt, i, retired, manifest);
    }
    // 清单换完了，登记的却是别的：账留着，等它登记上（导入接着就登记；撤销把它换回来时库里
    // 是旧的一组句子，要由下一次补账换掉）。
    if (!registered) return;
    await _registerCues(
      db,
      bookKey,
      file,
      manifest!,
      position ?? await AudiobookRepository(db).readPositionMs(bookKey),
    );
    await _step('external-registered');
    await _dropDebt(bookKey);
    await store.prune(bookKey, retired);
  }

  /// 第 [index] 次换页放回清单里的声音，从退下来的那一份里拿掉。
  static Future<MangaRetiredContent> _forgetRestored(
    MangaRetiredStore store,
    _ExternalDebt debt,
    int index,
    MangaRetiredContent retired,
    MangaRenderManifest manifest,
  ) async {
    final Map<String, int> restored = debt.owed[index].restored;
    if (restored.isEmpty) return retired;
    final Set<String> ids = <String>{
      for (final MangaRenderedLine l in manifest.lines) l.lineId,
    };
    bool isBack(MangaRetiredAudio a) =>
        a.belongsTo(MangaAudioProduct.external, debt.manifest) &&
        restored.containsKey(a.key) &&
        ids.contains(mangaLineIdOnPage('${a.row['id']}', restored[a.key]!));
    final MangaRetiredContent left = retired.withAudio(<MangaRetiredAudio>[
      for (final MangaRetiredAudio a in retired.audio)
        if (!isBack(a)) a,
    ], slotOf: (int page) => debt.slotSince(index, page));
    await store.save(debt.bookKey, left);
    return left;
  }

  // ── 位置 ──

  static Future<Directory> _workDir(String bookKey) async => Directory(
    p.join(
      (await enginePaths.areaDirectory(EngineStorageArea.ttsCast)).path,
      '${sha1.convert(utf8.encode(bookKey))}$_workSuffix',
    ),
  );

  static Future<MangaRetiredStore> _retiredStore() async => MangaRetiredStore(
    root: await enginePaths.areaDirectory(EngineStorageArea.ttsCast),
    audioRoot: await enginePaths.areaDirectory(EngineStorageArea.mangaAudio),
  );

  static Future<File> _ownManifest(
    String bookKey,
    MangaAudioProduct product,
  ) async => MangaRenderManifest.fileFor(
    await enginePaths.areaDirectory(
      product == MangaAudioProduct.drama
          ? EngineStorageArea.mangaDrama
          : EngineStorageArea.mangaAudio,
    ),
    bookKey,
  );

  /// 库里登记的成品清单；没登记（或登记的不是漫画有声）为 null。
  static Future<StoredPath?> _registeredManifest(
    FushiDatabase db,
    String bookKey,
  ) async {
    final AudiobookRow? row = await db.getAudiobookByBookKey(bookKey);
    return row?.alignmentFormat == kMangaAlignmentFormat
        ? row?.alignmentPath
        : null;
  }

  static Future<bool> _hasProducts(FushiDatabase db, String bookKey) async {
    final MangaRetiredStore retired = await _retiredStore();
    for (final File file in <File>[
      MangaAudioScriptStore(retired.root).fileFor(bookKey),
      MangaAnnotationLedgerStore(retired.root).fileFor(bookKey),
      CastVoicingStore(retired.root).fileFor(bookKey),
      retired.fileFor(bookKey),
      for (final MangaAudioProduct own in _own)
        await _ownManifest(bookKey, own),
    ]) {
      if (await file.exists()) return true;
    }
    return await _registeredManifest(db, bookKey) != null;
  }

  // ── 日志目录 ──

  static Future<void> _adoptFrom(Directory work) async {
    if (await _adopt(work, _journalName, _Journal.fromJson)
        case final _Journal journal) {
      _pending[journal.bookKey] = journal;
    }
    if (await _adopt(work, _debtName, _ExternalDebt.fromJson)
        case final _ExternalDebt debt) {
      _debts[debt.bookKey] = debt;
    }
  }

  /// 读一份日志；指到别的目录的不是这里写的：整份作废，删掉它，一个文件都不动。
  static Future<T?> _adopt<T>(
    Directory work,
    String name,
    T Function(Object? raw) parse,
  ) async {
    final Object? raw = await _readJson(work, name);
    if (raw == null) return null;
    try {
      return parse(raw);
    } on MangaAudioForeignPathException catch (error, stack) {
      engineLog.log('MangaAudioPageUpdates.adopt', error, stack);
      await File(p.join(work.path, name)).delete();
      return null;
    }
  }

  /// 写日志。开始新的一轮（[_State.planned]）时先清掉目录里以前的产出。
  static Future<void> _write(_Journal journal) async {
    final Directory work = await _workDir(journal.bookKey);
    if (journal.state == _State.planned) await _tidy(work);
    await _writeJson(work, _journalName, journal.toJson());
    _pending[journal.bookKey] = journal;
  }

  static Future<void> _writeDebt(_ExternalDebt debt) async {
    await _writeJson(await _workDir(debt.bookKey), _debtName, debt.toJson());
    _debts[debt.bookKey] = debt;
  }

  /// 先删日志再删别的：日志没了，剩下的产出就只是垃圾，下次启动也会清掉。
  static Future<void> _drop(String bookKey) async {
    final Directory work = await _workDir(bookKey);
    final File file = File(p.join(work.path, _journalName));
    if (await file.exists()) await file.delete();
    _pending.remove(bookKey);
    await _tidy(work);
  }

  static Future<void> _dropDebt(String bookKey) async {
    final Directory work = await _workDir(bookKey);
    final File file = File(p.join(work.path, _debtName));
    if (await file.exists()) await file.delete();
    _debts.remove(bookKey);
    await _tidy(work);
  }

  /// 没有日志管着的产出全部删掉；只剩空目录就连目录删。
  static Future<void> _tidy(Directory work) async {
    if (!await work.exists()) return;
    if (await File(p.join(work.path, _journalName)).exists()) return;
    for (final FileSystemEntity e in await work.list().toList()) {
      if (e is File && p.basename(e.path) != _debtName) await e.delete();
    }
    if (await work.list().isEmpty) await work.delete();
  }

  static Future<void> _writeJson(
    Directory work,
    String name,
    Map<String, Object?> json,
  ) async {
    await work.create(recursive: true);
    final File tmp = File(p.join(work.path, '$name.tmp'));
    await tmp.writeAsString(jsonEncode(json), flush: true);
    await tmp.rename(p.join(work.path, name));
  }

  static Future<Object?> _readJson(Directory work, String name) async {
    final File file = File(p.join(work.path, name));
    return await file.exists() ? jsonDecode(await file.readAsString()) : null;
  }

  static Future<Object> _requireJson(Directory work, String name) async =>
      await _readJson(work, name) ??
      (throw FileSystemException(
        'manga audio page output is missing',
        p.join(work.path, name),
      ));

  static Future<MangaRetiredContent> _retiredOutput(_Journal journal) async =>
      MangaRetiredContent.fromJson(
        await _requireJson(await _workDir(journal.bookKey), _retiredName),
      );

  static Future<MangaRenderManifest> _manifestOutput(
    _Journal journal,
    MangaAudioProduct product,
  ) async =>
      MangaRenderManifest.fromJson(
        await _requireJson(
          await _workDir(journal.bookKey),
          '${product.name}.json',
        ),
      ) ??
      (throw FormatException('not a manga audio manifest: ${product.name}'));

  static Future<void> _step(String step) async => debugOnStep?.call(step);
}

typedef _Retiring = ({
  List<MangaAudioFileMove> files,
  List<MangaRetiredAudio> audio,
});
