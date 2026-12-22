import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';

/// 上次打不开的 IPTV 频道（失效频道）。
///
/// 「打不开」是这台设备、这条网络上的观察结果，所以只存本机、不同步。它只用来在频道
/// 列表里标出来，**不**拦选台、不自动跳过、不删频道：频道常有恢复的一天，下次真的播出
/// 来就把记号摘掉（播放页写入，见 `live_channel.part.dart`）。
class IptvUnavailableChannels {
  IptvUnavailableChannels(this._prefs);

  final PreferencesRepository _prefs;

  /// 记号上限：聚合列表动辄几千个死台，只留最近的。
  static const int maxEntries = 500;

  /// 记号变了就通知（频道列表跟着刷新）。
  late final ValueListenable<String> changes = _prefs.listenable(
    kIptvUnavailableChannelsPref,
  );

  /// 有记号的频道（bookUid）。
  Set<String> read() => _entries().keys.toSet();

  /// 频道 [bookUid] 刚才没打开。
  Future<void> mark(String bookUid, {DateTime? at}) {
    final Map<String, int> entries = _entries()..remove(bookUid);
    entries[bookUid] = (at ?? DateTime.now()).millisecondsSinceEpoch;
    // 插入序即新旧序：从最旧的开始丢。
    while (entries.length > maxEntries) {
      entries.remove(entries.keys.first);
    }
    return _write(entries);
  }

  /// 频道 [bookUid] 播出来了。没有记号时不写盘。
  Future<void> clear(String bookUid) {
    final Map<String, int> entries = _entries();
    if (entries.remove(bookUid) == null) return Future<void>.value();
    return _write(entries);
  }

  Map<String, int> _entries() {
    final String raw = _prefs.get(kIptvUnavailableChannelsPref);
    if (raw.isEmpty) return <String, int>{};
    try {
      final Object? decoded = jsonDecode(raw);
      return <String, int>{
        if (decoded is Map<String, Object?>)
          for (final MapEntry<String, Object?> e in decoded.entries)
            if (e.value case final int at) e.key: at,
      };
    } on FormatException {
      // 只是一份可重建的记号，坏了就当没有。
      return <String, int>{};
    }
  }

  Future<void> _write(Map<String, int> entries) => _prefs.set(
    kIptvUnavailableChannelsPref,
    entries.isEmpty ? '' : jsonEncode(entries),
  );
}
