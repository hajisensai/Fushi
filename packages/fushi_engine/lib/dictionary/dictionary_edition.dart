/// 词典的「版次」：同名 / 改名的两份谁新谁旧、谁替代了谁（反馈 ZHr8nhs8vF）。
///
/// 同步此前只比名字：名字带日期的词典更新后两份都留着，名字不变的新版永远传不过去。版次把
/// 判断需要的事实收在一处，随词典自己的元数据走（`dictionary_metadata.metadataJson`，同步包
/// 原样带着它），云盘、互联、单本传输、无头服务端都从这里推导，不各写一份判据。
///
/// 事实只有两种来源，都不靠猜：
/// - 更新 / 覆盖导入时当场记下「这一份替代了哪一份」（[DictionaryEdition.supersedes]）；
/// - 版本号写法完全相同、只有数字不同时比数字（[compareDictionaryRevisions]）。
/// 两条都定不下来就是 [DictionaryEditionOrder.undecided]，两边都不动。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_core/fushi_core.dart' show DictionaryMetaRow;
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/utils/archive/zip_central_directory.dart';
import 'package:path/path.dart' as p;

/// `metadataJson` 里「这一份替代过的版次」的键；值是 JSON 数组的文本（元数据是
/// `String → String`）。
const String kDictSupersedesKey = 'supersedes';

/// `metadataJson` 里导入来源文件内容摘要的键（[dictionaryArchiveDigest]）。
const String kDictContentDigestKey = 'contentDigest';

/// 一份词典最多记住多少个被它替代过的版次。
const int kMaxSupersededEditions = 32;

/// 两个同名版次的先后。
enum DictionaryEditionOrder {
  /// 同一份。
  same,

  /// 左边是新版。
  newer,

  /// 左边是旧版。
  older,

  /// 不是同一份，但分不出先后。
  undecided,
}

/// 一份词典的版次。
class DictionaryEdition {
  const DictionaryEdition({
    required this.name,
    this.revision,
    this.indexDigest,
    this.contentDigest,
    this.supersedes = const <DictionaryEdition>[],
  });

  /// 由元数据列 [metadataJson] 还原；[indexDigest] 要读磁盘，由调用方给
  /// （[readInstalled]）。
  factory DictionaryEdition.fromMetadata(
    String name,
    String metadataJson, {
    String? indexDigest,
  }) {
    Map<Object?, Object?> metadata = const <Object?, Object?>{};
    try {
      final Object? decoded = jsonDecode(metadataJson);
      if (decoded is Map) metadata = decoded;
    } on FormatException {
      // 畸形元数据：当作什么都没声明。
    }
    return DictionaryEdition(
      name: name,
      revision: _text(metadata['revision']),
      indexDigest: indexDigest,
      contentDigest: _text(metadata[kDictContentDigestKey]),
      supersedes: _decodeSupersedes(metadata[kDictSupersedesKey]),
    );
  }

  /// 对端 / 云盘旁注里的版次。
  @remoteJsonParser
  static DictionaryEdition fromJson(Map<String, Object?> json) =>
      DictionaryEdition(
        name: json['name']?.toString() ?? '',
        revision: _text(json['revision']),
        indexDigest: _text(json['indexDigest']),
        contentDigest: _text(json['contentDigest']),
        supersedes: _parseSupersedes(json[kDictSupersedesKey]),
      );

  /// 本机装着的 [row]：元数据 + 磁盘上 `index.json` 的摘要。
  static Future<DictionaryEdition> readInstalled(
    DictionaryMetaRow row,
    Directory resourceRoot,
  ) async => DictionaryEdition.fromMetadata(
    row.name,
    row.metadataJson,
    indexDigest: await readDictionaryIndexDigest(
      Directory(p.join(resourceRoot.path, row.name)),
    ),
  );

  /// 词典真名（表主键 = 目录名）。
  final String name;

  /// 包自己声明的版本号；没有为 null。
  final String? revision;

  /// `index.json`（标题、作者、说明、版本……）的规范化摘要（[dictionaryIndexDigest]）。
  /// 同一个包在哪台设备导入都一样；名字和版本号撞上的另一本词典不一样。
  final String? indexDigest;

  /// 导入来源文件的内容摘要；这个键出现之前导入的没有。
  final String? contentDigest;

  /// 被这一份直接或间接替代过的版次，新的在前。里面的条目自己不再带这一列。
  final List<DictionaryEdition> supersedes;

  /// [other] 与这一份是不是同一份内容：名字、版本号相同，双方都知道的摘要也相同。
  bool matches(DictionaryEdition other) =>
      name == other.name &&
      revision == other.revision &&
      _agree(indexDigest, other.indexDigest) &&
      _agree(contentDigest, other.contentDigest);

  /// 这一份替代过 [other] 吗。
  bool supersedesEdition(DictionaryEdition other) =>
      supersedes.any((DictionaryEdition e) => e.matches(other));

  /// 装好这一份之后可以把 [other] 删掉吗：替代记录里有它，且 `index.json` 摘要**两边都
  /// 知道并且相同**。只凭名字和版本号对上不删——那可能是用户自己导入的另一本。
  bool mayRemove(DictionaryEdition other) =>
      other.indexDigest != null &&
      supersedes.any(
        (DictionaryEdition e) =>
            e.indexDigest == other.indexDigest && e.matches(other),
      );

  /// 与同名的 [other] 比先后。
  DictionaryEditionOrder orderAgainst(DictionaryEdition other) {
    final bool over = supersedesEdition(other);
    final bool under = other.supersedesEdition(this);
    // 双方都说自己替代了对方：回退过旧版，或本来就是同一份（替代记录随包走）。
    if (over != under) {
      return over ? DictionaryEditionOrder.newer : DictionaryEditionOrder.older;
    }
    if (matches(other)) return DictionaryEditionOrder.same;
    if (over) return DictionaryEditionOrder.undecided;
    final int? byRevision = compareDictionaryRevisions(
      revision,
      other.revision,
    );
    if (byRevision == null || byRevision == 0) {
      return DictionaryEditionOrder.undecided;
    }
    return byRevision > 0
        ? DictionaryEditionOrder.newer
        : DictionaryEditionOrder.older;
  }

  /// 换掉 [replaced] 装上这一份之后，这一份该记的替代记录：被换掉的那几份、它们各自替代过
  /// 的、以及包里本来就带着的。确定与这一份是同一份的（原样重导）不记。
  DictionaryEdition replacing(Iterable<DictionaryEdition> replaced) {
    final List<DictionaryEdition> lineage = <DictionaryEdition>[];
    void add(DictionaryEdition e) {
      if (lineage.length >= kMaxSupersededEditions || _surelySame(e)) return;
      if (lineage.any((DictionaryEdition k) => k._sameRecord(e))) return;
      lineage.add(e._bare());
    }

    replaced.forEach(add);
    supersedes.forEach(add);
    for (final DictionaryEdition e in replaced) {
      e.supersedes.forEach(add);
    }
    return DictionaryEdition(
      name: name,
      revision: revision,
      indexDigest: indexDigest,
      contentDigest: contentDigest,
      supersedes: lineage,
    );
  }

  /// 替代记录写进元数据的文本；没有记录为 null（不写键）。
  String? get supersedesMetadata => supersedes.isEmpty
      ? null
      : jsonEncode(<Object?>[
          for (final DictionaryEdition e in supersedes) e.toJson(),
        ]);

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'revision': ?revision,
    'indexDigest': ?indexDigest,
    'contentDigest': ?contentDigest,
    if (supersedes.isNotEmpty)
      kDictSupersedesKey: <Object?>[
        for (final DictionaryEdition e in supersedes) e.toJson(),
      ],
  };

  /// 整个版次（含替代记录）的短标识：两端相同就不用读内容。
  String get fingerprint => sha256
      .convert(utf8.encode(jsonEncode(toJson())))
      .toString()
      .substring(0, 16);

  bool _surelySame(DictionaryEdition e) =>
      matches(e) &&
      (revision != null ||
          (contentDigest != null && contentDigest == e.contentDigest));

  bool _sameRecord(DictionaryEdition e) =>
      name == e.name &&
      revision == e.revision &&
      indexDigest == e.indexDigest &&
      contentDigest == e.contentDigest;

  DictionaryEdition _bare() => supersedes.isEmpty
      ? this
      : DictionaryEdition(
          name: name,
          revision: revision,
          indexDigest: indexDigest,
          contentDigest: contentDigest,
        );
}

bool _agree(String? a, String? b) => a == null || b == null || a == b;

String? _text(Object? value) {
  if (value is! String) return null;
  final String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

List<DictionaryEdition> _decodeSupersedes(Object? raw) {
  if (raw is! String) return const <DictionaryEdition>[];
  try {
    return _parseSupersedes(jsonDecode(raw));
  } on FormatException {
    return const <DictionaryEdition>[];
  }
}

List<DictionaryEdition> _parseSupersedes(Object? raw) => <DictionaryEdition>[
  if (raw is List)
    for (final Object? e in raw.take(kMaxSupersededEditions))
      if (e is Map && _text(e['name']) != null)
        DictionaryEdition(
          name: _text(e['name'])!,
          revision: _text(e['revision']),
          indexDigest: _text(e['indexDigest']),
          contentDigest: _text(e['contentDigest']),
        ),
];

final RegExp _digits = RegExp('[0-9]+');

/// 数字之间只许是这些分隔符：夹着字母的（提交哈希、`1a2b`）数字没有先后含义。
final RegExp _revisionSeparator = RegExp(r'^[\s._:/+TZ-]+$');

/// 两个版本号的先后（-1 / 0 / 1，`a > b` 为 1）；写法不同、没有数字或数字不表示先后时为 null。
///
/// 只比「去掉数字后一模一样」的两个：`2026-05-17` 与 `2026-06-01`、`JMdict.3.1` 与
/// `JMdict.3.12`。`20260517` 与 `2026-05-17` 这种不同写法不比，免得比出反的。
int? compareDictionaryRevisions(String? a, String? b) {
  if (a == null || b == null) return null;
  final List<String> textA = a.split(_digits);
  final List<String> textB = b.split(_digits);
  if (textA.length < 2 || textA.length != textB.length) return null;
  for (int i = 0; i < textA.length; i++) {
    if (textA[i] != textB[i]) return null;
    final bool between = i > 0 && i < textA.length - 1;
    if (between && !_revisionSeparator.hasMatch(textA[i])) return null;
  }
  final List<BigInt> numbersA = _numbersOf(a);
  final List<BigInt> numbersB = _numbersOf(b);
  for (int i = 0; i < numbersA.length; i++) {
    final int order = numbersA[i].compareTo(numbersB[i]);
    if (order != 0) return order.sign;
  }
  return 0;
}

List<BigInt> _numbersOf(String revision) => <BigInt>[
  for (final RegExpMatch m in _digits.allMatches(revision)) BigInt.parse(m[0]!),
];

/// `index.json` 文本的规范化摘要：键排序、去掉空值与 `false`（导入器版本不同会多写 / 少写
/// 默认值）。不是 JSON 对象时按原文摘要。
String dictionaryIndexDigest(String indexJson) {
  String canonical = indexJson;
  try {
    final Object? decoded = jsonDecode(indexJson);
    if (decoded is Map) canonical = jsonEncode(_canonical(decoded));
  } on FormatException {
    // 按原文摘要。
  }
  return sha256.convert(utf8.encode(canonical)).toString().substring(0, 32);
}

Object? _canonical(Object? value) {
  if (value is Map) {
    final List<String> keys = <String>[
      for (final Object? k in value.keys)
        if (!_isBlank(value[k])) '$k',
    ]..sort();
    return <String, Object?>{
      for (final String k in keys) k: _canonical(value[k]),
    };
  }
  if (value is List) {
    return <Object?>[for (final Object? v in value) _canonical(v)];
  }
  return value;
}

bool _isBlank(Object? v) =>
    v == null ||
    v == false ||
    v == '' ||
    (v is List && v.isEmpty) ||
    (v is Map && v.isEmpty);

/// 已装词典目录 [directory] 的 `index.json` 摘要；没有 / 读不了为 null。
Future<String?> readDictionaryIndexDigest(Directory directory) async {
  try {
    return dictionaryIndexDigest(
      utf8.decode(
        await File(p.join(directory.path, 'index.json')).readAsBytes(),
        allowMalformed: true,
      ),
    );
  } on FileSystemException {
    return null;
  }
}

/// 导入来源文件的内容摘要。zip 取中央目录里每个条目的（名字、CRC、大小），重新打包、换压缩
/// 级别不影响结果；其它格式取大小与首尾各 64 KiB。读不了为 null（只是少一条判据）。
Future<String?> dictionaryArchiveDigest(File archive) async {
  RandomAccessFile? file;
  try {
    file = await archive.open();
    final RandomAccessFile input = file;
    final int length = await input.length();
    Future<Uint8List> read(int offset, int count) async {
      await input.setPosition(offset);
      return input.read(count);
    }

    if (p.extension(archive.path).toLowerCase() == '.zip') {
      final List<ZipCentralDirectoryEntry> entries =
          await readZipCentralDirectory(length: length, read: read);
      final List<String> lines = <String>[
        for (final ZipCentralDirectoryEntry e in entries)
          if (!e.name.endsWith('/')) '${e.name}\u0000${e.crc32}\u0000${e.size}',
      ]..sort();
      return _digestOf(utf8.encode('zip\n${lines.join('\n')}'));
    }
    const int sample = 64 * 1024;
    final int tail = length > sample ? length - sample : 0;
    return _digestOf(<int>[
      ...utf8.encode('file\n$length\n'),
      ...await read(0, sample),
      ...await read(tail, sample),
    ]);
  } on ZipCentralDirectoryException {
    return null;
  } on FileSystemException {
    return null;
  } finally {
    await file?.close();
  }
}

String _digestOf(List<int> bytes) =>
    sha256.convert(bytes).toString().substring(0, 32);

/// 两端词典清单对出来的搬运计划（只算名字；方向裁剪与能不能打包由调用方定）。
class DictionaryTransferPlan {
  const DictionaryTransferPlan({
    required this.pulls,
    required this.pushes,
    required this.updatesRemote,
    required this.undecided,
  });

  /// 该拉的：本机没有的，和远端是新版的同名词典。
  final List<String> pulls;

  /// 该推的：远端没有的，和本机是新版的同名词典。
  final List<String> pushes;

  /// [pushes] 里远端已有同名旧版的那些（要覆盖它）。
  final Set<String> updatesRemote;

  /// 两边都有、内容不同又分不出先后的：不动，如实报给用户。
  final List<String> undecided;
}

/// 算 [local] 与 [remote] 之间该搬哪些词典。
///
/// 已被另一份替代的旧版两个方向都不搬：替代它的那份不论在哪一端，搬过去就是把旧版放回去。
/// [lost]：本机登记着、文件丢了的词典名，照拉（恢复），不参与比较。
/// [unread]：版次读不出来的远端词典名：两边都有的不动；只在远端的，被谁的替代记录点过名就
/// 不拉回来，否则照拉。
DictionaryTransferPlan planDictionaryTransfer({
  required Map<String, DictionaryEdition> local,
  required Map<String, DictionaryEdition> remote,
  Set<String> lost = const <String>{},
  Set<String> unread = const <String>{},
}) {
  final List<DictionaryEdition> all = <DictionaryEdition>[
    for (final DictionaryEdition e in local.values)
      if (!lost.contains(e.name)) e,
    ...remote.values,
  ];
  // 同名的先后由 orderAgainst 定，这里只看「被另一个名字的替代」。
  bool retired(DictionaryEdition e) => all.any(
    (DictionaryEdition other) =>
        other.name != e.name &&
        (unread.contains(e.name)
            ? other.supersedes.any((DictionaryEdition s) => s.name == e.name)
            : other.supersedesEdition(e) && !e.supersedesEdition(other)),
  );

  final List<String> pulls = <String>[];
  final List<String> pushes = <String>[];
  final Set<String> updatesRemote = <String>{};
  final List<String> undecided = <String>[];
  for (final MapEntry<String, DictionaryEdition> r in remote.entries) {
    final DictionaryEdition? mine = local[r.key];
    if (lost.contains(r.key)) {
      pulls.add(r.key);
    } else if (mine == null) {
      if (!retired(r.value)) pulls.add(r.key);
    } else if (!unread.contains(r.key)) {
      switch (r.value.orderAgainst(mine)) {
        case DictionaryEditionOrder.newer:
          pulls.add(r.key);
        case DictionaryEditionOrder.older:
          pushes.add(r.key);
          updatesRemote.add(r.key);
        case DictionaryEditionOrder.undecided:
          undecided.add(r.key);
        case DictionaryEditionOrder.same:
      }
    }
  }
  for (final MapEntry<String, DictionaryEdition> l in local.entries) {
    if (lost.contains(l.key) || remote.containsKey(l.key)) continue;
    if (!retired(l.value)) pushes.add(l.key);
  }
  return DictionaryTransferPlan(
    pulls: pulls,
    pushes: pushes,
    updatesRemote: updatesRemote,
    undecided: undecided,
  );
}
