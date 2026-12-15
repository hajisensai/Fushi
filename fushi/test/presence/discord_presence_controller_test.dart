import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/presence/discord_presence_controller.dart';
import 'package:fushi/src/presence/discord_presence_payload.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/presence/presence_privacy.dart';
import 'package:fushi_core/fushi_core.dart';

/// [DiscordPresenceController] 的硬规则：私密 / 上锁 / NSFW（含经合集继承、游戏成人向）
/// 一律清空不发；正在显示的作品被改成私密后立刻清空；开关 / 种类开关；只在内容变时下发。
class _FakeTransport implements DiscordPresenceTransport {
  final List<String> log = <String>[];

  @override
  void start(String applicationId) => log.add('start:$applicationId');
  @override
  void setActivity(String activityJson) => log.add('set:$activityJson');
  @override
  void clearActivity() => log.add('clear');
  @override
  void stop() => log.add('stop');

  List<String> get sets =>
      log.where((String e) => e.startsWith('set:')).toList();
  String? get lastDetails {
    final List<String> s = sets;
    if (s.isEmpty) return null;
    final Map<String, Object?> json =
        jsonDecode(s.last.substring(4)) as Map<String, Object?>;
    return json['details'] as String?;
  }
}

void main() {
  late FushiDatabase db;
  late PresenceHub hub;
  late _FakeTransport transport;
  late ValueNotifier<DiscordPresenceSettings> settings;
  late StreamController<void> privacyChanges;
  late DiscordPresenceController controller;

  final DiscordPresenceStrings strings = DiscordPresenceStrings(
    neutralName: (PresenceKind k) => k.name,
    activityLine: (PresenceKind k) => 'doing ${k.name}',
    chapter: (String c) => 'Ch. $c',
    chapterOf: (int c, int n) => 'Ch. $c/$n',
    volume: (String v) => 'Vol. $v',
    page: (int p) => 'p. $p',
    pageOf: (int p, int n) => 'p. $p/$n',
    seasonEpisode: (int se, int e) => 'S$se E$e',
    episode: (int e) => 'E$e',
    byArtist: (String a) => 'by $a',
    cardsLeft: (int n) => '$n left',
    appName: 'Fushi',
    buttonProfile: 'My profile',
    buttonGetApp: 'Get Fushi',
    buttonWork: 'View title',
  );
  late ValueNotifier<int> linksChanged;
  late DiscordPresenceLinks links;
  late int linkLookups;

  PresenceActivity book(String key) => PresenceActivity(
    kind: PresenceKind.book,
    subject: PresenceBookSubject(key),
    title: 'Title $key',
  );

  Future<void> settle() async {
    // 快照读取是异步的：让 load → recompute 跑完。
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    await db.customSelect('SELECT 1').get();
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    hub = PresenceHub();
    transport = _FakeTransport();
    settings = ValueNotifier<DiscordPresenceSettings>(
      const DiscordPresenceSettings(),
    );
    privacyChanges = StreamController<void>.broadcast();
    linksChanged = ValueNotifier<int>(0);
    links = DiscordPresenceLinks.none;
    linkLookups = 0;
    controller = DiscordPresenceController(
      hub: hub,
      transport: transport,
      settings: settings,
      strings: () => strings,
      privacyChanges: privacyChanges.stream,
      loadPrivacy: () => PresencePrivacyView.load(db),
      linksFor: (PresenceActivity _) {
        linkLookups++;
        return links;
      },
      linksChanged: linksChanged,
      applicationId: 'app-id',
      privacyReloadDebounce: Duration.zero,
    );
  });

  tearDown(() async {
    controller.dispose();
    linksChanged.dispose();
    await privacyChanges.close();
    await db.close();
  });

  Future<void> startAndLoad() async {
    controller.start();
    privacyChanges.add(null);
    await settle();
  }

  test('public book is sent; identical recompute is not resent', () async {
    await startAndLoad();
    expect(transport.log.first, 'start:app-id');
    hub.open().update(book('pub'));
    await settle();
    expect(transport.lastDetails, 'Title pub');
    final int before = transport.sets.length;
    privacyChanges.add(null);
    await settle();
    expect(transport.sets.length, before, reason: 'nothing changed');
  });

  test('nothing is sent before the privacy snapshots are loaded', () async {
    controller.start(); // no privacyChanges event yet → no snapshot
    hub.open().update(book('pub'));
    await settle();
    expect(transport.sets, isEmpty);
  });

  test('private, locked and NSFW books are never sent', () async {
    await db.setMediaPrivate(TagHostKind.epub, 'priv', true);
    await db.setMediaLocked(TagHostKind.epub, 'lock', true);
    await db.setMediaNsfw(TagHostKind.epub, 'nsfw', true);
    await startAndLoad();
    final PresenceSlot slot = hub.open();
    for (final String key in <String>['priv', 'lock', 'nsfw']) {
      slot.update(book(key));
      await settle();
      expect(transport.sets, isEmpty, reason: key);
    }
  });

  test('a book in a private collection is never sent', () async {
    final int id = await db.createMediaCollection('secret');
    await db.setMediaPrivate(
      TagHostKind.collection,
      collectionTagEntryKey(id),
      true,
    );
    await db.addToCollection(id, MediaKind.epub, 'inherit');
    await startAndLoad();
    hub.open().update(book('inherit'));
    await settle();
    expect(transport.sets, isEmpty);
  });

  test('an adult game is never sent', () async {
    await startAndLoad();
    hub.open().update(
      const PresenceActivity(
        kind: PresenceKind.game,
        subject: PresenceGameSubject('g1', adult: true),
        title: 'VN',
      ),
    );
    await settle();
    expect(transport.sets, isEmpty);
  });

  test('switching from a public to a private item clears right away', () async {
    await db.setMediaPrivate(TagHostKind.epub, 'priv', true);
    await startAndLoad();
    final PresenceSlot slot = hub.open()..update(book('pub'));
    await settle();
    expect(transport.lastDetails, 'Title pub');
    slot.update(book('priv'));
    expect(
      transport.log.last,
      'clear',
      reason: 'synchronous, no reload needed',
    );
  });

  test(
    'marking the shown item private clears after the snapshot reload',
    () async {
      await startAndLoad();
      hub.open().update(book('pub'));
      await settle();
      expect(transport.log.last, startsWith('set:'));
      await db.setMediaPrivate(TagHostKind.epub, 'pub', true);
      privacyChanges.add(null);
      await settle();
      expect(transport.log.last, 'clear');
    },
  );

  test(
    'turned-off kinds are cleared, not replaced with a generic line',
    () async {
      await startAndLoad();
      hub.open().update(book('pub'));
      await settle();
      settings.value = const DiscordPresenceSettings(
        kindsOff: <PresenceKind>{PresenceKind.book},
      );
      await settle();
      expect(transport.log.last, 'clear');
    },
  );

  test('main switch off clears and stops; on again restarts', () async {
    await startAndLoad();
    hub.open().update(book('pub'));
    await settle();
    settings.value = const DiscordPresenceSettings(enabled: false);
    await settle();
    expect(transport.log.sublist(transport.log.length - 2), <String>[
      'clear',
      'stop',
    ]);
    settings.value = const DiscordPresenceSettings();
    privacyChanges.add(null);
    await settle();
    expect(transport.log, contains('start:app-id'));
    expect(transport.log.last, startsWith('set:'));
  });

  test(
    'no application id or unsupported platform → transport never started',
    () async {
      final _FakeTransport t2 = _FakeTransport();
      final DiscordPresenceController c2 = DiscordPresenceController(
        hub: hub,
        transport: t2,
        settings: settings,
        strings: () => strings,
        privacyChanges: privacyChanges.stream,
        loadPrivacy: () => PresencePrivacyView.load(db),
        applicationId: '',
      )..start();
      final DiscordPresenceController c3 = DiscordPresenceController(
        hub: hub,
        transport: t2,
        settings: settings,
        strings: () => strings,
        privacyChanges: privacyChanges.stream,
        loadPrivacy: () => PresencePrivacyView.load(db),
        applicationId: 'app-id',
        platformSupported: false,
      )..start();
      hub.open().update(book('pub'));
      await settle();
      expect(t2.log, isEmpty);
      c2.dispose();
      c3.dispose();
    },
  );

  test('review activity has no media identity and is not blocked', () async {
    await startAndLoad();
    hub.open().update(
      const PresenceActivity(
        kind: PresenceKind.review,
        subject: PresenceReviewSubject(),
        title: 'Flashcards',
      ),
    );
    await settle();
    expect(transport.lastDetails, 'Flashcards');
  });

  // 隐私快照载入（startAndLoad）之后，动态更新与链接变化通知都在通知回调里同步重算、
  // 同步下发（PresenceHub._reevaluate → _recompute → _send），断言不用再等。
  test('leaderboard link changes (login / sync) re-send the buttons', () async {
    await startAndLoad();
    hub.open().update(book('pub'));
    final int before = transport.sets.length;
    expect(transport.sets.last, contains('Get Fushi'));
    links = DiscordPresenceLinks(
      profile: Uri.parse('https://rank.fushi.moe/u/me'),
    );
    linksChanged.value++;
    expect(transport.sets.length, before + 1);
    expect(transport.sets.last, contains('https://rank.fushi.moe/u/me'));
    // 同样的链接再通知一次：内容没变，不重发。
    final int lookups = linkLookups;
    linksChanged.value++;
    expect(linkLookups, lookups + 1, reason: '通知后确实重算过');
    expect(transport.sets.length, before + 1);
  });

  test(
    'buttons off: links are not looked up and nothing is attached',
    () async {
      settings.value = const DiscordPresenceSettings(showButtons: false);
      await startAndLoad();
      hub.open().update(book('pub'));
      expect(linkLookups, 0);
      expect(transport.sets.last, isNot(contains('buttons')));
    },
  );
}
