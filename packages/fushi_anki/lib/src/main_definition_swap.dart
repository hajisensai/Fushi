import 'dart:convert';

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

  /// 撤销时发现主释义在换过之后又被改过：不覆盖那份改动。
  changedSince,
}

class MainDefinitionSwapException implements Exception {
  const MainDefinitionSwapException(this.failure);

  final MainDefinitionSwapFailure failure;

  @override
  String toString() => 'MainDefinitionSwapException: ${failure.name}';
}

/// 一次已经写成的替换。[before] / [after] 键相同（字段名），只含主释义字段：撤销把
/// [before] 写回，写前用 [after] 核对没有别的改动。
class MainDefinitionSwap {
  const MainDefinitionSwap({
    required this.note,
    required this.dictionary,
    required this.before,
    required this.after,
  });

  final AnkiNoteHandle note;
  final String dictionary;
  final Map<String, String> before;
  final Map<String, String> after;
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
Future<MainDefinitionSwap> runMainDefinitionSwap({
  required AnkiNoteHandle note,
  required MainDefinitionRequest request,
  required Future<Map<String, String>> Function(MainDefinitionRequest request)
  render,
  required MainDefinitionFieldReader read,
  required MainDefinitionFieldWriter write,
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
  await write(note, next);
  // 后端存下的可能与写进去的不逐字节相同（Anki 会规范化 Unicode），撤销核对以存下的为准。
  final Map<String, String>? stored = await read(note);
  return MainDefinitionSwap(
    note: note,
    dictionary: request.dictionary,
    before: <String, String>{
      for (final String field in next.keys) field: current[field]!,
    },
    after: <String, String>{
      for (final MapEntry<String, String> e in next.entries)
        e.key: stored?[e.key] ?? e.value,
    },
  );
}

/// 撤销 [swap]：只把主释义字段写回换之前的值。
Future<void> runMainDefinitionUndo({
  required MainDefinitionSwap swap,
  required MainDefinitionFieldReader read,
  required MainDefinitionFieldWriter write,
}) async {
  final Map<String, String>? current = await read(swap.note);
  if (current == null) {
    throw const MainDefinitionSwapException(MainDefinitionSwapFailure.noteGone);
  }
  if (swap.after.entries.any(
    (MapEntry<String, String> e) => current[e.key] != e.value,
  )) {
    throw const MainDefinitionSwapException(
      MainDefinitionSwapFailure.changedSince,
    );
  }
  await write(swap.note, swap.before);
}
