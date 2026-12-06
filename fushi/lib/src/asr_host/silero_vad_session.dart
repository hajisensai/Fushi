/// 不装识别包也要用 Silero VAD 的地方（Galgame 回环切片人声检测、无字幕时间时的
/// 句子音频人声检测）共用的取模型与 ONNX 会话：模型经 [SileroVadModelAsset]（全应用
/// [modelAssets] 单飞），会话全应用一份。以前两处各写一份「找已下的包 → 否则直下 →
/// 建会话」，下载绕过 `ModelAssetManager`（BUG-5696）。
library;

import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

import 'package:fushi/src/asr_host/silero_vad_model_asset.dart';
import 'package:fushi/src/model_assets/app_model_assets.dart' show modelAssets;
import 'package:fushi/src/onnx/onnx_inference_ort.dart';

/// 盘上可用的 `silero_vad.onnx`；没有就经 [assets]（缺省全应用 [modelAssets]）装上
/// [SileroVadModelAsset] 再取。装失败 / 被取消时抛出管理器给的错误。
Future<File> ensureSileroVadModel({ModelAssetManager? assets}) async {
  final File? existing = await findSileroVadModel();
  if (existing != null) return existing;
  await (assets ?? modelAssets)
      .ensure(const SileroVadModelAsset())
      .drain<void>();
  final File? installed = await findSileroVadModel();
  if (installed == null) {
    throw StateError('silero_vad.onnx missing after install');
  }
  return installed;
}

/// 全应用一份的 Silero VAD 会话（CPU、单线程）：会话很小，建一次后一直复用（VAD 的
/// LSTM 状态在每次的打分器 / 切分器里，不在会话上）。失败不缓存，下次（网络恢复后）
/// 重新装模型 / 建会话。
class SileroVadSessions {
  SileroVadSessions._();

  static final SileroVadSessions shared = SileroVadSessions._();

  Future<asr.OnnxSession>? _session;

  Future<asr.OnnxSession> open() async {
    final Future<asr.OnnxSession> pending = _session ??= _create();
    try {
      return await pending;
    } on Object {
      if (identical(_session, pending)) _session = null;
      rethrow;
    }
  }

  Future<asr.OnnxSession> _create() async {
    final File model = await ensureSileroVadModel();
    return OrtOnnxSessionFactory().createSession(
      model.path,
      providers: const <asr.OnnxExecutionProvider>[
        asr.OnnxExecutionProvider.cpu,
      ],
      intraOpNumThreads: 1,
    );
  }
}
