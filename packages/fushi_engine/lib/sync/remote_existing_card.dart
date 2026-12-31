/// 浏览器扩展对已有卡片的「查看 / 覆写 / 撤销」（反馈 NRFGJuBBVY）。
///
/// 端点（全部 POST，主机没有这项能力时 404，扩展据此照旧只问「新增为重复卡 / 取消」）：
///
/// - `/api/anki/matches`：`{expression, reading, openChooser?, miningButtonId?}` →
///   `{mineNew: true}`（单击且主机开着「允许重复」），或
///   `{matches: [{noteId, noteCollection, preview, canUndoOverwrite?}]}`；
/// - `/api/anki/note/open`：`{noteId, noteCollection}` → `{opened}`；
/// - `/api/anki/overwrite`：与 `/api/mine` 同一份请求体，外加 `noteId` / `noteCollection`；
///   回包同 `/api/mine`，外加 `canUndo`；
/// - `/api/anki/overwrite/undo`：`{noteId, noteCollection}` → `{ok, message, canUndo}`。
///
/// 覆写单开端点而不是给 `/api/mine` 加字段：老主机不认识新字段会照旧**新建**一张卡，不认识
/// 新端点则什么都不写。
library;

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

const String kRemoteCardMatchesPath = '/api/anki/matches';
const String kRemoteCardOpenPath = '/api/anki/note/open';
const String kRemoteCardOverwritePath = '/api/anki/overwrite';
const String kRemoteCardOverwriteUndoPath = '/api/anki/overwrite/undo';

/// 本组端点。
const Set<String> kRemoteExistingCardPaths = <String>{
  kRemoteCardMatchesPath,
  kRemoteCardOpenPath,
  kRemoteCardOverwritePath,
  kRemoteCardOverwriteUndoPath,
};

/// 一张命中的已有卡。
class RemoteExistingCard {
  const RemoteExistingCard(this.ref, {this.canUndoOverwrite = false});

  final MinedNoteRef ref;

  /// 这张卡刚被覆写过、主机还留着覆写前的内容。
  final bool canUndoOverwrite;

  Map<String, Object?> toJson() => <String, Object?>{
    ...ref.toJson(),
    if (canUndoOverwrite) 'canUndoOverwrite': true,
  };
}

/// 撤销一次覆写给用户看的结局；[message] 已按主机界面语言写好。
class RemoteOverwriteUndo {
  const RemoteOverwriteUndo({
    required this.ok,
    required this.message,
    this.canUndo = false,
  });

  final bool ok;
  final String message;

  /// 失败后还能不能再试。
  final bool canUndo;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'message': message,
    'canUndo': canUndo,
  };
}

/// 可选能力：挖词 service 能列出、打开、覆写已有的卡时实现它。
abstract interface class FushiRemoteExistingCardService {
  /// 此刻的制卡后端能不能做这几件事（AnkiMobile、转发到配对设备等做不到）。实现方不得抛。
  Future<bool> canManageExistingCards();

  /// 与查重同一判据命中的全部卡，新的在前。[overrides] 是点的那颗制卡方案按钮的覆盖项。
  Future<List<RemoteExistingCard>> findExistingCards({
    required String expression,
    required String reading,
    MiningRequestOverrides? overrides,
  });

  Future<bool> openExistingCard(AnkiNoteHandle note);

  /// 用 [payload] 覆写 [note]：媒体与字段与新制一张走同一条链路，不新增、不查重。
  Future<RemoteMineResult> overwriteExistingCard(
    AnkiNoteHandle note,
    ImmersionMinePayload payload,
  );

  /// [note] 刚被覆写过、还撤得回。
  bool canUndoOverwrite(AnkiNoteHandle note);

  Future<RemoteOverwriteUndo> undoOverwrite(AnkiNoteHandle note);
}
