/// Anki 仓库的**纯委派**基类：所有后端会覆盖的成员都原样转给 [inner]。
///
/// 仓库层装饰器（制卡后自动重排、待发制卡队列……）的语义都是「行为与被包装的
/// 仓库完全一致，只在 [mineEntry] 上多做一件事」。Dart 没有自动转发，漏委派一个
/// 成员不会报错——调用会静默掉回 [BaseAnkiRepository] 的降级默认（例如
/// `supportsNoteTypeEditing` 变 false、`noteFields` 恒返回 null）。所以这份委派
/// 清单只写**一次**，放在这里；装饰器继承本类，只覆盖自己真正改变行为的方法。
///
/// 守卫测试 `fushi/test/anki/auto_reposition_repository_delegation_test.dart`
/// 钉死本文件：基类里新增或被任一后端覆盖的成员，没在这里委派就会红。
library;

import 'package:fushi_anki/fushi_anki.dart';

/// 把除构造外的一切转给 [inner] 的 Anki 仓库。子类覆盖 [mineEntry] 等需要
/// 附加行为的方法。
abstract class DelegatingAnkiRepository extends BaseAnkiRepository {
  DelegatingAnkiRepository({required BaseAnkiRepository inner})
    : _inner = inner;

  final BaseAnkiRepository _inner;

  /// 被包装的仓库。
  BaseAnkiRepository get inner => _inner;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => inner.mineEntry(rawPayloadJson: rawPayloadJson, context: context);

  @override
  AnkiSettingsStore get settingsStore => inner.settingsStore;

  @override
  Future<String?> readSettingsJson(AnkiSettingsStore store) =>
      inner.readSettingsJson(store);

  @override
  Future<AnkiSettings> loadSettings() => inner.loadSettings();

  @override
  Future<void> saveSettings(AnkiSettings settings) =>
      inner.saveSettings(settings);

  @override
  Future<AnkiSettings> updateSettings(
    AnkiSettings Function(AnkiSettings) transform,
  ) => inner.updateSettings(transform);

  @override
  Future<AnkiFetchResult> fetchConfiguration() => inner.fetchConfiguration();

  @override
  Future<bool> probeLocalAnkiPresent() => inner.probeLocalAnkiPresent();

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => inner.updateMinedNote(
    note: note,
    rawPayloadJson: rawPayloadJson,
    context: context,
  );

  @override
  Future<AnkiNoteHandle?> findOverwriteTargetNote(
    String expression,
    String reading,
  ) => inner.findOverwriteTargetNote(expression, reading);

  @override
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) => inner.findMatchingNotes(expression, reading);

  /// 同 [isDuplicateFor]：不改身份走本层的 [findMatchingNotes]，改了才转里层。
  @override
  Future<List<MinedNoteRef>> findMatchingNotesFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) => overrides == null || !overrides.changesNoteIdentity
      ? findMatchingNotes(expression, reading)
      : inner.findMatchingNotesFor(expression, reading, overrides);

  @override
  Future<Map<String, String>?> noteFields(AnkiNoteHandle note) =>
      inner.noteFields(note);

  @override
  Future<String?> miningTargetDeckName(MiningRequestOverrides? overrides) =>
      inner.miningTargetDeckName(overrides);

  @override
  bool get canSwapMainDefinition => inner.canSwapMainDefinition;

  @override
  Future<Map<String, String>> renderMainDefinition(
    AnkiNoteHandle note,
    MainDefinitionRequest request,
  ) => inner.renderMainDefinition(note, request);

  @override
  Future<MainDefinitionSwap> swapMainDefinition({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required String dictionary,
    required void Function(MainDefinitionSwap pending) onWriting,
  }) => inner.swapMainDefinition(
    note: note,
    rawPayloadJson: rawPayloadJson,
    dictionary: dictionary,
    onWriting: onWriting,
  );

  @override
  Future<void> undoMainDefinitionSwap(MainDefinitionSwap swap) =>
      inner.undoMainDefinitionSwap(swap);

  @override
  bool get canUndoOverwrite => inner.canUndoOverwrite;

  @override
  Future<Map<String, String>?> readMinedNoteFields(AnkiNoteHandle note) =>
      inner.readMinedNoteFields(note);

  @override
  Future<void> writeMinedNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => inner.writeMinedNoteFields(note, fields);

  @override
  Future<MinedNoteOverwrite?> editMinedNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => inner.editMinedNoteFields(note, fields);

  @override
  Future<MinedNoteMeta?> minedNoteMeta(AnkiNoteHandle note) =>
      inner.minedNoteMeta(note);

  @override
  Future<String?> overwriteNoteTypeName(AnkiNoteHandle note) =>
      inner.overwriteNoteTypeName(note);

  @override
  Future<bool> openNoteInAnki(AnkiNoteHandle note) =>
      inner.openNoteInAnki(note);

  @override
  MinedNoteHome get minedNoteHome => inner.minedNoteHome;

  @override
  bool get canOpenMinedNote => inner.canOpenMinedNote;

  @override
  Future<Map<String, String>> prepareSourceNoteFields({
    required AnkiSourceNote original,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => inner.prepareSourceNoteFields(
    original: original,
    rawPayloadJson: rawPayloadJson,
    context: context,
  );

  @override
  Future<List<AnkiNoteHandle>> findSourceNoteCandidates(String sourceId) =>
      inner.findSourceNoteCandidates(sourceId);

  @override
  Future<Map<String, String>?> sourceNoteFields(AnkiNoteHandle note) =>
      inner.sourceNoteFields(note);

  @override
  Future<void> writeSourceNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields, {
    bool nsfwCover = false,
  }) => inner.writeSourceNoteFields(note, fields, nsfwCover: nsfwCover);

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) =>
      inner.readSourceNote(sourceId);

  @override
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
    bool nsfwCover = false,
  }) => inner.patchSourceNote(
    original: original,
    fields: fields,
    nsfwCover: nsfwCover,
  );

  @override
  Future<AnkiOpenWordOutcome> openWordInAnki(
    String expression,
    String reading,
  ) => inner.openWordInAnki(expression, reading);

  @override
  Future<Set<AnkiNoteHandle>> findDeletedNotes(Set<AnkiNoteHandle> notes) =>
      inner.findDeletedNotes(notes);

  @override
  Future<bool> isDuplicate(String expression, String reading) =>
      inner.isDuplicate(expression, reading);

  /// 不改卡身份的查询走**本层自己的** [isDuplicate]（子类可能在这一层回答，如离线
  /// 缓存、本机复习）；按制卡方案改了身份的才原样转给里层（拍板台 b1JDe8McbS）。
  @override
  Future<bool> isDuplicateFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) => overrides == null || !overrides.changesNoteIdentity
      ? isDuplicate(expression, reading)
      : inner.isDuplicateFor(expression, reading, overrides);

  @override
  Future<bool?> probeDuplicate(String expression, String reading) =>
      inner.probeDuplicate(expression, reading);

  @override
  Future<String?> minedCacheScope() => inner.minedCacheScope();

  @override
  Future<List<String>?> listMinedFirstFields() => inner.listMinedFirstFields();

  /// 不委派的后果不是「少个功能」而是**正确性回归**：装饰器会拿到基类默认 `true`，
  /// 于是开了自动重排的 iOS 用户点 ✓ 时，编排层以为「这个后端能回读 Anki」，把
  /// AnkiMobile 恒空的反查当成「卡已被删」，默默再制一张重复卡。
  @override
  bool get canVerifyExistingCards => inner.canVerifyExistingCards;

  @override
  bool get switchesAppPerNote => inner.switchesAppPerNote;

  @override
  bool get canDeleteMinedNotes => inner.canDeleteMinedNotes;

  @override
  Future<bool> deleteMinedNote(AnkiNoteHandle note) =>
      inner.deleteMinedNote(note);

  @override
  Future<bool> forgetMinedCard(String expression) =>
      inner.forgetMinedCard(expression);

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) =>
      inner.createNoteType(template);

  @override
  Future<bool> createDeck(String name) => inner.createDeck(name);

  @override
  bool get supportsNoteTypeEditing => inner.supportsNoteTypeEditing;

  @override
  bool get supportsSourceNotes => inner.supportsSourceNotes;

  @override
  bool get forwardsToPairedDevice => inner.forwardsToPairedDevice;

  @override
  Future<void> bindSourcePeer(
    String sourceId,
    String peerUrl, {
    required String pairingIdentity,
  }) =>
      inner.bindSourcePeer(sourceId, peerUrl, pairingIdentity: pairingIdentity);

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(String modelName) =>
      inner.readNoteTypeDefinition(modelName);

  @override
  Future<bool?> rendersSynchronizedClip() => inner.rendersSynchronizedClip();

  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) => inner.effectiveFieldMappings(overrides: overrides, into: into);

  @override
  Future<List<MinedFieldPreview>?> previewMinedCard({
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
  }) => inner.previewMinedCard(payload: payload, context: context);

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) =>
      inner.updateNoteTypeStyling(modelName, css);

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) => inner.updateNoteTypeTemplates(modelName, templates);

  @override
  bool get supportsMediaMaintenance => inner.supportsMediaMaintenance;

  @override
  Future<bool> probeMediaMaintenance() => inner.probeMediaMaintenance();

  @override
  bool get supportsMediaMaintenanceProgress =>
      inner.supportsMediaMaintenanceProgress;

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({
    bool dryRun = false,
    Future<void> Function(Map<String, dynamic> entry)? onJournal,
    AnkiMediaDedupOnProgress? onProgress,
    bool Function()? shouldCancel,
  }) => inner.runMediaDedup(
    dryRun: dryRun,
    onJournal: onJournal,
    onProgress: onProgress,
    shouldCancel: shouldCancel,
  );

  @override
  bool get supportsDeckReposition => inner.supportsDeckReposition;

  @override
  Future<bool> probeDeckReposition() => inner.probeDeckReposition();

  @override
  bool get repositionCanOverwriteProgress =>
      inner.repositionCanOverwriteProgress;

  @override
  bool get supportsAutoReposition => inner.supportsAutoReposition;

  @override
  Future<List<AnkiCardInfo>> listNewCards(String deckName) =>
      inner.listNewCards(deckName);

  @override
  Future<Set<int>> newCardIdsIn(String deckName) =>
      inner.newCardIdsIn(deckName);

  @override
  List<int> assignNewCardPositions(List<AnkiCardInfo> ordered) =>
      inner.assignNewCardPositions(ordered);

  @override
  Future<AnkiCardDueWriteResult> setNewCardPositions(
    List<AnkiCardDueUpdate> updates,
  ) => inner.setNewCardPositions(updates);
}
