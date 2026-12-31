import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/manga/external_mokuro_runner.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/ocr_llm_default_consent.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart'
    show resolveMangaOcrLanguage;
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi/src/sync/interconnect_manga_ocr_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';

// 漫画 OCR 引擎的**生产装配**（读 AppModel 的偏好、互联客户端、大模型档位）。
//
// 与值类型 [MangaOcrWizardEngines]（`manga_ocr_wizard_engines.dart`）分文件：只持有 / 传递
// 引擎集合的件（阅读器 OCR 控制器、整卷任务流、引擎探测等）不该为一个类型连到 AppModel——
// 合在一个文件时它们经此全部进了 lib/ 大 import 环（import_cycle_guard_test）。
// 需要现场装配的入口（向导、阅读页、设置区、控制通道）import 本文件。

/// 互联「服务端代跑 OCR」客户端的唯一装配点：点名的服务端模型每次探测现读偏好。
/// 向导与三处 OCR 设置区共用，别各自 new 一个漏掉模型偏好。
MangaOcrRemoteRunner createInterconnectMangaOcrRunner(
  AppModel appModel,
  FushiDatabase db,
) => InterconnectMangaOcrClient(
  repo: SyncRepository(db),
  preferredModel: () => appModel.prefsRepo.mangaOcrPairedHostModel,
  // 上传前给页图算内容哈希发清单，host 已识别过的页不再上传。
  hashCache: appModel.contentHashCache,
);

/// 漫画 OCR 大模型识别器的唯一装配点：档位关、没指派（也没默认）提供商、指派的
/// 那家没配全，都回 null——此时整条链路与没有 AI 完全一致，不发任何请求。
///
/// 每次任务开跑时现读偏好（[MangaOcrWizardEngines.aiRefinerFactory]），设置里
/// 改了档位不必重开阅读器。
///
/// 外部 AI 发起、用户选了由它自己重读时也回 null：只留本机识别结果，交给
/// `library.ocr.blocks.*` 读写。
MangaAiOcrRefiner? createMangaAiOcrRefiner(AppModel appModel) {
  if (aiFeatureHandedToAgent(AiFeature.mangaOcr)) return null;
  final MangaAiOcrMode mode = MangaAiOcrMode.fromStorageKey(
    appModel.prefsRepo.mangaOcrAiMode,
  );
  if (mode == MangaAiOcrMode.off) return null;
  final AiProviderConfig? provider = appModel.prefsRepo
      .resolveAiFeatureProvider(AiFeature.mangaOcr);
  if (provider == null) return null;
  return MangaAiOcrRefiner(provider: provider, mode: mode);
}

/// 「设置 › AI」里给漫画 OCR 解析到了能用的提供商（不看档位）。设置页用它提示
/// 「档位开了但没人接」。
bool mangaAiOcrProviderReady(AppModel appModel) =>
    appModel.prefsRepo.resolveAiFeatureProvider(AiFeature.mangaOcr) != null;

/// 生产依赖集的**唯一**装配点。所有入口都必须经此，不得再手抄参数表。
///
/// [remoteRunnerOverride] / [desktopOverride] 只是测试缝：前者替换互联客户端，
/// 后者覆盖「是否桌面平台」（外部 mokuro CLI 只在桌面存在）。
MangaOcrWizardEngines resolveMangaOcrWizardEngines({
  required BuildContext context,
  required FushiDatabase db,
  String? bookLanguage,
  MangaOcrRemoteRunner? remoteRunnerOverride,
  bool? desktopOverride,
}) {
  final ProviderContainer container = ProviderScope.containerOf(
    context,
    listen: false,
  );
  final AppModel appModel = container.read(appProvider);
  final bool desktop = desktopOverride ?? isDesktopPlatform;
  final String configured = appModel.prefsRepo.mangaExternalMokuroPath.trim();
  return MangaOcrWizardEngines(
    service: container.read(mangaOcrServiceProvider),
    externalRunner: desktop
        ? ExternalMokuroRunner(
            configuredPath: configured.isEmpty ? null : configured,
          )
        : null,
    remoteRunner:
        remoteRunnerOverride ?? createInterconnectMangaOcrRunner(appModel, db),
    lensRunner: GoogleLensMangaOcrService(),
    systemOcrRunner: SystemOcrMangaService(),
    initialEnginePreference: appModel.prefsRepo.mangaOcrEnginePreference,
    initialLensLanguage: appModel.prefsRepo.mangaOcrLanguageFor(
      bookLanguage: bookLanguage,
    ),
    initialExplicitLensLanguage:
        appModel.prefsRepo.explicitMangaOcrLensLanguage,
    autoLensLanguage: resolveMangaOcrLanguage(
      bookLanguage: bookLanguage,
      defaultContentLanguage: appModel.prefsRepo.defaultContentLanguage,
    ),
    lensLanguageSetter: appModel.prefsRepo.setMangaOcrLensLanguage,
    localModel: MangaOcrLocalModel.forPlatform(
      appModel.prefsRepo.mangaOcrLocalModel,
    ),
    localModelSetter: appModel.prefsRepo.setMangaOcrLocalModel,
    modelServiceFor: (MangaOcrLocalModel model) =>
        createMangaOcrService(localModel: model),
    aiRefinerFactory: () => createMangaAiOcrRefiner(appModel),
    decideAiDefault: () => ensureMangaAiOcrDefaultDecided(context, appModel),
  );
}
