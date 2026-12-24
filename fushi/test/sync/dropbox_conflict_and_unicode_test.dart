// BUG-6449：Dropbox 的 409 要按内层 tag 分「不存在 / 已存在 / 其它」，`Dropbox-API-Arg`
// 头只能是 ASCII。这里把两个 Dropbox 域名改写到本机 HttpServer，请求走真的 dart:io
// （MockClient 不校验请求头，测不出 FormatException）；假服务端带内存文件树，回包
// 形状照 Dropbox API v2。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/dropbox_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_http.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// 把请求原样转给本机假服务端，只换 scheme / host / port。
class _LoopbackClient extends http.BaseClient {
  _LoopbackClient(this.port);

  final int port;
  final IOClient _inner = IOClient(HttpClient());

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final http.StreamedRequest copy = http.StreamedRequest(
      request.method,
      request.url.replace(scheme: 'http', host: '127.0.0.1', port: port),
    );
    copy.headers.addAll(request.headers);
    copy.contentLength = request.contentLength;
    request.finalize().listen(
      copy.sink.add,
      onError: copy.sink.addError,
      onDone: copy.sink.close,
    );
    return _inner.send(copy);
  }

  @override
  void close() => _inner.close();
}

class _FakeDropbox {
  final Set<String> folders = <String>{};
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final List<String> apiArgs = <String>[];

  /// 端点 → 强制回的 409 `error` 对象。
  final Map<String, Map<String, Object?>> forcedErrors =
      <String, Map<String, Object?>>{};

  static Map<String, Object?> pathError(Map<String, Object?> inner) =>
      <String, Object?>{'.tag': 'path', 'path': inner};

  Map<String, Object?> _entry(String path) => <String, Object?>{
    '.tag': folders.contains(path) ? 'folder' : 'file',
    'name': path.split('/').last,
    'path_display': path,
    'path_lower': path.toLowerCase(),
  };

  Future<void> handle(HttpRequest req) async {
    final String endpoint = req.uri.path.replaceFirst('/2/', '');
    final Uint8List body = await req
        .fold<BytesBuilder>(
          BytesBuilder(),
          (BytesBuilder b, List<int> c) => b..add(c),
        )
        .then((BytesBuilder b) => b.takeBytes());
    final String? header = req.headers.value('Dropbox-API-Arg');
    if (header != null) apiArgs.add(header);
    final Map<String, dynamic> arg =
        jsonDecode(header ?? utf8.decode(body)) as Map<String, dynamic>;
    final String? path = arg['path'] as String?;

    void reply(int status, Object json) {
      req.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(json));
    }

    void fail(Map<String, Object?> error) =>
        reply(409, <String, Object?>{'error_summary': '..', 'error': error});

    final Map<String, Object?>? forced = forcedErrors[endpoint];
    if (forced != null) {
      fail(forced);
    } else {
      switch (endpoint) {
        case 'files/get_metadata':
          if (folders.contains(path) || files.containsKey(path)) {
            reply(200, _entry(path!));
          } else {
            fail(pathError(<String, Object?>{'.tag': 'not_found'}));
          }
        case 'files/create_folder_v2':
          if (folders.contains(path) || files.containsKey(path)) {
            fail(
              pathError(<String, Object?>{
                '.tag': 'conflict',
                'conflict': <String, Object?>{
                  '.tag': folders.contains(path) ? 'folder' : 'file',
                },
              }),
            );
          } else {
            folders.add(path!);
            reply(200, <String, Object?>{'metadata': _entry(path)});
          }
        case 'files/delete_v2':
          if (folders.remove(path) || files.remove(path) != null) {
            reply(200, <String, Object?>{});
          } else {
            fail(<String, Object?>{
              '.tag': 'path_lookup',
              'path_lookup': <String, Object?>{'.tag': 'not_found'},
            });
          }
        case 'files/upload':
          files[path!] = body;
          reply(200, _entry(path));
        case 'files/upload_session/start':
          reply(200, <String, Object?>{'session_id': 's'});
        case 'files/upload_session/append_v2':
          reply(200, <String, Object?>{});
        case 'files/upload_session/finish':
          final String target =
              (arg['commit'] as Map<String, dynamic>)['path'] as String;
          files[target] = Uint8List(0);
          reply(200, _entry(target));
        case 'files/download':
          req.response.headers.contentType = ContentType.binary;
          req.response.add(files[path]!);
        default:
          reply(400, <String, Object?>{'unexpected': endpoint});
      }
    }
    await req.response.close();
  }
}

void main() {
  late HttpServer server;
  late _LoopbackClient client;
  late _FakeDropbox dropbox;
  late Directory tmp;
  final DropboxSyncBackend backend = DropboxSyncBackend.instance;

  setUp(() async {
    dropbox = _FakeDropbox();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(dropbox.handle);
    client = _LoopbackClient(server.port);
    debugSetSyncHttpClient(client);
    backend
      ..clearCache()
      ..debugSetAccessToken('t');
    tmp = await Directory.systemTemp.createTemp('dbx_unicode_test');
  });

  tearDown(() async {
    debugSetSyncHttpClient(null);
    backend
      ..clearCache()
      ..debugSetAccessToken(null);
    DropboxSyncBackend.debugUploadSessionThresholdBytes = null;
    client.close();
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  group('409 按内层 tag 区分', () {
    test('文件夹已存在：同一轮再次确保、第二轮、第二台设备都成功', () async {
      Future<void> round() async {
        final String root = await backend.findOrCreateRootFolder();
        expect(root, '/fushi-data');
        for (int i = 0; i < 2; i++) {
          expect(await backend.ensureNamespace('tags'), '$root/tags');
        }
        expect(
          await backend.ensureBookFolder(bookTitle: 'Book', rootFolderId: root),
          '$root/Book',
        );
      }

      await round();
      // 第二轮 / 第二台设备：内存缓存是空的，远端文件夹都在。
      backend.clearCache();
      await round();
      expect(dropbox.folders, <String>{
        '/fushi-data',
        '/fushi-data/tags',
        '/fushi-data/Book',
      });
    });

    test('探根与建根之间被另一台设备抢先建好：仍算成功', () async {
      dropbox
        ..folders.add('/fushi-data')
        ..forcedErrors['files/get_metadata'] = _FakeDropbox.pathError(
          <String, Object?>{'.tag': 'not_found'},
        );
      expect(await backend.findOrCreateRootFolder(), '/fushi-data');
    });

    test('同名的是文件：不能当成文件夹已就绪', () async {
      dropbox.files['/fushi-data/tags'] = Uint8List(0);
      await expectLater(
        backend.ensureNamespace('tags'),
        throwsA(
          isA<SyncBackendError>().having(
            (SyncBackendError e) => e.message,
            'message',
            contains('conflict'),
          ),
        ),
      );
    });

    test('不存在：查找返回 null，删除幂等', () async {
      expect(await backend.findContentFile('/fushi-data', 'a.epub'), isNull);
      await backend.deleteAsset('/fushi-data/gone.json');
    });

    test('其它 path 错误照常抛出，不当成「不存在」', () async {
      final Map<String, Object?> denied = <String, Object?>{
        '.tag': 'no_write_permission',
      };
      dropbox.forcedErrors['files/delete_v2'] = <String, Object?>{
        '.tag': 'path_write',
        'path_write': denied,
      };
      dropbox.forcedErrors['files/get_metadata'] = _FakeDropbox.pathError(
        <String, Object?>{'.tag': 'restricted_content'},
      );
      dropbox.forcedErrors['files/create_folder_v2'] = _FakeDropbox.pathError(
        denied,
      );
      final Matcher throwsReal = throwsA(
        allOf(isA<SyncBackendError>(), isNot(isA<SyncNotFoundError>())),
      );
      await expectLater(backend.deleteAsset('/x'), throwsReal);
      await expectLater(backend.findContentFile('/x', 'y'), throwsReal);
      await expectLater(backend.ensureNamespace('tags'), throwsReal);
    });
  });

  group('Dropbox-API-Arg 只含 ASCII', () {
    // 含增补平面字符（代理对）与 DEL（JSON 不转义它，HTTP 头不许出现）。
    const String title = '吾輩は猫である 𠮟る\x7f';
    const String folder = '/fushi-data/$title';

    tearDown(() {
      expect(dropbox.apiArgs, isNotEmpty);
      for (final String arg in dropbox.apiArgs) {
        expect(arg, matches(RegExp(r'^[\x20-\x7e]+$')));
      }
    });

    test('JSON 与字节资产：上传、下载往返', () async {
      const Map<String, Object?> payload = <String, Object?>{'書名': '猫'};
      await backend.putJsonAsset(folder, '進捗.json', payload);
      expect(dropbox.files.keys, <String>['$folder/進捗.json']);
      expect(await backend.getJsonAsset('$folder/進捗.json'), payload);
      expect(
        await backend.getBytesAsset('$folder/進捗.json'),
        utf8.encode(jsonEncode(payload)),
      );
    });

    test('内容文件：单次上传与下载往返', () async {
      final File source = File('${tmp.path}/in')..writeAsStringSync('本文');
      final File target = File('${tmp.path}/out');
      await backend.uploadContentFile(
        folderId: folder,
        fileName: '猫.epub',
        file: source,
      );
      await backend.downloadContentFile(
        fileId: '$folder/猫.epub',
        destination: target,
      );
      expect(await target.readAsString(), '本文');
    });

    test('内容文件：大文件的 upload session', () async {
      DropboxSyncBackend.debugUploadSessionThresholdBytes = 1;
      final File source = File('${tmp.path}/in')..writeAsStringSync('本文');
      await backend.uploadContentFile(
        folderId: folder,
        fileName: '猫.epub',
        file: source,
      );
      expect(dropbox.files.keys, <String>['$folder/猫.epub']);
    });
  });
}
