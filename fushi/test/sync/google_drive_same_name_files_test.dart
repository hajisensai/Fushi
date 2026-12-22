// BUG-6300：Google Drive 同一个文件夹里可以有多个同名文件。覆盖写前要把它们全删掉，所以后端必须
// 答得出「全部同名文件」：翻完所有页、不把同名文件夹算进去（拿去删会连内容一起删）；
// 「防扫盘混淆」那层包装也不能把它退化成只看第一份。
//
// 走真实的 GoogleDriveHandler / 后端 / 包装，假的只有底层 HTTP。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/google_drive_auth.dart';
import 'package:fushi/src/sync/google_drive_handler.dart';
import 'package:fushi/src/sync/google_drive_sync_backend.dart';
import 'package:fushi/src/sync/obfuscating_sync_backend.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:googleapis_auth/googleapis_auth.dart' as auth;
import 'package:http/http.dart' as http;

/// `files.list` 每页一个文件，共三份同名的。
class _PagedDrive extends http.BaseClient {
  final List<String> queries = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final Map<String, String> params = request.url.queryParameters;
    queries.add(params['q'] ?? '');
    final int page = int.parse(params['pageToken'] ?? '0');
    return http.StreamedResponse(
      Stream<List<int>>.value(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'files': <Object?>[
              <String, Object?>{'id': 'f$page', 'name': 'meta.json'},
            ],
            if (page < 2) 'nextPageToken': '${page + 1}',
          }),
        ),
      ),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );
  }
}

void main() {
  late _PagedDrive google;

  setUp(() {
    google = _PagedDrive();
    GoogleDriveAuth.instance.debugInstallDesktopSession(
      google,
      auth.AccessCredentials(
        auth.AccessToken(
          'Bearer',
          'token',
          DateTime.now().toUtc().add(const Duration(minutes: 30)),
        ),
        'refresh-token',
        <String>['https://www.googleapis.com/auth/drive.appdata'],
      ),
    );
  });

  tearDown(() async {
    await GoogleDriveAuth.instance.signOut();
    GoogleDriveHandler.instance.clearCache();
  });

  for (final (String name, SyncAssetStore store) in <(String, SyncAssetStore)>[
    ('Drive 后端', GoogleDriveSyncBackend.instance),
    ('混淆包装', ObfuscatingSyncBackend(GoogleDriveSyncBackend.instance)),
  ]) {
    test('$name：同名文件一份不漏，跨页也算，不含文件夹', () async {
      final List<AssetEntry> found = await store.findAssetsNamed(
        'dir',
        'meta.json',
      );
      expect(found.map((AssetEntry e) => e.id), <String>['f0', 'f1', 'f2']);
      expect(google.queries, hasLength(3));
      for (final String q in google.queries) {
        expect(q, contains("'dir' in parents"));
        expect(q, contains("name='meta.json'"));
        expect(q, contains("mimeType!='application/vnd.google-apps.folder'"));
      }
    });
  }
}
