/// 漫画卷就地换页表时，把按页号做的有声产物一起换过去（BUG-6339）：落盘、崩溃续做、与
/// 标注 / 生成互斥。怎么换是纯函数，在 `manga_audio_page_relocation.dart`。
///
/// 页表（书目录里的 `manga.json`）与有声产物（演出稿、两份账本、成品清单、几百个音频文件
/// 名、库里的 cue）不在一处，换不出一个原子操作来。所以先写一份日志，再照着它做：
///
/// 1. **换目录之前**写下日志（[_State.planned]：旧页 → 新页、两版 OCR 签名、退下来的页的
///    原文），并在备好的新目录里放一个带更新 id 的标记文件。之后进程死在哪里都分得清：
///    现在的书目录带着这个标记 = 目录换成了，接着做；不带 = 没换成，日志作废，产物没动过。
/// 2. **换目录之后**按旧产物算出新产物，全部先写进日志目录（[_State.prepared]）；再挪音频
///    （先全部挪到一边 [_State.parked]，再落到新名——插一页会让后面整串互相占着对方的旧
///    名）；最后换清单、演出稿、账本与库里的登记。每一步重放一遍结果都一样。
/// 3. 做完删日志。日志还在的卷一律当成忙着（[isBlocked]），标注、生成、播放都不碰它；
///    启动时 [settleAll]、播放前 [settle]、下一次更新前都会接着做完。
///
/// 外部导入的清单在用户自己的目录里，可能在一块没接上的盘上：别的产物照常做完，只把这一份
/// 记成欠着（[_State.external]），不挡这一卷的标注与生成，盘接回来后播放前补上；期间又更新
/// 过就把几次换页合成一次补。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_audio/fushi_audio_core.dart' show AudiobookRepository;
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_relocation.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_registration.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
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

  /// 别的都做完了，只欠一份现在读不到的外部清单。
  external,
}

/// 一份成品清单是哪一种（日志里的键，也是日志目录里新清单的文件名）。
enum _Product { audio, drama, external }

class _Journal {
  const _Journal({
    required this.bookKey,
    required this.state,
    required this.change,
    this.externalChange,
    this.externalManifest,
    this.externalOwed = false,
    this.moves = const <_Product, List<MangaAudioFileMove>>{},
    this.registered,
    this.positionMs = 0,
    this.prior,
  });

  final String bookKey;
  final _State state;
  final MangaAudioPageChange change;

  /// 外部清单要按哪次换页改（之前欠着的与这次合成的）；null = 就是 [change]。
  final MangaAudioPageChange? externalChange;

  /// 外部清单的路径（库里的逻辑路径文本）。
  final String? externalManifest;

  /// 这一轮外部清单读不到，做完别的转成 [_State.external]。
  final bool externalOwed;

  final Map<_Product, List<MangaAudioFileMove>> moves;

  /// 库里登记着的是哪一份；null = 没登记（或登记的那份这次没换）。
  final _Product? registered;

  /// 换完以后的续听位置（算好存下：重放时旧 cue 已经不在了，不能再算）。
  final int positionMs;

  /// 换目录没成时要放回去的上一份日志（欠着外部清单的那份）。
  final Map<String, Object?>? prior;

  _Journal copyWith({
    _State? state,
    MangaAudioPageChange? externalChange,
    String? externalManifest,
    bool? externalOwed,
    Map<_Product, List<MangaAudioFileMove>>? moves,
    _Product? registered,
    int? positionMs,
  }) => _Journal(
    bookKey: bookKey,
    state: state ?? this.state,
    change: change,
    externalChange: externalChange ?? this.externalChange,
    externalManifest: externalManifest ?? this.externalManifest,
    externalOwed: externalOwed ?? this.externalOwed,
    moves: moves ?? this.moves,
    registered: registered ?? this.registered,
    positionMs: positionMs ?? this.positionMs,
    prior: prior,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'book': bookKey,
    'state': state.name,
    'change': change.toJson(),
    if (externalChange != null) 'externalChange': externalChange!.toJson(),
    if (externalManifest != null) 'externalManifest': externalManifest,
    if (externalOwed) 'externalOwed': true,
    'moves': <String, Object?>{
      for (final MapEntry<_Product, List<MangaAudioFileMove>> e
          in moves.entries)
        e.key.name: <Object?>[
          for (final MangaAudioFileMove m in e.value) <String>[m.from, m.to],
        ],
    },
    if (registered != null) 'registered': registered!.name,
    'position': positionMs,
    if (prior != null) 'prior': prior,
  };

  static _Journal fromJson(Object? raw) {
    if (raw case {
      'book': final String book,
      'state': final String state,
      'change': final Object change,
      'moves': final Map<Object?, Object?> moves,
      'position': final int position,
    }) {
      final Object? registered = raw['registered'];
      final Object? prior = raw['prior'];
      return _Journal(
        bookKey: book,
        state: _State.values.byName(state),
        change: MangaAudioPageChange.fromJson(change),
        externalChange: raw['externalChange'] == null
            ? null
            : MangaAudioPageChange.fromJson(raw['externalChange']),
        externalManifest: raw['externalManifest'] as String?,
        externalOwed: raw['externalOwed'] == true,
        moves: <_Product, List<MangaAudioFileMove>>{
          for (final MapEntry<Object?, Object?> e in moves.entries)
            _Product.values.byName('${e.key}'): <MangaAudioFileMove>[
              for (final Object? m in e.value! as List<Object?>)
                if (m case [final String from, final String to])
                  (from: from, to: to),
            ],
        },
        registered: registered is String
            ? _Product.values.byName(registered)
            : null,
        positionMs: position,
        prior: prior is Map
            ? <String, Object?>{
                for (final MapEntry<Object?, Object?> e in prior.entries)
                  '${e.key}': e.value,
              }
            : null,
      );
    }
    throw const FormatException('not a manga audio page journal');
  }
}

abstract final class MangaAudioPageUpdates {
  /// 日志目录：`<tts_cast>/<sha1(书键)>.manga-pages/`（日志 + 算好的新产物）。
  static const String _workSuffix = '.manga-pages';
  static const String _journalName = 'journal.json';
  static const String _scriptName = 'script.json';
  static const String _annotateName = 'annotate.json';
  static const String _voicingName = 'voicing.json';

  /// 新书目录里的标记文件：内容是更新 id。
  static const String _markerName = '.manga-audio-pages';

  /// 成品目录里音频改名途中暂放的子目录。
  static const String _parkingName = '_moving';

  static final Set<String> _claimed = <String>{};
  static final Map<String, _Journal> _pending = <String, _Journal>{};

  /// 每走完一步叫一次（测试据此在任意一步「断电」）。
  @visibleForTesting
  static Future<void> Function(String step)? debugOnStep;

  /// 忘掉本进程记着的状态，像刚启动一样（之后 [settleAll] 从盘上重新认）。
  @visibleForTesting
  static void debugForgetPending() {
    _claimed.clear();
    _pending.clear();
  }

  /// 这一卷的有声产物现在碰不得：正在换页号，或上一次没换完。
  static bool isBlocked(String bookKey) {
    if (_claimed.contains(bookKey)) return true;
    final _Journal? journal = _pending[bookKey];
    return journal != null &&
        (journal.state != _State.external || _externalIsBack(journal));
  }

  /// 演出稿正等着被换好页号的那一份替掉：这时写进去的改动会被盖掉，存盘一律拒绝。只欠外部
  /// 清单时演出稿早就换完了，不算。
  static bool holdsScript(String bookKey) {
    final _Journal? journal = _pending[bookKey];
    return journal != null && journal.state != _State.external;
  }

  static bool _externalIsBack(_Journal journal) =>
      _externalFile(journal)?.existsSync() ?? false;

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
    final _Journal? owed = _pending[bookKey];
    final MangaAudioPageChange change = MangaAudioPageChange.of(id, carry);
    await _write(
      _Journal(
        bookKey: bookKey,
        state: _State.planned,
        change: change,
        externalChange: (owed?.externalChange ?? owed?.change)?.followedBy(
          change,
        ),
        externalManifest: owed?.externalManifest,
        prior: owed?.toJson(),
      ),
    );
    await _step('planned');
    await File(p.join(stagedDir, _markerName)).writeAsString(id, flush: true);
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

  /// 播放 / 读成品之前：这一卷没有没换完的页号，或当场补完了，返回 true。
  static Future<bool> settle(FushiDatabase db, String bookKey) async {
    if (!isBlocked(bookKey)) return true;
    try {
      await guarded<void>(db, bookKey, () async {});
    } on MangaAudioVolumeBusyException {
      return false;
    } on Object catch (e, stack) {
      engineLog.log('MangaAudioPageUpdates.settle', e, stack);
      return false;
    }
    return !isBlocked(bookKey);
  }

  /// 进程启动时：接着做完上次中断的。先把盘上的日志全部认下（从这一刻起这些卷就当忙着），
  /// 再逐卷补。补不完的留到播放前 / 下一次更新 / 下次启动。
  static Future<void> settleAll(FushiDatabase db) async {
    final Directory root = await enginePaths.areaDirectory(
      EngineStorageArea.ttsCast,
    );
    if (!await root.exists()) return;
    final List<String> found = <String>[];
    for (final FileSystemEntity e in await root.list().toList()) {
      if (e is! Directory || !e.path.endsWith(_workSuffix)) continue;
      final File file = File(p.join(e.path, _journalName));
      try {
        if (!await file.exists()) {
          await _deleteWorkDir(e);
          continue;
        }
        final _Journal journal = _Journal.fromJson(
          jsonDecode(await file.readAsString()),
        );
        _pending[journal.bookKey] = journal;
        found.add(journal.bookKey);
      } on Object catch (err, stack) {
        engineLog.log('MangaAudioPageUpdates.settleAll', err, stack);
      }
    }
    for (final String bookKey in found) {
      await settle(db, bookKey);
    }
  }

  // ── 照日志做 ──

  static Future<void> _settle(FushiDatabase db, String bookKey) async {
    _Journal? journal = _pending[bookKey] ?? await _adopt(bookKey);
    if (journal == null) return;
    await _step('settling');
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    if (row == null) {
      // 书删了：产物跟着书走，日志没有意义了。
      await _drop(journal);
      return;
    }
    if (journal.state == _State.planned) {
      final Directory bookDir = Directory(
        rootRegistry.localPathOrEmpty(row.extractDir),
      );
      if (!await bookDir.exists()) {
        throw FileSystemException('manga volume is missing', bookDir.path);
      }
      final File marker = File(p.join(bookDir.path, _markerName));
      if (!await marker.exists() ||
          await marker.readAsString() != journal.change.id) {
        // 目录没换成：产物一个都没动过。
        final Map<String, Object?>? prior = journal.prior;
        if (prior == null) {
          await _drop(journal);
          return;
        }
        journal = _Journal.fromJson(prior);
        await _write(journal);
      } else {
        journal = await _prepare(db, journal, _Product.values);
      }
    }
    if (journal.state == _State.external) {
      final File? file = await _owedExternal(db, journal);
      if (file == null) {
        await _drop(journal);
        return;
      }
      if (!await file.exists()) return;
      journal = await _prepare(db, journal, const <_Product>[
        _Product.external,
      ]);
    }
    if (journal.state == _State.prepared) {
      await _park(journal);
      journal = journal.copyWith(state: _State.parked);
      await _write(journal);
      await _step('parked');
    }
    await _land(journal);
    await _step('landed');
    await _replaceProducts(journal);
    await _step('replaced');
    await _register(db, journal);
    await _step('registered');
    if (journal.externalOwed) {
      await _write(
        _Journal(
          bookKey: bookKey,
          state: _State.external,
          change: journal.externalChange ?? journal.change,
          externalManifest: journal.externalManifest,
        ),
      );
    } else {
      await _drop(journal);
    }
    final File marker = File(
      p.join(rootRegistry.localPathOrEmpty(row.extractDir), _markerName),
    );
    if (await marker.exists()) await marker.delete();
  }

  /// 盘上有日志、本进程还不知道（[settleAll] 还没扫到）：认下来，免得新的一次换页把它盖掉。
  static Future<_Journal?> _adopt(String bookKey) async {
    final Object? raw = await _readJson(await _workDir(bookKey), _journalName);
    return raw == null ? null : _pending[bookKey] = _Journal.fromJson(raw);
  }

  /// 按旧产物算出新产物，全部写进日志目录；只读旧产物，中途死了重算一遍即可。
  static Future<_Journal> _prepare(
    FushiDatabase db,
    _Journal journal,
    List<_Product> products,
  ) async {
    final String bookKey = journal.bookKey;
    final Directory work = await _workDir(bookKey);
    final Directory cast = work.parent;
    if (journal.state == _State.planned) {
      final MangaAudioScriptStore scripts = MangaAudioScriptStore(cast);
      if (await scripts.fileFor(bookKey).exists()) {
        final MangaAudioScript script = await scripts.load(bookKey);
        relocateMangaScript(script, journal.change);
        await _writeJson(work, _scriptName, script.toJson());
      }
      final MangaAnnotationLedgerStore annotate = MangaAnnotationLedgerStore(
        cast,
      );
      if (await annotate.fileFor(bookKey).exists()) {
        await _writeJson(
          work,
          _annotateName,
          relocateMangaAnnotationLedger(
            await annotate.load(bookKey),
            journal.change,
          ).toJson(),
        );
      }
      final CastVoicingStore voicing = CastVoicingStore(cast);
      if (await voicing.fileFor(bookKey).exists()) {
        await _writeJson(
          work,
          _voicingName,
          relocateMangaVoicingLedger(
            await voicing.load(bookKey),
            journal.change,
          ).toJson(),
        );
      }
    }

    final AudiobookRow? row = await db.getAudiobookByBookKey(bookKey);
    final StoredPath? alignment = row?.alignmentFormat == kMangaAlignmentFormat
        ? row?.alignmentPath
        : null;
    final String active = rootRegistry.localPathOrEmpty(alignment);
    _Product? registered;
    String? externalManifest = journal.externalManifest;
    bool owed = false;
    int position = 0;
    final Map<_Product, List<MangaAudioFileMove>> moves =
        <_Product, List<MangaAudioFileMove>>{};
    if (active.isNotEmpty) {
      registered = _Product.external;
      for (final _Product own in const <_Product>[
        _Product.audio,
        _Product.drama,
      ]) {
        if (p.equals((await _ownManifest(bookKey, own)).path, active)) {
          registered = own;
        }
      }
    }
    for (final _Product product in products) {
      final File file;
      MangaAudioPageChange change = journal.change;
      if (product == _Product.external) {
        if (registered != _Product.external) continue;
        file = File(active);
        final String stored = alignment!.encode();
        // 之前欠着的是另一份清单（登记换过了）：那几次换页与现在这份无关。
        if (journal.externalManifest == stored) {
          change = journal.externalChange ?? journal.change;
        }
        externalManifest = stored;
        if (!await file.exists()) {
          owed = true;
          registered = null;
          continue;
        }
      } else {
        file = await _ownManifest(bookKey, product);
      }
      final MangaRenderManifest? before = await MangaRenderManifest.load(file);
      if (before == null) {
        if (registered == product) registered = null;
        continue;
      }
      final MangaManifestRelocation relocated = relocateMangaManifest(
        before,
        change,
        ownsDirectory: product != _Product.external,
      );
      await _writeJson(
        work,
        '${product.name}.json',
        relocated.manifest.toJson(),
      );
      moves[product] = relocated.moves;
      if (registered == product) {
        position = relocated.positionOf(
          await AudiobookRepository(db).readPositionMs(bookKey),
          before,
        );
      }
    }
    // 只补外部清单的那一轮，别的登记早就换过了。
    if (registered != null && !moves.containsKey(registered)) registered = null;
    final _Journal next = _Journal(
      bookKey: bookKey,
      state: _State.prepared,
      change: journal.change,
      externalChange: journal.externalChange,
      externalManifest: externalManifest,
      externalOwed: owed,
      moves: moves,
      registered: registered,
      positionMs: position,
    );
    await _write(next);
    await _step('prepared');
    return next;
  }

  /// 要改名的音频全部挪到一边。
  static Future<void> _park(_Journal journal) =>
      _eachMove(journal, (File from, File parked, File to) async {
        if (await parked.exists() || !await from.exists()) return;
        await parked.parent.create(recursive: true);
        await from.rename(parked.path);
      });

  /// 挪开的全部落到新名。新名上还有文件时它已经不被任何清单引用（引用着的不是没动过、就是
  /// 也挪开了），是生成端留下的残留。
  static Future<void> _land(_Journal journal) =>
      _eachMove(journal, (File from, File parked, File to) async {
        if (!await parked.exists()) return;
        await to.parent.create(recursive: true);
        if (await to.exists()) await to.delete();
        await parked.rename(to.path);
      });

  static Future<void> _eachMove(
    _Journal journal,
    Future<void> Function(File from, File parked, File to) act,
  ) async {
    for (final MapEntry<_Product, List<MangaAudioFileMove>> e
        in journal.moves.entries) {
      final String dir = (await _manifestFile(journal, e.key)).parent.path;
      final Directory parking = Directory(p.join(dir, _parkingName));
      for (int i = 0; i < e.value.length; i++) {
        final MangaAudioFileMove move = e.value[i];
        await act(
          File(p.join(dir, move.from)),
          File(p.join(parking.path, '${journal.change.id}-$i')),
          File(p.join(dir, move.to)),
        );
        await _step('move');
      }
      if (await parking.exists() && await parking.list().isEmpty) {
        await parking.delete();
      }
    }
  }

  static Future<void> _replaceProducts(_Journal journal) async {
    final Directory work = await _workDir(journal.bookKey);
    for (final _Product product in journal.moves.keys) {
      final MangaRenderManifest? manifest = await _relocatedManifest(
        work,
        product,
      );
      if (manifest == null) continue;
      await manifest.save(await _manifestFile(journal, product));
    }
    if (await _readJson(work, _scriptName) case final Object script) {
      await MangaAudioScriptStore(
        work.parent,
      ).replaceRelocated(journal.bookKey, MangaAudioScript.fromJson(script));
    }
    if (await _readJson(work, _annotateName) case final Object ledger) {
      await MangaAnnotationLedgerStore(
        work.parent,
      ).save(journal.bookKey, MangaAnnotationLedger.fromJson(ledger));
    }
    if (await _readJson(work, _voicingName) case final Object ledger) {
      await CastVoicingStore(
        work.parent,
      ).save(journal.bookKey, CastVoicingLedger.fromJson(ledger));
    }
  }

  static Future<void> _register(FushiDatabase db, _Journal journal) async {
    final _Product? product = journal.registered;
    if (product == null) return;
    final MangaRenderManifest? manifest = await _relocatedManifest(
      await _workDir(journal.bookKey),
      product,
    );
    if (manifest == null) return;
    final File file = await _manifestFile(journal, product);
    await AudiobookRepository(db).relocateCues(
      bookKey: journal.bookKey,
      cues: mangaAudioCues(journal.bookKey, manifest),
      audioPaths: <String>[
        for (final MangaRenderedLine line in manifest.lines)
          mangaAudioLinePath(file.absolute, line),
      ],
      positionMs: journal.positionMs,
    );
  }

  // ── 位置 ──

  static Future<Directory> _workDir(String bookKey) async => Directory(
    p.join(
      (await enginePaths.areaDirectory(EngineStorageArea.ttsCast)).path,
      '${sha1.convert(utf8.encode(bookKey))}$_workSuffix',
    ),
  );

  static Future<File> _ownManifest(String bookKey, _Product product) async =>
      MangaRenderManifest.fileFor(
        await enginePaths.areaDirectory(
          product == _Product.drama
              ? EngineStorageArea.mangaDrama
              : EngineStorageArea.mangaAudio,
        ),
        bookKey,
      );

  static File? _externalFile(_Journal journal) {
    final String? stored = journal.externalManifest;
    if (stored == null) return null;
    final String path = rootRegistry.localPathOrEmpty(StoredPath.parse(stored));
    return path.isEmpty ? null : File(path);
  }

  static Future<File> _manifestFile(_Journal journal, _Product product) async {
    if (product != _Product.external) {
      return _ownManifest(journal.bookKey, product);
    }
    final File? file = _externalFile(journal);
    if (file == null) {
      throw FileSystemException(
        'external manga audio manifest cannot be located on this device',
        journal.externalManifest,
      );
    }
    return file;
  }

  /// 欠着的那份外部清单；登记已经换成别的（或删了）就不用再补，返回 null。
  static Future<File?> _owedExternal(FushiDatabase db, _Journal journal) async {
    final AudiobookRow? row = await db.getAudiobookByBookKey(journal.bookKey);
    if (row?.alignmentFormat != kMangaAlignmentFormat ||
        row?.alignmentPath?.encode() != journal.externalManifest) {
      return null;
    }
    return _externalFile(journal);
  }

  static Future<bool> _hasProducts(FushiDatabase db, String bookKey) async {
    final Directory cast = (await _workDir(bookKey)).parent;
    for (final File file in <File>[
      MangaAudioScriptStore(cast).fileFor(bookKey),
      MangaAnnotationLedgerStore(cast).fileFor(bookKey),
      CastVoicingStore(cast).fileFor(bookKey),
      await _ownManifest(bookKey, _Product.audio),
      await _ownManifest(bookKey, _Product.drama),
    ]) {
      if (await file.exists()) return true;
    }
    final AudiobookRow? row = await db.getAudiobookByBookKey(bookKey);
    return row?.alignmentFormat == kMangaAlignmentFormat;
  }

  // ── 日志目录 ──

  static Future<void> _write(_Journal journal) async {
    final Directory work = await _workDir(journal.bookKey);
    await _writeJson(work, _journalName, journal.toJson());
    _pending[journal.bookKey] = journal;
  }

  /// 先删日志再删别的：日志没了，剩下的半个目录就只是垃圾，下次启动清掉。
  static Future<void> _drop(_Journal journal) async {
    final Directory work = await _workDir(journal.bookKey);
    final File file = File(p.join(work.path, _journalName));
    if (await file.exists()) await file.delete();
    _pending.remove(journal.bookKey);
    await _deleteWorkDir(work);
  }

  static Future<void> _deleteWorkDir(Directory work) async {
    if (!await work.exists()) return;
    for (final FileSystemEntity e in await work.list().toList()) {
      if (e is File) await e.delete();
    }
    await work.delete();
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

  static Future<MangaRenderManifest?> _relocatedManifest(
    Directory work,
    _Product product,
  ) async => MangaRenderManifest.fromJson(
    await _readJson(work, '${product.name}.json'),
  );

  static Future<void> _step(String step) async => debugOnStep?.call(step);
}
