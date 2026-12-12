import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/presence/discord_presence_wiring.dart';

/// 拍板 pr4659：Discord 动态默认关，检测到本机 Discord 在运行时只提示一次「可以开启」，
/// 不替用户开。[DiscordPresenceOffer] 的调度：已开 / 已提示过就不探；探到才弹，弹出去才
/// 记已提示并停表；messenger 没挂上时下一轮再试；Discord 后开也能等到。
void main() {
  late bool present;
  late bool enabled;
  late bool offered;
  late bool canShow;
  late int probes;
  late int shows;

  DiscordPresenceOffer build() => DiscordPresenceOffer(
    discordPresent: () {
      probes++;
      return present;
    },
    enabled: () => enabled,
    offered: () => offered,
    markOffered: () async => offered = true,
    show: () {
      if (!canShow) return false;
      shows++;
      return true;
    },
    interval: const Duration(minutes: 2),
  );

  setUp(() {
    present = false;
    enabled = false;
    offered = false;
    canShow = true;
    probes = 0;
    shows = 0;
  });

  test('Discord running at start: offered once, then stops probing', () {
    fakeAsync((FakeAsync async) {
      present = true;
      final DiscordPresenceOffer offer = build()..start();
      async.flushMicrotasks();
      expect(shows, 1);
      expect(offered, isTrue);
      expect(offer.debugWatching, isFalse);
      async.elapse(const Duration(minutes: 10));
      expect(shows, 1);
      expect(probes, 1);
      offer.dispose();
    });
  });

  test('Discord opened later: offered on a later probe', () {
    fakeAsync((FakeAsync async) {
      final DiscordPresenceOffer offer = build()..start();
      expect(shows, 0);
      expect(offer.debugWatching, isTrue);
      async.elapse(const Duration(minutes: 4));
      expect(shows, 0);
      present = true;
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(shows, 1);
      expect(offered, isTrue);
      expect(offer.debugWatching, isFalse);
      offer.dispose();
    });
  });

  test('already enabled or already offered: never probes, never shows', () {
    fakeAsync((FakeAsync async) {
      present = true;
      enabled = true;
      build()
        ..start()
        ..dispose();
      enabled = false;
      offered = true;
      build()
        ..start()
        ..dispose();
      async.elapse(const Duration(minutes: 10));
      expect(probes, 0);
      expect(shows, 0);
    });
  });

  test('user turns it on before Discord shows up: stops without offering', () {
    fakeAsync((FakeAsync async) {
      final DiscordPresenceOffer offer = build()..start();
      enabled = true;
      present = true;
      async.elapse(const Duration(minutes: 2));
      expect(shows, 0);
      expect(offered, isFalse);
      expect(offer.debugWatching, isFalse);
      offer.dispose();
    });
  });

  test('messenger not ready: not marked, retried on the next probe', () {
    fakeAsync((FakeAsync async) {
      present = true;
      canShow = false;
      final DiscordPresenceOffer offer = build()..start();
      expect(offered, isFalse);
      expect(offer.debugWatching, isTrue);
      canShow = true;
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(shows, 1);
      expect(offered, isTrue);
      offer.dispose();
    });
  });

  test('dispose stops probing', () {
    fakeAsync((FakeAsync async) {
      final DiscordPresenceOffer offer = build()..start();
      offer.dispose();
      present = true;
      async.elapse(const Duration(minutes: 10));
      expect(probes, 1);
      expect(shows, 0);
    });
  });
}
