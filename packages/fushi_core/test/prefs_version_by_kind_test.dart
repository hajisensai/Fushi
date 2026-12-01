import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 架构重构 F5 第一步：写偏好要不要抬跨进程水位 `prefs_version` 由键类别决定，在写库入口
/// 一处判定（不由调用方挑）。设置、跨进程状态、未登记的键抬；状态不抬。
void main() {
  final PrefKeyRegistry registry = PrefKeyRegistry(<PrefKeyDef>[
    PrefKey.untyped(
      'font_size',
      policy: PrefPolicy.profile,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      'work_session',
      policy: PrefPolicy.local,
      kind: PrefKind.crossProcessState,
    ),
    PrefKey.untyped(
      'onboarding_done',
      policy: PrefPolicy.unscoped,
      kind: PrefKind.state,
    ),
    PrefKeyFamily.untyped(
      prefix: 'audiobook_pos_',
      policy: PrefPolicy.progress,
      kind: PrefKind.state,
    ),
    // 包住一个状态族的设置族：同一个键命中两条声明，有一条要抬就抬。
    PrefKeyFamily.untyped(
      prefix: 'video_',
      policy: PrefPolicy.profile,
      kind: PrefKind.setting,
    ),
    PrefKeyFamily.untyped(
      prefix: 'video_position_',
      policy: PrefPolicy.profile,
      kind: PrefKind.state,
    ),
    // 开放命名空间的成员不算声明过：按未登记处理。
    PrefKeyFamily.openNamespace(
      prefix: 'src:',
      policy: PrefPolicy.profile,
      kind: PrefKind.state,
    ),
  ]);

  group('PrefKeyRegistry.signalsOtherProcesses', () {
    test('按类别：设置 / 跨进程状态抬，状态不抬', () {
      expect(registry.signalsOtherProcesses('font_size'), isTrue);
      expect(registry.signalsOtherProcesses('work_session'), isTrue);
      expect(registry.signalsOtherProcesses('onboarding_done'), isFalse);
      expect(registry.signalsOtherProcesses('audiobook_pos_book1'), isFalse);
    });

    test('未登记的键按设置处理（保守）', () {
      expect(registry.signalsOtherProcesses('nobody_registered_me'), isTrue);
    });

    test('开放命名空间的成员按未登记处理', () {
      expect(registry.signalsOtherProcesses('src:mangadex:lang'), isTrue);
    });

    test('命中多条声明时只要有一条要抬就抬', () {
      expect(registry.signalsOtherProcesses('video_position_ep1'), isTrue);
    });

    test('PrefKind 每个值都给了答案', () {
      expect(
        <PrefKind, bool>{
          for (final PrefKind kind in PrefKind.values)
            kind: kind.signalsOtherProcesses,
        },
        <PrefKind, bool>{
          PrefKind.setting: true,
          PrefKind.state: false,
          PrefKind.crossProcessState: true,
        },
      );
    });
  });

  group('写库入口按类别抬 prefs_version', () {
    late FushiDatabase db;

    Future<int> version() async {
      final String? raw = await db.getPref(FushiDatabase.prefsVersionKey);
      return raw == null ? 0 : PrefCodec.decode<int>(raw, 0);
    }

    /// 跑 [write]，返回它让水位涨了多少。
    Future<int> bumpsOf(Future<void> Function() write) async {
      final int before = await version();
      await write();
      return await version() - before;
    }

    setUp(() {
      db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
        hostContext: DatabaseHostContext.forTests(prefRegistry: registry),
      );
    });
    tearDown(() => db.close());

    test('setPref：状态不抬，设置 / 跨进程状态 / 未登记抬一次', () async {
      expect(await bumpsOf(() => db.setPref('audiobook_pos_b', 'i:5')), 0);
      expect(await bumpsOf(() => db.setPref('onboarding_done', 'b:true')), 0);
      expect(await bumpsOf(() => db.setPref('font_size', 'i:16')), 1);
      expect(await bumpsOf(() => db.setPref('work_session', 's:3')), 1);
      expect(await bumpsOf(() => db.setPref('unregistered', 's:x')), 1);
      // 状态值照常落库。
      expect(await db.getPref('audiobook_pos_b'), 'i:5');
    });

    test('setPrefs：全是状态不抬；混了设置只抬一次', () async {
      expect(
        await bumpsOf(
          () => db.setPrefs(<String, String>{
            'audiobook_pos_a': 'i:1',
            'audiobook_pos_b': 'i:2',
          }),
        ),
        0,
      );
      expect(
        await bumpsOf(
          () => db.setPrefs(<String, String>{
            'audiobook_pos_a': 'i:3',
            'font_size': 'i:18',
            'work_session': 's:4',
          }),
        ),
        1,
      );
    });

    test('删除也按类别抬（删一个设置别的进程同样要看到）', () async {
      await db.setPref('font_size', 'i:16');
      await db.setPref('audiobook_pos_b', 'i:5');
      expect(await bumpsOf(() => db.deletePref('audiobook_pos_b')), 0);
      expect(await bumpsOf(() => db.deletePref('font_size')), 1);
      await db.setPref('font_size', 'i:16');
      expect(
        await bumpsOf(() => db.deletePrefs(<String>['audiobook_pos_a'])),
        0,
      );
      expect(
        await bumpsOf(
          () => db.deletePrefs(<String>['audiobook_pos_a', 'font_size']),
        ),
        1,
      );
    });

    test('条件写入口：写成了才按类别抬', () async {
      await db.setPref('audiobook_pos_b', 'i:1');
      await db.setPref('font_size', 'i:1');
      expect(
        await bumpsOf(
          () => db.compareAndSetPref(
            'audiobook_pos_b',
            expectedValue: 'i:1',
            newValue: 'i:2',
          ),
        ),
        0,
      );
      expect(
        await bumpsOf(
          () => db.compareAndSetPref(
            'font_size',
            expectedValue: 'i:1',
            newValue: 'i:2',
          ),
        ),
        1,
      );
      expect(
        await bumpsOf(() => db.insertPrefIfAbsent('audiobook_pos_new', 'i:1')),
        0,
      );
      expect(
        await bumpsOf(() => db.insertPrefIfAbsent('work_session', 's:1')),
        1,
      );
      expect(
        await bumpsOf(
          () => db.setPrefIfNewer('audiobook_pos_c', 'i:1', updatedAt: 10),
        ),
        0,
      );
      expect(
        await bumpsOf(
          () => db.setPrefIfNewer('font_size', 'i:9', updatedAt: 1),
        ),
        0,
        reason: '没写成（本地戳更新）就不抬',
      );
    });

    test('不动 LWW 戳的入口与库内直写同样按类别', () async {
      expect(
        await bumpsOf(() => db.putPrefRowUnstamped('audiobook_pos_x', 'i:1')),
        0,
      );
      expect(
        await bumpsOf(() => db.putPrefRowUnstamped('unregistered', 's:1')),
        1,
      );
      expect(
        await bumpsOf(
          () => db.writePrefRowsDirect(
            <String, String?>{'onboarding_done': 'b:true'},
            () => db.customStatement(
              "INSERT INTO preferences (key, value, updated_at) VALUES "
              "('onboarding_done', 'b:true', 0)",
            ),
          ),
        ),
        0,
      );
    });

    test('快照替换无条件抬一次', () async {
      expect(await bumpsOf(db.signalPrefsSnapshotReplaced), 1);
    });

    test('直写版本键本身不在自己的值上再抬', () async {
      await db.setPref(FushiDatabase.prefsVersionKey, PrefCodec.encode(7));
      expect(await version(), 7);
    });
  });

  test('开库上下文的登记表为空：每个键都按未登记的设置抬', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.setPref('audiobook_pos_b', 'i:5');
    final String? raw = await db.getPref(FushiDatabase.prefsVersionKey);
    expect(raw == null ? 0 : PrefCodec.decode<int>(raw, 0), 1);
  });
}
