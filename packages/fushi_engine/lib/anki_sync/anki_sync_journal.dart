import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fushi_core/fushi_core.dart' show copyFileToDisk;
import 'package:path/path.dart' as p;

/// 一条旧日志（没有字段名）认领不了同名笔记类型此刻的字段：制卡后笔记类型改过，
/// 位置语义不再成立。[message] 告诉用户怎么修，原样进日志的失败原因。
class AnkiSyncFieldNamesUnadoptable implements Exception {
  const AnkiSyncFieldNamesUnadoptable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一张已经渲染好、可以直接交给 `add_note` 的卡。
class AnkiSyncNote {
  const AnkiSyncNote({
    required this.notetype,
    required this.deck,
    required this.fields,
    this.fieldNames,
    this.tags = const <String>[],
    this.media = const <(String, String)>[],
    this.allowDuplicate = false,
  });

  factory AnkiSyncNote.fromJson(Map<String, Object?> json) => AnkiSyncNote(
    notetype: json['notetype']! as String,
    deck: json['deck']! as String,
    fields: <String>[
      for (final Object? f in json['fields']! as List) f! as String,
    ],
    fieldNames: (json['fieldNames'] as List?)?.cast<String>(),
    tags: <String>[for (final Object? t in json['tags']! as List) t! as String],
    media: <(String, String)>[
      for (final Object? m in json['media']! as List)
        if (m case [final String name, final String path]) (name, path),
    ],
    allowDuplicate: json['allowDuplicate'] == true,
  );

  final String notetype;
  final String deck;

  /// 按笔记类型字段顺序排好的值。
  final List<String> fields;

  /// 与值一一对应的制卡时字段名。只有旧日志没有这份身份信息，重放前由
  /// [adoptingFieldNames] 补上；补不上的不重放。
  final List<String>? fieldNames;

  /// 旧日志条目（没有字段名）认领 [current]——同名笔记类型此刻的字段——作为自己的
  /// 字段名。这些卡是按「第 i 个值写进第 i 个字段」制的，字段个数对得上时这就是它
  /// 当时的写法；认领结果落进日志（[AnkiSyncJournal.rewriteNote]），之后与新条目
  /// 一样按字段名身份重放（[orderedFor]），不再有第二种语义。
  ///
  /// 个数对不上 = 笔记类型在制卡之后改过，位置语义已经不成立：抛
  /// [AnkiSyncFieldNamesUnadoptable] 说明差在哪，条目留在日志里带着这句原因，不盲写。
  /// 已有字段名的原样返回。
  AnkiSyncNote adoptingFieldNames(List<String> current) {
    if (fieldNames != null) return this;
    if (current.length != fields.length ||
        current.toSet().length != current.length) {
      throw AnkiSyncFieldNamesUnadoptable(
        'This card was made before Fushi recorded field names, with '
        '${fields.length} field values, but the note type "$notetype" now has '
        '${current.length} fields. Restore the note type to ${fields.length} '
        'fields in Anki and sync again, or discard the card.',
      );
    }
    return AnkiSyncNote(
      notetype: notetype,
      deck: deck,
      fields: fields,
      fieldNames: List<String>.unmodifiable(current),
      tags: tags,
      media: media,
      allowDuplicate: allowDuplicate,
    );
  }

  /// 当前库可能已经整库替换，绝不可拿旧下标直接写入。
  List<String> orderedFor(List<String> current) {
    final List<String>? names = fieldNames;
    if (names == null ||
        names.length != fields.length ||
        names.toSet().length != names.length ||
        current.toSet().length != current.length ||
        current.isEmpty ||
        !current.toSet().containsAll(names)) {
      throw StateError(
        'Cannot safely match fields for "$notetype". Check the note type in Anki.',
      );
    }
    final Map<String, String> values = Map<String, String>.fromIterables(
      names,
      fields,
    );
    return <String>[for (final String name in current) values[name] ?? ''];
  }

  final List<String> tags;

  /// （Anki 媒体名, 本地源路径）。媒体名按内容哈希，同名即同内容。
  final List<(String, String)> media;

  /// 用户这次明确要「新增为重复卡」：重放时不做查重。
  final bool allowDuplicate;

  AnkiSyncNote withMedia(List<(String, String)> media) => AnkiSyncNote(
    notetype: notetype,
    deck: deck,
    fields: fields,
    fieldNames: fieldNames,
    tags: tags,
    media: media,
    allowDuplicate: allowDuplicate,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'notetype': notetype,
    'deck': deck,
    'fields': fields,
    if (fieldNames != null) 'fieldNames': fieldNames,
    'tags': tags,
    'media': <List<String>>[
      for (final (String name, String path) in media) <String>[name, path],
    ],
    'allowDuplicate': allowDuplicate,
  };
}

/// 日志里的一条：一张**还没被同步确认**的卡。
class AnkiSyncJournalEntry {
  const AnkiSyncJournalEntry({
    required this.id,
    required this.createdAt,
    required this.note,
    this.noteId,
    this.guid,
    this.lastError,
    this.mediaOnly = false,
  });

  factory AnkiSyncJournalEntry.fromJson(Map<String, Object?> json) =>
      AnkiSyncJournalEntry(
        id: json['id']! as String,
        createdAt: (json['createdAt']! as num).toInt(),
        note: AnkiSyncNote.fromJson(
          (json['note']! as Map).cast<String, Object?>(),
        ),
        noteId: (json['noteId'] as num?)?.toInt(),
        guid: json['guid'] as String?,
        lastError: json['lastError'] as String?,
        mediaOnly: json['mediaOnly'] == true,
      );

  final String id;
  final int createdAt;
  final AnkiSyncNote note;

  /// 最近一次写进本地库拿到的 note id。它**不**说明卡此刻还在库里（整库下载会冲掉），
  /// 是否在库里每次都向 helper 核对（`existing_notes`）；null = 还没写进去。
  final int? noteId;

  /// 那张笔记的 guid（跨同步不变）。核对「还在不在」按 (note id, guid)：
  /// 字段内容会被 rslib 规范化，不能拿来比。
  final String? guid;

  /// 最近一次写进本地库失败的原因（下次打开 / 同步时再试）。
  final String? lastError;

  /// 集合已确认，只有附件还需要同步。不得再用此记录重写笔记。
  final bool mediaOnly;

  String get firstField => note.fields.isEmpty ? '' : note.fields.first;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'createdAt': createdAt,
    'note': note.toJson(),
    if (noteId != null) 'noteId': noteId,
    if (guid != null) 'guid': guid,
    if (lastError != null) 'lastError': lastError,
    if (mediaOnly) 'mediaOnly': true,
  };
}

/// 「未同步的卡」日志：Fushi 这边的真相源。
///
/// 本地 collection 不可信——服务器要求整库同步时，整库下载会**静默丢掉**本地还没推上去
/// 的卡。所以每张卡先进日志、再进本地库；只有「同步成功之后，它的 note id 确实还在
/// 本地库里」才出日志；不在的一律重新写进去再同步。
///
/// 一条一个文件（`<dir>/<id>.json`，`.tmp` → rename 原子写），媒体复制进
/// `<dir>/media/`（内容哈希名，天然去重），不依赖制卡时那些临时文件还在不在。
/// 所有读写串行（[_locked]）：清理媒体不会删掉正在写入的条目的媒体；Windows 上
/// 覆盖一个正被读的文件会失败，读写也不能并发。
class AnkiSyncJournal {
  AnkiSyncJournal(this.dir, {int Function()? clock})
    : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Directory dir;
  final int Function() _clock;
  static final Random _random = Random.secure();
  Future<void> _tail = Future<void>.value();

  Directory get _mediaDir => Directory(p.join(dir.path, 'media'));

  /// 写一条（还不在本地库里）。媒体先复制进日志目录，条目里的路径随之改指那里。
  Future<AnkiSyncJournalEntry> append(AnkiSyncNote note) => _locked(() async {
    await _mediaDir.create(recursive: true);
    final List<(String, String)> media = <(String, String)>[];
    for (final (String name, String source) in note.media) {
      final File target = File(p.join(_mediaDir.path, name));
      if (!target.existsSync()) {
        final File tmp = File('${target.path}.tmp');
        await copyFileToDisk(File(source), tmp.path);
        await tmp.rename(target.path);
      }
      media.add((name, target.path));
    }
    final AnkiSyncJournalEntry entry = AnkiSyncJournalEntry(
      id: _newId(),
      createdAt: _clock(),
      note: note.withMedia(media),
    );
    await _write(entry);
    return entry;
  });

  /// 写进了本地库（或查到库里已有同词卡），笔记为 [noteId] / [guid]。
  Future<void> markAdded(AnkiSyncJournalEntry entry, int noteId, String guid) =>
      _locked(
        () => _write(
          AnkiSyncJournalEntry(
            id: entry.id,
            createdAt: entry.createdAt,
            note: entry.note,
            noteId: noteId,
            guid: guid,
          ),
        ),
      );

  /// 写进本地库（或补附件）失败：记下原因，条目留着下次再试。只等附件的条目仍只等附件，
  /// 不能因为记了一次错就变回「要重写笔记」（那会在服务器上多出一张重复卡）。
  Future<void> markFailed(AnkiSyncJournalEntry entry, String error) => _locked(
    () => _write(
      AnkiSyncJournalEntry(
        id: entry.id,
        createdAt: entry.createdAt,
        note: entry.note,
        noteId: entry.noteId,
        guid: entry.guid,
        lastError: error,
        mediaOnly: entry.mediaOnly,
      ),
    ),
  );

  /// 换掉条目里的卡（旧条目补字段名），其余状态原样保留；返回落盘后的条目。
  Future<AnkiSyncJournalEntry> rewriteNote(
    AnkiSyncJournalEntry entry,
    AnkiSyncNote note,
  ) => _locked(() async {
    final AnkiSyncJournalEntry next = AnkiSyncJournalEntry(
      id: entry.id,
      createdAt: entry.createdAt,
      note: note,
      noteId: entry.noteId,
      guid: entry.guid,
      lastError: entry.lastError,
      mediaOnly: entry.mediaOnly,
    );
    await _write(next);
    return next;
  });

  /// 全部条目，按写入先后。读不出的文件跳过（它们不会被 [remove] 删掉，留给人看）。
  Future<List<AnkiSyncJournalEntry>> entries() => _locked(_entries);

  Future<int> count() async => (await entries()).length;

  /// 笔记和附件分开确认。原子替换成只等附件的记录，在媒体同步
  /// 成功前继续持有日志内的附件，换号与登出保护也能看到它。
  Future<void> confirm(Set<String> confirmed, {required bool mediaSynced}) =>
      _locked(() async {
        final List<String> done = <String>[];
        for (final AnkiSyncJournalEntry entry in await _entries()) {
          if (entry.mediaOnly) {
            if (mediaSynced) done.add(entry.id);
          } else if (confirmed.contains(entry.id)) {
            if (mediaSynced || entry.note.media.isEmpty) {
              done.add(entry.id);
            } else {
              await _write(
                AnkiSyncJournalEntry(
                  id: entry.id,
                  createdAt: entry.createdAt,
                  note: entry.note,
                  noteId: entry.noteId,
                  guid: entry.guid,
                  mediaOnly: true,
                ),
              );
            }
          }
        }
        await _remove(done);
      });

  /// 出日志（同步确认 / 加卡失败回滚 / 用户放弃），再清掉没有条目引用的媒体。
  Future<void> remove(Iterable<String> ids) => _locked(() => _remove(ids));

  Future<void> _remove(Iterable<String> ids) async {
    for (final String id in ids) {
      final File f = File(p.join(dir.path, '$id.json'));
      if (f.existsSync()) await f.delete();
    }
    if (!_mediaDir.existsSync()) return;
    final Set<String> kept = <String>{
      for (final AnkiSyncJournalEntry e in await _entries())
        for (final (String name, String _) in e.note.media) name,
    };
    for (final FileSystemEntity f in _mediaDir.listSync()) {
      if (f is File && !kept.contains(p.basename(f.path))) await f.delete();
    }
  }

  Future<List<AnkiSyncJournalEntry>> _entries() async {
    if (!dir.existsSync()) return const <AnkiSyncJournalEntry>[];
    final List<AnkiSyncJournalEntry> out = <AnkiSyncJournalEntry>[];
    for (final FileSystemEntity f in dir.listSync()) {
      if (f is! File || !f.path.endsWith('.json')) continue;
      try {
        out.add(
          AnkiSyncJournalEntry.fromJson(
            (jsonDecode(await f.readAsString()) as Map).cast<String, Object?>(),
          ),
        );
      } catch (_) {
        continue;
      }
    }
    out.sort(
      (AnkiSyncJournalEntry a, AnkiSyncJournalEntry b) =>
          a.createdAt.compareTo(b.createdAt),
    );
    return out;
  }

  Future<T> _locked<T>(Future<T> Function() action) {
    final Future<T> run = _tail.then((_) => action());
    _tail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _write(AnkiSyncJournalEntry entry) async {
    await dir.create(recursive: true);
    final File target = File(p.join(dir.path, '${entry.id}.json'));
    final File tmp = File('${target.path}.tmp');
    await tmp.writeAsString(jsonEncode(entry.toJson()), flush: true);
    await tmp.rename(target.path);
  }

  String _newId() {
    final StringBuffer b = StringBuffer();
    for (int i = 0; i < 16; i++) {
      b.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return b.toString();
  }
}
