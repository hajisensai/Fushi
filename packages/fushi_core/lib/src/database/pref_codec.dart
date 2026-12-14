import 'dart:convert';

/// Sentinel distinguishing "the raw string is not in tagged format" from
/// "the raw string is a tagged value that decodes to Dart `null`" (the `z`
/// tag). Using plain `null` for both would make a stored null indistinguishable
/// from an untagged legacy value, sending it down the heuristic path and losing
/// the null. Private + const so no caller can forge or observe it.
class _NotTagged {
  const _NotTagged();
}

const Object _kNotTagged = _NotTagged();

/// Type-tagged preference serialization.
///
/// Format: single-char type tag + colon + value.
/// Tags: `b` (bool), `i` (int), `d` (double), `s` (string), `j` (JSON list),
/// `z` (explicit Dart `null`). Untagged values (written by older code) fall
/// through to heuristic parsing for backward compatibility.
///
/// Null round-trip (TODO-1106 / BUG-532): `encode(null)` emits the `z:` tag so
/// that a preference deliberately set to null (e.g. clearing a book-title
/// override) decodes back to `null`, not the literal string `"null"`. Before
/// the `z` tag, `encode(null)` fell through to `'s:null'` and reload surfaced
/// the four-character string "null" in the UI.
///
/// List support is limited to `List<String>`: [decode] always rebuilds list
/// prefs as `List<String>`. A stored list whose elements are not all strings
/// reads back as the default (typed reads never fail on the stored shape). No
/// typed-list pref exists in the codebase; do not add generic `List<T>`
/// support unless a concrete need appears.
class PrefCodec {
  PrefCodec._();

  static String encode(dynamic value) {
    if (value == null) return 'z:';
    if (value is bool) return 'b:$value';
    if (value is int) return 'i:$value';
    if (value is double) return 'd:$value';
    if (value is List) return 'j:${jsonEncode(value)}';
    return 's:$value';
  }

  static T decode<T>(String raw, T defaultValue) {
    final dynamic parsed = _tryTagged(raw);
    if (identical(parsed, _kNotTagged)) {
      return _heuristic<T>(raw, defaultValue);
    }
    if (parsed == null) {
      // Explicit `z:` null. Honour it when T is nullable; otherwise fall back to
      // the (non-null) default so a null can never violate a non-null contract.
      if (null is T) return null as T;
      return defaultValue;
    }
    if (parsed is T) return parsed;
    final Object? widened = _widen(parsed, defaultValue);
    return widened is T ? widened : defaultValue;
  }

  /// 解码层给出的值 [value]（[decodeUntyped] / 偏好仓库的原始读）按 [T] 收：是 [T] 就给它，
  /// 存的是整数、要的是 `double` 时转换，存的是字符串列表、要的是 `List<String>` 时重建；别的
  /// 形状（存值的类型与读法不符：键改过类型、外部导入的设置）给 [defaultValue]。与 [decode]
  /// 同一契约：类型化读永远不因存值的形状失败。
  static T typed<T extends Object>(Object? value, T defaultValue) {
    if (value is T) return value;
    final Object? widened = _widen(value, defaultValue);
    return widened is T ? widened : defaultValue;
  }

  /// [typed] 的可空版：显式存的 `null`（`z:` 标签）读成 null；形状不符给 [defaultValue]
  /// （没给 = null）。
  static T? typedOrNull<T extends Object>(Object? value, {T? defaultValue}) {
    if (value == null) return null;
    if (value is T) return value;
    final Object? widened = _widen(value, defaultValue);
    return widened is T ? widened : defaultValue;
  }

  /// 存值与读法之间允许的两种放宽：整数读成 `double`，JSON 列表读成 `List<String>`（元素都是
  /// 字符串时）。不放宽 = null。
  static Object? _widen(Object? value, Object? defaultValue) {
    if (value is int && defaultValue is double) return value.toDouble();
    if (value is List && defaultValue is List) return _strings(value);
    return null;
  }

  /// [value] 的元素全是字符串时给 `List<String>`，否则 null。
  static List<String>? _strings(List<Object?> value) {
    final List<String> out = <String>[];
    for (final Object? e in value) {
      if (e is! String) return null;
      out.add(e);
    }
    return out;
  }

  static dynamic decodeUntyped(String raw) {
    final dynamic parsed = _tryTagged(raw);
    if (identical(parsed, _kNotTagged)) return _heuristicUntyped(raw);
    return parsed;
  }

  /// Returns the decoded value, or the [_kNotTagged] sentinel when [raw] is not
  /// in tagged format. A genuine `null` return means the tagged value decoded
  /// to Dart `null` (the `z` tag, or a malformed `i`/`d`/`j` payload).
  static dynamic _tryTagged(String raw) {
    if (raw.length < 2 || raw[1] != ':') return _kNotTagged;
    final String tag = raw[0];
    final String payload = raw.substring(2);
    switch (tag) {
      case 'z':
        return null;
      case 'b':
        return payload == 'true';
      case 'i':
        return int.tryParse(payload);
      case 'd':
        return double.tryParse(payload);
      case 's':
        return payload;
      case 'j':
        try {
          return jsonDecode(payload);
        } on FormatException {
          return null;
        }
      default:
        return _kNotTagged;
    }
  }

  static T _heuristic<T>(String raw, T defaultValue) {
    final Object? parsed = switch (defaultValue) {
      int() => int.tryParse(raw),
      double() => double.tryParse(raw),
      bool() => raw == 'true',
      List() => _legacyList(raw),
      _ => raw,
    };
    return parsed is T ? parsed : defaultValue;
  }

  /// 无标签旧值里的 JSON 字符串列表；不是合法 JSON、或元素不全是字符串 = null。
  static List<String>? _legacyList(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    return decoded is List ? _strings(decoded) : null;
  }

  static dynamic _heuristicUntyped(String raw) {
    if (raw == 'true') return true;
    if (raw == 'false') return false;
    final int? asInt = int.tryParse(raw);
    if (asInt != null) return asInt;
    final double? asDouble = double.tryParse(raw);
    if (asDouble != null) return asDouble;
    return raw;
  }
}
