// 失效频道的记号：只存本机、播出来就摘、有上限、坏数据当没有。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/iptv_unavailable_channels.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/memory_prefs.dart';

void main() {
  late PreferencesRepository prefs;
  late IptvUnavailableChannels channels;

  setUp(() async {
    prefs = await openMemoryPrefs();
    channels = IptvUnavailableChannels(prefs);
  });

  test('记上 → 通知 → 摘掉；没有记号时摘不写盘', () async {
    int notified = 0;
    channels.changes.addListener(() => notified++);
    await channels.mark('a');
    await channels.mark('b');
    expect(channels.read(), <String>{'a', 'b'});
    await channels.clear('a');
    expect(channels.read(), <String>{'b'});
    expect(notified, 3);
    await channels.clear('missing');
    expect(notified, 3);
    await channels.clear('b');
    expect(prefs.get(kIptvUnavailableChannelsPref), isEmpty);
  });

  test('超过上限丢最旧的；重复记把它变成最新', () async {
    for (int i = 0; i < IptvUnavailableChannels.maxEntries; i++) {
      await channels.mark('c$i');
    }
    await channels.mark('c0');
    await channels.mark('new');
    final Set<String> marked = channels.read();
    expect(marked, hasLength(IptvUnavailableChannels.maxEntries));
    expect(marked, containsAll(<String>['c0', 'new']));
    expect(marked, isNot(contains('c1')));
  });

  test('坏数据当没有；键是本机状态，不随 Profile / 同步走', () async {
    await prefs.set(kIptvUnavailableChannelsPref, '{broken');
    expect(channels.read(), isEmpty);
    await prefs.set(kIptvUnavailableChannelsPref, '["a"]');
    expect(channels.read(), isEmpty);
    expect(kIptvUnavailableChannelsPref.policy, PrefPolicy.local);
  });
}
