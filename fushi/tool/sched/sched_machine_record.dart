// A small JSON record every scheduler on this machine shares (a remote
// slot's, sched_remote_claims.dart; a remote node's, sched_remote_nodes.dart),
// kept so that no crash can lose it.
//
// Two copies, `<stem>.a.json` and `<stem>.b.json`, each
// `{"seq": <n>, "sum": <sha256 of data>, "data": "<the record as JSON text>"}`.
// A write goes to the copy that does NOT hold the newest valid record, with
// the next sequence number; a read takes the valid copy with the highest
// sequence number. A write cut short by a crash (a copy truncated, half
// written) fails its checksum and is passed over, so the record read is the
// last one written whole -- never an empty one. Writers are serialized by
// their caller (the slot's claim, the node's write lock); readers need no
// lock. Written in place, not renamed over: on Windows a rename onto a file
// a reader has open fails.
//
// 2026-12-04 (review of #4869): the slot record was one file written in
// place; a crash in the middle of that write left it empty, the slot's
// tenure was forgotten and the next take under a new one met this
// machine's own lock as busy.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

/// One shared record ([stem] without the `.a.json` / `.b.json` ending).
class SchedMachineRecord {
  SchedMachineRecord(this.stem);

  final String stem;

  File get _a => File('$stem.a.json');
  File get _b => File('$stem.b.json');

  /// The newest record written whole, with its sequence number; null when
  /// there is none.
  ({int seq, Object? data})? read() {
    final ({int seq, Object? data})? a = _readCopy(_a);
    final ({int seq, Object? data})? b = _readCopy(_b);
    if (a == null) return b;
    if (b == null) return a;
    return b.seq > a.seq ? b : a;
  }

  /// Writes [data] as the next record; returns its sequence number. Only
  /// one writer at a time (the caller's lock).
  int write(Object? data) {
    final ({int seq, Object? data})? a = _readCopy(_a);
    final ({int seq, Object? data})? b = _readCopy(_b);
    final int newest = <int>[a?.seq ?? 0, b?.seq ?? 0].reduce(_max);
    // The copy not holding the newest valid record (an invalid one counts
    // as holding nothing).
    final File target = (a != null && a.seq == newest && newest > 0) ? _b : _a;
    final String text = jsonEncode(data);
    final int seq = newest + 1;
    target.parent.createSync(recursive: true);
    target.writeAsStringSync(
      jsonEncode(<String, Object?>{
        'seq': seq,
        'sum': _sum(text),
        'data': text,
      }),
      flush: true,
    );
    return seq;
  }

  static int _max(int x, int y) => x > y ? x : y;

  static String _sum(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  static ({int seq, Object? data})? _readCopy(File f) {
    try {
      final Object? outer = jsonDecode(f.readAsStringSync());
      if (outer is! Map) return null;
      final Object? seq = outer['seq'];
      final Object? sum = outer['sum'];
      final Object? text = outer['data'];
      if (seq is! int || sum is! String || text is! String) return null;
      if (_sum(text) != sum) return null;
      return (seq: seq, data: jsonDecode(text));
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }
}

/// [known] -- every key the writing code knows, as it would write them --
/// over what the record held [before]: the keys of [before] this code does
/// not know (a newer scheduler generation's) are written back as they
/// were, so no generation drops what a newer one keeps in a record they
/// share. Only for generations from this one on: an older one writes its
/// own keys only (BUG-5975 review: a generation 37 daemon wrote a node's
/// record without the quarantine generation 38 kept there). A newer
/// generation therefore keeps what an older one must not drop in a record
/// of its own (see sched_remote_nodes.dart, sched_remote_claims.dart).
Map<String, Object?> schedKeepUnknown(
  Object? before,
  Map<String, Object?> known,
) => <String, Object?>{
  if (before is Map)
    for (final MapEntry<Object?, Object?> e in before.entries)
      if (e.key is String && !known.containsKey(e.key))
        e.key! as String: e.value,
  ...known,
};
