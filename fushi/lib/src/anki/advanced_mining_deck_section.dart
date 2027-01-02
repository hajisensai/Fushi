import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart' show computeWithRoots;

/// 「高级制卡」对话框的卡组分区：从 Anki 设置组装（纯函数，可单测）。
///
/// * 可选卡组 = 已拉取的 `availableDecks` 名字，按名字排序；没连过 Anki 时为空
///   （对话框只显示默认卡组名、不给下拉）。
/// * 默认卡组 = 一键「+」会写进的那个：与后端 `resolveSelectedDeck` 同口径（id 优先、
///   名字兜底）；两者都对不上列表时退回存档里的名字（旧存档 / 卡组刚被改名），
///   仍是 null 就表示尚未选择。
AdvancedMiningDeckSection buildAdvancedMiningDeckSection(
  AnkiSettings settings, {
  Future<void> Function(String deckName)? setDefaultDeck,
}) {
  final List<String> decks =
      settings.availableDecks.map((AnkiDeck d) => d.name).toSet().toList()
        ..sort();
  final AnkiDeck? selected =
      settings.availableDecks.firstWhereOrNull(
        (AnkiDeck d) => d.id == settings.selectedDeckId,
      ) ??
      (settings.selectedDeckName != null
          ? settings.availableDecks.firstWhereOrNull(
              (AnkiDeck d) => d.name == settings.selectedDeckName,
            )
          : null);
  return AdvancedMiningDeckSection(
    decks: decks,
    defaultDeckName: selected?.name ?? settings.selectedDeckName,
    setDefaultDeck: setDefaultDeck,
  );
}

/// 挖词目标是 Fushi 复习时的卡组分区（反馈 0h0e_6fqhY，纯函数，可单测）。
///
/// 卡真正落在哪由 `SrsMiner` 按复习的挖词去向决定，Anki 的卡组列表与这张卡无关——
/// 此前这里照样列 Anki 卡组、按钮写「制卡到 <Anki 卡组>」，卡却进了复习默认牌组。
///
/// * 可选卡组 = 复习牌组的「父::子」全名（[SrsMiningChoices.decks] 已按全名排）。
/// * 默认卡组 = 偏好解析后的实际落地牌组（被删时已回落默认牌组）。
/// * [choices] 为 null（复习存储打不开）时没有可选项，也没有默认名。
AdvancedMiningDeckSection buildSrsAdvancedMiningDeckSection(
  SrsMiningChoices? choices, {
  Future<void> Function(String deckName)? setDefaultDeck,
}) {
  if (choices == null) {
    return AdvancedMiningDeckSection(
      decks: const <String>[],
      defaultDeckName: null,
      setDefaultDeck: setDefaultDeck,
    );
  }
  return AdvancedMiningDeckSection(
    decks: <String>[for (final (String, String) deck in choices.decks) deck.$2],
    defaultDeckName: choices.resolved.deckName,
    setDefaultDeck: setDefaultDeck,
  );
}

/// 开窗函数用：按当前挖词目标组装卡组分区。
///
/// * 卡落进本机 Fushi 复习（[miningDestinationProvider]）：列复习牌组，「同时设为默认卡组」
///   写复习的挖词牌组（[AppModel.setSrsMiningDeckId]，与设置页同一条持久化路径）。
/// * 否则读当前 Anki 设置。「同时设为默认卡组」走 [AnkiViewModel.selectDeck]（与设置页
///   同一条持久化路径，id + 名字一起写）。
///
/// 两边都是名字在这次读到的列表里找不到就不写（不凭空造卡组）。
///
/// [preset] 是入口制卡按钮的方案：它点名的卡组在列表里就是对话框的默认卡组。
Future<AdvancedMiningDeckSection> loadAdvancedMiningDeckSection(
  WidgetRef ref, {
  MiningRequestOverrides? preset,
}) async => presetAdvancedMiningDeckSection(
  await _loadAdvancedMiningDeckSection(ref),
  preset,
);

/// [preset] 点名的卡组在 [section] 里就作默认；没点名 / 找不到时原样返回（与后端找不到卡组就
/// 照设置走同一纪律）。
AdvancedMiningDeckSection presetAdvancedMiningDeckSection(
  AdvancedMiningDeckSection section,
  MiningRequestOverrides? preset,
) {
  final String? deck = preset?.deckName;
  return deck == null || !section.decks.contains(deck)
      ? section
      : AdvancedMiningDeckSection(
          decks: section.decks,
          defaultDeckName: deck,
          setDefaultDeck: section.setDefaultDeck,
        );
}

Future<AdvancedMiningDeckSection> _loadAdvancedMiningDeckSection(
  WidgetRef ref,
) => _loadAdvancedMiningDeckSectionWith(ref.read);

/// 供无 [WidgetRef] 的顶层宿主（如应用外 galgame 查词卡直弹主窗对话框）复用同一份
/// 卡组组装逻辑，通过 `ProviderScope.containerOf(navigatorContext, listen: false)`
/// 传入 [container]。
Future<AdvancedMiningDeckSection> loadAdvancedMiningDeckSectionFromContainer(
  ProviderContainer container, {
  MiningRequestOverrides? preset,
}) async => presetAdvancedMiningDeckSection(
  await _loadAdvancedMiningDeckSectionWith(container.read),
  preset,
);

Future<AdvancedMiningDeckSection> _loadAdvancedMiningDeckSectionWith(
  T Function<T>(ProviderListenable<T>) read,
) async {
  if (read(miningDestinationProvider).landsInLocalReview) {
    final SrsMiningChoices? choices = await read(
      srsMiningChoicesProvider.future,
    );
    return buildSrsAdvancedMiningDeckSection(
      choices,
      setDefaultDeck: (String deckName) async {
        final String? id = choices?.decks
            .where(((String, String) d) => d.$2 == deckName)
            .firstOrNull
            ?.$1;
        if (id == null) return;
        await read(preferencesRepositoryProvider).setSrsMiningDeckId(id);
      },
    );
  }
  final AnkiSettings settings = await read(
    ankiRepositoryProvider,
  ).loadSettings();
  return buildAdvancedMiningDeckSection(
    settings,
    setDefaultDeck: (String deckName) async {
      final AnkiDeck? deck = settings.availableDecks.firstWhereOrNull(
        (AnkiDeck d) => d.name == deckName,
      );
      if (deck == null) return;
      await read(ankiViewModelProvider.notifier).selectDeck(deck);
    },
  );
}

/// 「高级制卡」的卡片字段分区：从字段映射组装（纯函数，可单测，反馈 -K86qlwBg6）。
///
/// * 字段 = 映射里模板非空的字段（映射顺序）；映射为空时返回 null（分区不渲染）。
/// * 显示哪些 = 用户记住的选择（只认映射里还在的名字）；[remembered] 为 null（从没
///   选过）时默认显示释义类字段（模板含 `glossary`）——反馈的原话就是「想改释义」。
AdvancedMiningFieldsSection? buildAdvancedMiningFieldsSection(
  AnkiSettings settings, {
  List<String>? remembered,
  Future<void> Function(Set<String> names)? setVisibleFields,
  AdvancedMiningFieldPreview? loadPreview,
}) {
  final List<AdvancedMiningField> fields = <AdvancedMiningField>[
    for (final MapEntry<String, String> e in settings.fieldMappings.entries)
      if (e.value.trim().isNotEmpty)
        AdvancedMiningField(
          name: e.key,
          template: e.value.trim(),
          generatedAtMining: AnkiNoteComposer.isLateBoundTemplate(e.value),
        ),
  ];
  if (fields.isEmpty) return null;
  final Set<String> visible = remembered != null
      ? remembered.toSet()
      : <String>{
          for (final AdvancedMiningField f in fields)
            if (f.template.contains('glossary')) f.name,
        };
  return AdvancedMiningFieldsSection(
    fields: fields,
    visibleFields: <String>{
      for (final AdvancedMiningField f in fields)
        if (visible.contains(f.name)) f.name,
    },
    setVisibleFields: setVisibleFields,
    loadPreview: loadPreview,
  );
}

/// 字段预填（反馈 -K86qlwBg6）：取回「+」点下去会发出的那份 payload（[fetchPayload]），
/// 交给后端的 [AnkiNoteComposer.previewMinedFields]——与落卡同一条渲染管线。句子取
/// 对话框句子分区合成的那句；没有句子分区时用 [fallbackSentence]（宿主当前句）。
/// payload 取不到 → null（对话框退回空输入框 + 提示）。
AdvancedMiningFieldPreview advancedMiningFieldPreview({
  required BaseAnkiRepository repository,
  required AnkiSettings settings,
  required Future<Map<String, String>?> Function() fetchPayload,
  required String Function() fallbackSentence,
}) {
  // 只在这次开窗内复用解析后的词条和裁剪后的释义。句子和自定义模板仍逐次渲染。
  Future<(AnkiMiningPayload, MiningGlossaries)?> prepare() async {
    final Map<String, String>? raw = await fetchPayload();
    if (raw == null) return null;
    final AnkiMiningPayload payload = AnkiMiningPayload.fromJson(raw);
    final MiningGlossaries input = (
      combined: payload.glossary,
      first: payload.glossaryFirst,
      singles: payload.singleGlossaries,
    );
    final MiningGlossaries ready =
        input.combined.length + input.first.length >= 32768
        ? await computeWithRoots<MiningGlossaries, MiningGlossaries>(
            slimMiningGlossaries,
            input,
            debugName: 'advanced-preview',
          )
        : slimMiningGlossaries(input);
    return (payload, ready);
  }

  Future<(AnkiMiningPayload, MiningGlossaries)?>? pending;
  return (String? sentence) async {
    final Future<(AnkiMiningPayload, MiningGlossaries)?> request = pending ??=
        prepare();
    final (AnkiMiningPayload, MiningGlossaries)? data;
    try {
      data = await request;
    } catch (_) {
      if (identical(pending, request)) pending = null;
      rethrow;
    }
    if (data == null) {
      if (identical(pending, request)) pending = null;
      return null;
    }
    return repository.previewMinedFields(
      settings: settings,
      payload: data.$1,
      preparedGlossaries: data.$2,
      context: AnkiMiningContext(sentence: sentence ?? fallbackSentence()),
    );
  };
}

/// 开窗函数用：读当前 Anki 设置与记住的「显示哪些字段」组装卡片字段分区。
///
/// [fetchPayload] / [fallbackSentence] 见 [advancedMiningFieldPreview]；[fetchPayload]
/// 为 null 时不给预填。
Future<AdvancedMiningFieldsSection?> loadAdvancedMiningFieldsSection(
  WidgetRef ref, {
  Future<Map<String, String>?> Function()? fetchPayload,
  String Function()? fallbackSentence,
  MiningRequestOverrides? preset,
}) => _loadAdvancedMiningFieldsSectionWith(
  ref.read,
  fetchPayload: fetchPayload,
  fallbackSentence: fallbackSentence,
  preset: preset,
);

/// [loadAdvancedMiningFieldsSection] 的 [ProviderContainer] 入口，与 [WidgetRef]
/// 入口共用同一份实现。
Future<AdvancedMiningFieldsSection?>
loadAdvancedMiningFieldsSectionFromContainer(
  ProviderContainer container, {
  Future<Map<String, String>?> Function()? fetchPayload,
  String Function()? fallbackSentence,
  MiningRequestOverrides? preset,
}) => _loadAdvancedMiningFieldsSectionWith(
  container.read,
  fetchPayload: fetchPayload,
  fallbackSentence: fallbackSentence,
  preset: preset,
);

Future<AdvancedMiningFieldsSection?> _loadAdvancedMiningFieldsSectionWith(
  T Function<T>(ProviderListenable<T>) read, {
  Future<Map<String, String>?> Function()? fetchPayload,
  String Function()? fallbackSentence,
  MiningRequestOverrides? preset,
}) async {
  final BaseAnkiRepository repository = read(ankiRepositoryProvider);
  // 入口按钮的方案换了笔记类型 / 字段模板时，列的是那套映射（与落卡同一个 forRequest）。
  final AnkiSettings settings = (await repository.loadSettings()).forRequest(
    preset,
  );
  final AppModel appModel = read(appProvider);
  return buildAdvancedMiningFieldsSection(
    settings,
    remembered: appModel.prefsRepo.advancedMiningVisibleFields,
    setVisibleFields: (Set<String> names) => appModel.prefsRepo
        .setAdvancedMiningVisibleFields(names.toList()..sort()),
    loadPreview: fetchPayload == null
        ? null
        : advancedMiningFieldPreview(
            repository: repository,
            settings: settings,
            fetchPayload: fetchPayload,
            fallbackSentence: fallbackSentence ?? () => '',
          ),
  );
}
