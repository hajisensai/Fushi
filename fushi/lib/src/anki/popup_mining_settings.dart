import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart';
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/srs/srs_mining.dart';

/// 在宿主接受弹窗制卡前，先完成必须由用户决定的去向、权限，并固定本次
/// 作品会话的设置。预检失败仍走原制卡链，保留待定去向冻结和错误分类，
/// 只禁止本次请求触发制卡后的关窗、续播。
Future<T> withPopupMiningSettings<T>(
  BaseAnkiRepository repo,
  Future<T> Function() run, {
  required bool overwrite,
  required void Function() suppressAcceptance,
  Map<String, String>? fields,
}) {
  Future<T> prepare(BaseAnkiRepository? target) async {
    if (target == null) {
      suppressAcceptance();
      return run();
    }
    BaseAnkiRepository backend = target;
    SrsMiningAnkiRepository? review;
    final Map<Object, Object> options = Map<Object, Object>.identity();
    while (backend is DelegatingAnkiRepository) {
      if (backend is SrsMiningAnkiRepository) review = backend;
      if (backend is MiningSentenceTtsRepository) {
        options[backend] = (voice: backend.deps.synthesizer());
      }
      if (!overwrite && backend is MiningLoudnessRepository) {
        options[backend] = backend.policy();
      }
      backend = backend.inner;
    }
    if (review != null && !await review.captureMiningTarget(options)) {
      suppressAcceptance();
    }
    final AnkiSettings settings = await target.loadSettings();
    final AnkiMiningSettings snapshot = AnkiMiningSettings(
      backend,
      settings,
      options,
    );
    if (review != null) return snapshot.run(run);

    // 批量模式只入待发队列，不应请求本机权限。互联转发的目标由主机判定。
    if (!overwrite && settings.batchMiningEnabled) return snapshot.run(run);
    if (backend is AnkiConnectRepository ||
        backend is AnkiRepository ||
        backend.switchesAppPerNote) {
      if (overwrite) {
        final AnkiSettings effective = settings.forRequest(
          fields == null ? null : MiningRequestOverrides.readFrom(fields),
        );
        final String? type =
            effective.selectedNoteType?.name ?? effective.selectedNoteTypeName;
        final Set<String>? onlyFields = effective.appendsContextFor(type)
            ? null
            : effective.overwriteFieldsFor(type);
        if (rejectNoOverwriteFieldsSelectedOutcome(onlyFields) != null) {
          suppressAcceptance();
          return snapshot.run(run);
        }
      } else if (fields != null && !snapshot.hasTarget(fields)) {
        suppressAcceptance();
        return snapshot.run(run);
      }
    }
    if (backend is AnkiRepository &&
        !await backend.captureMiningPermission(options)) {
      suppressAcceptance();
    }
    return snapshot.run(run);
  }

  // 去向选择只拦新建。覆写沿原句柄的链走，不让用户再选一次目标。
  return AnkiMiningSettings.detached(() {
    if (!overwrite && repo is MiningDestinationChoiceAnkiRepository) {
      return repo.withMiningDestination(prepare);
    }
    return prepare(repo);
  });
}
