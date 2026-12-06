// 拍板台 pr4581-remote-sources（coexist）：本机库的远端来源（互联 / 云盘）并存，
// 书架按来源优先级合并、每本书记住自己的来源。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/own_library_remote_sources.dart';
import 'package:fushi/src/sync/remote_book_sources.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteBookInfo;

void main() {
  group('resolveOwnLibraryRemoteSources', () {
    test('互联与云盘都可用：两者并存，互联在前', () async {
      final OwnLibraryRemoteSources<String> r =
          await resolveOwnLibraryRemoteSources<String>(
            interconnect: () async => 'interconnect',
            cloud: () async => 'cloud',
          );
      expect(r.sources, <String>['interconnect', 'cloud']);
      expect(r.failures, isEmpty);
    });

    test('只有云盘：只列云盘（此前的回退语义仍成立）', () async {
      final OwnLibraryRemoteSources<String> r =
          await resolveOwnLibraryRemoteSources<String>(
            interconnect: () async => null,
            cloud: () async => 'cloud',
          );
      expect(r.sources, <String>['cloud']);
    });

    test('一个来源解析抛错：另一个照常可用，错误进 failures', () async {
      final OwnLibraryRemoteSources<String> r =
          await resolveOwnLibraryRemoteSources<String>(
            interconnect: () async => 'interconnect',
            cloud: () async => throw StateError('offline'),
          );
      expect(r.sources, <String>['interconnect']);
      expect(r.failures.single.error, isA<StateError>());
      expect(r.sourcesOrThrow, throwsStateError);
    });
  });

  group('mergeRemoteBookListings', () {
    String keyOf(String title) => title.toLowerCase();
    RemoteBookInfo book(String title, {String? bookKey}) =>
        RemoteBookInfo(title: title, hasContent: true, bookKey: bookKey);

    test('同一本书（书名键相同）只留优先级高的来源，各来源独有的都列出', () {
      final MergedRemoteBooks merged = mergeRemoteBookListings(
        <RemoteBookSourceListing>[
          RemoteBookSourceListing(
            sourceId: 'interconnect',
            books: <RemoteBookInfo>[
              book('Shared', bookKey: 'shared'),
              book('HostOnly', bookKey: 'hostonly'),
            ],
          ),
          RemoteBookSourceListing(
            sourceId: 'cloud:webDav',
            // 云盘的 downloadId 是文件夹定位符，与互联的 bookKey 不同值域：靠书名键认出同一本。
            books: <RemoteBookInfo>[book('shared'), book('CloudOnly')],
          ),
        ],
        keyOf: keyOf,
      );
      expect(merged.books.map((RemoteBookInfo b) => b.title), <String>[
        'Shared',
        'HostOnly',
        'CloudOnly',
      ]);
      expect(merged.owners['shared'], 'interconnect');
      expect(merged.owners['hostonly'], 'interconnect');
      expect(merged.owners['CloudOnly'], 'cloud:webDav');
    });

    test('host 显式 bookKey 与书名不同源时也认得出同一本', () {
      final MergedRemoteBooks merged = mergeRemoteBookListings(
        <RemoteBookSourceListing>[
          RemoteBookSourceListing(
            sourceId: 'interconnect',
            books: <RemoteBookInfo>[book('Renamed (2)', bookKey: 'k1')],
          ),
          RemoteBookSourceListing(
            sourceId: 'cloud:webDav',
            books: <RemoteBookInfo>[book('Other', bookKey: 'k1')],
          ),
        ],
        keyOf: keyOf,
      );
      expect(merged.books, hasLength(1));
      expect(merged.owners['k1'], 'interconnect');
    });

    test('同一来源内部不互相去重（那是来源自己的清单语义）', () {
      final MergedRemoteBooks merged = mergeRemoteBookListings(
        <RemoteBookSourceListing>[
          RemoteBookSourceListing(
            sourceId: 'cloud:webDav',
            books: <RemoteBookInfo>[
              book('A', bookKey: 'f1'),
              book('a', bookKey: 'f2'),
            ],
          ),
        ],
        keyOf: keyOf,
      );
      expect(merged.books, hasLength(2));
    });
  });
}
