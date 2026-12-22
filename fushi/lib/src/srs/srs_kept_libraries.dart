/// 安全重建之后保留着的旧库（engine `srs_library_rebuild.dart`）与「彻底清除」：每个清除入口先问要不要一并清，没清就事后
/// 说明还有几份、在哪里删。
library;

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 彻底清除之前：本机有保留着的旧库时说明那里仍有原文，让用户选「一并清除」或「只清除现在的库」。没有旧库就不问
/// （= [SrsPurgeKept.clear]：万一这之后才换了库，也一起清）；取消 = null，整个清除不做。
Future<SrsPurgeKept?> askSrsPurgeKept(
  BuildContext context,
  SrsDbStore store,
) async {
  final int kept = (await srsRebuildState(store)).retained.length;
  if (kept == 0) return SrsPurgeKept.clear;
  if (!context.mounted) return null;
  return showFushiChoiceDialog<SrsPurgeKept>(
    context: context,
    title: t.srs_purge_kept_title,
    message: t.srs_purge_kept_body(count: kept),
    icon: FushiIcons.delete,
    options: <FushiChoiceOption<SrsPurgeKept>>[
      FushiChoiceOption<SrsPurgeKept>(
        value: SrsPurgeKept.clear,
        label: t.srs_purge_kept_clear,
        subtitle: t.srs_purge_kept_clear_hint,
        icon: FushiIcons.deleteSweep,
      ),
      FushiChoiceOption<SrsPurgeKept>(
        value: SrsPurgeKept.leave,
        label: t.srs_purge_kept_leave,
        subtitle: t.srs_purge_kept_leave_hint,
        icon: FushiIcons.delete,
      ),
    ],
  );
}

/// 清除做完之后：还有 [kept] 份旧库没清就提示。
void noteSrsPurgeKept(int kept) {
  if (kept == 0) return;
  FushiToast.show(
    msg: t.srs_purge_kept_left(count: kept),
    severity: ToastSeverity.warning,
  );
}
