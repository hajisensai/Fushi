import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 路径类偏好键（`PrefKey.pathShape`，第 3 批 D2）的**每个**写入口都经写边界换算：本机绝对
/// 路径写进去，库里落逻辑路径文本。漏一个入口，对端发来的（`setPrefIfNewer`，设置同步入境）
/// 或运行期改写的（`putPrefRowUnstamped`）绝对路径就原样躺进逻辑路径键。
void main() {
  const String docs = '/home/u/Fushi/data';
  const String key = 'test_path_key';
  final PrefKeyRegistry registry = PrefKeyRegistry(<PrefKeyDef>[
    PrefKey.untyped(
      key,
      policy: PrefPolicy.profile,
      kind: PrefKind.setting,
      pathShape: const BarePathShape(),
    ),
  ]);
  const String local = '$docs/video_subtitles/a.srt';
  const String stored = 'fushi-root://documents/video_subtitles/a.srt';

  late FushiDatabase db;

  setUp(() {
    rootRegistry.reset();
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: docs}),
    );
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: DatabaseHostContext.forTests(prefRegistry: registry),
    );
  });

  tearDown(() async {
    await db.close();
    rootRegistry.reset();
  });

  final Map<String, Future<void> Function(FushiDatabase db)> writes =
      <String, Future<void> Function(FushiDatabase db)>{
        'setPref': (FushiDatabase db) => db.setPref(key, 's:$local'),
        'insertPrefIfAbsent': (FushiDatabase db) =>
            db.insertPrefIfAbsent(key, 's:$local'),
        'setPrefIfNewer': (FushiDatabase db) =>
            db.setPrefIfNewer(key, 's:$local', updatedAt: 5),
        'putPrefRowUnstamped': (FushiDatabase db) =>
            db.putPrefRowUnstamped(key, 's:$local'),
      };

  for (final MapEntry<String, Future<void> Function(FushiDatabase db)> write
      in writes.entries) {
    test('${write.key}：本机路径落库为逻辑路径，读口还原成本机路径', () async {
      await write.value(db);
      expect(await db.getPref(key), 's:$stored');
      expect(db.localPrefValue(key, (await db.getPref(key))!), 's:$local');
    });
  }

  test('已是库内形态的值写回不变（运行期改写经 putPrefRowUnstamped 写回）', () async {
    await db.putPrefRowUnstamped(key, 's:$stored');
    expect(await db.getPref(key), 's:$stored');
  });
}
