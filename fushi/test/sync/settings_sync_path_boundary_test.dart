import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/sync/settings_sync.dart';
import '../helpers/app_prefs_host_context.dart';

/// 设置同步的线上形态不因第 3 批 D2 改形（设计 §5）：路径类可移植键在库里存逻辑路径，出境
/// 换回本机路径，入境经写边界换回逻辑路径。
void main() {
  const String docs = '/home/u/docs';
  const String key = 'video_remote_subtitle_files';
  String filesJson(String path) => jsonEncode(<String, List<String>>{
    'remote/1#ep0': <String>[path],
  });

  late FushiDatabase db;

  setUp(() {
    rootRegistry.reset();
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: docs}),
    );
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: appPrefsTestHostContext(),
    );
  });

  tearDown(() async {
    await db.close();
    rootRegistry.reset();
    rootRegistry.registerRoots(StorageRootTable.none);
  });

  test('路径类可移植键出境是本机路径、入境落逻辑路径', () async {
    expect(PortableSettingsPolicy.isPortable(key), isTrue);
    await db.setPref(key, filesJson('$docs/video_subtitles/a.srt'));
    expect(
      await db.getPref(key),
      contains('fushi-root://documents/video_subtitles/a.srt'),
    );

    final Map<String, PortableSettingValue> out =
        await loadLocalPortableSettings(db);
    expect(out[key]!.value, filesJson('$docs/video_subtitles/a.srt'));

    final int now = DateTime.now().millisecondsSinceEpoch;
    final int changed =
        await applyAdoptedSettings(db, <String, PortableSettingValue>{
          key: PortableSettingValue(
            filesJson('$docs/video_subtitles/b.srt'),
            now + 60000,
          ),
        }, nowMs: now);
    expect(changed, 1);
    expect(
      await db.getPref(key),
      contains('fushi-root://documents/video_subtitles/b.srt'),
    );
  });
}
