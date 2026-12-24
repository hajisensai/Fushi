import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:fushi_core/fushi_core.dart'
    show NativeLibraryUnavailableError, scratchRootDirectory;
import 'package:fushi_platform/fushi_channels.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../anki_local_media.dart' show writeAnkiMediaStagingFile;
import '../anki_context_slots.dart';
import '../anki_models.dart';
import '../anki_note_handle.dart';
import '../card_source_link.dart';
import '../fushi_card_fields.dart';
import '../anki_note_type_definition.dart';
import '../anki_remote_media_http.dart';
import '../base_anki_repository.dart';
import '../main_definition_swap.dart';
import '../mining_request_overrides.dart';
import '../ankiconnect/ankiconnect_repository.dart';
import '../lapis_note_type.dart';
import 'ankidroid_apps.dart';

class AnkiRepository extends BaseAnkiRepository {
  AnkiRepository({super.settingsStore});

  static const FushiMethodChannel _channel = FushiChannels.anki;
  static const _legacyDeckKey = 'last_selected_deck';

  /// BUG-2098：碰 AnkiDroid provider 之前**确保权限已到手**。
  ///
  /// 此前每个入口都是裸的 `invokeMethod('requestAnkidroidPermissions')`：native 发起
  /// 系统权限请求后立刻回 true，这里 await 完马上就去查 provider——权限对话框还开着，
  /// 错误已经报完了，而且报的是 provider 的英文原文。现在 native 会等到用户答复再
  /// 回终态，非 `granted` 一律在此短路成带**稳定码**的 [PlatformException]，由
  /// [classifyPlatformError] 归类、主 app 映射本地化文案。
  ///
  /// 旧 native / 测试桩返回 `true` 或 `null`（没有这个方法的桩），一律视为已授权，
  /// 保持向后兼容——只有明确的失败终态才短路。
  Future<void> _ensurePermission() async {
    final Object? status = await _channel.invokeMethod(
      'requestAnkidroidPermissions',
    );
    switch (status) {
      case null:
      case true:
      case 'granted':
        return;
      case 'unavailable':
        throw PlatformException(
          code: 'ANKI_NOT_INSTALLED',
          message: 'AnkiDroid is not installed or its API is disabled.',
        );
      case 'permanently_denied':
        throw PlatformException(
          code: 'PERMISSION_PERMANENTLY_DENIED',
          message:
              'AnkiDroid permission was permanently denied. '
              'Grant it in the system app settings.',
        );
      default:
        // 'denied'（用户刚拒绝）/ 'no_activity'（副 engine 弹不了框，须回主 app 授予）
        // / false / 任何未知终态：都当作「这次没拿到权限」。
        throw PlatformException(
          code: 'PERMISSION_DENIED',
          message: 'AnkiDroid permission not granted. Please grant and retry.',
        );
    }
  }

  /// BUG-2098：打开本应用的系统设置详情页，让用户手动授予被永久拒绝的
  /// AnkiDroid 权限——那种状态下系统不再弹框，这是唯一出路。成功返回 true。
  static Future<bool> openPermissionSettings() async {
    try {
      final Object? ok = await _channel.invokeMethod(
        'openAnkiPermissionSettings',
      );
      return ok == true;
    } on PlatformException catch (e, stack) {
      debugPrint('AnkiRepository.openPermissionSettings: $e\n$stack');
      return false;
    } on MissingPluginException {
      // 非 Android（或旧 native）：没有这个能力，调用方据此不显示「去设置」。
      return false;
    }
  }

  /// 这台设备上有一份能用的 AnkiDroid API 应用（[listApps] 的 [AnkiDroidApps.activePackage]）。
  /// 只问 native 快照，不请求权限、不打开 AnkiDroid。
  @override
  Future<bool> probeLocalAnkiPresent() async =>
      (await listApps()).activePackage != null;

  /// 这台设备上装着的 AnkiDroid API 应用与用户的选择（「Anki 应用」设置行）。
  /// 选择由 native 持有（`AnkiDroidTarget`），每次都当场取；非 Android 回 [AnkiDroidApps.none]。
  static Future<AnkiDroidApps> listApps() async {
    try {
      return AnkiDroidApps.fromChannel(
        await _channel.invokeMethod('listAnkiApps'),
      );
    } on MissingPluginException {
      return AnkiDroidApps.none;
    }
  }

  /// 指定制卡用哪一份（[packageName] 为 `null` = 自动），返回切换后的快照。
  /// native 只收候选表里的包名，其余抛 `ANKI_APP_UNSUPPORTED`。之后所有 provider 调用
  /// （加卡、查重、权限、媒体）都由 native 按新选择解析；牌组 / 笔记类型属于那一份的
  /// 收藏，调用方随后要重新 [fetchConfiguration]。
  static Future<AnkiDroidApps> chooseApp(String? packageName) async =>
      AnkiDroidApps.fromChannel(
        await _channel.invokeMethod('setAnkiApp', <String, Object?>{
          'package': packageName,
        }),
      );

  @override
  Future<AnkiSettings> loadSettings() async {
    // 原始串必须经基类 readSettingsJson 取（载入期迁移的唯一通道）；直接读存储
    // 会绕过它们。
    final AnkiSettingsStore store = settingsStore;
    final String? raw = await readSettingsJson(store);
    if (raw == null) {
      await _migrateFromLegacy(store);
      final migrated = await store.read();
      if (migrated != null) {
        try {
          return AnkiSettings.fromJson(
            jsonDecode(migrated) as Map<String, dynamic>,
          );
        } catch (e, stack) {
          debugPrint('AnkiRepository.loadSettings.legacy: $e\n$stack');
        }
      }
      return const AnkiSettings();
    }
    try {
      return AnkiSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (e, stack) {
      debugPrint('AnkiRepository.loadSettings: $e\n$stack');
      return const AnkiSettings();
    }
  }

  @override
  Future<AnkiFetchResult> fetchConfiguration() async {
    try {
      await _ensurePermission();
      final decksRaw = await _channel.invokeMethod('getDecks') as Map?;
      final modelsRaw = await _channel.invokeMethod('getModelList') as Map?;
      if (decksRaw == null || modelsRaw == null) {
        return const AnkiFetchResult.error('AnkiDroid is not available.');
      }

      // HBK-AUDIT-063: AnkiDroid deck/model ids are 13-digit epoch longs. The
      // StandardMessageCodec normally decodes them as Dart int, but a JSON
      // string id (or any contract drift) would make an unchecked `as int`
      // throw a CastError that escapes the PlatformException-only catch. Parse
      // ids and names defensively instead.
      final decks = decksRaw.entries
          .map(
            (e) => AnkiDeck(id: _asInt(e.key), name: e.value?.toString() ?? ''),
          )
          .toList();

      final noteTypes = <AnkiNoteType>[];
      for (final entry in modelsRaw.entries) {
        final name = entry.value?.toString() ?? '';
        final fieldsRaw = await _channel.invokeMethod('getFieldList', {
          'model': name,
        });
        final fields = List<String>.from(fieldsRaw as List? ?? []);
        noteTypes.add(
          AnkiNoteType(id: _asInt(entry.key), name: name, fields: fields),
        );
      }

      if (decks.isEmpty || noteTypes.isEmpty) {
        return const AnkiFetchResult.error(
          'No AnkiDroid decks or note types found.',
        );
      }

      final updated = await updateSettings((current) {
        final selectedDeck = selectDeckAfterFetch(decks, current);
        final selectedNoteType = selectNoteTypeAfterFetch(noteTypes, current);
        return current.copyWith(
          selectedDeckId: selectedDeck.id,
          selectedDeckName: selectedDeck.name,
          selectedNoteTypeId: selectedNoteType.id,
          selectedNoteTypeName: selectedNoteType.name,
          availableDecks: decks,
          availableNoteTypes: noteTypes,
          fieldMappings: fieldMappingsAfterFetch(selectedNoteType, current),
        );
      });
      return AnkiFetchResult.success(
        decks: updated.availableDecks,
        noteTypes: updated.availableNoteTypes,
      );
    } on PlatformException catch (e) {
      // TODO-292: carry the stable channel error code (e.g.
      // ANKI_COLLECTION_UNAVAILABLE) back to the UI so it can map a known
      // failure to a localized, actionable hint instead of AnkiDroid's raw
      // English exception text. The verbatim message is still kept as the
      // fallback for unclassified errors (code == null).
      //
      // BUG-2098：码必须过 [classifyPlatformError]。此前直传 `e.code`，native 的裸
      // `PERMISSION_DENIED` 与本地化表的 `ANKI_PERMISSION_DENIED` 对不上，于是
      // 「AnkiDroid 尚未授予卡片访问权限」这句已译好的话永远显示不出来，用户看到的
      // 是 PlatformException 的英文原文。未分类的码仍原样上传（如 ADD_NOTE_FAILED）。
      return AnkiFetchResult.error(
        e.message ?? 'Could not access AnkiDroid. Grant permission and retry.',
        code: classifyPlatformError(e) ?? e.code,
      );
    } catch (e, stack) {
      // HBK-AUDIT-063: a malformed/typed channel response (TypeError,
      // FormatException, etc.) must not crash the fetch out of the provider;
      // surface it as a fetch error instead.
      debugPrint('AnkiRepository.fetchConfiguration: $e\n$stack');
      return const AnkiFetchResult.error(
        'Unexpected response from AnkiDroid. Update AnkiDroid and retry.',
      );
    }
  }

  /// HBK-AUDIT-063: coerce an untyped platform-channel id to int. AnkiDroid
  /// deck/model ids are epoch-based longs; accept either a Dart int or a
  /// stringified long without throwing an uncaught CastError.
  static int _asInt(Object? value) {
    if (value is int) return value;
    return int.parse(value.toString());
  }

  // BUG-077: mirror AnkiConnectRepository — never let mineEntry throw. The
  // popup mine button disables itself and awaits this Future; an escape would
  // hang the '+' with no toast. Convert any unhandled error into
  // MineResult.error so the caller's switch always runs.
  //
  // BUG-089: carry the real cause back to the UI via MineOutcome (errorDetail
  // for the toast, error/stackTrace for ErrorLogService) instead of swallowing
  // it in debugPrint.
  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    try {
      return await _mineEntryInner(
        rawPayloadJson: rawPayloadJson,
        context: context,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      // 带上错误码：_ensurePermission 抛的 PlatformException 正是从这里冒出去的，
      // 不分类就等于把刚收口的英文原文原样糊回 UI。
      return MineOutcome.failure(
        'AnkiDroid: unexpected error: $e',
        errorCode: e is PlatformException ? classifyPlatformError(e) : null,
        error: e,
        stackTrace: stack,
      );
    }
  }

  Future<MineOutcome> _mineEntryInner({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    // BUG-2098：native 的 requirePermission 只做「没权限就干净失败」的兜底，
    // **不再自己弹框**（那次请求无人等待，会被静默丢弃）。发起与等待的单一职责
    // 在 requestAnkidroidPermissions 上，所以每个碰 provider 的用户主动入口都得
    // 先过这道门 —— 漏掉就等于该入口再也弹不出权限框，只剩 PERMISSION_DENIED。
    await _ensurePermission();
    final AnkiSettings loaded = await loadSettings();

    // 「高级制卡」的卡组覆盖在 payload 里，目标卡组必须在 payload 解析**之后**才能定
    // （见 resolveTargetDeck）。解析失败时沿用旧判定次序：设置里根本没有卡组 → 仍报
    // notConfigured（旧代码先查卡组），否则报同样的 payload failure。
    final AnkiMiningPayload payload;
    try {
      final json = Map<String, dynamic>.from(jsonDecode(rawPayloadJson) as Map);
      payload = AnkiMiningPayload.fromJson(json);
    } catch (e, stack) {
      if (resolveSelectedDeck(loaded) == null) {
        return const MineOutcome.notConfigured();
      }
      return MineOutcome.failure(
        'Invalid card data (payload parse failed): $e',
        error: e,
        stackTrace: stack,
      );
    }
    // 这一次的制卡方案（笔记类型 / 字段模板）叠到设置上，下面一律用这一份。
    final AnkiSettings settings = loaded.forRequest(payload.overrides);

    // 覆盖卡组命中时即便设置里没选卡组也能落卡（它取自 availableDecks，是用户这一次
    // 明确挑的）；没有覆盖 / 没命中 → 退回设置卡组，为空仍是 notConfigured。
    final AnkiDeck? deck = resolveTargetDeck(settings, payload);
    if (deck == null) return const MineOutcome.notConfigured();

    final noteType =
        settings.availableNoteTypes.firstWhereOrNull(
          (t) => t.id == settings.selectedNoteTypeId,
        ) ??
        (settings.selectedNoteTypeName != null
            ? settings.availableNoteTypes.firstWhereOrNull(
                (t) => t.name == settings.selectedNoteTypeName,
              )
            : null);
    if (noteType == null) return const MineOutcome.notConfigured();

    final rendered = await _renderMinedFields(
      settings: settings,
      payload: payload,
      context: context,
    );
    // 渲染键与笔记类型字段名新旧不一致（Fushi 卡片改名）时按别名对上，AnkiDroid 按名取值。
    final Map<String, String> fields = FushiCardFields.alignToFields(
      rendered.fields,
      noteType.fields,
    );
    // TODO-779: 单词远程音频下载失败时带可见原因到成功 toast（卡片仍建好）。
    final String? audioWarning = rendered.audioWarning;

    // BUG-2605：「新增为重复卡」是用户对这一次请求的裁决——跳过查重，与 AnkiConnect
    // 侧 `allowDuplicate: settings.allowDupes || payload.allowDuplicate` 同口径。
    if (!settings.allowDupes && !payload.allowDuplicate) {
      final firstFieldValue = noteType.fields.isNotEmpty
          ? (fields[noteType.fields.first] ?? '')
          : '';
      if (firstFieldValue.isNotEmpty) {
        final readingIdx = _findReadingFieldIndex(
          noteType,
          FushiCardFields.alignToFields(
            settings.fieldMappings,
            noteType.fields,
          ),
        );
        try {
          final isDupe = await _channel.invokeMethod('checkForDuplicates', {
            'models': [noteType.name],
            'key': firstFieldValue,
            'reading': payload.reading,
            'readingFieldIndices': [readingIdx],
          });
          if (isDupe == true) return const MineOutcome.duplicate();
        } catch (e, stack) {
          debugPrint('AnkiRepository.mineEntry.dupeCheck: $e\n$stack');
        }
      }
    }

    final fieldArray = noteType.fields.map((f) => fields[f] ?? '').toList();
    // AddContentApi accepts an array of empty strings and creates a blank note
    // that the channel reports as success. Refuse if nothing rendered into any
    // field (HBK-AUDIT-018).
    if (fieldArray.every((v) => v.trim().isEmpty)) {
      return MineOutcome.failure(
        'All fields are empty — refusing to create a blank card. '
        'Check your note type field mappings.',
        errorCode: AnkiErrorCode.allFieldsEmpty,
      );
    }
    // BUG-1900：Anki 的 `fields_check()` **只看第一个字段**——其余字段填得再满，首字段
    // 空照样整张卡被拒。上面那条 every-empty 守卫拦不住「首字段空、别的字段有内容」。
    // 与 AnkiConnect 后端共用同一条预检和同一组分类错误码，两个后端行为一致。
    final MineOutcome? rejected = preflightNoteFields(
      noteType,
      fields,
      fieldsForNoteType(noteType, fields),
    );
    if (rejected != null) return rejected;
    // TODO-062: append the `fushi` tag (de-duped, order preserved) to the
    // user's configured tags via the shared base helper — same behavior as the
    // AnkiConnect backend.
    final tags = buildNoteTags(
      await newNoteUserTags(settings, context),
      source: context.source,
      includeHibiki: settings.tagIncludeHibiki,
      includeCategory: settings.tagIncludeCategory,
      nestTitleUnderCategory: settings.tagNestTitleUnderCategory,
      // TODO-681 / BUG-393：调用方按「自动添加书名到标签」开关注入已清洗书名/番名标签
      // （书籍/视频同语义）；关闭或无标题时为 null，buildNoteTags 不追加。
      titleTag: context.bookTitleTag,
      // 合集/系列名标签（同上开关）：视频=播放列表系列名、书籍=所属合集名；不属合集时 null。
      collectionTag: context.collectionTag,
      nsfwCover: context.nsfwCover,
    );

    try {
      // TODO-270 B / 拍板台 pr5240a：native addNote 回 `{noteId, package}`——新建
      // note 的 id 连同**这一次**落进的那份 AnkiDroid（包名 = 收藏身份）一起带回，
      // 之后按句柄覆写 / 删除 / 打开时 native 比对包名，切换过 Anki 应用就拒绝。
      final Object? addResult = await _channel
          .invokeMethod('addNote', <String, dynamic>{
            'deck': deck.name,
            'model': noteType.name,
            'fields': fieldArray,
            'tags': tags,
          });
      // BUG-1549：实际落卡的牌组名随成功结果带回（与 AnkiConnect 后端对称）。
      return MineOutcome.success(
        note: _handleFrom(addResult),
        deckName: deck.name,
        audioWarning: audioWarning,
        noteTypeFallback: loaded.noteTypeFallbackFor(payload.overrides),
      );
    } on PlatformException catch (e, stack) {
      return MineOutcome.failure(
        'AnkiDroid: ${e.message ?? e.code}',
        errorCode: classifyPlatformError(e),
        error: e,
        stackTrace: stack,
      );
    }
  }

  /// BUG-824：把 native AnkiDroid 通道抛回的 [PlatformException] 分类成稳定错误码，
  /// 供 UI 映射本地化文案。权限未授予——native `requirePermission` 守卫返回的
  /// `PERMISSION_DENIED` 码，或极少数漏守卫时 provider 直接抛出的英文
  /// «permission not granted» 原文——统一归到 [AnkiErrorCode.permissionDenied]；
  /// 其余保持未分类（`null`，调用方退回旧的 errorDetail 文案）。
  ///
  /// BUG-2098：这里此前叫 `_classifyMineError`，**只有制卡路径**调它。于是 native
  /// 发的裸码（`PERMISSION_DENIED`）与本地化表查的带前缀码
  /// （`ANKI_PERMISSION_DENIED`）成了两个不相通的码域：fetch / 建 Lapis 路径把裸码
  /// 原样往上传，`localizeAnkiFetchError` 恒查不中，于是回退显示 provider 的英文
  /// 原文——「权限未授予」的中文文案明明早就写好了却永远用不上。现在这是**唯一**
  /// 的分类入口，凡是从这个 repository 往上冒的 [PlatformException] 都过它。
  static String? classifyPlatformError(PlatformException e) {
    switch (e.code) {
      case 'PERMISSION_DENIED':
        return AnkiErrorCode.permissionDenied;
      case 'PERMISSION_PERMANENTLY_DENIED':
        return AnkiErrorCode.permissionPermanentlyDenied;
      case 'ANKI_NOT_INSTALLED':
        return AnkiErrorCode.ankiDroidUnavailable;
      case AnkiErrorCode.collectionUnavailable:
        return AnkiErrorCode.collectionUnavailable;
      case AnkiErrorCode.noteCollectionChanged:
        return AnkiErrorCode.noteCollectionChanged;
    }
    final String msg = (e.message ?? '').toLowerCase();
    if (msg.contains('permission not granted')) {
      return AnkiErrorCode.permissionDenied;
    }
    return null;
  }

  /// native addNote 的回包 `{noteId, package}` → 句柄。native 与 Dart 同包构建，
  /// 回包形状不对是契约破了：抛出，不退回「没有句柄」掩盖。
  static AnkiNoteHandle _handleFrom(Object? value) {
    if (value is Map) {
      final Object? id = value['noteId'];
      final Object? package = value['package'];
      if (id is int && id > 0 && package is String && package.isNotEmpty) {
        return AnkiNoteHandle(collection: package, noteId: id);
      }
    }
    throw StateError('Invalid AnkiDroid addNote response: $value');
  }

  /// 按句柄的通道参数：id 连同收藏（包名）。native 与本次解析出的 AnkiDroid 比对，
  /// 不一致回 `ANKI_TARGET_CHANGED`、不碰笔记。收藏不明（旧数据）的句柄在 Dart 侧
  /// 就拒绝（[AnkiNoteCollectionMismatch]），不发给 native。
  static Map<String, Object> _noteArgs(AnkiNoteHandle note) {
    final String? package = note.collection;
    if (package == null) {
      throw AnkiNoteCollectionMismatch(handle: note, currentCollection: null);
    }
    return <String, Object>{'noteId': note.noteId, 'package': package};
  }

  /// native 查询类回包 `{package, ...}` 里的包名（这一次查询落在的那份 AnkiDroid）。
  static String _packageOf(Map<Object?, Object?> raw) {
    final Object? package = raw['package'];
    if (package is! String || package.isEmpty) {
      throw StateError('AnkiDroid response carries no package');
    }
    return package;
  }

  /// TODO-270 C2：把 [payload] + [context] 按 [settings] 的字段映射渲染成 Anki note
  /// 字段（含并发媒体写入）。制卡（[_mineEntryInner]）与更新已制卡片
  /// （[updateMinedNote]）共用这一段，避免两份漂移——与 AnkiConnect 的
  /// [AnkiConnectRepository] `_renderMinedFields` 对称。
  ///
  /// BUG-166: 封面、句子(sasayaki)音频、单词远程音频、N 条词典外字这几路媒体写入
  /// 彼此独立（每路一次 AnkiDroid `addFileToMedia` 平台通道往返 + 文件读取/SHA256），
  /// 一次性 `Future.wait` 并发，总耗时从「各路之和」降到「最慢一路」。
  Future<RenderedMinedFields> _renderMinedFields({
    required AnkiSettings settings,
    required AnkiMiningPayload payload,
    required AnkiMiningContext context,
    bool keepEmpty = false,
  }) async {
    final Future<String?> coverFuture = context.coverPath != null
        ? _addCoverImage(context.coverPath!)
        : Future<String?>.value(null);
    final Future<String?> sentenceAudioFuture =
        context.sentenceAudioPath != null && !context.synchronizedVideo
        ? _addSentenceAudio(context.sentenceAudioPath!)
        : Future<String?>.value(null);
    final Future<AudioFetchOutcome> remoteAudioFuture = payload.audio.isNotEmpty
        ? _addRemoteAudio(payload.audio)
        : Future<AudioFetchOutcome>.value(const AudioFetchOutcome.none());
    final Future<Map<String, String>> dictionaryMediaFuture =
        buildDictionaryMediaTags(payload.dictionaryMedia, _addDictionaryMedia);
    // 四路并发：Future.wait 接住每一路（不留没人接的失败），有失败就抛第一路的；都成了再逐路取值。
    await Future.wait<Object?>(<Future<Object?>>[
      coverFuture,
      sentenceAudioFuture,
      remoteAudioFuture,
      dictionaryMediaFuture,
    ]);
    final String? coverRef = await coverFuture;
    final String? sentenceAudioRef = await sentenceAudioFuture;
    final AudioFetchOutcome remoteAudio = await remoteAudioFuture;
    final String? rawAudio = remoteAudio.ref;
    final Map<String, String> dictionaryMediaTags = await dictionaryMediaFuture;

    return renderMediaPayload(
      settings: settings,
      payload: payload,
      context: context,
      coverRef: coverRef,
      sentenceAudioRef: sentenceAudioRef,
      processedAudio: rawAudio != null ? '[sound:$rawAudio]' : '',
      dictionaryMediaTags: dictionaryMediaTags,
      audioWarning: remoteAudio.failureReason,
      keepEmpty: keepEmpty,
    );
  }

  /// TODO-270 C2：更新一张**已存在**的 AnkiDroid 制卡（[note]）的字段。
  ///
  /// 复用 [_renderMinedFields]（与制卡同一字段渲染 + 媒体写入链路）从
  /// [rawPayloadJson] + [context] 生成 fields，再经平台通道 `updateNoteFields`
  /// 按 id 覆盖。与 [mineEntry] 一样保证**返回** [MineOutcome] 而非抛出（供调用方
  /// 统一 switch 处理 toast/UI）。不新增卡片、不查重（更新语义）——与 AnkiConnect
  /// 后端对称。
  ///
  /// BUG-858：覆盖=整体替换。keepEmpty 保留所有映射字段（含渲染为空的）。native
  /// `updateNoteFields` 默认只覆盖给出的字段——不发空字段则句子瞬时选区为空时旧句被
  /// 静默保留（表现为「只覆盖图片和语音」），故发送空值以真正清空。仅当所有字段皆
  /// 空白时拒绝（会清空整卡），部分有内容时照常整体替换。
  ///
  /// BUG-2606：整体替换还要覆盖到**没映射的**字段——`clearUnspecified: true` 让
  /// native 把 note 里没被点名的字段写空（native 本来就握着整条 note，按位置合并，
  /// 不必再经通道回读一次），否则 Lapis 的 `SentenceFurigana` 这类别的工具填过、
  /// 模板又优先读的字段会让卡面停在旧句子。`tags` 是新制会打的那组标签，native
  /// 与现有标签取并集——覆盖后的卡与新制的卡在字段与标签上都一样。
  ///
  /// 反馈 nWWjBp3Clo：用户给当前笔记类型选了「只覆写这些字段」时只点名选中的字段
  /// （没映射到的选中字段写空串），`clearUnspecified: false` 让 native 保留其余字段。
  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    if (!note.hasKnownCollection) {
      return BaseAnkiRepository.noteCollectionChangedOutcome(
        AnkiNoteCollectionMismatch(handle: note, currentCollection: null),
      );
    }
    try {
      // BUG-2098：native 的 requirePermission 只做「没权限就干净失败」的兜底，
      // **不再自己弹框**（那次请求无人等待，会被静默丢弃）。发起与等待的单一职责
      // 在 requestAnkidroidPermissions 上，所以每个碰 provider 的用户主动入口都得
      // 先过这道门 —— 漏掉就等于该入口再也弹不出权限框，只剩 PERMISSION_DENIED。
      await _ensurePermission();
      final AnkiMiningPayload payload;
      try {
        final json = Map<String, dynamic>.from(
          jsonDecode(rawPayloadJson) as Map,
        );
        payload = AnkiMiningPayload.fromJson(json);
      } catch (e, stack) {
        return MineOutcome.failure(
          'Invalid card data (payload parse failed): $e',
          error: e,
          stackTrace: stack,
        );
      }
      final AnkiSettings settings = (await loadSettings()).forRequest(
        payload.overrides,
      );
      final AnkiNoteType? noteType = settings.selectedNoteType;
      final String? noteTypeName =
          noteType?.name ?? settings.selectedNoteTypeName;
      // 反馈 u1ikGj0ams：这种笔记类型选了「追加语境」时不覆写，写进下一个空编号槽；
      // 「覆写哪些字段」只管覆写，此时不参与。
      final bool append = settings.appendsContextFor(noteTypeName);
      final Set<String>? onlyFields = append
          ? null
          : settings.overwriteFieldsFor(noteTypeName);
      // 拍板 lt2wobUYfE：一个字段都没勾就不渲染、不写，直接拒绝。
      final MineOutcome? noneSelected = rejectNoOverwriteFieldsSelectedOutcome(
        onlyFields,
      );
      if (noneSelected != null) return noneSelected;
      if (context.sourceLink != null ||
          settings.fieldMappings.values.any(
            (String mapping) => mapping.contains('{source-link}'),
          )) {
        // 经会抛的 [notesInfo] 读：收藏换了是 ANKI_TARGET_CHANGED（下面统一分类），
        // 不能被 [noteFields] 的 fail-soft 折成「读不到」。
        context = await contextForExistingSourceNote(
          note,
          context,
          existingFields: await notesInfo(note),
        );
      }

      final rendered = await _renderMinedFields(
        settings: settings,
        payload: payload,
        context: context,
        keepEmpty: true,
      );
      final Map<String, String> fields;
      if (append) {
        // 找空槽要看现有字段的值：这一条路径才经通道回读一次。读不到就没法知道哪个
        // 槽是空的，明确失败而不是盲写 1 号槽（那就是覆盖）。
        final Map<String, String>? existingFields = await notesInfo(note);
        if (existingFields == null) {
          return MineOutcome.failure(
            'AnkiDroid: the card to add context to could not be read '
            '(was it deleted in Anki?).',
          );
        }
        switch (planAppendContext(
          existingFields: existingFields,
          rendered: rendered.fields,
        )) {
          case final AnkiAppendContextRejected rejected:
            return rejected.toOutcome();
          case AnkiAppendContextWrite(fields: final Map<String, String> slot):
            fields = slot;
        }
      } else {
        // 整卡覆写：只发映射字段，其余由 native 的 clearUnspecified 按位置写空（它
        // 握着整条 note，不必经通道回读）。只覆写选中字段：只点名选中字段，其余保留。
        fields = onlyFields == null
            ? rendered.fields
            : BaseAnkiRepository.fieldsForOverwrite(
                existingFieldNames: noteType?.fields ?? const <String>[],
                rendered: rendered.fields,
                onlyFields: onlyFields,
              );

        // 要写的字段渲染皆空白说明会把它们（整卡覆写时 = 整卡）清空——拒绝。部分
        // 字段有内容时按覆盖语义替换（空字段随之清空，见 BUG-858）。
        final MineOutcome? empty = BaseAnkiRepository.rejectEmptyOverwrite(
          fields,
          onlyFields: onlyFields,
        );
        if (empty != null) return empty;
      }

      // BUG-2606：与 [mineEntry] 同一组标签、同一个 helper。
      final List<String> tags = buildNoteTags(
        settings.noteTags,
        source: context.source,
        includeHibiki: settings.tagIncludeHibiki,
        includeCategory: settings.tagIncludeCategory,
        nestTitleUnderCategory: settings.tagNestTitleUnderCategory,
        titleTag: context.bookTitleTag,
        collectionTag: context.collectionTag,
        nsfwCover: context.nsfwCover,
      );

      try {
        await _channel.invokeMethod('updateNoteFields', <String, dynamic>{
          ..._noteArgs(note),
          'fieldValues': fields,
          'clearUnspecified': !append && onlyFields == null,
          'tags': tags,
        });
        // TODO-779: 覆盖路径同样把音频下载失败原因带给成功 toast。
        // BUG-1549：覆写成功 toast 的牌组名与新制同源（按设置解析的目标牌组）。
        return MineOutcome.success(
          note: note,
          deckName: resolveSelectedDeck(settings)?.name,
          audioWarning: rendered.audioWarning,
        );
      } on PlatformException catch (e, stack) {
        return MineOutcome.failure(
          'AnkiDroid: ${e.message ?? e.code}',
          errorCode: classifyPlatformError(e),
          error: e,
          stackTrace: stack,
        );
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      // 带上错误码：_ensurePermission 抛的 PlatformException 正是从这里冒出去的，
      // 不分类就等于把刚收口的英文原文原样糊回 UI。
      return MineOutcome.failure(
        'AnkiDroid: unexpected error: $e',
        errorCode: e is PlatformException ? classifyPlatformError(e) : null,
        error: e,
        stackTrace: stack,
      );
    }
  }

  /// TODO-270 C2：按句柄 [note] 覆盖该 note 的给定字段（字段名 → 值，未给出的字段
  /// 保留）。直接经平台通道 `updateNoteFields` 调 AnkiDroid `AddContentApi`。
  /// 与 AnkiConnect 的 `AnkiConnectService.updateNoteFields` 对称的低层入口；高层「制卡后覆盖」
  /// 走 [updateMinedNote]（含字段渲染 + 媒体写入）。幂等。
  Future<void> updateNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields, {
    List<String> tags = const <String>[],
  }) async {
    await _channel.invokeMethod('updateNoteFields', <String, dynamic>{
      ..._noteArgs(note),
      'fieldValues': fields,
      if (tags.isNotEmpty) 'tags': tags,
    });
  }

  @override
  Future<Map<String, String>> prepareSourceNoteFields({
    required AnkiSourceNote original,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    requireLocalSourceNote(original);
    await _ensurePermission();
    final AnkiSettings settings = await loadSettings();
    final AnkiMiningPayload payload = AnkiMiningPayload.fromJson(
      Map<String, dynamic>.from(jsonDecode(rawPayloadJson) as Map),
    );
    final RenderedMinedFields rendered = await _renderMinedFields(
      settings: settings,
      payload: payload,
      context: context,
      keepEmpty: true,
    );
    if (rendered.audioWarning != null) throw StateError(rendered.audioWarning!);
    return rendered.fields;
  }

  @override
  bool get canSwapMainDefinition => true;

  /// 不另核对笔记类型：候选卡由 native 按笔记类型名反查（`findNotesByContent` 的
  /// `models`），本来就只有映射所属的那种。
  @override
  Future<Map<String, String>> renderMainDefinition(
    AnkiNoteHandle note,
    MainDefinitionRequest request,
  ) async {
    await _ensurePermission();
    final AnkiSettings settings = (await loadSettings()).forRequest(
      request.overrides,
    );
    final (:Map<String, String> mapping, :AnkiMiningPayload payload) = request
        .plan(settings.fieldMappings);
    final RenderedMinedFields rendered = await _renderMinedFields(
      settings: settings.copyWith(fieldMappings: mapping),
      payload: payload,
      context: MainDefinitionRequest.context,
      keepEmpty: true,
    );
    return rendered.fields;
  }

  @override
  bool get supportsSourceNotes => true;

  @override
  Future<List<AnkiNoteHandle>> findSourceNoteCandidates(String sourceId) async {
    await _ensurePermission();
    // The native side validates the UUID and builds the field substring query
    // itself; no free-form search string crosses the channel. The reply names
    // the installation the lookup ran in: candidates are handles of it.
    final Object? raw = await _channel.invokeMethod<Object?>(
      'findNotesBySourceId',
      <String, Object>{'sourceId': CardSourceLink.validateSourceId(sourceId)},
    );
    final Object? ids = raw is Map ? raw['noteIds'] : null;
    if (raw is! Map ||
        ids is! List ||
        ids.any((dynamic value) => value is! int || value <= 0)) {
      throw StateError('Invalid source note lookup response');
    }
    final String package = _packageOf(raw);
    return <AnkiNoteHandle>[
      for (final int id in ids.cast<int>())
        AnkiNoteHandle(collection: package, noteId: id),
    ];
  }

  @override
  Future<Map<String, String>?> sourceNoteFields(AnkiNoteHandle note) async {
    await _ensurePermission();
    return _translateTargetChanged(note, () => notesInfo(note));
  }

  @override
  Future<void> writeSourceNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields, {
    bool nsfwCover = false,
  }) async {
    await _ensurePermission();
    await _translateTargetChanged(
      note,
      () => updateNoteFields(
        note,
        fields,
        tags: <String>[if (nsfwCover) kAnkiNsfwTag],
      ),
    );
  }

  /// native 回 `ANKI_TARGET_CHANGED` 时改抛 [AnkiNoteCollectionMismatch]（运行期状态的
  /// 类型化异常），其余异常原样往上。
  Future<T> _translateTargetChanged<T>(
    AnkiNoteHandle note,
    Future<T> Function() op,
  ) async {
    try {
      return await op();
    } on PlatformException catch (e) {
      if (e.code != AnkiErrorCode.noteCollectionChanged) rethrow;
      throw AnkiNoteCollectionMismatch(
        handle: note,
        currentCollection: e.details is String ? e.details as String : null,
      );
    }
  }

  /// TODO-270 C2：读取句柄 [note] 对应 note 的现有字段（字段名 → 值），用于覆盖前
  /// 回显/合并。note 不存在时返回 `null`；收藏换了抛（native `ANKI_TARGET_CHANGED`）。
  /// 直接经平台通道 `notesInfo` 调 AnkiDroid `AddContentApi.getNote`（native 端把位置
  /// 数组按 model 字段名拍平成 name→value）。与 AnkiConnect 的
  /// `AnkiConnectService.notesInfo` 对称。
  Future<Map<String, String>?> notesInfo(AnkiNoteHandle note) async {
    final result = await _channel.invokeMethod('notesInfo', _noteArgs(note));
    if (result is! Map) return null;
    return result.map(
      (dynamic key, dynamic value) =>
          MapEntry<String, String>(key.toString(), value?.toString() ?? ''),
    );
  }

  // TODO-1007/1008：反查**所有**同词卡（第一字段=expression，可选 reading 过滤）的
  // note id + 一行预览，使 AnkiDroid 与桌面 AnkiConnect 行为一致——能发现「别处/上次
  // 会话建的卡」。经 native `findNotesByContent`（ContentProvider findDuplicateNotes →
  // NoteInfo.getId），native 已按 id 降序去重。失败 / 拿不到时静默回空（fail-soft）。
  @override
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) => _findMatchingNotes(expression, reading, null);

  /// 制卡方案按钮的「已制卡」操作单（拍板台 b1JDe8McbS）：按方案的笔记类型与第一字段值
  /// 反查（与 [isDuplicateFor] 同一判据；本后端没有卡组维度，见 [isDuplicate]）。
  @override
  Future<List<MinedNoteRef>> findMatchingNotesFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) => _findMatchingNotes(expression, reading, overrides);

  Future<List<MinedNoteRef>> _findMatchingNotes(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async {
    if (expression.isEmpty) return const <MinedNoteRef>[];
    final AnkiSettings loaded = await loadSettings();
    final AnkiSettings settings = loaded.forRequest(overrides);
    final noteType = settings.selectedNoteType;
    if (noteType == null) return const <MinedNoteRef>[];
    final readingIdx = _findReadingFieldIndex(noteType, settings.fieldMappings);
    try {
      final dynamic raw = await _channel.invokeMethod(
        'findNotesByContent',
        <String, dynamic>{
          'models': [noteType.name],
          'key': loaded.duplicateKeyFor(expression, reading, overrides),
          'reading': reading,
          'readingFieldIndices': [readingIdx],
        },
      );
      // 回包 `{package, notes: [{noteId, preview}]}`：命中全部属于这一次查询落在的
      // 那份 AnkiDroid（拍板台 pr5240a）。
      final Object? notes = raw is Map ? raw['notes'] : null;
      if (raw is! Map || notes is! List) return const <MinedNoteRef>[];
      final String package = _packageOf(raw);
      final result = <MinedNoteRef>[];
      for (final item in notes) {
        if (item is! Map) continue;
        final rawId = item['noteId'];
        final int? id = rawId is int
            ? rawId
            : int.tryParse(rawId?.toString() ?? '');
        if (id == null) continue;
        result.add(
          MinedNoteRef(
            note: AnkiNoteHandle(collection: package, noteId: id),
            preview: BaseAnkiRepository.previewFromFieldValue(
              item['preview']?.toString() ?? '',
            ),
          ),
        );
      }
      return result;
    } catch (e, stack) {
      debugPrint('AnkiRepository.findMatchingNotes: $e');
      debugPrint('$stack');
      return const <MinedNoteRef>[];
    }
  }

  // TODO-1007/1008：读取一张已存在 note 的现有字段，供 note viewer 只读展示（复用
  // 已有的 [notesInfo] 平台通道）。
  @override
  Future<Map<String, String>?> noteFields(AnkiNoteHandle note) async {
    try {
      return await notesInfo(note);
    } catch (e, stack) {
      debugPrint('AnkiRepository.noteFields: $e');
      debugPrint('$stack');
      return null;
    }
  }

  @override
  bool get canOpenMinedNote => true;

  @override
  Future<bool> deleteMinedNote(AnkiNoteHandle note) async {
    // 原生侧 `AnkiProvider.deleteNote`（CardContentProvider.delete notes/<id>）；
    // 没权限 / provider 出错经 PlatformException 照抛；切换过 Anki 应用抛
    // [AnkiNoteCollectionMismatch]（native 比对包名，不删任何笔记）。
    final Object? deleted = await _translateTargetChanged(
      note,
      () => _channel.invokeMethod<Object?>('deleteNote', _noteArgs(note)),
    );
    return deleted == true;
  }

  @override
  bool get canDeleteMinedNotes => true;

  // TODO-1007/1008：用 ACTION_VIEW intent 在 AnkiDroid 中打开该 note（native `openNote`）。
  @override
  Future<bool> openNoteInAnki(AnkiNoteHandle note) async {
    try {
      await _ensurePermission();
      final dynamic ok = await _channel.invokeMethod(
        'openNote',
        _noteArgs(note),
      );
      return ok == true;
    } catch (e, stack) {
      debugPrint('AnkiRepository.openNoteInAnki: $e');
      debugPrint('$stack');
      return false;
    }
  }

  /// [AnkiSettings.duplicateScope] 在本后端**没有对应物**，故不读：AnkiDroid 的
  /// ContentProvider `findDuplicateNotes` 是按笔记类型在**整库**查的，没有卡组维度，
  /// 等价于 [AnkiDuplicateScope.collection]。设置项的说明里已写明「仅 AnkiConnect
  /// 生效」——这里不是漏接线。
  @override
  Future<bool> isDuplicate(String expression, String reading) async =>
      (await probeDuplicate(expression, reading)) ?? false;

  /// 反馈 JAEwvc6Lmr：provider 出错（AnkiDroid 后台进程被杀后 collection 打不开、
  /// API 被关、未授权）回 `null`「没问到」，不再折成 `false`——离线缓存据此退回本地
  /// 已制卡词表，而不是把 ✓ 全部擦掉。native 的 `checkForDuplicates` 在未授权时同样
  /// 报错（`PERMISSION_DENIED`），不再回 `false` 冒充「查过了、没有」。
  @override
  Future<bool?> probeDuplicate(String expression, String reading) =>
      _probeDuplicate(expression, reading, null);

  /// 制卡方案按钮的 ✓（拍板台 b1JDe8McbS）：与一键「+」同一条判据，笔记类型与第一字段值
  /// 按这一次的方案算。
  @override
  Future<bool> isDuplicateFor(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async => (await _probeDuplicate(expression, reading, overrides)) ?? false;

  Future<bool?> _probeDuplicate(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  ) async {
    final AnkiSettings loaded = await loadSettings();
    final AnkiSettings settings = loaded.forRequest(overrides);
    final noteType = settings.selectedNoteType;
    if (noteType == null) return false;
    final readingIdx = _findReadingFieldIndex(noteType, settings.fieldMappings);
    try {
      final result = await _channel.invokeMethod('checkForDuplicates', {
        'models': [noteType.name],
        'key': loaded.duplicateKeyFor(expression, reading, overrides),
        'reading': reading,
        'readingFieldIndices': [readingIdx],
      });
      return result == true;
    } catch (e, stack) {
      debugPrint('AnkiRepository.probeDuplicate: $e\n$stack');
      return null;
    }
  }

  /// AnkiDroid 的 `findDuplicateNotes` 按笔记类型在**整库**查（没有卡组维度，见
  /// [isDuplicate] 上方说明），所以作用域是「哪一份应用的收藏 + 笔记类型」。
  ///
  /// 应用身份必须进作用域：官方 AnkiDroid、并行版、kuma3 Anki 各有各的收藏，同名笔记
  /// 类型里的词并不相同；不分开时切换「Anki 应用」后离线 ✓ 会答出另一份收藏的结果。
  /// 官方主包沿用改名前的键 `ankidroid|model:<名>`（磁盘上已有的缓存文件名由它派生，
  /// 存量持久化名冻结），其余带上包名。没有任何一份可用时没有收藏可言，回 `null`。
  @override
  Future<String?> minedCacheScope() async {
    final AnkiNoteType? noteType = (await loadSettings()).selectedNoteType;
    if (noteType == null) return null;
    final String? app;
    try {
      app = await _channel.invokeMethod<String>('activeAnkiApp');
    } on PlatformException catch (e, stack) {
      // 分不清是哪一份的收藏时不能挑一个作用域硬答（会答出别的收藏的 ✓）：回
      // 「本后端此刻不支持缓存」，查重退回只用实时结果。
      debugPrint('AnkiRepository.minedCacheScope: $e\n$stack');
      return null;
    }
    if (app == null) return null;
    if (app == kAnkiDroidMainPackage) return 'ankidroid|model:${noteType.name}';
    return 'ankidroid|$app|model:${noteType.name}';
  }

  /// native `listFirstFields`：该笔记类型下全部笔记的第一字段原文。
  @override
  Future<List<String>?> listMinedFirstFields() async {
    final AnkiNoteType? noteType = (await loadSettings()).selectedNoteType;
    if (noteType == null) return null;
    final List<Object?>? raw = await _channel.invokeListMethod<Object?>(
      'listFirstFields',
      <String, dynamic>{'model': noteType.name},
    );
    if (raw == null) {
      throw StateError('AnkiDroid listFirstFields returned no result');
    }
    return <String>[
      for (final Object? value in raw)
        if (value is String) value,
    ];
  }

  /// BUG-2380：存在性判断**只在 native 一处**（`AnkiChannelHandler.createNoteType`
  /// 按「名字 + 字段数」查），返回值 true = 这次真建了、false = 本来就有。
  ///
  /// 此前这里还有一份自己的判据（`getModelList` 里按名字精确相等），与 native 那份
  /// 不一致：两边判断分歧时，Dart 认为「不存在，去建」，native 认为「已存在，跳过」，
  /// 然后报成功——建没建成没人知道。判据只留一份，分歧就无从产生。
  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async {
    await _ensurePermission();
    final bool? created =
        await _channel.invokeMethod('createNoteType', <String, dynamic>{
              'noteTypeName': template.name,
              'noteTypeFields': template.fields,
              'cardName': template.cardName,
              'front': template.front,
              'back': template.back,
              'css': template.css,
            })
            as bool?;
    // null 只可能来自契约漂移（native 该回 bool）。当成「建了」，最坏只是 toast
    // 说成新建而非已存在；真正的成败由 native 抛 CREATE_MODEL_FAILED 表达。
    return created ?? true;
  }

  // ── note type 模板读写（Lapis 客制化/备份/自动迁移）────────────────────
  //
  // 长期以来这里默认降级（基类的 false），依据是「AnkiDroid Content Provider
  // 改不了已存在的 note type」。那个前提是错的：AnkiDroid 的
  // CardContentProvider.update() 在 `models/<mid>` 分支支持写 `Model.CSS`，
  // 在 `models/<mid>/templates/<ord>` 分支支持写 QUESTION_FORMAT /
  // ANSWER_FORMAT；被明确拒绝的只有改字段名（"Field names cannot be changed
  // via provider"），而 Lapis 样式客制化一个字段名都不改。真正的平台边界是
  // iOS 的 AnkiMobile（只有加卡的 URL scheme），那边仍然降级。

  @override
  bool get supportsNoteTypeEditing => true;

  /// 制卡前的模板探测只在**已授权**时读模板：没授权时 [readNoteTypeDefinition] 会弹
  /// 授权框，用户一拒，紧接着的加卡又弹一次。未授权 / 旧 native 没有这个查询 →
  /// 无法判定，加卡那一步照常请求授权。
  @override
  Future<bool?> rendersSynchronizedClip() async {
    final Object? granted;
    try {
      granted = await _channel.invokeMethod('hasAnkidroidPermission');
    } on MissingPluginException {
      return null;
    }
    if (granted != true) return null;
    return super.rendersSynchronizedClip();
  }

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async {
    await _ensurePermission();
    final Map? raw =
        await _channel.invokeMethod('readNoteType', <String, dynamic>{
              'noteTypeName': modelName,
            })
            as Map?;
    if (raw == null) return null;
    final List<dynamic> templates =
        (raw['templates'] as List?) ?? const <dynamic>[];
    return AnkiNoteTypeDefinition(
      name: raw['name']?.toString() ?? modelName,
      fields: ((raw['fields'] as List?) ?? const <dynamic>[])
          .map((dynamic e) => e?.toString() ?? '')
          .toList(growable: false),
      // ord 只在写回时用于定位（Java 侧按模板名反查），backend 无关的
      // AnkiCardTemplate 不带它——备份文件里存位置号毫无意义，模板被重排
      // 之后按位置写回就会把正面写进另一张卡。
      templates: templates
          .map((dynamic e) {
            final Map tmpl = e as Map;
            return AnkiCardTemplate(
              name: tmpl['name']?.toString() ?? '',
              front: tmpl['front']?.toString() ?? '',
              back: tmpl['back']?.toString() ?? '',
            );
          })
          .toList(growable: false),
      css: raw['css']?.toString() ?? '',
    );
  }

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async {
    await _ensurePermission();
    final bool? ok =
        await _channel.invokeMethod('updateNoteTypeStyling', <String, dynamic>{
              'noteTypeName': modelName,
              'css': css,
            })
            as bool?;
    return ok ?? false;
  }

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async {
    if (templates.isEmpty) return false;
    await _ensurePermission();
    final bool? ok =
        await _channel.invokeMethod(
              'updateNoteTypeTemplates',
              <String, dynamic>{
                'noteTypeName': modelName,
                'templates': templates
                    .map(
                      (AnkiCardTemplate t) => <String, String>{
                        'name': t.name,
                        'front': t.front,
                        'back': t.back,
                      },
                    )
                    .toList(growable: false),
              },
            )
            as bool?;
    return ok ?? false;
  }

  /// BUG-2380：与 [createNoteType] 同理——存在性判断只留 native 一处（那边是大小写
  /// 不敏感比较，这里此前是精确相等，两者分歧时 Dart 请求创建、native 静默跳过并报
  /// 成功）。返回值 true = 这次真建了、false = 本来就有；建失败由 native 抛
  /// `CREATE_DECK_FAILED`，不再被吞成成功。
  @override
  Future<bool> createDeck(String name) async {
    await _ensurePermission();
    final bool? created =
        await _channel.invokeMethod('createDeck', <String, dynamic>{
              'deckName': name,
            })
            as bool?;
    return created ?? true;
  }

  Future<String?> _addCoverImage(String path) async {
    final preferredName = await _preferredMediaNameForFile(
      path,
      'fushi_cover_',
    );
    if (preferredName == null) return null;
    final raw = await _addMediaFile(path, preferredName, mimeTypeForPath(path));
    // 图片 `<img>` / 视频片段 `[sound:]` 的分流与 AnkiConnect 共用一处（coverMediaRef）。
    return raw != null ? coverMediaRef(raw) : null;
  }

  Future<String?> _addSentenceAudio(String path) async {
    final preferredName = await _preferredMediaNameForFile(
      path,
      'fushi_audio_',
    );
    if (preferredName == null) return null;
    final raw = await _addMediaFile(path, preferredName, mimeTypeForPath(path));
    return raw != null ? '[sound:$raw]' : null;
  }

  Future<String?> _preferredMediaNameForFile(
    String path,
    String prefix, {
    String fallbackExtension = 'bin',
  }) async {
    final file = File(path);
    if (!file.existsSync()) return null;
    final bytes = await file.readAsBytes();
    // BUG-933：sha256 卸到后台 isolate（大媒体），避免阻塞 UI。
    return fushiAnkiMediaFilenameForBytesAsync(
      prefix: prefix,
      bytes: bytes,
      sourceName: file.path,
      fallbackExtension: fallbackExtension,
    );
  }

  /// TODO-779：返回 [AudioFetchOutcome]（ref 成功 / failureReason 可见失败 / none
  /// 无音频）而非裸 `String?`，让非 200 与异常不再静默落空，而是把原因冒泡到
  /// [MineOutcome.audioWarning] 给用户看。拒绝坏字节的 HBK-AUDIT-019 语义不变。
  Future<AudioFetchOutcome> _addRemoteAudio(String url) async {
    try {
      File? audioFile;
      switch (AnkiAudioRef.classify(url)) {
        case AnkiAudioRefKind.empty:
          return const AudioFetchOutcome.none();
        case AnkiAudioRefKind.dataUri:
          // BUG-1050：查词弹窗把本地音频库命中的单词发音编码成 `data:` URI 塞进
          // fields['audio']。解码内联字节写入缓存文件，走与远端下载相同的入库尾部
          // （下方 _addMediaFile），不再当成不存在的本地文件丢弃。
          final data = AnkiAudioRef.decodeDataUri(url);
          if (data == null) return const AudioFetchOutcome.none();
          final preferredName = await fushiAnkiMediaFilenameForBytesAsync(
            prefix: 'fushi_audio_',
            bytes: data.bytes,
            sourceName: 'word_audio.${data.extension}',
            fallbackExtension: data.extension,
          );
          audioFile = await writeAnkiMediaStagingFile(
            preferredName,
            bytes: data.bytes,
          );
        case AnkiAudioRefKind.localFile:
          // file:// URI or a bare absolute path (Unix `/…` or Windows `C:\…`).
          final file = File(AnkiAudioRef.localPath(url));
          final preferredName = await _preferredMediaNameForFile(
            file.path,
            'fushi_audio_',
            fallbackExtension: 'mp3',
          );
          if (preferredName == null) return const AudioFetchOutcome.none();
          final localRef = await _addMediaFile(
            file.path,
            preferredName,
            mimeTypeForPath(preferredName),
          );
          return localRef != null
              ? AudioFetchOutcome.stored(localRef)
              : const AudioFetchOutcome.none();
        case AnkiAudioRefKind.remoteUrl:
          // BUG-1498：任意公网 URL（Forvo / 词典音频源），必须经应用代理出口。
          final client = createAnkiRemoteMediaHttpClient();
          try {
            final request = await client.getUrl(Uri.parse(url));
            final response = await request.close();
            // A non-200 returns an HTML/JSON error body; writing it verbatim to
            // .mp3 would embed a broken "audio" file into the card
            // (HBK-AUDIT-019). TODO-779: surface the failure instead of dropping
            // it silently — the card is still created, only the audio is missing.
            if (response.statusCode != 200) {
              final reason = audioFetchHttpFailureReason(
                response.statusCode,
                url,
              );
              debugPrint('AnkiRepository._addRemoteAudio: $reason');
              return AudioFetchOutcome.failed(reason);
            }
            final bytes = await response.fold<List<int>>(
              [],
              (a, b) => a..addAll(b),
            );
            final ext = _audioExtension(response.headers.contentType, url);
            // BUG-933：远端音频 sha256 卸到后台 isolate。
            final preferredName = await fushiAnkiMediaFilenameForBytesAsync(
              prefix: 'fushi_audio_',
              bytes: bytes,
              sourceName: url,
              fallbackExtension: ext,
            );
            audioFile = await writeAnkiMediaStagingFile(
              preferredName,
              bytes: bytes,
            );
          } finally {
            client.close();
          }
      }
      // Every switch branch above either returns or assigns audioFile, so it is
      // non-null here; only existence can still fail (missing local file or a
      // download that produced no file).
      if (!audioFile.existsSync()) return const AudioFetchOutcome.none();
      final ref = await _addMediaFile(
        audioFile.path,
        audioFile.uri.pathSegments.last,
        mimeTypeForPath(audioFile.path),
      );
      return ref != null
          ? AudioFetchOutcome.stored(ref)
          : const AudioFetchOutcome.none();
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      // TODO-779: a thrown exception (DNS/connection/timeout) is also a visible
      // audio failure — the card is still created, surface the reason.
      final reason = audioFetchErrorReason(e, url);
      debugPrint('AnkiRepository._addRemoteAudio: $reason\n$stack');
      return AudioFetchOutcome.failed(reason);
    }
  }

  Future<String?> _addDictionaryMedia(DictionaryMedia media) async {
    try {
      final cacheDir = await _mediaCacheDir();
      // 命名与主 app 的 writeDictionaryMediaCache 共用同一 helper（防漂移；也修了旧
      // split('.').last 在无扩展名时把整串当扩展名的边角）。
      final filename = ankiDictionaryMediaCacheFilename(
        media.dictionary,
        media.path,
      );
      final file = File('${cacheDir.path}/$filename');
      if (!file.existsSync()) return null;
      final result = await _addMediaFile(
        file.path,
        filename,
        mimeTypeForPath(media.path),
      );
      return result != null ? ankiInlineMediaReference(result) : null;
    } catch (e, stack) {
      debugPrint('AnkiRepository._addDictionaryMedia: $e\n$stack');
      return null;
    }
  }

  Future<String?> _addMediaFile(
    String filePath,
    String preferredName,
    String mimeType,
  ) async {
    try {
      final String stagedPath = await _stageForMediaProvider(
        filePath,
        preferredName,
      );
      final result = await _channel
          .invokeMethod('addFileToMedia', <String, dynamic>{
            'filename': stagedPath,
            'preferredName': preferredName,
            'mimeType': mimeType,
          });
      return result as String?;
    } catch (e, stack) {
      debugPrint('AnkiRepository._addMediaFile $preferredName: $e\n$stack');
      return null;
    }
  }

  /// BUG-827：把要交给 AnkiDroid 的媒体文件搬进 FileProvider 覆盖得到的根，再返回其
  /// 路径。AnkiDroid 通过原生 `FileProvider.getUriForFile` 摄取媒体，而 FileProvider
  /// 只能服务 `provider_paths.xml` 声明过的根（code_cache / files / cache / external*）。
  /// 专属临时根（fushi_core `scratchRootDirectory()`，移动端就是系统临时目录）解析到 app 的 `code_cache`，所以已经写在那里的媒体
  /// （句子音频 `fushi_mine_sentence_audio_*`、词典媒体、下载音频、视频制卡封面）都能被
  /// FileProvider 服务。但**书籍封面**是直接从 EPUB 解压目录取的——解压目录 base 是
  /// `getApplicationDocumentsDirectory()` = `/data/data/<pkg>/app_flutter`（`files` 的
  /// 兄弟目录，**不在任何配置根下**）。对该路径调用 `getUriForFile` 会抛
  /// `IllegalArgumentException「Failed to find configured root」`，被 [_addMediaFile]
  /// 的 catch 吞掉 → 返回 null → `{card-image}` 恒空（仅 AnkiDroid；AnkiConnect 走 HTTP
  /// 传字节、书架直接读文件，都不经 FileProvider，故电脑/书架正常）。
  ///
  /// 根因修复：源文件若不在 `code_cache`（专属临时根）下，就先 copy 进
  /// FileProvider 覆盖的 `anki-media` 缓存目录，让**每一种**交给 AnkiDroid 的媒体都落在
  /// 声明过的根里。已在 temp 下的媒体原样返回（零行为改动、不多余复制）。
  Future<String> _stageForMediaProvider(
    String filePath,
    String preferredName,
  ) async {
    final String tempRoot = scratchRootDirectory().path;
    if (filePath == tempRoot ||
        filePath.startsWith('$tempRoot${Platform.pathSeparator}') ||
        filePath.startsWith('$tempRoot/')) {
      return filePath;
    }
    // 经暂存目录唯一写入口落位：同一次制卡里单词音频与句子音频常是同一个文件（同名并发
    // 暂存），原地 copy 会互相截断，Windows 上后到的 copy 还会撞「目标已存在」失败。
    final File staged = await writeAnkiMediaStagingFile(
      preferredName,
      copyFrom: File(filePath),
    );
    return staged.path;
  }

  Future<Directory> _mediaCacheDir() async {
    final dir = Directory(ankiDictionaryMediaCacheDirPath());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  String _audioExtension(ContentType? contentType, String url) {
    switch (contentType?.mimeType) {
      case 'audio/mpeg':
        return 'mp3';
      case 'audio/aac':
        return 'aac';
      case 'audio/mp4':
      case 'audio/x-m4a':
        return 'm4a';
      case 'audio/wav':
      case 'audio/x-wav':
        return 'wav';
      case 'audio/ogg':
      case 'audio/opus':
        return 'ogg';
      case 'audio/webm':
        return 'webm';
      case 'audio/flac':
      case 'audio/x-flac':
        return 'flac';
    }
    final path = Uri.tryParse(url)?.path ?? url;
    final lastDot = path.lastIndexOf('.');
    final lastSlash = path.lastIndexOf('/');
    if (lastDot > lastSlash && lastDot < path.length - 1) {
      return path.substring(lastDot + 1).toLowerCase();
    }
    return 'mp3';
  }

  int _findReadingFieldIndex(
    AnkiNoteType noteType,
    Map<String, String> fieldMappings,
  ) {
    for (var i = 0; i < noteType.fields.length; i++) {
      final handlebar = fieldMappings[noteType.fields[i]] ?? '';
      if (handlebar == '{reading}') return i;
    }
    return -1;
  }

  /// 更早的「只存牌组名」旧键（SharedPreferences）：设置存储里一份都没有时，用它
  /// 种一份初始设置写进 [store]。只读 SP、不改 SP。
  Future<void> _migrateFromLegacy(AnkiSettingsStore store) async {
    final prefs = await SharedPreferences.getInstance();
    final legacyDeck = prefs.getString(_legacyDeckKey);
    if (legacyDeck != null && legacyDeck != 'Default') {
      final settings = AnkiSettings(selectedDeckName: legacyDeck);
      await store.write(jsonEncode(settings.toJson()));
    }
  }
}
