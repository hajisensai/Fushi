import 'package:flutter/foundation.dart' show Listenable, VoidCallback;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';

import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:meta/meta.dart' show visibleForOverriding;

/// 一个本机 OCR 模型在 [ModelAssetManager] 上的 provider：就绪判据是服务的
/// [MangaOcrModelStatus.allReady]（当前一代的检测 + 识别文件齐全），安装是
/// [MangaOcrService.downloadModels]。
class MangaOcrModelAsset extends ModelAsset {
  MangaOcrModelAsset(this.model, this.service);

  final MangaOcrLocalModel model;

  /// 服务 [model] 的那份本机 OCR 服务（各模型落在互不相干的兄弟目录）。
  final MangaOcrService service;

  /// 单飞键：一个模型一个目录。不同模型可以并行下载。
  static String idOf(MangaOcrLocalModel model) => 'ocr:${model.key}';

  @override
  String get id => idOf(model);

  @override
  Future<ModelAssetReadiness> readiness() async {
    final MangaOcrModelStatus status = await service.modelStatus();
    // 总量不报：服务的下载事件是否覆盖已在盘的文件没有约定，进度只显示已收。
    return ModelAssetReadiness(
      ready: status.allReady,
      obtainedBytes: status.obtainedBytes,
    );
  }

  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() => service
      .downloadModels()
      .where((MangaOcrDownloadEvent e) => !e.done)
      .map(
        (MangaOcrDownloadEvent e) => ModelAssetItemProgress(
          item: e.fileName,
          receivedBytes: e.receivedBytes,
        ),
      );
}

/// 本机 OCR 模型的**按模型视图**（全应用单例，经 provider 取）：状态、进度、失败
/// 原因、取消都读写全应用唯一的 [ModelAssetManager]（[modelAssets]），本类不持有
/// 槽位 / 进度 / 失败记录。
///
/// 下载订阅归管理器而不归页面——页面只是观察者，关掉页面下载照跑，完成 / 失败由
/// 这里弹全局提示；设置区、「设置 › 存储」、导入向导与 `fushi_cli models … ocr`
/// 看到的是同一份进度。
class MangaOcrModelDownloads implements Listenable {
  MangaOcrModelDownloads({this.onFinished, ModelAssetManager? assets})
    : assets = assets ?? modelAssets;

  /// 本视图发起的下载结束时回调（`failed` 为真表示出错；取消不回调）。生产接线
  /// 用它弹全局 toast——页面可能早已关闭，提示不能依赖页面。
  final void Function(MangaOcrLocalModel model, {required bool failed})?
  onFinished;

  /// 唯一的安装调度（单飞、进度、失败原因、取消）。
  final ModelAssetManager assets;

  @override
  void addListener(VoidCallback listener) => assets.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => assets.removeListener(listener);

  /// 最近一次下载失败的原因；没失败过 / 之后重新下载过为 null。`fushi_cli models
  /// status ocr` 事后要能查到为什么没下完。
  String? lastErrorOf(MangaOcrLocalModel model) =>
      assets.lastErrorOf(MangaOcrModelAsset.idOf(model));

  /// 该模型是否正在下载（含取消收尾中——收尾前那批文件仍归下载器，删除 / 导入
  /// 入口据此保持禁用）。
  bool isActive(MangaOcrLocalModel model) =>
      assets.isInstalling(MangaOcrModelAsset.idOf(model));

  /// 当前进度（按文件名归并，BUG-1732）；未在下载时为 null。
  ModelAssetProgress? progressOf(MangaOcrLocalModel model) =>
      assets.progressOf(MangaOcrModelAsset.idOf(model));

  /// 在后台发起下载。同一模型已在下载时返回 false，不另起第二条流。
  bool start(MangaOcrLocalModel model, MangaOcrService service) => assets.start(
    MangaOcrModelAsset(model, service),
    onFinished: (ModelAssetOutcome outcome) =>
        onFinished?.call(model, failed: outcome.error != null),
  );

  /// 取消下载；等下载器确认收尾（删 `.part`）后才返回。
  Future<void> cancel(MangaOcrLocalModel model) =>
      assets.cancel(MangaOcrModelAsset.idOf(model));
}
