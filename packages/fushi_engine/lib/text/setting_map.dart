import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';

/// 一次任务使用同一份不可变快照。错误信息不包含原文与回填内容。
class SettingMap {
  const SettingMap._(
    this.tokens,
    this._originals,
    this._targets,
    this._sources,
    this.fingerprint,
  );

  static const SettingMap empty = SettingMap._({}, {}, {}, null, '');
  final Map<String, String> tokens;
  final Map<String, String> _originals;
  final Map<String, String> _targets;
  final RegExp? _sources;
  final String fingerprint;
  bool get isEmpty => tokens.isEmpty;
  String get instruction => isEmpty
      ? ''
      : 'Preserve each [[SETTING_...]] marker verbatim in its original segment. Never expand, invent, remove or rename markers.';

  static final RegExp _id = RegExp(r'^[A-Z][A-Z0-9_]{0,63}$');
  static final RegExp _marker = RegExp(r'\[\[SETTING_[A-Z][A-Z0-9_]{0,63}\]\]');
  static final RegExp _reserved = RegExp(
    r'\[\[\s*SETTING_',
    caseSensitive: false,
  );

  /// 宿主测试不应访问真实用户的映射表。显式传入的文件仍按生产逻辑读取。
  static SettingMap? debugOverride;

  static Future<SettingMap> load({File? file}) async {
    if (file == null) {
      if (debugOverride case final SettingMap injected) return injected;
      if (enginePaths is UninstalledEnginePaths) return empty;
      file = File(
        EngineStorageArea.settingMap.pathUnder(
          (await enginePaths.supportRootDirectory()).path,
        ),
      );
    }
    try {
      return SettingMap.parse(await file.readAsString());
    } on PathNotFoundException {
      return empty;
    }
  }

  factory SettingMap.parse(String tsv) {
    final List<String> lines = const LineSplitter().convert(
      tsv.replaceFirst(RegExp('^\\uFEFF'), ''),
    );
    if (lines.isEmpty || lines.first != 'id\tsource\treplacement') {
      throw const FormatException(
        'Expected id, source and replacement TSV columns',
      );
    }
    final Map<String, String> tokens = {};
    final Map<String, String> originals = {};
    final Map<String, String> targets = {};
    for (int i = 1; i < lines.length; i++) {
      if (lines[i].isEmpty) continue;
      final List<String> fields = lines[i].split('\t').map(_field).toList();
      if (fields.length != 3) {
        throw FormatException('Invalid setting row', null, i + 1);
      }
      final String id = fields.first.trim();
      final String source = fields[1];
      final String target = fields[2].trim();
      final String token = '[[SETTING_$id]]';
      if (!_id.hasMatch(id) ||
          source.trim().isEmpty ||
          _reserved.hasMatch(source) ||
          _reserved.hasMatch(target) ||
          tokens.containsKey(source) ||
          originals.containsKey(token)) {
        throw FormatException('Invalid or duplicate setting row', null, i + 1);
      }
      tokens[source] = token;
      originals[token] = source;
      targets[token] = target;
    }
    if (tokens.isEmpty) return empty;
    final List<String> words = tokens.keys.toList()
      ..sort((String a, String b) => b.length.compareTo(a.length));
    return SettingMap._(
      Map.unmodifiable(tokens),
      originals,
      targets,
      RegExp(words.map(RegExp.escape).join('|')),
      sha256.convert(utf8.encode(jsonEncode([originals, targets]))).toString(),
    );
  }

  // 支持 TSV 导出时双引号的转义。字段内不允许制表符或换行。
  static String _field(String value) {
    if (!value.startsWith('"')) return value;
    if (!RegExp(r'^"(?:[^"]|"")*"$').hasMatch(value)) {
      throw const FormatException('Invalid quoted setting');
    }
    return value.substring(1, value.length - 1).replaceAll('""', '"');
  }

  Map<String, int> counts(String text) {
    final Map<String, int> result = {};
    final String rest = text.replaceAllMapped(_marker, (Match m) {
      final String token = m[0]!;
      if (!_originals.containsKey(token)) {
        throw const FormatException('Unknown setting marker');
      }
      result.update(token, (int n) => n + 1, ifAbsent: () => 1);
      return '';
    });
    if (_reserved.hasMatch(rest)) {
      throw const FormatException('Damaged setting marker');
    }
    return result;
  }

  String mask(String text) {
    if (isEmpty) return text;
    counts(text);
    return text.splitMapJoin(
      _marker,
      onMatch: (Match m) => m[0]!,
      onNonMatch: (String part) =>
          part.replaceAllMapped(_sources!, (Match m) => tokens[m[0]]!),
    );
  }

  String restore(String text, {bool original = false}) {
    counts(text);
    final String restored = text.replaceAllMapped(_marker, (Match m) {
      final String value = (original ? _originals : _targets)[m[0]]!;
      if (value.isEmpty) {
        throw const FormatException('Missing setting replacement');
      }
      return value;
    });
    if (_reserved.hasMatch(restored)) {
      throw const FormatException('Residual setting marker');
    }
    return restored;
  }

  String restoreChecked(
    String maskedSource,
    String output, {
    bool original = false,
  }) {
    if (!keepsMarkers(maskedSource, output)) {
      throw const FormatException('Setting marker count mismatch');
    }
    return restore(output, original: original);
  }

  /// 模型改写的 [output] 是否逐个保留了 [maskedSource] 的标记（种类与次数都相同、
  /// 没有损坏或未知的）。模型写坏标记是正常会发生的回复，调用方据此弃用这一处改写、
  /// 保留底本；不涉及回填词，缺回填词由 [substitute] 在请求之前报出。
  bool keepsMarkers(String maskedSource, String output) {
    if (isEmpty) return true;
    final Map<String, int> expected = counts(maskedSource);
    final Map<String, int> actual;
    try {
      actual = counts(output);
    } on FormatException {
      return false;
    }
    return actual.length == expected.length &&
        expected.keys.every((String key) => expected[key] == actual[key]);
  }

  /// 本地直接换词（不经模型）。命中的条目没填回填词时抛 [FormatException]。
  String substitute(String text) => isEmpty ? text : restore(mask(text));

  /// 结构化标注不是逐字稿，可省略原文，但不能从别的请求引入标记。
  Object? restoreJson(
    Object? value, {
    required String maskedSource,
    bool original = false,
  }) {
    final Map<String, int> allowed = counts(maskedSource);
    Object? visit(Object? item) {
      if (item is String) {
        if (counts(item).keys.any((String key) => !allowed.containsKey(key))) {
          throw const FormatException('Unexpected setting marker');
        }
        return restore(item, original: original);
      }
      if (item is List) return item.map(visit).toList();
      if (item is Map) {
        final Map<String, Object?> result = {};
        for (final MapEntry<dynamic, dynamic> entry in item.entries) {
          final Object? key = visit(entry.key);
          if (key is! String) {
            throw const FormatException('Non-string JSON key');
          }
          if (result.containsKey(key)) {
            throw const FormatException('Duplicate restored key');
          }
          result[key] = visit(entry.value);
        }
        return result;
      }
      return item;
    }

    return visit(value);
  }
}
