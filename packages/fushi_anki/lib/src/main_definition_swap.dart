import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;

import 'anki_models.dart';
import 'anki_note_handle.dart';
import 'mining_request_overrides.dart';

/// 已经做好的卡片，事后把主释义换成另一本词典的释义（拍板 b3m0LAqu-p）。
///
/// 「主释义字段」与「换成哪本的释义」都沿用新制卡那一套，不另立判据：
/// * 字段 = 字段映射里模板由 `{glossary-first}` / `{selected-glossary}` 这类主释义占位符
///   组成的字段（[AnkiHandlebarRenderer.isMainDefinitionTemplate]）；
/// * 内容 = 把载荷的 `selectedDictionary` 换成所选词典，再走同一条渲染链路，
///   等价于制卡前长按选中那本。
///
/// 只写这些字段：其余字段、标签、牌组、排程一律不提交，用户手改过的内容原样留着。

/// 换不成 / 撤不回的原因。
enum MainDefinitionSwapFailure {
  /// 字段映射里没有只放主释义的字段（没映射，或模板里混着句子、音频等别的内容，
  /// 重渲染会把那些一起换掉）。
  noMainDefinitionField,

  /// 所选词典在这次查词里没有这个词的释义。
  dictionaryHasNoEntry,

  /// 卡已不在。
  noteGone,

  /// 卡是另一种笔记类型：同名字段在那里可能放着别的内容，字段映射不适用。
  otherNoteType,

  /// 撤销时发现主释义在换过之后又被改过：不覆盖那份改动。
  changedSince,
}

class MainDefinitionSwapException implements Exception {
  const MainDefinitionSwapException(this.failure);

  final MainDefinitionSwapFailure failure;

  @override
  String toString() => 'MainDefinitionSwapException: ${failure.name}';
}

/// 撤销一次替换要的全部信息：写之前就建好（[runMainDefinitionSwap] 的 `onWriting`），所以
/// 写入的回包丢了、写完再读失败也撤得回。只含主释义字段。
class MainDefinitionSwap {
  const MainDefinitionSwap({
    required this.note,
    required this.before,
    required this.written,
  });

  final AnkiNoteHandle note;

  /// 字段名 → 换之前的值，撤销写回它。
  final Map<String, String> before;

  /// 字段名 → 我们写进去过（或可能写进去了）的值。撤销只认这些值和 [before]，字段里是
  /// 别的内容就是别处改过。
  final Map<String, Set<String>> written;

  /// 接在同一张卡更早的一次替换 [earlier] 后面：字段换之前的值本来就是我们留下的，撤销就
  /// 回到更早那份（可能是用户手写的），不是上一本词典；被别处改过的字段从这次算起。
  MainDefinitionSwap following(MainDefinitionSwap? earlier) {
    if (earlier == null) return this;
    final Map<String, String> before = <String, String>{...earlier.before};
    final Map<String, Set<String>> written = <String, Set<String>>{
      ...earlier.written,
    };
    for (final MapEntry<String, String> e in this.before.entries) {
      final bool ours = earlier._ours(e.key, e.value);
      if (!ours) before[e.key] = e.value;
      written[e.key] = <String>{
        if (ours) ...?earlier.written[e.key],
        ...this.written[e.key]!,
      };
    }
    return MainDefinitionSwap(note: note, before: before, written: written);
  }

  bool _ours(String field, String? value) =>
      before.containsKey(field) &&
      (value == before[field] || written[field]!.contains(value));
}

/// 一次替换请求：查词弹窗的制卡载荷 + 所选词典。
class MainDefinitionRequest {
  MainDefinitionRequest._(this._json, this.dictionary, this.overrides);

  factory MainDefinitionRequest.parse(
    String rawPayloadJson,
    String dictionary,
  ) {
    final Map<String, dynamic> json = Map<String, dynamic>.from(
      jsonDecode(rawPayloadJson) as Map,
    );
    // 制卡方案（换笔记类型 / 字段模板）决定字段映射，要保留；「高级制卡」手写的字段值
    // 是给那一次制卡的，不能写进这张已有卡。
    final MiningRequestOverrides? requested = MiningRequestOverrides.readFrom(
      json,
    );
    final MiningRequestOverrides? kept = requested == null
        ? null
        : MiningRequestOverrides(
            noteTypeName: requested.noteTypeName,
            fieldTemplates: requested.fieldTemplates,
          );
    json
      ..remove(MiningRequestOverrides.wireKey)
      ..['selectedDictionary'] = dictionary
      // 主释义用不到单词音频：不下载、不往媒体库存一份没人引用的文件。
      ..['audio'] = '';
    final AnkiMiningPayload payload = AnkiMiningPayload.fromJson(json);
    if (!AnkiHandlebarRenderer.hasGlossaryOf(payload, dictionary)) {
      throw const MainDefinitionSwapException(
        MainDefinitionSwapFailure.dictionaryHasNoEntry,
      );
    }
    return MainDefinitionRequest._(json, dictionary, kept);
  }

  final Map<String, dynamic> _json;
  final String dictionary;

  /// 决定字段映射的那部分覆盖项（交给 `AnkiSettings.forRequest`）。
  final MiningRequestOverrides? overrides;

  /// 渲染用不到语境（主释义占位符只读载荷）。
  static const AnkiMiningContext context = AnkiMiningContext(sentence: '');

  /// 从一份字段映射里挑出主释义字段，连同只带它们用得到的词典图片的载荷。
  ({Map<String, String> mapping, AnkiMiningPayload payload}) plan(
    Map<String, String> fieldMappings,
  ) {
    final Map<String, String> mapping = <String, String>{
      for (final MapEntry<String, String> e in fieldMappings.entries)
        if (AnkiHandlebarRenderer.isMainDefinitionTemplate(e.value))
          e.key: e.value,
    };
    if (mapping.isEmpty) {
      throw const MainDefinitionSwapException(
        MainDefinitionSwapFailure.noMainDefinitionField,
      );
    }
    final AnkiMiningPayload payload = AnkiMiningPayload.fromJson(_json);
    final String html = <String>[
      for (final String template in mapping.values)
        AnkiHandlebarRenderer.render(template, payload, context),
    ].join();
    return (
      mapping: mapping,
      payload: AnkiMiningPayload.fromJson(<String, dynamic>{
        ..._json,
        'dictionaryMedia': <Map<String, dynamic>>[
          for (final DictionaryMedia m in payload.dictionaryMedia)
            if (html.contains(m.filename))
              <String, dynamic>{
                'dictionary': m.dictionary,
                'path': m.path,
                'filename': m.filename,
              },
        ],
      }),
    );
  }
}

typedef MainDefinitionFieldReader =
    Future<Map<String, String>?> Function(AnkiNoteHandle note);
typedef MainDefinitionFieldWriter =
    Future<void> Function(AnkiNoteHandle note, Map<String, String> fields);

/// 替换的唯一实现，各后端只交「渲染 / 读字段 / 写部分字段」三件事。读写都必须在
/// 问不到后端时抛，不能把失败折成「没有这张卡」。
///
/// [onWriting] 在写之前拿到撤销记录：从写入请求发出起，卡就可能已经变了，之后无论写入报错
/// 还是写完回读失败，调用方手里都有旧值。
Future<MainDefinitionSwap> runMainDefinitionSwap({
  required AnkiNoteHandle note,
  required MainDefinitionRequest request,
  required Future<Map<String, String>> Function(MainDefinitionRequest request)
  render,
  required MainDefinitionFieldReader read,
  required MainDefinitionFieldWriter write,
  required void Function(MainDefinitionSwap pending) onWriting,
}) async {
  // 先渲染（含词典图片落库，慢）再读：读到的旧值离写入最近，撤销才还得回写入前那一刻。
  final Map<String, String> rendered = await render(request);
  final Map<String, String>? current = await read(note);
  if (current == null) {
    throw const MainDefinitionSwapException(MainDefinitionSwapFailure.noteGone);
  }
  final Map<String, String> next = <String, String>{
    for (final MapEntry<String, String> e in rendered.entries)
      if (current.containsKey(e.key) && e.value.trim().isNotEmpty)
        e.key: e.value,
  };
  if (next.isEmpty) {
    throw const MainDefinitionSwapException(
      MainDefinitionSwapFailure.noMainDefinitionField,
    );
  }
  final MainDefinitionSwap pending = MainDefinitionSwap(
    note: note,
    before: <String, String>{
      for (final String field in next.keys) field: current[field]!,
    },
    written: <String, Set<String>>{
      for (final MapEntry<String, String> e in next.entries)
        e.key: <String>{e.value},
    },
  );
  onWriting(pending);
  await write(note, next);
  // 后端存下的可能与写进去的不逐字节相同（Anki 会规范化 Unicode），两种都算我们写的。
  // 卡已经写成了：这次读不到不影响结论，撤销按写进去的值核对。
  final Map<String, String>? stored;
  try {
    stored = await read(note);
  } on Object catch (e, stack) {
    fushiDebugPrint('runMainDefinitionSwap: read back failed: $e\n$stack');
    return pending;
  }
  return MainDefinitionSwap(
    note: note,
    before: pending.before,
    written: <String, Set<String>>{
      for (final MapEntry<String, String> e in next.entries)
        e.key: <String>{e.value, ?stored?[e.key]},
    },
  );
}

/// 撤销 [swap]：只把主释义字段写回换之前的值。那次写入其实没生效（卡上还是旧值）时
/// 不用再写。
Future<void> runMainDefinitionUndo({
  required MainDefinitionSwap swap,
  required MainDefinitionFieldReader read,
  required MainDefinitionFieldWriter write,
}) async {
  final Map<String, String>? current = await read(swap.note);
  if (current == null) {
    throw const MainDefinitionSwapException(MainDefinitionSwapFailure.noteGone);
  }
  if (swap.before.keys.any((String f) => !swap._ours(f, current[f]))) {
    throw const MainDefinitionSwapException(
      MainDefinitionSwapFailure.changedSince,
    );
  }
  if (swap.before.entries.every(
    (MapEntry<String, String> e) => current[e.key] == e.value,
  )) {
    return;
  }
  await write(swap.note, swap.before);
}
