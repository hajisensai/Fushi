import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';
import 'package:test/test.dart';

/// BUG-5995：下载失败的文案 / 日志要写出失败的主机与文件。握手 / 连接 / 超时异常的
/// 文本本身不含请求地址，原异常类型又不能换（调用方按类型分类重试），所以由下载器
/// 层挂来源、展示点用 [describeDownloadFailure] 读。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('dlfail_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ResumableDownloader build(String url, ResumableDownloadOpen open) =>
      ResumableDownloader(
        url: url,
        destination: File('${tmp.path}/pack-file.onnx'),
        partFile: File('${tmp.path}/pack-file.onnx.part'),
        open: open,
      );

  test('握手失败：类型不变，文本不含主机，describe 补上主机与文件名', () async {
    final ResumableDownloader d = build(
      'https://github.com/o/r/releases/download/v1/pack-file.onnx',
      (Uri uri, Map<String, String> headers) =>
          Future<ResumableDownloadResponse>.error(
            const HandshakeException('Handshake error in client'),
          ),
    );
    Object? caught;
    try {
      await d.download();
    } on Object catch (e) {
      caught = e;
    }
    expect(caught, isA<HandshakeException>());
    expect('$caught', isNot(contains('github.com')));
    final String text = describeDownloadFailure(caught!);
    expect(text, contains('Handshake error in client'));
    expect(text, contains('github.com'));
    expect(text, contains('pack-file.onnx'));
  });

  test('真连接被拒（本地关着的端口）：describe 含该主机', () async {
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = probe.port;
    await probe.close();
    final HttpClient client = HttpClient();
    addTearDown(() => client.close(force: true));
    final ResumableDownloader d = build(
      'http://127.0.0.1:$port/pack-file.onnx',
      (Uri uri, Map<String, String> headers) async {
        final HttpClientResponse r = await (await client.getUrl(uri)).close();
        return ResumableDownloadResponse(
          statusCode: r.statusCode,
          headers: const <String, String>{},
          stream: r,
        );
      },
    );
    Object? caught;
    try {
      await d.download();
    } on Object catch (e) {
      caught = e;
    }
    expect(caught, isA<SocketException>());
    expect(describeDownloadFailure(caught!), contains('127.0.0.1'));
  });

  test('超时：仍是 TimeoutException，describe 带主机', () async {
    final ResumableDownloader d = ResumableDownloader(
      url: 'https://huggingface.co/x/y/resolve/main/pack-file.onnx',
      destination: File('${tmp.path}/pack-file.onnx'),
      partFile: File('${tmp.path}/pack-file.onnx.part'),
      open: (Uri uri, Map<String, String> headers) =>
          Completer<ResumableDownloadResponse>().future,
      firstByteTimeout: const Duration(milliseconds: 20),
    );
    Object? caught;
    try {
      await d.download();
    } on Object catch (e) {
      caught = e;
    }
    expect(caught, isA<TimeoutException>());
    expect(describeDownloadFailure(caught!), contains('huggingface.co'));
  });

  test('异常文本已含主机时不重复；未标注的异常原样', () {
    final HttpException e = HttpException(
      'download failed (404): https://a.b/c',
    );
    tagDownloadFailure(
      e,
      DownloadFailureOrigin.fromUrls(<String>['https://a.b/c']),
    );
    expect(describeDownloadFailure(e), '$e');
    expect(describeDownloadFailure(StateError('x')), '${StateError('x')}');
  });

  test('镜像：多个候选主机都列出，先到先得不被后来的覆盖', () {
    final StateError e = StateError('x');
    tagDownloadFailure(
      e,
      DownloadFailureOrigin.fromUrls(<String>[
        'https://huggingface.co/a',
        'https://hf-mirror.com/a',
      ], fileName: 'a'),
    );
    tagDownloadFailure(
      e,
      DownloadFailureOrigin.fromUrls(<String>['https://other.example/a']),
    );
    final String text = describeDownloadFailure(e);
    expect(text, contains('huggingface.co, hf-mirror.com'));
    expect(text, isNot(contains('other.example')));
  });
}
