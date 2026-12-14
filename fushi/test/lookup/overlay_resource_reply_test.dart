// tests-for-changes: fushi/assets/popup/**
// review-overlay-mime-single-source：应用外查词浮窗的 Content-Type 只由 Dart 定，
// 与 app 内 WebView 同一个出口（DictionaryMediaRequest.contentType），随字节一起
// 经 getMedia 回包下发；弹窗静态资源的类型清单随 prepare 下发。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart'
    show resolveGlobalLookupMedia;
import 'package:fushi/src/lookup/overlay_resource_reply.dart';
import 'package:fushi/src/lookup/overlay_window_channel.dart';
import 'package:fushi_engine/dictionary/dictionary_media_types.dart'
    show DictionaryMediaRequest;
import 'package:path/path.dart' as p;

const MethodChannel _kChannel = MethodChannel(
  'app.fushi.reader/test_overlay_resource_reply',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('overlayWireContentType', () {
    test('文本类补 utf-8，二进制原样，已带参数不重复加', () {
      expect(overlayWireContentType('text/css'), 'text/css; charset=utf-8');
      expect(
        overlayWireContentType('application/javascript'),
        'application/javascript; charset=utf-8',
      );
      expect(
        overlayWireContentType('application/json'),
        'application/json; charset=utf-8',
      );
      expect(overlayWireContentType('image/png'), 'image/png');
      expect(overlayWireContentType('image/svg+xml'), 'image/svg+xml');
      expect(overlayWireContentType('font/woff2'), 'font/woff2');
      expect(
        overlayWireContentType('text/html; charset=shift_jis'),
        'text/html; charset=shift_jis',
      );
    });
  });

  group('词典媒体：与 app 内 WebView 同一个类型出口', () {
    String wireTypeFor(String url) {
      final DictionaryMediaRequest request = resolveGlobalLookupMedia(url)!;
      return OverlayResourceReply(
        data: Uint8List.fromList(<int>[1]),
        mime: request.contentType,
      ).contentType;
    }

    test('image:// 按扩展名，取 DictionaryMediaRequest.contentType', () {
      for (final (String url, String type) in <(String, String)>[
        ('image://?dictionary=D&path=a.png', 'image/png'),
        ('image://?dictionary=D&path=g/x.svg', 'image/svg+xml'),
        ('image://?dictionary=D&path=a.JPG', 'image/jpeg'),
        ('image://dict/D/fonts/f.woff2', 'font/woff2'),
        ('image://dict/D/s/app.js', 'application/javascript; charset=utf-8'),
        ('image://?dictionary=D&path=snd.mp3', 'audio/mpeg'),
      ]) {
        final DictionaryMediaRequest request = resolveGlobalLookupMedia(url)!;
        expect(wireTypeFor(url), overlayWireContentType(request.contentType));
        expect(wireTypeFor(url), type, reason: url);
      }
    });

    test('dictmedia:// 一律是样式表', () {
      expect(
        wireTypeFor('dictmedia://style.png?dictionary=D'),
        'text/css; charset=utf-8',
      );
    });
  });

  test('toWire 的形状与原生读取的键一致', () {
    final OverlayResourceReply reply = OverlayResourceReply(
      data: Uint8List.fromList(<int>[1, 2, 3]),
      mime: 'image/png',
    );
    expect(reply.toWire(), <String, Object>{
      kOverlayReplyDataKey: Uint8List.fromList(<int>[1, 2, 3]),
      kOverlayReplyContentTypeKey: 'image/png',
    });
    expect(kOverlayReplyDataKey, 'data');
    expect(kOverlayReplyContentTypeKey, 'contentType');
  });

  test('getMedia 反向调用回 {data, contentType}，没有资源回 null', () async {
    const StandardMethodCodec codec = StandardMethodCodec();
    const OverlayWindowChannel channel = OverlayWindowChannel(_kChannel);
    channel.setHandlers(
      onGetMedia: (String url) async => url == 'image://?dictionary=D&path=a'
          ? OverlayResourceReply(
              data: Uint8List.fromList(<int>[7]),
              mime: 'image/gif',
            )
          : null,
      onJsMessage: (_) {},
    );

    Future<Object?> call(String url) async {
      ByteData? raw;
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            _kChannel.name,
            codec.encodeMethodCall(
              MethodCall('getMedia', <String, Object?>{'url': url}),
            ),
            (ByteData? data) => raw = data,
          );
      return codec.decodeEnvelope(raw!);
    }

    final Object? hit = await call('image://?dictionary=D&path=a');
    expect(hit, isA<Map<Object?, Object?>>());
    final Map<Object?, Object?> map = hit! as Map<Object?, Object?>;
    expect(map['contentType'], 'image/gif');
    expect(map['data'], Uint8List.fromList(<int>[7]));
    expect(await call('image://?dictionary=D&path=b'), isNull);
  });

  test('prepare 下发弹窗静态资源的类型清单', () async {
    MethodCall? prepared;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_kChannel, (MethodCall call) async {
          prepared = call;
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_kChannel, null),
    );
    const OverlayWindowChannel channel = OverlayWindowChannel(_kChannel);
    await channel.prepare('/assets', <String, String>{
      'popup.html': 'text/html; charset=utf-8',
    });
    expect(prepared?.method, 'prepare');
    final Map<Object?, Object?> args =
        prepared!.arguments as Map<Object?, Object?>;
    expect(args['assetsDir'], '/assets');
    expect(args[kOverlayAssetContentTypesKey], <String, String>{
      'popup.html': 'text/html; charset=utf-8',
    });
  });

  group('popupAssetContentTypes', () {
    test('递归列出每个文件，键用 / 分隔，类型查单一 MIME 表', () async {
      final Directory dir = await Directory.systemTemp.createTemp('popup_mime');
      addTearDown(() => dir.delete(recursive: true));
      for (final String name in <String>[
        'popup.html',
        'popup.js',
        'popup.css',
        'fonts/a.woff2',
        'img/x.svg',
        'data.json',
      ]) {
        final File file = File(
          p.joinAll(<String>[dir.path, ...name.split('/')]),
        );
        await file.create(recursive: true);
      }
      expect(await popupAssetContentTypes(dir.path), <String, String>{
        'popup.html': 'text/html; charset=utf-8',
        'popup.js': 'application/javascript; charset=utf-8',
        'popup.css': 'text/css; charset=utf-8',
        'fonts/a.woff2': 'font/woff2',
        'img/x.svg': 'image/svg+xml',
        'data.json': 'application/json; charset=utf-8',
      });
    });

    test('目录不存在回空表', () async {
      expect(
        await popupAssetContentTypes(
          p.join(Directory.systemTemp.path, 'no_such_popup_dir_${pid}_x'),
        ),
        isEmpty,
      );
    });

    test('真实弹窗资源目录里每个文件都拿到非兜底类型', () async {
      final Map<String, String> types = await popupAssetContentTypes(
        'assets/popup',
      );
      expect(types, isNotEmpty);
      for (final MapEntry<String, String> e in types.entries) {
        expect(
          e.value,
          isNot(startsWith('application/octet-stream')),
          reason: '${e.key} 的类型落到了兜底：fushi_core MIME 表缺这个扩展名',
        );
      }
    });
  });
}
