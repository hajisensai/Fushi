import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/downloads/host_download_routes.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// 互联 wire 的「容忍对端多发字段」只在挂载层声明一次（`interconnectOpDispatcher` →
/// `CtlCall.peerWire`），不按操作声明逐条开：新挂到互联面的操作自动带上，app / admin
/// 面的同一份声明照旧严格校验。
void main() {
  test('守卫：engine 里挂互联操作的分发器只经 interconnectOpDispatcher 建', () {
    final RegExp direct = RegExp(r'\bCtlShelfDispatcher\s*\(');
    final List<String> offenders = <String>[
      for (final FileSystemEntity f in Directory(
        'lib',
      ).listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            !f.path.endsWith('interconnect_op_dispatcher.dart') &&
            direct.hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(offenders, isEmpty);
  });

  test('互联面：对端多发的未知字段被忽略（老 / 新对端照常能建任务）', () async {
    final _Host host = _Host();
    final shelf.Response r = await HostDownloadsInterconnectModule(host)
        .dispatch(
          shelf.Request(
            'POST',
            Uri.parse('http://h/api/downloads'),
            body: jsonEncode(<String, Object?>{
              'magnet': 'magnet:?xt=urn:btih:abc&dn=Work',
              'fieldFromTheFuture': 1,
            }),
            headers: const <String, String>{'Content-Type': 'application/json'},
          ),
        );
    expect(r.statusCode, 200, reason: await r.readAsString());
    expect(host.titles, <String>['Work']);
  });
}

class _Host implements HostDownloadHost {
  final List<String> titles = <String>[];

  @override
  Future<String> add(HostDownloadAddRequest request) async {
    titles.add(request.title);
    return 'j${titles.length}';
  }

  @override
  Future<VideoDownloadJobRow?> getJob(String jobId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
