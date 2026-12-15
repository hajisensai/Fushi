import 'package:fushi_anki/fushi_anki_core.dart';

/// Strict wire decoding for source edits; malformed snapshots never become an
/// empty original that could bypass the host's field-conflict checks.
AnkiSourceNote decodeRemoteSourceNote(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Invalid source note');
  }
  final Object? sourceId = value['sourceId'];
  final Object? noteId = value['noteId'];
  if (sourceId is! String || noteId is! int || noteId <= 0) {
    throw const FormatException('Invalid source note identity');
  }
  CardSourceLink.validateSourceId(sourceId);
  // 句柄连同收藏（拍板台 pr5240a）：没带收藏的旧对端解出收藏不明的句柄，主机写前
  // 按句柄比对时一律不认（不会写到主机此刻那份收藏里同号的别的笔记）。
  return AnkiSourceNote(
    sourceId: sourceId,
    note: AnkiNoteHandle.fromMap(value)!,
    fields: decodeRemoteSourceFields(value['fields']),
  );
}

Map<String, String> decodeRemoteSourceFields(Object? value) {
  if (value is! Map ||
      value.keys.any((Object? key) => key is! String) ||
      value.values.any((Object? field) => field is! String)) {
    throw const FormatException('Invalid source note fields');
  }
  return Map<String, String>.from(value);
}

Map<String, dynamic> encodeRemoteSourceNote(AnkiSourceNote note) =>
    <String, dynamic>{
      'sourceId': note.sourceId,
      ...note.note.toJson(),
      'fields': note.fields,
    };
