import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/utils/components/fushi_destructive_confirm_dialog.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 「删除已下载的推荐包」的共享编排：确认 → 删整个包目录 → 阶段落回 idle。
///
/// 提成库级函数：controller 那边只有 [RecommendedPackDownloadController.deletePack]
/// 这个原语，它不弹任何 UI —— 删几 GB 要用户按，controller 不能替用户按。
///
/// 确认框走全 app 统一的 [FushiDestructiveConfirmDialog]，不自造裸 `AlertDialog`
/// （2026-07-22 UI 巡检收口过同一语义的四种实现，这里不再开第五种）。
Future<void> confirmAndDeleteRecommendedPack(
  BuildContext context,
  RecommendedPackDownloadController controller,
) async {
  if (!controller.isActive || controller.isDeleting.value) return;
  final FushiDestructiveConfirmResult? confirmed =
      await showAppDialog<FushiDestructiveConfirmResult>(
        context: context,
        builder: (BuildContext ctx) => FushiDestructiveConfirmDialog(
          title: t.onboarding_pack_delete_action,
          message: t.onboarding_pack_delete_confirm,
        ),
      );
  if (confirmed == null) return;
  await controller.deletePack();
}
