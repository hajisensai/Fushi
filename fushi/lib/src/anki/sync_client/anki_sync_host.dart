import 'package:fushi_engine/anki_sync/anki_sync_session.dart';
import 'package:fushi_engine/anki_sync/fushi_anki_sync_client.dart';
import 'package:fushi_engine/anki_sync/fushi_anki_sync_locator.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

bool _resolved = false;
AnkiSyncSession? _session;

/// 全 app 唯一的同步客户端会话（一个 helper 进程、一个本地库、一份日志）。
/// 本机找不到 `fushi-anki-sync`（移动端、没带 helper 的安装包）时为 null——
/// 设置页据此不显示这个后端。
AnkiSyncSession? get sharedAnkiSyncSession {
  if (_resolved) return _session;
  _resolved = true;
  final String? exe = resolveFushiAnkiSyncExecutable();
  if (exe == null) return null;
  return _session = AnkiSyncSession(
    root: () => AppPaths.areaDirectory(EngineStorageArea.ankiSync),
    startClient: () => FushiAnkiSyncClient.start(exe),
  );
}
