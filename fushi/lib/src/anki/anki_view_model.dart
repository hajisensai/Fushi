import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:fushi_engine/models/content_language.dart'
    show resolveContentLanguage;
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi/src/anki/anki_auto_reposition.dart';
import 'package:fushi/src/anki/anki_deck_reposition_runner.dart';
import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/anki/anki_media_dedup_runner.dart';
import 'package:fushi/src/anki/mining_chain.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/creator/mining_sentence_tts.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show WordAudioUnavailable, reportWordAudioUnavailable;
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart'
    show MiningDestinationChoiceLayerDeps;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi/src/anki/lapis_template_service.dart';
import 'package:fushi/src/anki/anki_video_template_service.dart';
import 'package:fushi/src/anki/pending_mining/pending_mine_store.dart';
import 'package:fushi/src/anki/remote_mining_anki_repository.dart';
import 'package:fushi/src/mining/mining_destination_chooser.dart'
    show MiningDestinationChooser;
import 'package:fushi/src/mining/mining_image_mode_target.dart'
    show probeSynchronizedClipSupport;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi_core/fushi_core.dart'
    show PendingMineRow, PrefsSnapshotCause;
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/profile/combo/combo_repository.dart' show ComboScope;
import 'package:fushi/src/profile/combo/srs_library_resolver.dart';
import 'package:fushi/src/profile/work_profile_anki_settings_store.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart'
    show SrsMiningDestination;
import 'package:fushi/src/srs/srs_generation_kind.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi/src/srs/srs_app_host.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi_engine/utils/net/url_input_normalizer.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/srs/lookup_event_recorder.dart';

class AnkiUiState {
  const AnkiUiState({
    this.settings = const AnkiSettings(),
    this.isFetching = false,
    this.errorMessage,
    this.mediaMaintenanceAvailable,
    this.deckRepositionAvailable,
    this.settingsLoaded = false,
  });
  final AnkiSettings settings;
  final bool isFetching;
  final String? errorMessage;

  /// 媒体去重此刻真能不能用；null = 还没探测出结论（没探过 / 后端不可达）。
  /// 设置页用它做区块门控，未知时回落到后端静态能力。
  final bool? mediaMaintenanceAvailable;

  /// 新卡重排此刻真能不能用（[BaseAnkiRepository.probeDeckReposition]）；null =
  /// 还没探测出结论（没探过 / 后端不可达）。只有明确 false 才置灰入口——未知时
  /// 入口照常可点，真跑时 runner 会当场再探一次。
  final bool? deckRepositionAvailable;

  /// [settings] 是否已从仓库装载过一次。视图模型构造时 state 是空的
  /// [AnkiSettings]，真值由异步的 `_loadSettings` 填进来；空列表在装载前后语义不同
  /// （「还没读」≠「真没有牌组」），按 state 当场取值的入口（查词弹窗的制卡目标
  /// 菜单）用它区分，而不是把装载中的空态当成用户没配牌组。
  final bool settingsLoaded;

  List<AnkiDeck> get availableDecks => settings.availableDecks;
  List<AnkiNoteType> get availableNoteTypes => settings.availableNoteTypes;
  AnkiNoteType? get selectedNoteType => settings.selectedNoteType;
  bool get isConfigured => settings.isConfigured;

  AnkiUiState copyWith({
    AnkiSettings? settings,
    bool? isFetching,
    String? errorMessage,
    bool clearError = false,
    bool? mediaMaintenanceAvailable,
    bool clearMediaMaintenanceAvailable = false,
    bool? deckRepositionAvailable,
    bool clearDeckRepositionAvailable = false,
    bool? settingsLoaded,
  }) => AnkiUiState(
    settings: settings ?? this.settings,
    isFetching: isFetching ?? this.isFetching,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    mediaMaintenanceAvailable: clearMediaMaintenanceAvailable
        ? null
        : (mediaMaintenanceAvailable ?? this.mediaMaintenanceAvailable),
    deckRepositionAvailable: clearDeckRepositionAvailable
        ? null
        : (deckRepositionAvailable ?? this.deckRepositionAvailable),
    settingsLoaded: settingsLoaded ?? this.settingsLoaded,
  );
}

class AnkiViewModel extends StateNotifier<AnkiUiState> {
  AnkiViewModel(this._repository) : super(const AnkiUiState()) {
    _loadSettings();
  }
  final BaseAnkiRepository _repository;

  /// 内存态抓取序号：切换 Anki 应用或重新刷新时递增，丢弃晚到的旧 Future，
  /// 避免旧目标的权限/连接错误覆盖新目标状态。
  int _fetchGeneration = 0;

  Future<void> _loadSettings() async {
    final settings = await _repository.loadSettings();
    state = state.copyWith(settings: settings, settingsLoaded: true);
    if (settings.selectedDeckId != null &&
        settings.selectedNoteTypeId != null &&
        (settings.availableDecks.isEmpty ||
            settings.availableNoteTypes.isEmpty)) {
      await fetchConfiguration();
    }
  }

  /// BUG-2150：AnkiMobile 的配置回传是**跨 app 异步**完成的——
  /// [fetchConfiguration] 只能先把「已跳转 AnkiMobile，去那边点同意」写进
  /// [AnkiUiState.errorMessage]，真正的结果稍后经 `fushi://ankiFetch` 回调送达。
  /// 回调成功时必须把那条中间态一并清掉，否则设置页会一直挂着「请去同意」，
  /// 在用户眼里就是「又失败了一次」。
  ///
  /// 这里不复用 `_loadSettings()`：那条路只负责装载，还会在「选了牌组但可用列表为空」
  /// 时反过来再触发一次 [fetchConfiguration]（又把用户弹去 AnkiMobile）。
  Future<void> applyFetchedConfiguration() async {
    final settings = await _repository.loadSettings();
    state = state.copyWith(
      settings: settings,
      isFetching: false,
      clearError: true,
      settingsLoaded: true,
    );
  }

  /// 回调带回的是**失败**时的对偶动作（BUG-2150 补修）：中间态「已跳转 AnkiMobile，
  /// 去那边点同意」是 [fetchConfiguration] 写进 [AnkiUiState.errorMessage] 的，
  /// 此前只有成功侧清了它。失败侧只弹一条几秒即逝的 toast，设置页那行红字仍旧说
  /// 「去 AnkiMobile 点同意」——用户于是反复回 AnkiMobile 同意，永远看不到真正
  /// 卡住的原因（例如系统「允许粘贴」被拒）。真结果必须覆盖中间态。
  void applyFetchedFailure(String message, String? code) {
    state = state.copyWith(
      isFetching: false,
      errorMessage: localizeAnkiFetchError(message, code),
    );
  }

  /// 拉取当前 Anki 后端的牌组与笔记类型快照；返回本次是否成功刷新。
  Future<bool> fetchConfiguration() async {
    final int generation = ++_fetchGeneration;
    state = state.copyWith(isFetching: true, clearError: true);
    final result = await _repository.fetchConfiguration();
    if (!mounted || generation != _fetchGeneration) return false;
    switch (result) {
      case AnkiFetchSuccess():
        final settings = await _repository.loadSettings();
        if (!mounted || generation != _fetchGeneration) return false;
        state = state.copyWith(
          settings: settings,
          isFetching: false,
          clearError: true,
        );
        return true;
      case AnkiFetchError(:final message, :final code):
        state = state.copyWith(
          isFetching: false,
          errorMessage: localizeAnkiFetchError(message, code),
        );
        return false;
    }
  }

  /// TODO-292: map a classified AnkiDroid fetch error to a localized,
  /// actionable hint. AnkiDroid raising "collection is not available" is
  /// external app state the host app cannot fix (collection in use / mid-sync /
  /// corrupt, AnkiDroid never opened once, API disabled, background process
  /// killed); show the user what to do instead of the raw English text.
  /// Unclassified errors keep their verbatim [message].
  static String localizeAnkiFetchError(String message, String? code) {
    if (code == AnkiErrorCode.collectionUnavailable) {
      return t.anki_error_collection_unavailable;
    }
    // BUG-2150：iOS AnkiMobile 的配置回传（URL scheme + 系统剪贴板）此前把「已跳转、
    // 等你去同意」「AnkiMobile 没写」「系统不让读」三种情形压成同一句硬编码英文
    // 「No AnkiMobile configuration was found on the clipboard.」——用户既看不出该做
    // 什么，中文 UI 里也是英文。按稳定码分开映射。
    switch (code) {
      case AnkiErrorCode.ankiMobileOpened:
        return t.anki_ankimobile_opened;
      case AnkiErrorCode.ankiMobilePasteboardEmpty:
        return t.anki_error_ankimobile_pasteboard_empty;
      case AnkiErrorCode.ankiMobilePasteboardDenied:
        return t.anki_error_ankimobile_pasteboard_denied;
      case AnkiErrorCode.ankiMobileNotActive:
        return t.anki_error_ankimobile_not_active;
      case AnkiErrorCode.ankiMobileNoDecks:
        return t.anki_error_ankimobile_no_decks;
    }
    // TODO-752a：AnkiConnect 网络错误也按稳定码本地化（与制卡 toast 同一组码），
    // 不再透传后端拼好的英文/可能乱码的 [message]。
    final String? mineLocalized = localizeAnkiMineError(code);
    if (mineLocalized != null) return mineLocalized;
    return message;
  }

  Future<void> selectDeck(AnkiDeck deck) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(selectedDeckId: deck.id, selectedDeckName: deck.name),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> selectNoteType(AnkiNoteType noteType) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(
        selectedNoteTypeId: noteType.id,
        selectedNoteTypeName: noteType.name,
        fieldMappings: NoteTypePresets.applyDefaults(noteType, {}),
      ),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateFieldMapping(String field, String value) async {
    final trimmed = value.trim();
    final updated = await _repository.updateSettings((s) {
      final mappings = Map<String, String>.from(s.fieldMappings);
      if (trimmed.isEmpty) {
        mappings.remove(field);
      } else {
        mappings[field] = value;
      }
      return s.copyWith(fieldMappings: mappings);
    });
    state = state.copyWith(settings: updated);
  }

  /// 所有 Profile 共用的标签（反馈 ORHr4_WDOy），见 [AnkiSettings.globalTags]。
  Future<void> updateGlobalTags(String tags) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(globalTags: tags),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateTags(String tags) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(tags: tags),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateTagIncludeHibiki(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(tagIncludeHibiki: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateTagIncludeCategory(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(tagIncludeCategory: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateTagSpeechSubtitle(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(tagSpeechSubtitle: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateSpeechSubtitleTag(String value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(speechSubtitleTag: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateIncludeWorkTags(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(includeWorkTags: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateTagNestTitleUnderCategory(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(tagNestTitleUnderCategory: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateAllowDupes(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(allowDupes: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateCompactGlossaries(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(compactGlossaries: value),
    );
    state = state.copyWith(settings: updated);
  }

  /// 设制卡卡型（[AnkiSettings.cardType]）；null = 照笔记类型的字段映射（出厂行为）。
  Future<void> updateCardType(CardType? value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(cardType: value, clearCardType: value == null),
    );
    state = state.copyWith(settings: updated);
  }

  /// TODO-614：切换「覆写已制卡片」范围（latest=仅最近一张 / all=全部已存在卡）。
  Future<void> updateOverwriteScope(AnkiOverwriteScope value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(overwriteScope: value),
    );
    state = state.copyWith(settings: updated);
  }

  /// 切换查重范围（deck=所选卡组 / deckRoot=根卡组全部子卡组 / collection=整库）。
  /// 见 [AnkiDuplicateScope]：Anki 的 `deck:X` 不含父卡组与兄弟子卡组，所以把目标
  /// 选成子卡组时同一个词制在别的子卡组里就查不出来。
  Future<void> updateDuplicateScope(AnkiDuplicateScope value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(duplicateScope: value),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateAnkiConnectHost(String host) async {
    // 不能对含 '/'、'?'、'#' 的输入静默 return（BUG-970）：那样用户逐字符敲
    // "http://" 时，敲到第一个 '/'（"http:/"）起就全被拒，失焦回退到最后被接受的
    // "http:"，看起来像 App 把地址吃成了 "http:"。AnkiConnect 恒在 http://host:port
    // 的根路径，故把 URL 形态输入规范化成裸主机：剥 scheme / path / query / fragment /
    // userinfo，并把尾部数字 ":port" 拆到独立端口字段（保留在主机里会让
    // Uri.parse('http://$host:$port') 变成 host:port:port 破坏请求）。
    final endpoint = normalizeAnkiConnectHostInput(host);
    if (endpoint.host.isEmpty) return;
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(
        ankiConnectHost: endpoint.host,
        // 仅当输入里带了合法端口才覆盖，否则保留用户在端口字段里的既有值。
        ankiConnectPort: endpoint.port ?? s.ankiConnectPort,
        ankiConnectUseHttps: endpoint.useHttps ?? s.ankiConnectUseHttps,
      ),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateAnkiConnectPort(String portStr) async {
    final port = int.tryParse(portStr.trim());
    if (port == null || port <= 0 || port > 65535) return;
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(ankiConnectPort: port),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateAnkiConnectApiKey(String apiKey) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(ankiConnectApiKey: apiKey.trim()),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> updateUseAnkiConnectOnMobile(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(
        useAnkiConnectOnMobile: value,
        clearSelectedDeck: true,
        clearSelectedNoteType: true,
        availableDecks: const <AnkiDeck>[],
        availableNoteTypes: const <AnkiNoteType>[],
        fieldMappings: const <String, String>{},
      ),
    );
    state = state.copyWith(settings: updated);
  }

  /// 「Anki 应用」：指定制卡发到哪一份 AnkiDroid（[packageName] 为 `null` = 自动）。
  ///
  /// 选择由 native 持有（每次 provider 调用当场解析），这里只把它交过去。牌组 / 笔记
  /// 类型属于那一份的收藏，切完立刻 [fetchConfiguration]：它先申请新那份自己的读写
  /// 权限，再按 id → 名称对上已存的牌组 / 笔记类型（两份收藏经 AnkiWeb 同步过时 id
  /// 相同，否则按名称），设置页随即显示对上的结果。离线已制卡缓存按应用分作用域
  /// （[AnkiRepository.minedCacheScope]），不用清。待发队列按当前设置重放，跟着走。
  ///
  /// 返回 native 是否接受了这次选择（拒绝时原因已写进 [AnkiUiState.errorMessage]；
  /// 被更新的一次选择顶掉时不写错误、不再拉取）。
  Future<bool> chooseAnkiDroidApp(String? packageName) async {
    final int generation = ++_fetchGeneration;
    state = state.copyWith(clearError: true);
    try {
      await AnkiRepository.chooseApp(packageName);
    } on PlatformException catch (e) {
      if (!mounted || generation != _fetchGeneration) return false;
      final String code = AnkiRepository.classifyPlatformError(e) ?? e.code;
      state = state.copyWith(
        isFetching: false,
        errorMessage: localizeAnkiFetchError(e.message ?? e.code, code),
      );
      return false;
    }
    if (!mounted || generation != _fetchGeneration) return true;
    await fetchConfiguration();
    return true;
  }

  Future<LapisSetupResult> createLapisSetup() async {
    final int generation = ++_fetchGeneration;
    state = state.copyWith(isFetching: true, clearError: true);
    try {
      // BUG-2380：牌组的返回值此前被丢掉，于是「笔记类型早就有、这次只补了牌组」
      // 会报成「已存在」。两者任一是新建的就算这次创建过。
      final bool noteTypeCreated = await _repository.createNoteType(
        LapisNoteType.template,
      );
      if (!mounted || generation != _fetchGeneration) {
        return const LapisSetupResult(LapisSetupOutcome.superseded);
      }
      final bool deckCreated = await _repository.createDeck(
        LapisNoteType.deckName,
      );
      if (!mounted || generation != _fetchGeneration) {
        return const LapisSetupResult(LapisSetupOutcome.superseded);
      }
      final bool created = noteTypeCreated || deckCreated;

      final fetch = await _repository.fetchConfiguration();
      if (!mounted || generation != _fetchGeneration) {
        return const LapisSetupResult(LapisSetupOutcome.superseded);
      }
      if (fetch is AnkiFetchError) {
        // BUG-2098：这里此前直接用 `fetch.message`（后端英文原文），漏了
        // [localizeAnkiFetchError]——同一个 fetch 失败，走 fetchConfiguration() 是
        // 中文提示，走建 Lapis 就变英文。两条路径统一过同一个本地化入口。
        final String message = localizeAnkiFetchError(
          fetch.message,
          fetch.code,
        );
        state = state.copyWith(isFetching: false, errorMessage: message);
        return LapisSetupResult(LapisSetupOutcome.failed, message, fetch.code);
      }

      final settings = await _repository.loadSettings();
      if (!mounted || generation != _fetchGeneration) {
        return const LapisSetupResult(LapisSetupOutcome.superseded);
      }
      // BUG-2380：建完之后必须在后端**回读的清单里真的看见** Lapis 才算数。
      //
      // 旧实现这两行是 `firstWhere(..., orElse: () => list.first)`。后端把创建静默
      // 吞掉时（AnkiDroid 的 `addNewDeck` 失败返回 null、native 侧照样报成功，是
      // 已知形态），兜底会把用户自己的**第一个**牌组/笔记类型当成 Lapis 选中，
      // 顺手套上 Lapis 的字段映射，最后还返回 `created` ——「创建成功」的 toast +
      // 选中的却是用户自己的『日语』牌组，字段映射还全是按 Lapis 排的。
      // 找不到就必须失败，绝不能拿别的牌组顶替。
      final noteType = settings.availableNoteTypes.firstWhereOrNull(
        (t) => t.name == LapisNoteType.modelName,
      );
      final deck = settings.availableDecks.firstWhereOrNull(
        (d) => d.name == LapisNoteType.deckName,
      );
      if (noteType == null || deck == null) {
        final String message = t.anki_create_lapis_not_found;
        state = state.copyWith(isFetching: false, errorMessage: message);
        return LapisSetupResult(
          LapisSetupOutcome.failed,
          message,
          AnkiErrorCode.lapisSetupMissing,
        );
      }

      final updated = await _repository.updateSettings(
        (s) => s.copyWith(
          selectedDeckId: deck.id,
          selectedDeckName: deck.name,
          selectedNoteTypeId: noteType.id,
          selectedNoteTypeName: noteType.name,
          fieldMappings: NoteTypePresets.applyDefaults(noteType, {}),
        ),
      );
      if (!mounted || generation != _fetchGeneration) {
        return const LapisSetupResult(LapisSetupOutcome.superseded);
      }
      state = state.copyWith(
        settings: updated,
        isFetching: false,
        clearError: true,
      );
      return LapisSetupResult(
        created ? LapisSetupOutcome.created : LapisSetupOutcome.alreadyExisted,
      );
    } catch (e, stack) {
      debugPrint('AnkiViewModel.createLapisSetup: $e\n$stack');
      // 已被新的刷新 / 切换应用顶掉：这次的失败针对的是旧状态，不该再报给用户。
      if (!mounted || generation != _fetchGeneration) {
        return const LapisSetupResult(LapisSetupOutcome.superseded);
      }
      final failure = _lapisSetupFailure(e);
      state = state.copyWith(isFetching: false, errorMessage: failure.message);
      return LapisSetupResult(
        LapisSetupOutcome.failed,
        failure.message,
        failure.code,
      );
    }
  }

  /// 一键配置 Lapis 失败时给用户看的那句话（连同稳定错误码，供 UI 决定是否给
  /// 「去设置」这类可操作按钮）。
  ///
  /// 这里此前是裸的 `e.toString()`，于是 AnkiConnect 端口被别的程序占着（连得上、
  /// 不应答）时，用户在新手引导里拿到的是一句
  /// `TimeoutException after 0:00:10.000000: Future not completed`——看不出是什么坏了，
  /// 更看不出下一步该干什么。传输层异常改走与 fetchConfiguration 同一套稳定码分类 +
  /// 本地化（TODO-752a）；其余（payload / 空列表 firstWhere 之类的本地编程错误）不是
  /// 连接问题，不套连接文案，保留原文供排障——它们不经 socket，不是乱码源。
  ///
  /// BUG-2098：AnkiDroid 抛的 [PlatformException] 不是传输错误，此前径直落进
  /// `e.toString()`，于是整条 `PlatformException(PERMISSION_DENIED, AnkiDroid
  /// permission not granted...)` 原样糊进 snackbar。现在先过 AnkiDroid 的稳定码
  /// 分类；仍未分类的才退回原文，且只取 message 而非整个 `toString()`。
  static ({String message, String? code}) _lapisSetupFailure(Object e) {
    if (e is PlatformException) {
      final String? code = AnkiRepository.classifyPlatformError(e);
      final String? localized = localizeAnkiMineError(code);
      if (localized != null) return (message: localized, code: code);
      return (message: e.message ?? e.code, code: code);
    }
    if (!isAnkiConnectTransportError(e)) {
      return (message: e.toString(), code: null);
    }
    final String code = classifyAnkiConnectError(e);
    return (
      message: localizeAnkiFetchError(ankiConnectErrorHint(code), code),
      code: code,
    );
  }

  // ── Lapis 样式客制化（备份/恢复/应用见 LapisTemplateService）──────────

  /// 当前后端能否读写已存在 note type 的模板（AnkiConnect true；AnkiDroid /
  /// AnkiMobile false，设置页据此隐藏 Lapis 样式区）。开启「制卡到已配对设备」
  /// 时恒 true——模板读写经互联作用于主机端 Anki，手机端因此也能可视化配置。
  bool get supportsNoteTypeEditing => _repository.supportsNoteTypeEditing;

  /// 与当前仓库绑定的模板服务（无状态，随用随建）。
  LapisTemplateService get lapisTemplateService =>
      LapisTemplateService(_repository);

  /// 视频适配同时修改目标模板与字段映射，两者必须属于同一后端。
  AnkiVideoTemplateService get videoTemplateService =>
      AnkiVideoTemplateService(_repository);

  /// 当前笔记类型能否直接播放同步视频片段；与制卡降级同一判据（null = 无法判定）。
  Future<bool?> rendersSynchronizedClip() =>
      probeSynchronizedClipSupport(_repository);

  Future<void> setLapisFontScalePercent(int percent) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(lapisFontScalePercent: percent),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> setLapisCustomCss(String css) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(lapisCustomCss: css),
    );
    state = state.copyWith(settings: updated);
  }

  /// 自定义区域整份覆盖（区域的增删改都在这一份列表里表达）。
  ///
  /// 只落 Fushi 侧偏好，**不写 Anki**：区域要变成卡片上的东西，仍须用户点
  /// 「应用样式到 Anki」——那是模板写入的唯一闸门（模板写坏是卡片内容不显示，
  /// 不该由一条用户没点过的路径承担）。
  Future<void> setLapisCustomBlocks(List<LapisCustomBlock> blocks) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(lapisCustomBlocks: blocks),
    );
    state = state.copyWith(settings: updated);
  }

  /// LapisTemplateService 落库（指纹/客制化对齐）后刷新 UI 侧 settings。
  Future<void> refreshSettingsFromStore() async {
    final settings = await _repository.loadSettings();
    state = state.copyWith(settings: settings);
  }

  // ── 媒体存储优化（字节级去重）──────────────────────────────────────

  /// 当前后端**类型**能否做媒体去重。这是静态能力，说不了「媒体目录这台机器
  /// 读得到」——那个由 [probeMediaMaintenance] 探测，设置页两者一起判。
  bool get supportsMediaMaintenance => _repository.supportsMediaMaintenance;

  /// 探测媒体去重此刻真能不能用，结论落进 [AnkiUiState.mediaMaintenanceAvailable]。
  ///
  /// 后端不可达（Anki 没开 / 局域网断了）时保持「未知」，绝不把它记成
  /// 「不支持」——那会让桌面用户下次打开设置页发现整区消失。
  Future<void> probeMediaMaintenance() async {
    if (!_repository.supportsMediaMaintenance) {
      state = state.copyWith(mediaMaintenanceAvailable: false);
      return;
    }
    try {
      final bool available = await _repository.probeMediaMaintenance();
      state = state.copyWith(mediaMaintenanceAvailable: available);
    } catch (e, stack) {
      debugPrint('AnkiViewModel.probeMediaMaintenance: $e\n$stack');
      state = state.copyWith(clearMediaMaintenanceAvailable: true);
    }
  }

  /// 与当前仓库绑定的去重编排器（无状态，随用随建）。
  AnkiMediaDedupRunner get mediaDedupRunner =>
      AnkiMediaDedupRunner(_repository);

  // ── 卡组新卡按词频重排 ───────────────────────────────────────────────────

  /// 当前设置快照（弹窗初始化用；后续变化仍以 [state] 为准）。
  AnkiSettings get settings => state.settings;

  /// 本后端能不能读卡组新卡并改写位置（只有 AnkiConnect 能）。
  bool get supportsDeckReposition => _repository.supportsDeckReposition;

  /// 重排读写的是 Fushi 复习（挖词目标 = Fushi 复习，装饰链里有 SRS 层）而不是 Anki：
  /// 弹窗据此选文案，别把「从 Anki 读取」显示给没装 Anki 的复习用户。
  bool get repositionTargetsSrs => repositionTargetsSrsFor(_repository);

  /// 本后端要不要「制卡后自动重排」（Fushi 复习不要：出卡直接按词频名次排）。
  bool get supportsAutoReposition => _repository.supportsAutoReposition;

  /// 后端类型支持重排、但探测明确说此刻不能（新版 AnkiConnect 没有原生
  /// `scheduling.repositionNewCards`）。UI 据此置灰入口并给出版本提示。
  bool get deckRepositionBlockedByBackend =>
      _repository.supportsDeckReposition &&
      state.deckRepositionAvailable == false;

  /// 「按词频重排新卡」入口此刻可用：后端类型支持，且探测没有明确说不能。
  bool get canRepositionDeck =>
      _repository.supportsDeckReposition && !deckRepositionBlockedByBackend;

  /// 「制卡后自动重排」开关此刻可用（同 [canRepositionDeck] 的探测判据）。
  bool get canAutoReposition =>
      _repository.supportsAutoReposition && !deckRepositionBlockedByBackend;

  Future<void>? _deckRepositionProbe;

  /// 探测新卡重排此刻真能不能用，结论落进 [AnkiUiState.deckRepositionAvailable]。
  ///
  /// 与 [probeMediaMaintenance] 同一套语义：后端不可达时保持「未知」，不记成
  /// 「不支持」。同一时刻多行同时要结论（重排行 + 自动重排开关）只发一次探测。
  Future<void> probeDeckReposition() => _deckRepositionProbe ??=
      _probeDeckReposition().whenComplete(() => _deckRepositionProbe = null);

  Future<void> _probeDeckReposition() async {
    if (!_repository.supportsDeckReposition) {
      state = state.copyWith(deckRepositionAvailable: false);
      return;
    }
    try {
      final bool available = await _repository.probeDeckReposition();
      if (!mounted) return;
      state = state.copyWith(deckRepositionAvailable: available);
    } catch (e, stack) {
      debugPrint('AnkiViewModel.probeDeckReposition: $e\n$stack');
      if (!mounted) return;
      state = state.copyWith(clearDeckRepositionAvailable: true);
    }
  }

  /// 与当前仓库绑定的重排编排器（无状态，随用随建）。
  AnkiDeckRepositionRunner get deckRepositionRunner => AnkiDeckRepositionRunner(
    _repository,
    snapshotFolder: repositionSnapshotFolderFor(_repository),
  );

  /// 记住用户上次选的词频来源 / 词典 / 复合方式，下次打开弹窗直接复用。
  Future<void> setRepositionOptions({
    required AnkiRepositionSource source,
    required List<String> dictionaries,
    required String aggregate,
    required bool rareFirst,
  }) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(
        repositionSource: source,
        repositionDictionaries: dictionaries,
        repositionAggregate: aggregate,
        repositionRareFirst: rareFirst,
      ),
    );
    state = state.copyWith(settings: updated);
  }

  /// 打开/关闭「制卡后自动重排新卡」。默认关。
  ///
  /// 只写设置，不碰调度器：调度器每轮跑之前重新读这个值，所以关掉是立即生效的
  /// （连正在等防抖的那一批也会在到期时被挡下），不需要在这里去把它叫醒。
  Future<void> setAutoRepositionEnabled(bool enabled) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(autoRepositionEnabled: enabled),
    );
    state = state.copyWith(settings: updated);
  }

  /// 打开/关闭「批量制卡」：制卡一律先存进待发队列，之后一次性发送。
  /// 待发队列装饰器每次制卡都重新读这个值，所以改完立即生效。
  /// 切到 / 切离「Anki 同步客户端」后端。两边看到的是用户同一份库、同样的牌组与
  /// 笔记类型名，而两个后端写卡都只认**名字**——所以什么都不清，只翻开关。
  /// 「刷新」后 [BaseAnkiRepository.selectDeckAfterFetch] 按 id 落空、按名字对回，
  /// 字段映射（含 Lapis 判定）照旧。库不是同一份时写卡报「找不到笔记类型」，刷新即可。
  Future<void> updateUseAnkiSyncClient(bool value) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(useAnkiSyncClient: value),
    );
    state = state.copyWith(settings: updated);
  }

  /// 打开/关闭「启动 Fushi 时自动启动 Anki」（issue #1949）。只在下次启动时生效。
  Future<void> setAutoLaunchAnkiDesktop(bool enabled) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(autoLaunchAnkiDesktop: enabled),
    );
    state = state.copyWith(settings: updated);
  }

  /// 写入 Anki 桌面版入口程序路径；空串 = 清除（回到平台默认入口）。
  Future<void> setAnkiDesktopExecutable(String path) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(ankiDesktopExecutable: path.trim()),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> setBatchMiningEnabled(bool enabled) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(batchMiningEnabled: enabled),
    );
    state = state.copyWith(settings: updated);
  }

  Future<void> setQueueUndeliveredMinesEnabled(bool enabled) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(queueUndeliveredMinesEnabled: enabled),
    );
    state = state.copyWith(settings: updated);
  }

  /// 打开/关闭去重的自动处理。默认关；打开后自动路径**仍然只做干跑并提示**，
  /// 要真删得由用户在确认弹窗里点，或另外打开 [setMediaDedupAutoDelete]。
  Future<void> setMediaDedupAutoEnabled(bool enabled) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(mediaDedupAutoEnabled: enabled),
    );
    state = state.copyWith(settings: updated);
  }

  /// 打开/关闭「自动直接删除」（跳过确认弹窗）。只在自动处理已打开时有意义。
  Future<void> setMediaDedupAutoDelete(bool enabled) async {
    final updated = await _repository.updateSettings(
      (s) => s.copyWith(mediaDedupAutoDelete: enabled),
    );
    state = state.copyWith(settings: updated);
  }
}

/// 把用户敲/粘进 AnkiConnect **主机**字段的自由文本规范化成裸主机、可选端口与协议。
///
/// AnkiConnect 使用 HTTP(S) 根路径，所以 `https://anki.example:48765/`
/// 之类的完整 URL不能被拒绝——保留 HTTP/HTTPS 语义，剥掉 scheme、path/query/
/// fragment 与 userinfo，并把尾部的数字 `:port` 拆出来交给独立端口字段（留在主机里
/// 会让 `Uri.parse('http://$host:$port')` 变成 `host:port:port` 破坏请求）。主机原样
/// 保留（不小写化、不做 IDNA punycode），用户看到的就是自己敲的值。返回的 [port] 仅在
/// 输入携带 1..65535 合法端口时非 null；非数字尾部（如错误的 IPv6/笔误）原样保留，
/// 尽力而为不擅自篡改。
@visibleForTesting
({String host, int? port, bool? useHttps}) normalizeAnkiConnectHostInput(
  String raw,
) {
  // 先折全角：这个函数按 `:` `/` 逐字符拆 scheme/host/port，全角标点会让每一步
  // 都判空，最终把 `192．168．1．5` 整串当主机名存下去（BUG-1807）。
  var s = normalizeUrlInput(raw);
  bool? useHttps;
  // 只接受并保留明确的 HTTP(S) scheme；其它 scheme 不能被静默降级。
  final schemeSep = s.indexOf('://');
  if (schemeSep >= 0) {
    final String scheme = s.substring(0, schemeSep).toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return (host: '', port: null, useHttps: null);
    }
    useHttps = scheme == 'https';
    s = s.substring(schemeSep + 3);
  }
  // 在第一个 path / query / fragment 分隔符处截断。
  for (final sep in const ['/', '?', '#']) {
    final cut = s.indexOf(sep);
    if (cut >= 0) s = s.substring(0, cut);
  }
  // 丢弃 userinfo（"user:pass@host" / "user@host"）。
  final at = s.lastIndexOf('@');
  if (at >= 0) s = s.substring(at + 1);
  // 拆分尾部 ":<数字>" 作为端口；顺带清掉打字途中残留的孤立尾冒号。
  int? port;
  final colon = s.lastIndexOf(':');
  if (colon >= 0) {
    final tail = s.substring(colon + 1);
    if (tail.isEmpty) {
      s = s.substring(0, colon);
    } else {
      final parsed = int.tryParse(tail);
      if (parsed != null) {
        if (parsed > 0 && parsed <= 65535) port = parsed;
        // 数字尾部一律剥离（越界也剥），保证主机不残留冒号破坏 Uri。
        s = s.substring(0, colon);
      }
    }
  }
  return (host: s.trim(), port: port, useHttps: useHttps);
}

/// 「创建并选用 Lapis」的结局。
///
/// [superseded]：建的过程中用户刷新了配置或切换了「Anki 应用」，这次的结果已经
/// 不代表当前状态（新的那次接管了 [AnkiUiState]），不是失败——UI 不弹失败提示。
enum LapisSetupOutcome { created, alreadyExisted, failed, superseded }

class LapisSetupResult {
  const LapisSetupResult(this.outcome, [this.message, this.code]);
  final LapisSetupOutcome outcome;
  final String? message;

  /// BUG-2098：失败时的稳定错误码（[AnkiErrorCode]），供 UI 决定要不要给可操作
  /// 按钮——例如权限被永久拒绝时的「去设置」。未分类的失败为 null。
  final String? code;
}

/// 本机制卡用的仓库 provider：查词 / 阅读器 / 视频所有制卡入口都读它，故一处切换即全量改道。
///
/// 链的形状只由制卡目标（[miningDestinationProvider]）决定，见 [miningChainLayers]：
/// - [AnkiDestination]：按平台编译期选择的本地仓库（AnkiConnect / AnkiDroid / AnkiMobile）
///   外包离线已制卡缓存、自动重排、待发队列；
/// - [ReviewDestination]：同上，最外再加复习层（[SrsMiningAnkiRepository]）；
/// - [PairedHostDestination]（「制卡到已配对设备」开着）：底座换成 [RemoteMiningAnkiRepository]，
///   `mineEntry` / `isDuplicate` 经互联链路转发到主机，配置类方法仍委派本地仓库——设置页据此
///   照常配置本地 Anki（供开关关闭时使用）。不套本机复习层：开关承诺的是「卡交给已配对设备」，
///   主机的挖词目标 / 手机选的「保存到」决定落进主机的 Anki 还是复习（§4.8）；后台制卡同理不适用
///   （主机要给确定结果）。
final ankiRepositoryProvider = Provider<BaseAnkiRepository>((ref) {
  // 全局偏好表被整体换过（切 Profile、设置同步导入、别的进程改过、备份恢复）：Anki 设置
  // 与后端选择都可能换了一份，仓库装饰链连同 watch 它的视图模型一起重建（fiwDIpFep7）。
  for (final PrefsSnapshotCause cause in PrefsSnapshotCause.baseReplacing) {
    ref.watch(prefsSnapshotEpochProvider(cause));
  }
  // 反馈 kEFPY4cuKZ：本机制卡的牌组 / 笔记类型 / 字段映射跟着打开作品的作品级配置走
  // （[WorkScopedAnkiSettingsStore]）。替对端 / 浏览器扩展制卡（[hostMiningAnkiRepositoryProvider]
  // 等）走自己的设置来源，不叠本机作品会话。
  // 偏好装载后才会有人读它（制卡目标读「制卡到已配对设备」等偏好）：入站的 AnkiMobile 回跳
  // 在初始化完成前只入队（main.dart），没装载就读抛。
  return buildMiningChain(
    destination: ref.watch(miningDestinationProvider),
    role: MiningChainRole.local,
    localBackend: ref
        .watch(platformServicesProvider)
        .createAnkiRepository(settingsStore: WorkScopedAnkiSettingsStore()),
    deps: _miningLayerDeps(
      ref,
      followWorkSession: true,
      background: true,
      asksDestination: true,
    ),
  );
});

/// 卡片来源回看（[MiningChainRole.sourceReview]）读 / 回写出处笔记用的仓库：出处笔记住在哪由
/// [miningChainBase] 按本机制卡目标给出——复习 → 本机复习层（复习里没有再问底座）；底座是本机
/// 后端，AnkiMobile 读不了出处笔记时改由已配对设备代读写；制卡到已配对设备 → 转发。不制新卡，
/// 故不套缓存 / 自动重排 / 待发队列；某条笔记在哪台设备读到由读回的句柄带着
/// （[AnkiSourceNote.location]），会话据此记草稿设备、改卡写回同一处。
final Provider<BaseAnkiRepository> sourceReviewAnkiRepositoryProvider =
    Provider<BaseAnkiRepository>((Ref ref) {
      return buildMiningChain(
        destination: ref.watch(miningDestinationProvider),
        role: MiningChainRole.sourceReview,
        localBackend: ref
            .watch(platformServicesProvider)
            .createAnkiRepository(settingsStore: WorkScopedAnkiSettingsStore()),
        deps: _miningLayerDeps(ref, followWorkSession: true),
      );
    });

/// 主机**替浏览器扩展 / 游戏串流等无本地制卡链的对端**制卡用的仓库：裸本机后端，
/// 不套待发队列 / 制卡到主机（[MiningChainRole.host]），但走媒体制备（例句 TTS 兜底 + 响度统一），
/// 并遵守本机的挖词目标——主机已迁到 Fushi 复习时，替对端制的卡也落复习，再经复习同步回到各设备；
/// 否则会继续写进主机已弃用的 Anki。
///
/// 整条链读**激活配置**的设置、不叠主机本机的作品会话（反馈 kEFPY4cuKZ）：Anki 侧是裸 live
/// 存储，复习侧的挖词目标 / 落点 / 复习副本同样按激活配置（[hostMiningDestinationProvider]、
/// `followWorkSession: false`）——主机此刻打开着哪本书与对端无关，两侧必须读同一份配置。
final hostMiningAnkiRepositoryProvider = Provider<BaseAnkiRepository>((
  Ref ref,
) {
  final MiningDestination destination = ref.watch(
    hostMiningDestinationProvider,
  );
  return buildMiningChain(
    destination: destination,
    role: MiningChainRole.host,
    localBackend: ref.watch(platformServicesProvider).createAnkiRepository(),
    deps: _miningLayerDeps(ref, followWorkSession: false),
  );
});

/// 互联主机收已配对设备转发卡（`/api/mine/forward`，[MiningChainRole.forwarded]）用的仓库：
/// 与 [hostMiningAnkiRepositoryProvider] 同一套目标与配置来源，但跳过媒体制备——来源设备已在
/// 自己的本地链上合成过例句音频与统一过响度，主机不再重复处理。
final Provider<BaseAnkiRepository> forwardedMiningAnkiRepositoryProvider =
    Provider<BaseAnkiRepository>((Ref ref) {
      final MiningDestination destination = ref.watch(
        hostMiningDestinationProvider,
      );
      return buildMiningChain(
        destination: destination,
        role: MiningChainRole.forwarded,
        localBackend: ref
            .watch(platformServicesProvider)
            .createAnkiRepository(),
        deps: _miningLayerDeps(ref, followWorkSession: false),
      );
    });

/// 手机遥控本机视频页制卡用的仓库（[MiningChainRole.remoteControl]）：卡落在本机、跟着本机作品
/// 会话（[WorkScopedAnkiSettingsStore]，与普通制卡落同一个作品配置的牌组，反馈 kEFPY4cuKZ），
/// 按本机挖词目标进 Anki 或复习（[localMiningDestinationProvider]，不随「制卡到已配对设备」
/// 改道）。不进待发队列、不接后台制卡：失败要当场报回手机。
///
/// 自动重排的调度器挂在这个 provider 上（不挂在视频页）：遥控打开收藏会替换页面，挂在页面上
/// 会把未到期的重排一起丢掉。
final Provider<BaseAnkiRepository> remoteControlAnkiRepositoryProvider =
    Provider<BaseAnkiRepository>((Ref ref) {
      final MiningDestination destination = ref.watch(
        localMiningDestinationProvider,
      );
      return buildMiningChain(
        destination: destination,
        role: MiningChainRole.remoteControl,
        localBackend: ref
            .watch(platformServicesProvider)
            .createAnkiRepository(settingsStore: WorkScopedAnkiSettingsStore()),
        deps: _miningLayerDeps(ref, followWorkSession: true),
      );
    });

/// Riverpod 装配的各条链交给 [buildMiningChain] 的依赖（层本身只在那里构造）。
///
/// [followWorkSession]：true = 本机制卡链（含遥控本机制卡、来源回看），挖词目标 / 落点 / 复习副本
/// 跟着本机作品会话走；false = 替对端制卡链，一律按激活配置。
///
/// [background]：本机制卡链路接上「后台制卡」开关（反馈 Rl00Di264R，每次制卡现读
/// [AppModel.srsMiningBackground]）。替别的设备制卡不接：对端要确定的结果，不能回「已入队」。
///
/// [asksDestination]：本机制卡链（[ankiRepositoryProvider]）接上去向选择层的依赖（拍板台
/// pr5045a）。选完后重新取的就是这条链本身。
MiningLayerDeps _miningLayerDeps(
  Ref ref, {
  required bool followWorkSession,
  bool background = false,
  bool asksDestination = false,
}) {
  final AppModel appModel = ref.read(appProvider);
  return MiningLayerDeps(
    audioPolicy: () {
      final PreferencesRepository prefs = ref.read(
        preferencesRepositoryProvider,
      );
      MiningAudioPolicy read() => MiningAudioPolicy(
        target: prefs.miningTargetLufs,
        format: prefs.miningAudioFormat,
        tier: prefs.miningAudioQuality,
      );
      return followWorkSession ? read() : prefs.withoutWorkScope(read);
    },
    sentenceTts: MiningSentenceTtsDeps(
      synthesizer: () {
        final PreferencesRepository prefs = ref.read(
          preferencesRepositoryProvider,
        );
        if (followWorkSession) {
          return miningSentenceTtsSynthesizer(
            prefs: prefs,
            contentLanguage: appModel.effectiveLookupLanguage(),
            dictionaryLanguages: () =>
                appModel.installedDictionarySourceLanguages,
          );
        }
        // 替对端 / 浏览器扩展制卡不叠本机作品会话的偏好、语言与作品级词典视图。
        return prefs.withoutWorkScope(
          () => miningSentenceTtsSynthesizer(
            prefs: prefs,
            contentLanguage: resolveContentLanguage(
              globalDefault: prefs.defaultContentLanguage,
            ),
            dictionaryLanguages: () => <String?>[
              for (final Dictionary d
                  in ref.read(dictionaryRepositoryProvider).dictionaries)
                d.effectiveSourceLanguage,
            ],
          ),
        );
      },
      reportFailure:
          (WordAudioUnavailable e, StackTrace st, {required bool notify}) =>
              notify
              ? reportWordAudioUnavailable(e, st, manual: true)
              : ErrorLogService.instance.log('MiningSentenceTts', e, st),
    ),
    autoRepositionScheduler: (BaseAnkiRepository inner) =>
        _autoRepositionScheduler(ref, inner),
    pendingQueue: PendingQueueLayerDeps(
      store: pendingMineStoreFor(appModel),
      openUrl: (Uri uri) =>
          launchUrl(uri, mode: LaunchMode.externalApplication),
    ),
    review: ReviewLayerDeps(
      miner: () => _readSrsMiner(ref, followWorkSession: followWorkSession),
      backgroundMining: background
          ? () => appModel.prefsRepo.srsMiningBackground
          : null,
      onBackgroundOutcome: background ? showSrsBackgroundMineOutcome : null,
      // 只读打开复习库的辅助进程（Android `:popup` 查词窗 / 第二块屏面板）里，写入转交主进程执行（BUG-5542）。
      writer: appModel.srsNoteWriter,
      // 「打开笔记」= 复习的笔记编辑页（复习模块开着时 SrsAppHost 已装上）。作品会话期间
      // 卡在作品配置的复习副本里，编辑页套那份副本打开。
      openNote: (String noteId) =>
          _openSrsNote(ref, noteId, followWorkSession: followWorkSession),
    ),
    pairedHost: PairedHostBaseDeps(
      client: appModel.syncHost.createRemoteMiningClient,
      // 「保存到」被主机退回默认时的提示跟着制卡结果走（RemoteMiningAnkiRepository 填
      // MineOutcome.notice）：单独弹一条会被紧随其后的结果提示顶掉（BUG-4287）。
      targetResetNotice: () => t.anki_mine_to_server_target_reset,
      // BUG-1185：主机拒绝互联 token 时查重根本没跑成。bool 契约表达不了「不知道」，
      // 所以在这里把它变成用户可见的失败提示，而不是让用户收到一个静默的「不重复」。
      onAuthRejected: (String message) =>
          FushiToast.showMine(msg: message, status: MineToastStatus.failed),
    ),
    destinationChoice: asksDestination
        ? MiningDestinationChoiceLayerDeps(
            choose: () => MiningDestinationChooser.instance.chooseForMining(
              appModel,
              ref.read(preferencesRepositoryProvider),
            ),
            // 偏好写完后按键监听已让本 provider 失效，从容器重新读就是按新去向拼的链。
            current: () => ref.container.read(ankiRepositoryProvider),
            heldNotice: () => t.anki_pending_mine_awaiting_destination,
            reportProbeError: (Object e, StackTrace st) => ErrorLogService
                .instance
                .log('MiningDestinationChoice.probe', e, st),
          )
        : null,
  );
}

Future<bool> _openSrsNote(
  Ref ref,
  String noteId, {
  required bool followWorkSession,
}) async {
  if (followWorkSession && WorkProfileScope.instance.active != null) {
    final AppModel app = ref.read(appProvider);
    final Future<bool> Function(SrsMiner, String)? open =
        app.srsProfileNoteOpener;
    final SrsMiner? miner = await _localSrsMiner(ref);
    return open != null && miner != null && await open(miner, noteId);
  }
  return await SrsAppHost.current?.openNote(noteId) ?? false;
}

/// 后台制卡（[SrsMiningAnkiRepository] 的后台队列）写完一张后的提示：入队时已经提示过
/// 「已加入后台制卡」，成功且无音频警告时不再打扰；失败 / 重复 / 音频缺失必须让用户看见
/// （失败原因经 [describeMineOutcome] 同时进错误日志）。
void showSrsBackgroundMineOutcome(
  String expression,
  MineOutcome outcome, {
  Future<void> Function()? addAnyway,
}) {
  final described = describeMineOutcome(outcome);
  if (outcome.result == MineResult.success &&
      described.status != MineToastStatus.addedWithWarning) {
    return;
  }
  FushiToast.showMine(
    msg: described.success
        ? described.message
        : t.srs_mining_background_failed(
            word: expression,
            reason: described.message,
          ),
    status: described.success || outcome.result == MineResult.duplicate
        ? described.status
        : MineToastStatus.failed,
    term: expression,
    detail: described.detail,
    // BUG-5085：复习库要升级时带「打开复习」；重复时带「仍要添加」（同一份冻结载荷允许重复再排）。
    action:
        mineFailureToastAction(outcome) ??
        mineAddAnywayToastAction(outcome, addAnyway),
  );
}

/// [repo] 的重排快照目录名：装饰链里有 SRS 层（挖词目标 = Fushi 复习）时用复习的
/// 目录，否则用 Anki 的（见 [AnkiDeckRepositionRunner.kSrsSnapshotFolder]）。
/// 诊断日志用：装饰链从外到内的类型名（`SrsMining… > PendingMining… > AnkiRepository`），
/// 只看最外层的 runtimeType 分不出实际落卡的是哪个后端。
String ankiRepositoryChainLabel(BaseAnkiRepository repo) {
  final List<String> names = <String>[];
  BaseAnkiRepository cur = repo;
  while (cur is DelegatingAnkiRepository) {
    names.add('${cur.runtimeType}');
    cur = cur.inner;
  }
  names.add('${cur.runtimeType}');
  return names.join(' > ');
}

/// 重排读写的是不是 Fushi 复习：与 [repositionSnapshotFolderFor] 同一个判据（装饰链里
/// 有 [SrsMiningAnkiRepository] 层），纯函数，不需要构造 [AnkiViewModel]。
bool repositionTargetsSrsFor(BaseAnkiRepository repo) =>
    repositionSnapshotFolderFor(repo) ==
    AnkiDeckRepositionRunner.kSrsSnapshotFolder;

String repositionSnapshotFolderFor(BaseAnkiRepository repo) {
  BaseAnkiRepository cur = repo;
  while (true) {
    if (cur is SrsMiningAnkiRepository) {
      return AnkiDeckRepositionRunner.kSrsSnapshotFolder;
    }
    if (cur is! DelegatingAnkiRepository) {
      return AnkiDeckRepositionRunner.kAnkiSnapshotFolder;
    }
    cur = cur.inner;
  }
}

/// 本进程查词事件的写入端（spec 2026-12-11「实现契约 B」，[LookupEventRecorder.attachSink]）：写进本机制卡要落的
/// 那份复习库（[_localSrsMiner]，跟着作品会话走——事件里关联的卡就在那份库里），由本进程的写入执行方落库（主进程
/// 本地写，只读打开复习库的辅助进程转交主进程，[AppModel.srsNoteWriter]）。复习不可用时没有可写的库，这次查词不记；
/// 库在换代途中时换代异常原样抛给记录器，记进错误日志（丢了哪些查词有据可查，换代完成前连制卡都写不进去）。
final Provider<LookupEventSink> lookupEventSinkProvider =
    Provider<LookupEventSink>((Ref ref) {
      final AppModel appModel = ref.read(appProvider);
      return (SrsLookupEvent event, {int? minedNoteHandle}) async {
        final SrsMiner? miner = await _localSrsMiner(ref);
        if (miner == null) return;
        await appModel.srsNoteWriter.recordLookup(
          miner,
          event,
          minedNoteHandle: minedNoteHandle,
        );
      };
    });

/// 把本进程的 [LookupEventRecorder] 接到 [container] 的写入端（每个会画查词结果的引擎入口各调一次：主进程、
/// 查词弹窗进程、伴屏面板、串流副屏面板，源码守卫 `lookup_event_recorder_guard_test.dart` 钉住）。
void attachLookupEventRecorder(ProviderContainer container) {
  LookupEventRecorder.instance.attachSink(
    container.read(lookupEventSinkProvider),
    onError: (String where, Object error, StackTrace stack) =>
        ErrorLogService.instance.log(where, error, stack),
  );
}

/// 本机制卡的落点：跟着本机作品会话的那份复习库的制卡器（[_readSrsMiner] 的 `followWorkSession: true`）。「本机
/// 制卡落哪份库」只在这里决定一次：本地制卡返回路径（[_miningLayerDeps] 经它的形参）、按作品会话打开笔记、查词事件的
/// 写入端（[lookupEventSinkProvider]，事件关联的卡就在这份库里）都经它，口径不会分叉。
Future<SrsMiner?> _localSrsMiner(Ref ref) =>
    _readSrsMiner(ref, followWorkSession: true);

/// 本机制卡要落的那份复习库的 SRS 制卡器（store / 媒体目录打不开时为 null，并留痕；库在换代途中原样抛出
/// 代际异常）。[followWorkSession] 见 [_miningLayerDeps]。
Future<SrsMiner?> _readSrsMiner(
  Ref ref, {
  required bool followWorkSession,
}) async {
  try {
    final AppModel app = ref.read(appProvider);
    // 卡落哪份复习库由组合的 `srs.library` 解析（design-srs-shared-library 方案 a，组合阶段 4，
    // srs_library_resolver.dart）：默认共享库——作品绑了别的组合也照样落共享库，牌组 / 笔记类型 id 在
    // 同一份库里都认得；作品会话的绑定层或激活配置拆出了独立库时落那一份（反馈 kEFPY4cuKZ 的「落进那份
    // 配置的复习」由此按库表达）。落点（[AppModel.srsMiningDestination]）读的是作品会话；替对端制卡读
    // 激活配置的落点、不叠本机作品会话。
    // 先看复习副本本身：srs.db 打不开 / 在换代途中对每份库都一样，不必先解析落哪份（换代异常原样抛出）。
    final SrsDbStore? viewed = await ref.read(srsStoreProvider.future);
    if (viewed == null) return null;
    final WorkProfileSession? session = followWorkSession
        ? WorkProfileScope.instance.active
        : null;
    final String libraryUid = await resolveSrsLibraryUid(
      app.database,
      layers: session?.layers ?? const <ComboScope, int>{},
    );
    if (libraryUid.isEmpty) return null;
    // 落点每次制卡现读：改牌组 / 笔记类型 / 映射不必重建整条装饰链。
    final SrsMiningDestination destination = followWorkSession
        ? app.srsMiningDestination
        : app.hostSrsMiningDestination;
    if (viewed.profileUid == libraryUid) {
      final SrsMediaStore? media = await ref.read(srsMediaStoreProvider.future);
      if (media == null) return null;
      return SrsMiner(store: viewed, media: media, destination: destination);
    }
    // 复习页此刻看的是别的库：制卡照样落解析出的那份（经登记处取它的副本，不抢复习页的激活副本）。
    return await ref
        .read(srsProfileStoresProvider)
        .minerFor(
          profileUid: libraryUid,
          destination: destination,
          fallbackRolloverHour: () => app.prefsRepo.statDayResetHour,
        );
  } on Exception catch (e, stack) {
    // 库在换代途中不是「打不开」：原样交给 [SrsMiningAnkiRepository]，制卡失败据它提示去复习页完成升级
    // （BUG-5085，[SrsMinerResolver] 的契约）。
    if (isSrsGenerationBlocked(e)) rethrow;
    ErrorLogService.instance.log('ankiRepositoryProvider.srsMiner', e, stack);
    return null;
  }
}

/// 本机的待发制卡队列存储（`<support>/pending_mine_queue`）。
PendingMineStore pendingMineStoreFor(AppModel appModel) =>
    pendingMineStoreAtSupportRoot(() => appModel.database);

/// 待发制卡队列此刻的张数：首帧读一次，队列表每变一次重读一次。
///
/// 「待发卡片」入口行露不露出由**排版它的分组**按这个值决定（#ZWr6B6u_RM）：行自己
/// 在空队列时缩成零尺寸的话，分段分组仍把它算作组尾，真正的末行拿不到组尾大圆角。
final StreamProvider<int> pendingMineCountProvider = StreamProvider<int>((
  Ref ref,
) async* {
  // 换库要重订队列表的变更流；其余 AppModel 通知与队列无关。
  ref.watch(fushiDatabaseProvider);
  final PendingMineStore store = pendingMineStoreFor(
    ref.watch(appProvider.notifier),
  );
  yield await store.count();
  await for (final void _ in store.changes()) {
    yield await store.count();
  }
});

/// 最近的待发卡（新的在前，至多 12 张）：首页「待发卡片」格够高时列出来。
final AutoDisposeStreamProvider<List<PendingMineRow>>
pendingMineRecentProvider = StreamProvider.autoDispose<List<PendingMineRow>>((
  Ref ref,
) async* {
  ref.watch(fushiDatabaseProvider);
  final PendingMineStore store = pendingMineStoreFor(
    ref.watch(appProvider.notifier),
  );
  Future<List<PendingMineRow>> read() async =>
      (await store.all()).reversed.take(12).toList(growable: false);
  yield await read();
  await for (final void _ in store.changes()) {
    yield await read();
  }
});

/// 待发张数的同步读数；还没读到 / 读失败（没有库的最小宿主）按 0。
int pendingMineCountOf(WidgetRef ref) =>
    ref.watch(pendingMineCountProvider).valueOrNull ?? 0;

/// 给 [repo] 建「制卡后自动重排新卡」的调度器（[MiningChainLayer.autoReposition] 层用）。
///
/// 调度器随 provider 生命周期走：provider 被 invalidate（切 Profile、改 Anki 连接
/// 设置）时旧的必须 [AnkiAutoRepositionScheduler.dispose]，否则它手里的防抖 Timer
/// 会在一个已经废弃的仓库上触发一次重排。
///
/// runner 与 loadSettings 都绑**被包装的 [repo]** 而不是包装后的自己：重排只读写
/// 卡片位置、不制卡，绑自己不会递归，但多绕一层没有意义。
///
/// 这里**不**看 `autoRepositionEnabled`：开关由调度器每轮重新读。若在此处按开关
/// 决定包不包，provider 就得 watch 它，而它存在 Anki 仓库的设置存储（Drift `anki_settings` 行）里
/// （不是 Riverpod 状态）watch 不到，那样改开关得重启 app 才生效。
AnkiAutoRepositionScheduler _autoRepositionScheduler(
  Ref ref,
  BaseAnkiRepository repo,
) {
  final AnkiAutoRepositionScheduler scheduler = AnkiAutoRepositionScheduler(
    runner: AnkiDeckRepositionRunner(
      repo,
      snapshotFolder: repositionSnapshotFolderFor(repo),
    ),
    loadSettings: repo.loadSettings,
    // 文案在这一层渲染：调度器本身够不到 `t.*`（它要保持无 Flutter 依赖），
    // 在那边拼字面量等于让 17 种语言的用户都看英文。
    onFailure: (String deckName, Object error, StackTrace? stack) {
      // 原因进错误日志（用户上传的就是这份）：自动重排无人值守，toast 只有
      // 牌组名，日志是唯一能定位「一直失败」的证据（BUG-3272）。
      ErrorLogService.instance.log(
        'AnkiAutoReposition[$deckName]',
        error,
        stack,
      );
      FushiToast.showMine(
        msg: t.anki_reposition_auto_failed(deck: deckName),
        status: MineToastStatus.failed,
      );
    },
  );
  ref.onDispose(scheduler.dispose);
  return scheduler;
}

/// 这台设备上装着的 AnkiDroid API 应用与用户的选择（设置里的「Anki 应用」行）。
/// 状态在 native，autoDispose：每次进设置页重新问一次，切换后由调用方 invalidate。
/// 非 Android 没有 AnkiDroid，不问。
final AutoDisposeFutureProvider<AnkiDroidApps> ankiDroidAppsProvider =
    FutureProvider.autoDispose<AnkiDroidApps>((Ref ref) async {
      if (!hostPlatform.isAndroid) return AnkiDroidApps.none;
      return AnkiRepository.listApps();
    });

/// 「Anki 应用」选一份 AnkiDroid（[packageName] 为 null = 自动）：设置页选择器与控制通道
/// （`config run card_creation.anki.rows`）共用。交给 native、重拉牌组 / 笔记类型后让
/// [ankiDroidAppsProvider] 重问一次；返回 native 是否接受。
Future<bool> selectAnkiDroidApp(WidgetRef ref, String? packageName) async {
  final bool ok = await ref
      .read(ankiViewModelProvider.notifier)
      .chooseAnkiDroidApp(packageName);
  ref.invalidate(ankiDroidAppsProvider);
  return ok;
}

/// [ankiDroidAppsProvider] 的当前值，没取到（取数中 / 出错）时为 [AnkiDroidApps.none]。
/// 设置行与它的可见性判据都读这一个同步值，取数中时不闪出一行空选择。
final AutoDisposeProvider<AnkiDroidApps> ankiDroidAppsSnapshotProvider =
    Provider.autoDispose<AnkiDroidApps>(
      (AutoDisposeProviderRef<AnkiDroidApps> ref) =>
          ref.watch(ankiDroidAppsProvider).valueOrNull ?? AnkiDroidApps.none,
    );

final ankiViewModelProvider = StateNotifierProvider<AnkiViewModel, AnkiUiState>(
  (ref) {
    // 反馈 kEFPY4cuKZ：作品级配置会话装上 / 撤下后 Anki 设置的生效值换了一份（见
    // [WorkScopedAnkiSettingsStore]），丢掉缓存的设置快照重读。
    void onWorkScopeChanged() => ref.invalidateSelf();
    WorkProfileScope.instance.addListener(onWorkScopeChanged);
    ref.onDispose(
      () => WorkProfileScope.instance.removeListener(onWorkScopeChanged),
    );
    return AnkiViewModel(ref.watch(ankiRepositoryProvider));
  },
);
