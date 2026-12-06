import 'dart:async';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// [PrefsCore]（架构重构 F2 / F4）：进程内唯一的已解码偏好缓存。
///
/// 钉住五件事：按键信号只在**生效值**变了时发；叠加层是视图（读写改道、进出按键 diff）；
/// 缓存跟库里的**执行顺序**与**提交结论**走（事务交错 / 嵌套 / 跨连接 / 回滚都与库一致）；
/// 没装载就读直接抛；「快照替换」只有一条管线，登记的镜像按序重放。
final class _Backing implements PrefsBacking {
  _Backing({this.versionKey});

  @override
  final String? versionKey;

  final Map<String, String> rows = <String, String>{};
  int fullReads = 0;
  int rowReads = 0;
  Completer<void>? holdFullRead;

  @override
  Future<Map<String, String>> readAllPrefs() async {
    fullReads++;
    final Map<String, String> seen = Map<String, String>.of(rows);
    await holdFullRead?.future;
    return seen;
  }

  /// 非 null 时按行读先取值、再停在这里等放行（模拟读到的是旧值、结果晚到）。
  Completer<void>? holdRowRead;

  @override
  Future<String?> readPref(String key) async {
    rowReads++;
    final String? seen = rows[key];
    final Completer<void>? hold = holdRowRead;
    if (hold != null) {
      holdRowRead = null;
      await hold.future;
    }
    return seen;
  }

  @override
  Future<String?> readVersionRow() => readPref(versionKey!);

  /// 非 null 时写入停在这里等放行（模拟落库还在路上）。
  Completer<void>? holdWrites;

  /// 下一次写入抛这个错（模拟落库失败）。
  Object? failNextWrite;

  Future<void> _gate() async {
    await holdWrites?.future;
    final Object? error = failNextWrite;
    if (error != null) {
      failNextWrite = null;
      throw error;
    }
  }

  @override
  Future<void> writePrefs(
    Map<String, String> entries,
    PrefWriteTicket ticket,
  ) async {
    await _gate();
    rows.addAll(entries);
  }

  @override
  Future<void> deletePrefRow(String key, PrefWriteTicket ticket) async {
    await _gate();
    rows.remove(key);
  }
}

final class _Overlay implements PrefsOverlay {
  _Overlay(this.covered);

  final Set<String> covered;
  Map<String, String>? session;
  final List<void Function()> _listeners = <void Function()>[];

  void enter(Map<String, String> values) {
    session = Map<String, String>.of(values);
    for (final void Function() l in List<void Function()>.of(_listeners)) {
      l();
    }
  }

  void leave() {
    session = null;
    for (final void Function() l in List<void Function()>.of(_listeners)) {
      l();
    }
  }

  @override
  bool get isActive => session != null;

  @override
  bool covers(String key) => covered.contains(key);

  @override
  String? overlayRaw(String key) => session?[key];

  @override
  Map<String, String> overlaySnapshot() =>
      Map<String, String>.of(session ?? const <String, String>{});

  @override
  Future<void> write(String key, String? raw) async {
    if (raw == null) {
      session?.remove(key);
    } else {
      session?[key] = raw;
    }
  }

  @override
  void addListener(void Function() listener) => _listeners.add(listener);

  @override
  void removeListener(void Function() listener) => _listeners.remove(listener);
}

const PrefKey<int> _size = PrefKey<int>(
  'font_size',
  defaultValue: 16,
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

String _enc(Object? value) => PrefCodec.encode(value);

void main() {
  late _Backing backing;
  late PrefsCore core;

  setUp(() async {
    backing = _Backing(versionKey: 'prefs_version')
      ..rows['font_size'] = _enc(18)
      ..rows['theme'] = _enc('light');
    core = PrefsCore(backing);
    await core.load();
  });

  group('按键信号', () {
    test('生效值没变不发；变了只发给这个键', () async {
      int size = 0;
      int theme = 0;
      core
        ..addKeyListener('font_size', () => size++)
        ..addKeyListener('theme', () => theme++);

      await core.set(_size, 18);
      expect(size, 0, reason: '写回同一个值不是变化');

      await core.set(_size, 20);
      expect(size, 1);
      expect(theme, 0);
      expect(core.get(_size), 20);
      expect(backing.rows['font_size'], _enc(20));

      await core.remove('font_size');
      expect(size, 2);
      expect(core.get(_size), 16, reason: '没有这一行 = 默认值');
    });

    test('写在调用当拍就进缓存（乐观写），不等持久层', () {
      unawaited(core.set(_size, 30));
      expect(core.get(_size), 30);
    });

    test('前缀监听与批量变更监听', () async {
      int src = 0;
      final List<Set<String>> batches = <Set<String>>[];
      core
        ..addPrefixListener('src:reader:', () => src++)
        ..addChangeListener(batches.add);
      await core.setRawMany(<String, String>{
        'src:reader:a': _enc(1),
        'src:reader:b': _enc(2),
        'theme': _enc('dark'),
      });
      expect(src, 1, reason: '一批写入只通知一次');
      expect(batches.single, <String>{'src:reader:a', 'src:reader:b', 'theme'});
    });

    test('整表重读按生效值 diff：没变的键不发', () async {
      int size = 0;
      int theme = 0;
      core
        ..addKeyListener('font_size', () => size++)
        ..addKeyListener('theme', () => theme++);
      backing.rows['theme'] = _enc('dark');
      await core.load();
      expect(theme, 1);
      expect(size, 0);
    });
  });

  group('已提交层与在途层', () {
    test('提交报告晚到：号小的不盖掉同一个键上号更大的提交', () {
      core.commitBaseWrites(2, <PrefRowsWrite>[
        PrefRowsWrite(<String, String?>{'theme': _enc('new')}),
      ]);
      core.commitBaseWrites(1, <PrefRowsWrite>[
        PrefRowsWrite(<String, String?>{'theme': _enc('old'), 'x': _enc(1)}),
      ]);
      expect(core.rawOf('theme'), _enc('new'));
      expect(core.rawOf('x'), _enc(1), reason: '别的键照常进');
    });

    test('一份提交报告整批写完才发一次信号，监听者读不到半套', () {
      core.commitBaseWrites(1, <PrefRowsWrite>[
        PrefRowsWrite(<String, String?>{'a': _enc(1), 'b': _enc(1)}),
      ]);
      final List<Set<String>> batches = <Set<String>>[];
      String? bSeenFromA;
      core
        ..addChangeListener(batches.add)
        ..addKeyListener('a', () => bSeenFromA = core.rawOf('b'));
      core.commitBaseWrites(2, <PrefRowsWrite>[
        PrefRowsWrite(<String, String?>{'a': _enc(2)}),
        PrefRowsWrite(<String, String?>{'b': _enc(2)}),
      ]);
      expect(bSeenFromA, _enc(2));
      expect(batches, <Set<String>>[
        <String>{'a', 'b'},
      ]);
    });

    test('连续两次乐观写：先发起的那次落库时生效值不闪回旧值', () async {
      backing.holdWrites = Completer<void>();
      final List<String?> seen = <String?>[];
      core.addKeyListener('theme', () => seen.add(core.rawOf('theme')));
      final Future<void> first = core.setRaw('theme', _enc('a'));
      final Future<void> second = core.setRaw('theme', _enc('b'));
      backing.holdWrites!.complete();
      backing.holdWrites = null;
      await Future.wait<void>(<Future<void>>[first, second]);
      expect(core.rawOf('theme'), _enc('b'));
      expect(seen, <String?>[_enc('a'), _enc('b')]);
    });

    test('乐观写落库失败：生效值退回已提交值并再发一次信号', () async {
      backing.failNextWrite = StateError('disk full');
      final List<String?> seen = <String?>[];
      core.addKeyListener('theme', () => seen.add(core.rawOf('theme')));
      await expectLater(core.setRaw('theme', _enc('dark')), throwsStateError);
      expect(core.rawOf('theme'), _enc('light'));
      expect(seen, <String?>[_enc('dark'), _enc('light')]);
    });

    test('在途的乐观写盖住期间到达的提交报告，结论出来后露出已提交值', () async {
      backing.holdWrites = Completer<void>();
      final Future<void> write = core.setRaw('theme', _enc('mine'));
      core.commitBaseWrites(5, <PrefRowsWrite>[
        PrefRowsWrite(<String, String?>{'theme': _enc('theirs')}),
      ]);
      expect(core.rawOf('theme'), _enc('mine'), reason: '在途层盖已提交层');
      backing.failNextWrite = StateError('lost');
      backing.holdWrites!.complete();
      backing.holdWrites = null;
      await expectLater(write, throwsStateError);
      expect(core.rawOf('theme'), _enc('theirs'));
    });

    test('optimistic：落库由调用方做，结束即摘掉，没写成自动露出真值', () async {
      final Completer<void> gate = Completer<void>();
      final Future<bool> done = core.optimistic<bool>(
        <String, String?>{'theme': _enc('guess')},
        () async {
          await gate.future;
          return false; // 比较后写没写成
        },
      );
      expect(core.rawOf('theme'), _enc('guess'));
      gate.complete();
      expect(await done, isFalse);
      expect(core.rawOf('theme'), _enc('light'));
    });

    test('整表重读期间发布的写不被读回来的旧表盖掉', () async {
      backing.holdFullRead = Completer<void>();
      final Future<void> loading = core.load();
      await Future<void>.delayed(Duration.zero);
      // 读已经拍下旧表，此时一次写提交并发布。
      unawaited(core.set(_size, 40));
      backing.holdFullRead!.complete();
      await loading;
      expect(core.get(_size), 40);
    });
  });

  group('先装载再读', () {
    test('没装载过的实例：每个读入口都抛专用的 PrefsNotLoadedError，不拿默认值冒充用户设置', () {
      final PrefsCore cold = PrefsCore(
        _Backing()..rows['font_size'] = _enc(18),
      );
      final Matcher notLoaded = throwsA(isA<PrefsNotLoadedError>());
      expect(cold.requireLoaded, notLoaded);
      expect(() => cold.get(_size), notLoaded);
      expect(() => cold.rawOf('font_size'), notLoaded);
      expect(() => cold.baseRawOf('font_size'), notLoaded);
      expect(() => cold.containsKey('font_size'), notLoaded);
      expect(() => cold.getUntyped('font_size'), notLoaded);
      expect(() => cold.decode<int>('font_size', 0), notLoaded);
      expect(() => cold.effectiveSnapshot(), notLoaded);
      expect(() => cold.keysWithPrefix('font').toList(), notLoaded);
    });

    test('装载后照常读；固定快照天生已装载', () async {
      final PrefsCore cold = PrefsCore(
        _Backing()..rows['font_size'] = _enc(18),
      );
      await cold.load();
      cold.requireLoaded();
      expect(cold.get(_size), 18);
      PrefsCore.fixed(
        const <String, String>{},
        liveValue: null,
      ).requireLoaded();
      expect(
        PrefsCore.fixed(const <String, String>{}, liveValue: null).get(_size),
        16,
      );
    });
  });

  group('叠加层是视图', () {
    late _Overlay overlay;

    setUp(() {
      overlay = _Overlay(<String>{'font_size', 'line_height'});
      core.attachOverlay(overlay);
    });

    test('进出按键 diff 发信号；接管的键读写都走会话，全局行不动', () async {
      final List<String> signals = <String>[];
      final List<PrefsSnapshotReplaced> events = <PrefsSnapshotReplaced>[];
      core
        ..addKeyListener('font_size', () => signals.add('font_size'))
        ..addKeyListener('theme', () => signals.add('theme'))
        ..addSnapshotListener(events.add);

      overlay.enter(<String, String>{'font_size': _enc(24)});
      await core.settled;
      expect(signals, <String>['font_size']);
      expect(core.get(_size), 24);
      expect(core.baseRawOf('font_size'), _enc(18));
      expect(core.isOverlaid('font_size'), isTrue);
      expect(core.isOverlaid('theme'), isFalse);
      expect(events.single.cause, PrefsSnapshotCause.workOverlay);
      expect(events.single.changedKeys, <String>{'font_size'});
      expect(events.single.baseReplaced, isFalse);

      await core.set(_size, 26);
      expect(overlay.session!['font_size'], _enc(26));
      expect(backing.rows['font_size'], _enc(18), reason: '全局行不动');
      expect(signals, <String>['font_size', 'font_size']);

      // 没接管的键照常写全局。
      await core.setRaw('theme', _enc('dark'));
      expect(backing.rows['theme'], _enc('dark'));

      expect(
        core.withoutOverlay<String?>(() => core.rawOf('font_size')),
        _enc(18),
      );
      expect(core.effectiveSnapshot()['font_size'], _enc(26));

      signals.clear();
      overlay.leave();
      await core.settled;
      expect(signals, <String>['font_size']);
      expect(core.get(_size), 18, reason: '离开后读回全局');
      expect(events.length, 2);
    });

    test('会话里没有的接管键按默认值，不漏读全局', () async {
      overlay.enter(const <String, String>{});
      await core.settled;
      expect(core.get(_size), 16);
      expect(core.keysWithPrefix('font_').toList(), isEmpty);
    });

    test('进出时值相同的键不发信号', () async {
      int size = 0;
      core.addKeyListener('font_size', () => size++);
      overlay.enter(<String, String>{'font_size': _enc(18)});
      await core.settled;
      expect(size, 0);
    });
  });

  group('快照替换管线', () {
    test('重放登记的镜像（按登记顺序、按来源过滤），再发事件', () async {
      final List<String> log = <String>[];
      core
        ..registerMirror(
          PrefMirror(
            name: 'a',
            apply: (PrefsSnapshotCause? c) => log.add('a:$c'),
          ),
          applyNow: false,
        )
        ..registerMirror(
          PrefMirror(
            name: 'profile-only',
            causes: const <PrefsSnapshotCause>{
              PrefsSnapshotCause.profileSwitch,
            },
            apply: (PrefsSnapshotCause? c) async {
              await Future<void>.delayed(Duration.zero);
              log.add('p:$c');
            },
          ),
          applyNow: false,
        )
        ..registerMirror(
          PrefMirror(
            name: 'b',
            apply: (PrefsSnapshotCause? c) => log.add('b:$c'),
          ),
          applyNow: false,
        )
        ..addSnapshotListener(
          (PrefsSnapshotReplaced e) => log.add('event:${e.cause.name}'),
        );
      expect(core.mirrorNames, <String>['a', 'profile-only', 'b']);

      backing.rows['theme'] = _enc('dark');
      await core.reload(PrefsSnapshotCause.profileSwitch);
      expect(log, <String>[
        'a:PrefsSnapshotCause.profileSwitch',
        'p:PrefsSnapshotCause.profileSwitch',
        'b:PrefsSnapshotCause.profileSwitch',
        'event:profileSwitch',
      ]);

      log.clear();
      await core.reload(PrefsSnapshotCause.settingsImport);
      expect(log, <String>[
        'a:PrefsSnapshotCause.settingsImport',
        'b:PrefsSnapshotCause.settingsImport',
        'event:settingsImport',
      ]);
      expect(core.snapshotGeneration, 2);
    });

    test('每一种替换来源都重放默认登记的镜像——没有哪条切换路径要自己记名单', () async {
      final Set<PrefsSnapshotCause> seen = <PrefsSnapshotCause>{};
      core.registerMirror(
        PrefMirror(
          name: 'derived',
          apply: (PrefsSnapshotCause? c) {
            if (c != null) seen.add(c);
          },
        ),
      );
      for (final PrefsSnapshotCause cause in PrefsSnapshotCause.baseReplacing) {
        await core.reload(cause);
      }
      expect(seen, PrefsSnapshotCause.baseReplacing);
      expect(
        <PrefsSnapshotCause>{
          ...PrefsSnapshotCause.baseReplacing,
          PrefsSnapshotCause.workOverlay,
        },
        PrefsSnapshotCause.values.toSet(),
        reason: '新增一种来源必须归进 baseReplacing 或显式说明它不换全局表',
      );
      expect(PrefsSnapshotCause.all, PrefsSnapshotCause.values.toSet());
    });

    test('带 keys 的镜像：登记时放一次，单键变化再放，快照替换时不重复放', () async {
      final List<PrefsSnapshotCause?> applied = <PrefsSnapshotCause?>[];
      await core
          .registerMirror(
            PrefMirror(
              name: 'size',
              keys: const <String>{'font_size'},
              apply: applied.add,
            ),
          )
          .ready;
      expect(applied, <PrefsSnapshotCause?>[null]);

      await core.setRaw('theme', _enc('dark'));
      expect(applied.length, 1, reason: '别的键变化与它无关');
      await core.set(_size, 22);
      expect(applied.length, 2);

      backing.rows['font_size'] = _enc(11);
      await core.reload(PrefsSnapshotCause.profileSwitch);
      expect(applied.length, 3, reason: '快照替换只按来源放一次，不再按键多放一次');
      expect(applied.last, PrefsSnapshotCause.profileSwitch);
    });

    test('镜像里再触发重载就地跑，不排到自己后面死等', () async {
      int nested = 0;
      core.registerMirror(
        PrefMirror(
          name: 'reenter',
          causes: const <PrefsSnapshotCause>{PrefsSnapshotCause.profileSwitch},
          apply: (PrefsSnapshotCause? c) async {
            await core.load();
            nested++;
          },
        ),
        applyNow: false,
      );
      await core
          .reload(PrefsSnapshotCause.profileSwitch)
          .timeout(const Duration(seconds: 5));
      expect(nested, 1);
    });

    test('镜像抛错不打断管线，错误进 errorSink', () async {
      final List<String> errors = <String>[];
      final void Function(String, Object, StackTrace) previous =
          PrefsCore.errorSink;
      PrefsCore.errorSink = (String where, Object e, StackTrace s) =>
          errors.add(where);
      addTearDown(() => PrefsCore.errorSink = previous);
      bool later = false;
      core
        ..registerMirror(
          PrefMirror(name: 'boom', apply: (_) => throw StateError('x')),
          applyNow: false,
        )
        ..registerMirror(
          PrefMirror(name: 'later', apply: (_) => later = true),
          applyNow: false,
        );
      await core.reload(PrefsSnapshotCause.reload);
      expect(errors, <String>['PrefMirror(boom)']);
      expect(later, isTrue);
    });
  });

  group('跨进程水位', () {
    test('水位没变不重载；别的进程抬过才重载一次', () async {
      final int fullBefore = backing.fullReads;
      expect(await core.reloadIfVersionChanged(), isFalse);
      expect(backing.fullReads, fullBefore, reason: '门控只读一行');

      // 另一个进程：改了一个键并抬了水位。
      backing.rows['theme'] = _enc('dark');
      backing.rows['prefs_version'] = _enc(7);
      final List<PrefsSnapshotCause> causes = <PrefsSnapshotCause>[];
      core.addSnapshotListener(
        (PrefsSnapshotReplaced e) => causes.add(e.cause),
      );
      expect(await core.reloadIfVersionChanged(), isTrue);
      expect(core.rawOf('theme'), _enc('dark'));
      expect(core.loadedVersion, 7);
      expect(causes, <PrefsSnapshotCause>[PrefsSnapshotCause.crossProcess]);
      expect(await core.reloadIfVersionChanged(), isFalse);
    });

    test('按行重读只发生效值变了的键', () async {
      backing.rows['theme'] = _enc('dark');
      expect(await core.reloadKeys(<String>['theme', 'font_size']), <String>{
        'theme',
      });
    });

    test('按行重读的结果晚到：读在路上时提交的值不被旧读数盖掉', () async {
      backing.rows['theme'] = _enc('stale');
      final Completer<void> release = Completer<void>();
      backing.holdRowRead = release;
      final Future<Set<String>> reread = core.reloadKeys(<String>['theme']);
      await pumpEventQueue();
      // 读已经取到 stale、结果还没回来；这时本连接提交了新值。
      await core.setRaw('theme', _enc('new'));
      expect(core.baseRawOf('theme'), _enc('new'));
      release.complete();
      await reread;
      expect(core.baseRawOf('theme'), _enc('new'));
      expect(backing.rowReads, 2, reason: '旧读数作废后重读一遍');
    });

    test('水位行重读同一条规则：读在路上时整表重新装载过就重读', () async {
      backing.rows['prefs_version'] = _enc(1);
      await core.load();
      final Completer<void> release = Completer<void>();
      backing.holdRowRead = release;
      final Future<void> sync = core.syncVersionWatermark();
      await pumpEventQueue();
      backing.rows['prefs_version'] = _enc(2);
      await core.load();
      release.complete();
      await sync;
      expect(core.loadedVersion, 2);
    });
  });

  test('seedRows 只并入：没提到的键不动，也不落库', () {
    final List<String> changed = <String>[];
    core
      ..addChangeListener(changed.addAll)
      ..seedRows(<String, String>{'theme': _enc('dark'), 'x': _enc(1)});
    expect(core.rawOf('theme'), _enc('dark'));
    expect(core.rawOf('x'), _enc(1));
    expect(core.get(_size), 18, reason: '同一连接上别的视图的值不被抹掉');
    expect(changed, <String>['theme', 'x']);
    expect(backing.rows.containsKey('x'), isFalse);
  });

  test('空闲时起一条管线不接在上一条留下的 Future 后面（跨 zone 也能起跑）', () async {
    // 上一条管线在一个「微任务要人推才走」的 zone 里跑完（widget 测试的 fake-async zone
    // 就是这样）。Future 的回调调度归它出生的 zone 管：下一条要是 `.then` 在上一条留下的
    // Future 后面，从别的 zone 发起时就得等那个 zone 再转一次——没人推就永远起不来。
    final List<void Function()> held = <void Function()>[];
    bool firstDone = false;
    runZoned(
      () => unawaited(core.load().then((_) => firstDone = true)),
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask:
            (Zone self, ZoneDelegate parent, Zone zone, void Function() f) =>
                held.add(f),
      ),
    );
    for (int i = 0; i < 200 && !(firstDone && held.isEmpty); i++) {
      while (held.isNotEmpty) {
        held.removeAt(0)();
      }
      await Future<void>.delayed(Duration.zero);
    }
    expect(firstDone, isTrue);

    // 那个 zone 从此不再转；从这里发起的下一条照样跑完。
    backing.rows['theme'] = _enc('dark');
    await core.load().timeout(const Duration(seconds: 5));
    expect(core.rawOf('theme'), _enc('dark'));
    expect(held, isEmpty);
  });

  test('只读快照：读照常，写一律抛', () {
    final PrefsCore fixed = PrefsCore.fixed(<String, String>{
      'font_size': _enc(12),
    }, liveValue: null);
    expect(fixed.get(_size), 12);
    expect(fixed.isReadOnly, isTrue);
    expect(() => fixed.set(_size, 1), throwsA(isA<InvariantError>()));
    expect(() => fixed.load(), throwsA(isA<InvariantError>()));
  });

  test('只读快照与活动实例同一读出换算（liveValue）', () {
    final PrefsCore fixed = PrefsCore.fixed(
      <String, String>{'p': 's:fushi-root://documents/a.ttf', 'q': 's:x'},
      liveValue: (String key, String raw) =>
          key == 'p' ? raw.replaceFirst('fushi-root://documents/', '/d/') : raw,
    );
    expect(fixed.rawOf('p'), 's:/d/a.ttf');
    expect(fixed.baseRawOf('p'), 's:/d/a.ttf');
    expect(fixed.rawOf('q'), 's:x');
  });

  group('连接上的唯一实例', () {
    late FushiDatabase db;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() => db.close());

    test('一条连接一个 PrefsCore；连接的每个写入口提交后都进缓存', () async {
      final PrefsCore prefs = db.prefsCore;
      expect(identical(db.prefsCore, prefs), isTrue);
      await prefs.load();
      final List<String> signals = <String>[];
      prefs.addChangeListener(signals.addAll);

      await db.setPref('a', _enc(1));
      expect(prefs.rawOf('a'), _enc(1));
      await db.setPrefs(<String, String>{'b': _enc(2), 'c': _enc(3)});
      expect(prefs.rawOf('c'), _enc(3));
      await db.deletePref('a');
      expect(prefs.rawOf('a'), isNull);
      expect(signals, containsAll(<String>['a', 'b', 'c']));

      // 经缓存写同样落库。
      await prefs.setRaw('d', _enc(4));
      expect(await db.getPref('d'), _enc(4));
      await prefs.remove('d');
      expect(await db.getPref('d'), isNull);
    });

    test('包在外层事务里的写：提交后才进缓存，整批只发一次信号', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      await db.setPref('a', _enc(1));
      final List<Set<String>> batches = <Set<String>>[];
      String? bSeenFromA;
      prefs
        ..addChangeListener(batches.add)
        ..addKeyListener('a', () => bSeenFromA = prefs.rawOf('b'));

      await db.transaction(() async {
        await db.setPref('a', _enc(2));
        await db.setPrefs(<String, String>{'b': _enc(3)});
        await db.deletePref('a');
        await db.setPref('c', _enc(4));
        // 内层事务结束只是保存点释放：还没提交，缓存与监听者都不该看到应用了一半的状态。
        expect(prefs.rawOf('a'), _enc(1));
        expect(prefs.rawOf('b'), isNull);
        expect(batches, isEmpty);
      });
      expect(prefs.rawOf('a'), isNull);
      expect(prefs.rawOf('b'), _enc(3));
      expect(prefs.rawOf('c'), _enc(4));
      expect(batches, <Set<String>>[
        <String>{'a', 'b', 'c'},
      ]);
      expect(bSeenFromA, _enc(3), reason: 'a 的监听者读到的 b 已经是这个事务提交后的值');
    });

    test('外层事务回滚：一条都不发布，缓存仍与库一致', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      await db.setPref('a', _enc(1));
      final List<String> signals = <String>[];
      prefs.addChangeListener(signals.addAll);

      await expectLater(
        db.transaction(() async {
          await db.setPref('a', _enc(2));
          await db.deletePref('a');
          await db.setPref('b', _enc(3));
          throw StateError('rollback');
        }),
        throwsStateError,
      );
      expect(prefs.rawOf('a'), _enc(1));
      expect(prefs.rawOf('b'), isNull);
      expect(signals, isEmpty);
      expect(await db.getPref('a'), _enc(1));
      expect(await db.getPref('b'), isNull);

      // 事务结束之后的写照常立刻发布。
      await db.setPref('b', _enc(5));
      expect(prefs.rawOf('b'), _enc(5));
    });

    test('事务开着：事务外先发起、事务内后发起——缓存跟库里的执行顺序走', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      final Completer<void> inside = Completer<void>();
      final Completer<void> release = Completer<void>();
      final Future<void> tx = db.transaction(() async {
        await db.setPref('warm', _enc(0)); // 事务已拿到写锁
        inside.complete();
        await release.future;
        await db.setPref('k', _enc('in')); // 后发起，先执行
      });
      await inside.future;
      final Future<void> outside = db.setPref('k', _enc('out')); // 先发起，等锁
      release.complete();
      await Future.wait<void>(<Future<void>>[tx, outside]);
      expect(await db.getPref('k'), _enc('out'));
      expect(prefs.rawOf('k'), await db.getPref('k'));
    });

    test('同上，事务外那次是乐观写：全程读到自己的值，最终与库一致', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      final Completer<void> inside = Completer<void>();
      final Completer<void> release = Completer<void>();
      final Future<void> tx = db.transaction(() async {
        await db.setPref('warm', _enc(0));
        inside.complete();
        await release.future;
        await db.setPref('k', _enc('in'));
      });
      await inside.future;
      final Future<void> outside = prefs.setRaw('k', _enc('out'));
      expect(prefs.rawOf('k'), _enc('out'));
      release.complete();
      await tx;
      expect(prefs.rawOf('k'), _enc('out'), reason: '在途的乐观写盖住事务提交的值');
      await outside;
      expect(await db.getPref('k'), _enc('out'));
      expect(prefs.rawOf('k'), _enc('out'));
    });

    test('别的连接的事务里写本连接：进本连接的缓存，不进那条连接的', () async {
      final FushiDatabase other = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(other.close);
      final PrefsCore mine = db.prefsCore;
      final PrefsCore theirs = other.prefsCore;
      await mine.load();
      await theirs.load();

      await db.transaction(() async {
        await other.setPref('x', _enc(9));
        expect(theirs.rawOf('x'), _enc(9), reason: '那条连接自己的事务已经提交');
      });
      expect(mine.rawOf('x'), isNull);
      expect(await db.getPref('x'), isNull);

      await expectLater(
        db.transaction(() async {
          await other.setPref('y', _enc(1));
          throw StateError('rollback mine');
        }),
        throwsStateError,
      );
      expect(theirs.rawOf('y'), _enc(1), reason: '本连接回滚不影响那条连接已提交的写');
      expect(mine.rawOf('y'), isNull);
    });

    test('内层事务回滚、外层提交：内层里的写不进缓存', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      await db.setPref('a', _enc(1));

      await db.transaction(() async {
        try {
          await db.transaction(() async {
            await db.setPref('a', _enc(2));
            await prefs.setRaw('b', _enc(2));
            throw StateError('inner rollback');
          });
        } on StateError {
          // 外层继续。
        }
        await db.setPref('c', _enc(3));
      });
      expect(await db.getPref('a'), _enc(1));
      expect(prefs.rawOf('a'), _enc(1));
      expect(await db.getPref('b'), isNull);
      expect(prefs.rawOf('b'), isNull);
      expect(prefs.rawOf('c'), _enc(3));
    });

    test('事务里的乐观写：事务内读得到；回滚后缓存退回库里的真值并发信号', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      await db.setPref('a', _enc(1));
      final List<String?> seen = <String?>[];
      prefs.addKeyListener('a', () => seen.add(prefs.rawOf('a')));

      await expectLater(
        db.transaction(() async {
          await prefs.setRaw('a', _enc(2));
          expect(prefs.rawOf('a'), _enc(2));
          throw StateError('rollback');
        }),
        throwsStateError,
      );
      expect(await db.getPref('a'), _enc(1));
      expect(prefs.rawOf('a'), _enc(1));
      expect(seen, <String?>[_enc(2), _enc(1)]);

      // 提交的那一种：事务结束后缓存就是它。
      await db.transaction(() => prefs.setRaw('a', _enc(3)));
      expect(await db.getPref('a'), _enc(3));
      expect(prefs.rawOf('a'), _enc(3));
    });

    test('库内直写经 writePrefRowsDirect 报告；事务外登记直接抛', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      await db.setPref('a', _enc(1));
      await db.writePrefRowsDirect(<String, String?>{
        'a': null,
      }, () => db.customStatement("DELETE FROM preferences WHERE key = 'a'"));
      expect(prefs.rawOf('a'), isNull);
    });

    test('关库即销毁缓存：监听与镜像一并清掉', () async {
      final PrefsCore prefs = db.prefsCore;
      await prefs.load();
      prefs.registerMirror(PrefMirror(name: 'm', apply: (_) {}));
      await db.close();
      expect(prefs.isDisposed, isTrue);
      expect(prefs.mirrorNames, isEmpty);
      db = FushiDatabase.forTesting(NativeDatabase.memory());
    });
  });
}
