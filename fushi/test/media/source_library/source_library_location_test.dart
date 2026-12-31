import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/source_library/source_library_location.dart';
import 'package:fushi_core/fushi_core.dart';

MediaSourceRow _row(String transport, String root, {String? config}) =>
    MediaSourceRow(
      id: 1,
      label: 'x',
      mediaKind: 'book',
      transport: transport,
      rootPath: root,
      configJson: config,
      mediaCount: 0,
      recursive: true,
      videoGroupingMode: 'series',
      isPrivate: false,
      autoScan: false,
      sortOrder: 0,
      createdAt: 1,
      lastScanId: 0,
    );

void main() {
  test('本地来源：完整路径，带条目在来源里的位置', () {
    final MediaSourceRow row = _row('local', '/books');
    expect(sourceLibraryLocation(row), '/books');
    expect(sourceLibraryLocation(row, relPath: '.'), '/books');
    expect(sourceLibraryLocation(row, relPath: 'a/b.epub'), '/books/a/b.epub');
    expect(
      sourceLibraryLocation(_row('local', 'C:/'), relPath: 'b.epub'),
      'C:/b.epub',
    );
  });

  test('网络来源：详情页不写用户名，地址里自带的账号密码在哪都不显示', () {
    final MediaSourceRow sftp = _row(
      'sftp',
      '/srv/books',
      config: '{"host":"nas","username":"me"}',
    );
    expect(sourceLibraryLocation(sftp), 'SFTP · me@nas  /srv/books');
    expect(
      sourceLibraryLocation(sftp, relPath: 'a.epub', showAccount: false),
      'SFTP · nas  /srv/books/a.epub',
    );
    final MediaSourceRow webdav = _row(
      'webdav',
      'https://me:p%40ss@nas.example/dav/books@home',
      config: '{"host":"nas.example"}',
    );
    for (final bool account in <bool>[true, false]) {
      expect(
        sourceLibraryLocation(webdav, showAccount: account),
        'WEBDAV · nas.example  https://nas.example/dav/books@home',
      );
    }
  });
}
