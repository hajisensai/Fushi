/// ONNX 后端往返延迟基准：小模型（silero-vad）连续 run 的平均耗时，量本平台后端
/// （桌面 `fushi_asr_onnx_ffi`，移动端 `flutter_onnxruntime` 插件）的每次调用开销。
///
///   ASR_MODEL_SEED=<含 silero_vad.onnx 的目录>
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/src/onnx/onnx_backend.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('插件往返延迟', (WidgetTester tester) async {
    final String seed = Platform.environment['ASR_MODEL_SEED'] ?? '';
    expect(seed, isNotEmpty);
    final OnnxSessionFactory factory = buildAppOnnxSessionFactory();
    // ignore: avoid_print
    print(
      '[asr-latency] gpu budget=${await factory.deviceMemoryBudgetBytes()}',
    );
    final OnnxSession vad = await factory.createSession(
      p.join(seed, 'silero_vad.onnx'),
      providers: const <OnnxExecutionProvider>[OnnxExecutionProvider.cpu],
    );
    final Map<String, OnnxTensor> inputs = <String, OnnxTensor>{
      AsrModelIo.vadInputX: OnnxTensor.float32(
        Float32List(kAsrVadWindowSamples),
        <int>[1, kAsrVadWindowSamples],
      ),
      AsrModelIo.vadInputH: OnnxTensor.float32(Float32List(128), <int>[
        2,
        1,
        64,
      ]),
      AsrModelIo.vadInputC: OnnxTensor.float32(Float32List(128), <int>[
        2,
        1,
        64,
      ]),
    };
    for (int i = 0; i < 20; i++) {
      await vad.run(inputs);
    }
    const int n = 300;
    final Stopwatch sw = Stopwatch()..start();
    for (int i = 0; i < n; i++) {
      await vad.run(inputs);
    }
    sw.stop();
    // ignore: avoid_print
    print(
      '[asr-latency] '
      'runs=$n avg=${(sw.elapsedMicroseconds / n / 1000).toStringAsFixed(2)}ms',
    );
    await vad.close();
  });
}
