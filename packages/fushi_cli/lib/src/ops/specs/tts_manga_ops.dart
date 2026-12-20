/// 漫画有声（`tts.manga.*`）里按 [OpSpec] 声明的操作。同一个域的其余路由是迁移前的
/// 手写写法（app `fushi/lib/src/ops/ctl_tts_routes.dart` + `op_descriptions_tts.dart`，
/// 只减不增）；新操作一律在这里声明，app 在 `ctl_tts_routes.dart` 的
/// `buildTtsMangaOps` 里绑实现，CLI 命令（`commands/tts_commands.dart`）引用同一个对象。
///
/// 风险与撤销：
/// - `tts.manga.audio-delete`：irreversible。删掉这一卷生成的音频文件（本机生成与广播剧 /
///   动画音轨两份成品），撤销收不回；外部导入的成品只取消登记、文件不动。执行前要用户
///   确认：AI 出确认卡，CLI 要 `--yes`（表态参数 `confirm`，实现读不到，由绑定时的门判）。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class TtsMangaOps {
  /// 路由根（与 app `kTtsMangaCtlRoot` 一致，app 测试对齐）。
  static const String root = '/api/admin/tts/manga';

  /// 一卷。
  static const String volume = '$root/:key';

  static const OpParam key = OpParam.entityRef(
    'key',
    description:
        'Manga volume key book:<bookKey> (see library ls; local volumes '
        'only).',
    required: true,
    inPath: true,
  );

  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description:
        'User agreed to delete the audio of this volume (the generated audio '
        'files are deleted and cannot be restored).',
  );

  static const OpSpec deleteAudio = OpSpec(
    id: 'tts.manga.audio-delete',
    method: 'DELETE',
    pattern: '$volume/audio',
    summary:
        'Delete the audio version of a manga volume, like "Delete audio '
        'version" in the audio manga workbench: the volume\'s audio '
        'registration is removed and the audio generated on this device '
        '(text-to-speech render and drama / anime track) is deleted. Audio '
        'imported from the user\'s own folder (tts import) is only '
        'unregistered; its files are left alone. The script, annotation, '
        'speakers, voice assignments and OCR are kept, so the audio can be '
        'generated again. Refused while the volume is being annotated, '
        'generated, imported from a package or matched to a drama track.',
    risk: OpRisk.irreversible,
    params: <OpParam>[key, confirm],
  );
}
