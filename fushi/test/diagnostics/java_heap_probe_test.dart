import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/java_heap_probe.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('test/java_heap');

  tearDown(() {
    JavaHeapProbe.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  void answer(Object? Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (MethodCall call) async => handler(call),
        );
  }

  test('parses the native payload and rejects malformed shapes', () {
    final JavaHeapReading? reading = parseJavaHeapPayload(<String, Object?>{
      'used': 200 << 20,
      'max': 256 << 20,
    });
    expect(reading?.describe(), 'java=200/256MB');
    expect(parseJavaHeapPayload(null), isNull);
    expect(parseJavaHeapPayload(<String, Object?>{'used': 1}), isNull);
    expect(
      parseJavaHeapPayload(<String, Object?>{'used': 1, 'max': 0}),
      isNull,
    );
    expect(
      parseJavaHeapPayload(<String, Object?>{'used': '1', 'max': 2}),
      isNull,
    );
  });

  test(
    'probe reports the latest reading and keeps it across a failed read',
    () async {
      expect(JavaHeapProbe.probe(), isNull);
      answer((MethodCall call) {
        expect(call.method, 'javaHeap');
        return <String, Object?>{'used': 120 << 20, 'max': 256 << 20};
      });
      await JavaHeapProbe.refresh(channel);
      expect(JavaHeapProbe.probe(), 'java=120/256MB');

      answer((MethodCall call) => throw PlatformException(code: 'boom'));
      await JavaHeapProbe.refresh(channel);
      expect(JavaHeapProbe.probe(), 'java=120/256MB');
    },
  );

  test('a missing channel (secondary engine) stays silent', () async {
    await JavaHeapProbe.refresh(channel);
    expect(JavaHeapProbe.probe(), isNull);
  });

  test('start is a no-op off Android', () {
    JavaHeapProbe.start(channel: channel, isAndroid: false);
    expect(JavaHeapProbe.probe(), isNull);
  });
}
