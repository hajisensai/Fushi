/// Anki 卡组新卡按词频重排——**编排层**：取卡 → 算 rank → 快照 → 写回 → 撤销。
///
/// 只碰新卡（查询串限定 `is:new`，仓储层再按 `type == 0` 二次校验）；写回前把
/// 旧位置落到 `<supportRoot>/backups/anki_reposition/`，AnkiConnect 的写入不进
/// Anki 自己的撤销栈，这份快照是唯一的后悔药。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/anki/anki_deck_reposition.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 进度阶段。
enum AnkiRepositionStage { fetch, rank, write }

class AnkiRepositionProgress {
  const AnkiRepositionProgress({
    required this.stage,
    this.done = 0,
    this.total = 0,
  });

  final AnkiRepositionStage stage;
  final int done;
  final int total;
}

typedef AnkiRepositionOnProgress = void Function(AnkiRepositionProgress p);

/// 一次写回的结果。
class AnkiRepositionOutcome {
  const AnkiRepositionOutcome({
    required this.written,
    required this.failures,
    required this.snapshot,
    this.skipped = 0,
  });

  final int written;
  final Map<int, String> failures;

  /// 计划里、但写回那一刻已经不是新卡的卡数（用户在预览期间去 Anki 学了几张）。
  /// 它们的位置**没有**被写，见 [AnkiDeckRepositionRunner.apply]。
  final int skipped;

  /// 落盘的快照文件（写回前的旧位置）。
  final File? snapshot;
}

/// 写回前落盘的旧位置。
class AnkiRepositionSnapshot {
  const AnkiRepositionSnapshot({
    required this.file,
    required this.deckName,
    required this.createdAt,
    required this.positions,
  });

  final File file;
  final String deckName;
  final DateTime createdAt;
  final List<AnkiCardDueUpdate> positions;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'deckName': deckName,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'positions': positions.map((AnkiCardDueUpdate u) => u.toJson()).toList(),
  };

  static AnkiRepositionSnapshot? fromJson(File file, Object? raw) {
    if (raw is! Map) return null;
    final Object? deck = raw['deckName'];
    final DateTime? createdAt = DateTime.tryParse(
      raw['createdAt']?.toString() ?? '',
    );
    final Object? rawPositions = raw['positions'];
    if (deck is! String || createdAt == null || rawPositions is! List) {
      return null;
    }
    return AnkiRepositionSnapshot(
      file: file,
      deckName: deck,
      createdAt: createdAt,
      positions: <AnkiCardDueUpdate>[
        for (final Object? item in rawPositions)
          if (AnkiCardDueUpdate.fromJson(item) case final AnkiCardDueUpdate u)
            u,
      ],
    );
  }
}

/// 撤销结果。
class AnkiRepositionUndoOutcome {
  const AnkiRepositionUndoOutcome({
    required this.restored,
    required this.skipped,
    required this.failures,
  });

  /// 恢复到旧位置的卡数。
  final int restored;

  /// 快照里有、但现在已不是新卡（学过了 / 删了 / 移出卡组）的卡数——不碰。
  final int skipped;
  final Map<int, String> failures;
}

/// 取消信号。
class AnkiRepositionCancelled implements Exception {
  const AnkiRepositionCancelled();
}

/// 一批词形的词频查询：返回与入参等长的列表。生产实现是一条引擎命令
/// （[FushiDicts.queryFrequencies]），几千张卡一次过，不逐张过 isolate 边界。
typedef AnkiFrequencyBatchLookup =
    Future<List<List<FushiTermResult>>> Function(List<String> expressions);

/// 生产用的词典集合签名：引擎**跟上最新排期后**装着的释义词典目录（按装载顺序）。
/// 换了词典，缓存的词频序就作废；一本都没装时为空串（此时查不到不缓存）。
Future<String> defaultAnkiFrequencySignature() async =>
    (await FushiDicts.loadPendingAsync()).termDictionaryPaths.join('\n');

/// 生产用的引擎查询：引擎里没有词典时每项为空（当作没有词频，而不是崩）。只取词频
/// （[FushiDicts.queryFrequencies]）：重排只读 reading 与 frequencies，不让引擎为每张卡
/// 解压一遍全部词典的释义。
Future<List<List<FushiTermResult>>> defaultAnkiFrequencyLookup(
  List<String> expressions,
) => FushiDicts.queryFrequencies(expressions);

class AnkiDeckRepositionRunner {
  AnkiDeckRepositionRunner(
    this._repository, {
    AnkiFrequencyBatchLookup lookup = defaultAnkiFrequencyLookup,
    Future<String> Function() frequencySignature =
        defaultAnkiFrequencySignature,
    Future<Directory> Function()? snapshotDirectory,
    String snapshotFolder = kAnkiSnapshotFolder,
  }) : _lookup = lookup,
       _frequencySignature = frequencySignature,
       _snapshotDirectory =
           snapshotDirectory ??
           (() => _defaultSnapshotDirectory(snapshotFolder));

  /// 写 Anki 卡组的重排快照的目录名（`<supportRoot>/backups/<名字>/`）。
  static const String kAnkiSnapshotFolder = 'anki_reposition';

  /// 挖词目标 = Fushi 复习时的快照目录名。与 Anki 的分开：两边的牌组可能同名
  /// （都有「Default」），而撤销按牌组名挑最近一份快照，混在一起会挑到另一边的。
  static const String kSrsSnapshotFolder = 'srs_reposition';

  final NewCardRepositionTarget _repository;
  final AnkiFrequencyBatchLookup _lookup;
  final Future<String> Function() _frequencySignature;
  final Future<Directory> Function() _snapshotDirectory;

  /// 每处理这么多张卡报一次进度。
  static const int kYieldEvery = 32;

  /// 连续算 rank 最多占用 UI isolate 这么久就让出一次事件循环：词频已在前面一条引擎命令里批量
  /// 取好（[_lookup]），这里是逐张卡解析字段、套选项算 rank 的纯 Dart 循环，几千张卡的大牌组一口气
  /// 跑完会占满一帧以上，自动重排时界面无响应。
  static const Duration kYieldBudget = Duration(milliseconds: 8);

  /// 词典来源的 rank 缓存：(词形, 读音) → rank。词典集合（[_frequencySignature]）与选项不变时 rank 是确定的，
  /// 制卡后的自动重排只需给新卡查词典，不必每次把整组几千张卡重查一遍。
  final Map<String, int?> _dictionaryRanks = <String, int?>{};
  String? _dictionaryRanksKey;

  bool get isSupported => _repository.supportsDeckReposition;

  /// 自动重排只许写本机刚制的卡（[NewCardRepositionTarget.repositionCanOverwriteProgress]）；false = 可以整组重排。
  bool get autoOnlyFreshCards => _repository.repositionCanOverwriteProgress;

  static Future<Directory> _defaultSnapshotDirectory(String folder) async {
    final Directory support = await AppPaths.supportRootDirectory();
    final Directory dir = Directory(
      p.join(AppStorageArea.ankiBackups.pathUnder(support.path), folder),
    );
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 取 [deckName] 的新卡并算出计划；不写任何东西。
  ///
  /// 取消抛 [AnkiRepositionCancelled]；后端类型不支持返回 null；后端类型支持但
  /// 连着的那一端此刻没有重排能力（[BaseAnkiRepository.probeDeckReposition] 为
  /// false，如新版 AnkiConnect 缺原生接口）抛 [AnkiRepositionUnsupportedException]
  /// ——在读卡、算 rank 之前就挡掉，不白跑一整组词典查询。
  ///
  /// [onlyNoteIds] 非 null = 只给这些 note 的卡找位置、其余卡一张都不写
  /// （[planFreshCardInsertions]；[autoOnlyFreshCards] 的那一端自动重排必须这样调，见 [apply]）。
  /// null = 整组重排（手动路径；Fushi 复习的自动重排也走它）。
  Future<AnkiRepositionPlan?> plan({
    required String deckName,
    required AnkiSettings settings,
    required AnkiRepositionRankOptions options,
    AnkiRepositionOnProgress? onProgress,
    bool Function()? shouldCancel,
    Set<int>? onlyNoteIds,
  }) async {
    if (!isSupported) return null;
    onProgress?.call(
      const AnkiRepositionProgress(stage: AnkiRepositionStage.fetch),
    );
    if (!await _repository.probeDeckReposition()) {
      throw const AnkiRepositionUnsupportedException();
    }
    final List<AnkiCardInfo> cards = await _repository.listNewCards(deckName);
    if (shouldCancel?.call() ?? false) throw const AnkiRepositionCancelled();
    // 按旧位置升序传入：同 rank 的卡保持用户原有次序。
    cards.sort((AnkiCardInfo a, AnkiCardInfo b) {
      final int byDue = a.due.compareTo(b.due);
      return byDue != 0 ? byDue : a.cardId.compareTo(b.cardId);
    });

    // 词典来源：这一轮要查的词形先用一条引擎命令查完（[_prefetchFrequencies]），
    // 下面逐卡算 rank 时只读这张表。
    Map<String, List<FushiTermResult>> frequencies =
        const <String, List<FushiTermResult>>{};
    if (options.source == AnkiRepositionSource.dictionaries) {
      final String key = <Object?>[
        await _frequencySignature(),
        (options.dictionaries.toList()..sort()).join('\u0001'),
        options.aggregate.name,
      ].join('\u0000');
      if (key != _dictionaryRanksKey) {
        _dictionaryRanks.clear();
        _dictionaryRanksKey = key;
      }
      frequencies = await _prefetchFrequencies(cards, settings);
      if (shouldCancel?.call() ?? false) throw const AnkiRepositionCancelled();
    }
    final Stopwatch slice = Stopwatch()..start();
    final Map<int, AnkiRepositionCard> byNote = <int, AnkiRepositionCard>{};
    final Map<String, AnkiNoteFieldRoles> rolesByModel =
        <String, AnkiNoteFieldRoles>{};
    final List<AnkiRepositionCard> ranked = <AnkiRepositionCard>[];
    int done = 0;
    for (final AnkiCardInfo card in cards) {
      final AnkiRepositionCard? cached = byNote[card.noteId];
      if (cached != null) {
        ranked.add(
          AnkiRepositionCard(
            card: card,
            expression: cached.expression,
            rank: cached.rank,
          ),
        );
      } else {
        final AnkiNoteFieldRoles roles = rolesByModel.putIfAbsent(
          card.modelName,
          () => resolveNoteFieldRoles(
            modelName: card.modelName,
            fieldNames: card.fields.keys,
            settings: settings,
          ),
        );
        final AnkiRepositionCard entry = AnkiRepositionCard(
          card: card,
          expression: _plain(card.fields, roles.expression),
          rank: _rankFor(card, roles, options, frequencies),
        );
        byNote[card.noteId] = entry;
        ranked.add(entry);
      }
      done++;
      final bool checkpoint = done % kYieldEvery == 0;
      if (checkpoint) {
        onProgress?.call(
          AnkiRepositionProgress(
            stage: AnkiRepositionStage.rank,
            done: done,
            total: cards.length,
          ),
        );
      }
      // 进度点也让出一次：进度条要能画出来、取消按钮要能点到。
      if (checkpoint || slice.elapsed >= kYieldBudget) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
        if (shouldCancel?.call() ?? false) {
          throw const AnkiRepositionCancelled();
        }
      }
    }
    onProgress?.call(
      AnkiRepositionProgress(
        stage: AnkiRepositionStage.rank,
        done: cards.length,
        total: cards.length,
      ),
    );
    if (onlyNoteIds != null) {
      return planFreshCardInsertions(
        deckName,
        ranked,
        freshNoteIds: onlyNoteIds,
        rareFirst: options.rareFirst,
      );
    }
    return planCardPositions(
      deckName,
      ranked,
      rareFirst: options.rareFirst,
      assignPositions: _repository.assignNewCardPositions,
    );
  }

  /// 这一轮还没有缓存 rank 的词形，一次查完：词形 → 引擎词条。
  Future<Map<String, List<FushiTermResult>>> _prefetchFrequencies(
    List<AnkiCardInfo> cards,
    AnkiSettings settings,
  ) async {
    final Map<String, AnkiNoteFieldRoles> rolesByModel =
        <String, AnkiNoteFieldRoles>{};
    final Set<String> wanted = <String>{};
    for (final AnkiCardInfo card in cards) {
      final AnkiNoteFieldRoles roles = rolesByModel.putIfAbsent(
        card.modelName,
        () => resolveNoteFieldRoles(
          modelName: card.modelName,
          fieldNames: card.fields.keys,
          settings: settings,
        ),
      );
      final String expression = _plain(card.fields, roles.expression);
      if (expression.isEmpty) continue;
      final String reading = _plain(card.fields, roles.reading);
      if (_dictionaryRanks.containsKey('$expression\u0000$reading')) continue;
      wanted.add(expression);
    }
    if (wanted.isEmpty) return const <String, List<FushiTermResult>>{};
    final List<String> expressions = wanted.toList(growable: false);
    final List<List<FushiTermResult>> results = await _lookup(expressions);
    return <String, List<FushiTermResult>>{
      for (int i = 0; i < expressions.length; i++) expressions[i]: results[i],
    };
  }

  int? _rankFor(
    AnkiCardInfo card,
    AnkiNoteFieldRoles roles,
    AnkiRepositionRankOptions options,
    Map<String, List<FushiTermResult>> frequencies,
  ) {
    switch (options.source) {
      case AnkiRepositionSource.field:
        final String? name = roles.rank;
        if (name == null) return null;
        return parseFieldRank(card.fields[name] ?? '');
      case AnkiRepositionSource.dictionaries:
        final String expression = _plain(card.fields, roles.expression);
        final String reading = _plain(card.fields, roles.reading);
        final String key = '$expression\u0000$reading';
        if (_dictionaryRanks.containsKey(key)) return _dictionaryRanks[key];
        final int? rank = dictionaryRankFor(
          expression: expression,
          reading: reading,
          options: options,
          lookup: (String e) => frequencies[e] ?? const <FushiTermResult>[],
        );
        // 词典还没装载好时查不到不代表没有词频：不缓存，下次再查。
        if (_dictionaryRanksKey?.startsWith('\u0000') != true) {
          _dictionaryRanks[key] = rank;
        }
        return rank;
    }
  }

  static String _plain(Map<String, String> fields, String? name) =>
      name == null ? '' : ankiFieldPlainText(fields[name] ?? '');

  /// 写回 [plan]：只取**要写**的卡（[AnkiRepositionPlan.needsWrite]，位置没变的
  /// 不重发），按当前新卡集合重新过滤，再落快照，再批量写位置。
  ///
  /// 重校验只要新卡 id（[BaseAnkiRepository.newCardIdsIn]），不再把整个牌组连字段
  /// 读一遍——plan 刚读过，写回前再读一次全量是纯浪费（Fushi 复习要整组物化笔记）。
  ///
  /// 为什么要重新过滤：plan 是**预览之前**算的，而预览弹窗可以开任意久，这条链路
  /// 的前提又正是「Anki 正开着」——用户完全可能在这期间去学几张。卡一旦离开新卡
  /// 队列，`due` 的语义就从「队列位置」变成「到期日」，把位置写进去等于把复习卡
  /// 打成 1970 年代到期，进度被毁；而 [undo] 也救不回来（它同样只恢复「此刻仍是
  /// 新卡」的那些）。仓储层在 `listNewCards` 里为几百毫秒的窗口做了 `type == 0`
  /// 二次校验，真正长的这个窗口反而不能不设防。
  Future<AnkiRepositionOutcome> apply(
    AnkiRepositionPlan plan, {
    AnkiRepositionOnProgress? onProgress,
    bool auto = false,
  }) async {
    // 自动路径（无人值守、没有预览）在 Anki 上只许写本机刚制的卡：已有新卡可能已在别的设备上
    // 学过、只是还没同步过来，改它的位置会刷新修改时间，同步时把那边的学习进度覆盖掉
    // （反馈 aA3fKlAm45）。不带可写集合的计划在这里直接拒绝，而不是指望调用方记得。
    if (auto && autoOnlyFreshCards && plan.writableCardIds == null) {
      throw StateError(
        'Automatic reposition must be limited to freshly mined cards '
        '(plan(onlyNoteIds: ...)); refusing to rewrite existing cards.',
      );
    }
    final List<int> moving = <int>[
      for (int i = 0; i < plan.updates.length; i++)
        if (plan.needsWrite(i)) i,
    ];
    onProgress?.call(
      AnkiRepositionProgress(
        stage: AnkiRepositionStage.fetch,
        total: moving.length,
      ),
    );
    final Set<int> stillNew = await _repository.newCardIdsIn(plan.deckName);
    final List<int> writing = <int>[
      for (final int i in moving)
        if (stillNew.contains(plan.updates[i].cardId)) i,
    ];
    final List<AnkiCardDueUpdate> updates = <AnkiCardDueUpdate>[
      for (final int i in writing) plan.updates[i],
    ];
    final int skipped = moving.length - writing.length;
    // 快照只存真的会被写的那些：撤销要回到的是「我们动过的卡」的旧位置，
    // 没动过的卡不该出现在里面。
    final List<AnkiCardDueUpdate> previous = <AnkiCardDueUpdate>[
      for (final int i in writing) plan.previous[i],
    ];
    onProgress?.call(
      AnkiRepositionProgress(
        stage: AnkiRepositionStage.write,
        total: updates.length,
      ),
    );
    final File snapshot = await _writeSnapshot(plan, previous, auto: auto);
    final AnkiCardDueWriteResult result = await _repository.setNewCardPositions(
      updates,
    );
    return AnkiRepositionOutcome(
      written: result.written,
      failures: result.failures,
      snapshot: snapshot,
      skipped: skipped,
    );
  }

  Future<File> _writeSnapshot(
    AnkiRepositionPlan plan,
    List<AnkiCardDueUpdate> previous, {
    required bool auto,
  }) async {
    final Directory dir = await _snapshotDirectory();
    final DateTime now = DateTime.now();
    final String stamp = now.toUtc().toIso8601String().replaceAll(':', '-');
    final String prefix = auto ? kAutoPrefix : kManualPrefix;
    final File file = File(p.join(dir.path, '$prefix$stamp.json'));
    final AnkiRepositionSnapshot snapshot = AnkiRepositionSnapshot(
      file: file,
      deckName: plan.deckName,
      createdAt: now,
      positions: previous,
    );
    // 先 encode 再 open：encode 抛异常时文件不会被截成零字节。
    final String body = jsonEncode(snapshot.toJson());
    await file.writeAsString(body, flush: true);
    return file;
  }

  /// [deckName] 最近一次**手动**重排的快照；没有返回 null。坏文件跳过。
  ///
  /// **不看自动重排写的快照**：撤销按钮的语义是「撤销我刚才点的那次重排」。
  /// 自动重排每批新卡就写一份，若一并参与挑选，用户手动重排后随便挖一个词，
  /// 30 秒后撤销按钮指向的就变成「自动那次之前」＝手动重排的结果本身，于是
  /// 那次手动重排**永远撤不回去了**，而按钮看起来一切正常。
  Future<AnkiRepositionSnapshot?> latestSnapshot(String deckName) async {
    final Directory dir = await _snapshotDirectory();
    AnkiRepositionSnapshot? best;
    for (final FileSystemEntity entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      if (_isAutoSnapshot(entity.path)) continue;
      AnkiRepositionSnapshot? parsed;
      try {
        parsed = AnkiRepositionSnapshot.fromJson(
          entity,
          jsonDecode(await entity.readAsString()),
        );
      } catch (e) {
        debugPrint('AnkiDeckRepositionRunner: bad snapshot ${entity.path}: $e');
        continue;
      }
      if (parsed == null || parsed.deckName != deckName) continue;
      if (best == null || parsed.createdAt.isAfter(best.createdAt)) {
        best = parsed;
      }
    }
    return best;
  }

  /// 最多保留几份**自动**快照（[pruneSnapshots] 的默认值）。
  static const int kDefaultAutoSnapshots = 20;

  /// 自动重排写的快照文件名前缀。**来源编进文件名而不是文件内容**：
  /// [latestSnapshot] 与 [pruneSnapshots] 都只需要按来源筛，编进文件名就能
  /// 零解析地筛掉——否则每次都要把每份快照的整个 `positions` 数组读进来
  /// 反序列化一遍，只为看一眼它是谁写的。
  static const String kAutoPrefix = 'reposition-auto-';

  /// 手动重排写的快照文件名前缀（沿用历史文件名，旧快照照常认）。
  static const String kManualPrefix = 'reposition-';

  static bool _isAutoSnapshot(String path) =>
      p.basename(path).startsWith(kAutoPrefix);

  /// 只保留最近 [keep] 份**自动**快照，其余删除；返回删掉的份数。
  ///
  /// 三条都是有意的：
  /// * **只删自动的**。手动快照是用户点「重排」时留下的撤销点，一份都不能被
  ///   自动路径的产物挤掉——那会让撤销按钮静默失效。
  /// * **不按牌组分组**。自动快照不参与 [latestSnapshot]（撤销只认手动的），
  ///   它们只是诊断兜底，全局留最近若干份就够；分组反而要读文件内容。
  /// * **零解析**。来源与时刻都在文件名里（`reposition-auto-<ISO 时刻>.json`，
  ///   冒号换成 `-`，字典序 == 时间序），按名字排序即可，不必把每份快照的整个
  ///   `positions` 数组反序列化一遍——自动路径无人值守地跑，那笔开销会随牌组
  ///   变大而变成每轮几 MB 的 JSON 解析。
  Future<int> pruneSnapshots({int keep = kDefaultAutoSnapshots}) async {
    if (keep < 0) return 0;
    final Directory dir = await _snapshotDirectory();
    final List<String> autoSnapshots = <String>[
      for (final FileSystemEntity e in dir.listSync())
        if (e is File && e.path.endsWith('.json') && _isAutoSnapshot(e.path))
          e.path,
    ];
    if (autoSnapshots.length <= keep) return 0;
    // 文件名里的 ISO 时刻字典序即时间序，新的在后。
    autoSnapshots.sort();
    int deleted = 0;
    for (final String path in autoSnapshots.sublist(
      0,
      autoSnapshots.length - keep,
    )) {
      try {
        await File(path).delete();
        deleted++;
      } catch (e) {
        debugPrint('AnkiDeckRepositionRunner: cannot delete $path: $e');
      }
    }
    return deleted;
  }

  /// 把 [snapshot] 里的旧位置写回去——**只恢复此刻仍是新卡的那些**（快照之后
  /// 学过的卡 `due` 已经是日期，写位置进去就是毁进度）。成功后删掉快照文件。
  Future<AnkiRepositionUndoOutcome> undo(
    AnkiRepositionSnapshot snapshot,
  ) async {
    final Set<int> stillNew = await _repository.newCardIdsIn(snapshot.deckName);
    final List<AnkiCardDueUpdate> restorable = <AnkiCardDueUpdate>[
      for (final AnkiCardDueUpdate u in snapshot.positions)
        if (stillNew.contains(u.cardId)) u,
    ];
    final AnkiCardDueWriteResult result = await _repository.setNewCardPositions(
      restorable,
    );
    // 一张都没恢复就删快照 = 把唯一的后悔药静默销毁。restorable 为空时仓储层
    // 直接 early return（written=0, failures={}），hasFailures 是 false —— 只要
    // listNewCards 这一刻因为任何原因（卡组改名、连接抖动、用户手动动过）没返回
    // 这些卡，快照就没了。必须真的写成功过才删。
    if (result.written > 0 && !result.hasFailures) {
      try {
        await snapshot.file.delete();
      } on FileSystemException catch (e) {
        debugPrint('AnkiDeckRepositionRunner: delete snapshot failed: $e');
      }
    }
    return AnkiRepositionUndoOutcome(
      restored: result.written,
      skipped: snapshot.positions.length - restorable.length,
      failures: result.failures,
    );
  }
}
