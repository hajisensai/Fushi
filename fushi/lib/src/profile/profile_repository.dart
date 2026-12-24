import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show TableUpdateQuery, Value;
import 'package:flutter/foundation.dart' show debugPrint, mapEquals;
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show kDictKanjiPartSettingKeys, kanjiPartSettingsIn;
import 'package:fushi_engine/profile/profile_document.dart';
import 'package:fushi_engine/media/media_pref_keys.dart'
    show dbSourcePrefKey, kReaderSourcePersistedKey;
import 'package:fushi/src/models/preference_keys.dart'
    show
        kMiningTtsFallbackVoicePref,
        kSentenceTtsLanguageVoicesParkedPrefix,
        kSentenceTtsLanguageVoicesPref,
        kSentenceTtsVoiceParkedPrefix,
        kSentenceTtsVoicePref,
        kTtsLanguageVoicesPref,
        kTtsLanguageVoicesParkedPrefix,
        kMiningTtsFallbackVoiceProfilePrefKeyPrefix,
        kComboMigrationNoticePendingPrefKey,
        kComboMigrationReportPrefKey,
        kProfileFallbackIdPrefKey;
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/combo/combo_repository.dart';
import 'package:fushi/src/profile/combo/fushi_settings_tree.dart'
    show
        FushiComboNode,
        fushiSettingsTree,
        kComboSrsLibraryKey,
        kComboSrsLibraryOwn,
        normalizeLegacySettingKey;
import 'package:fushi/src/profile/combo/srs_library_resolver.dart';
import 'package:fushi/src/profile/language_binding.dart';
import 'package:fushi/src/profile/profile_deletion_cascade.dart'
    show ProfileHostsSharedSrsLibraryException;
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/remote_dictionary_profile_meta.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart'
    show kFushiPrefRegistry;
import 'package:fushi/src/storage/v182_local_audio_copies.dart';
import 'package:fushi/src/sync/backup_path_rebase.dart'
    show rebaseFontCatalogJson, rebaseFontListJson;
import 'package:fushi/src/sync/sync_repository.dart'
    show SyncRepository, remoteDictionaryLookupHostIdsOf;
import 'package:fushi_engine/sync/host_identity.dart' show HostIdentity;
import 'package:fushi/src/utils/adaptive/page_backdrop_style.dart'
    show kPageBackdropProfileParkedPrefKeyPrefixes;
import 'package:fushi/src/utils/misc/error_log_service.dart';

// 分享 JSON 的模型与异常已下沉引擎（服务端共用），这里转出，调用方 import 不变。
export 'package:fushi_engine/profile/profile_document.dart'
    show ProfileExport, ProfileImportException, ProfileSettingEntry;
// 服务器词典快照 key 的编解码搬到了独立文件（目录对账也要用，BUG-4693），这里转出。
export 'package:fushi/src/profile/remote_dictionary_profile_meta.dart'
    show remoteDictionaryProfileKey, remoteDictionaryHostIdOfProfileKey;

/// 导入模式：新建一个 Profile（默认，重名加后缀），或覆盖一个已有 Profile。
enum ProfileImportMode { createNew, overwrite }

/// 复习库里哪些 Profile uid 有用户数据（组合迁移 §4.2 的判据）；返回 null = 复习库此刻读不了
/// （换代中 / 打不开），复习库结论留到下次。
typedef ComboSrsUserDataProbe =
    Future<Set<String>?> Function(List<String> uids);

class ProfileRepository {
  ProfileRepository(
    this._db,
    this._ankiRepo, {
    bool Function(String name)? isDictionaryInstalled,
    ComboSrsUserDataProbe? srsUserData,
    Future<Directory> Function()? comboMigrationBackupDirectory,
    bool normalizesCombos = true,
  }) : _isDictionaryInstalled = isDictionaryInstalled,
       _srsUserData = srsUserData,
       _comboMigrationBackupDirectory = comboMigrationBackupDirectory,
       _normalizesCombos = normalizesCombos;
  final FushiDatabase _db;
  final BaseAnkiRepository _ankiRepo;

  /// 组合迁移定复习库归属用（§4.2）；null = 这个仓储实例不定（只有一份 Profile 时不需要它）。
  final ComboSrsUserDataProbe? _srsUserData;

  /// 组合迁移前把原快照整份写进这里（撤销途径）；null = 不写备份文件（测试 / 只读用途的实例）。
  final Future<Directory> Function()? _comboMigrationBackupDirectory;

  /// 这个实例能不能做组合格式的一次性改写（[normalizeCombos]）。进程角色是开库宿主的事实
  /// （库本身不再记「谁开的」）：辅助进程（Android `:popup` 查词进程、无界面复习写入宿主）
  /// 的宿主传 false，只读不改；主进程与测试按默认 true。
  final bool _normalizesCombos;

  /// 组合仓库（拍板台 design-combo-node-split 阶段 2）：默认组合 = 激活配置，live 值由
  /// [currentSettings] 现读。
  late final ComboRepository combos = ComboRepository(
    _db,
    liveSettings: currentSettings,
    activeProfileId: getActiveProfileId,
    normalizeStored: _reconcileStoredAnkiIds,
  );

  /// 库里 / 导入文件里的 Anki id 对到此刻的牌组清单（[ProfileKeys.reconcileStoredAnkiIds]）。
  Future<Map<SettingKey, String>> _reconcileStoredAnkiIds(
    Map<SettingKey, String> values,
  ) async =>
      values.keys.any((SettingKey k) => k.category == ProfileKeys.categoryAnki)
      ? ProfileKeys.reconcileStoredAnkiIds(
          values,
          await _ankiRepo.loadSettings(),
        )
      : values;

  /// 「这本词典**真的装着**吗」的唯一真值源：磁盘上有没有
  /// `dictionaryResourceDirectory/<name>/`。元数据行的存在性**不是**这个判据——
  /// BUG-1994 的旧 prune 恰恰会把已安装词典的行删掉。
  ///
  /// 可空：不注入时 [applyProfile] 一律不回插（等于「无法证明装着」）。测试与
  /// 不关心词典的调用方保持零依赖。
  final bool Function(String name)? _isDictionaryInstalled;

  Future<List<ProfileRow>> getAllProfiles() => _db.getAllProfiles();

  /// BUG-3148：`profiles` 表的任何写入（新建 / 改名 / 删除 / 导入）都会在这里冒一个
  /// 事件，不论写入方是谁。
  ///
  /// 配置列表的视图模型是常驻的（非 autoDispose），以前只在自己发起的操作之后重读；
  /// 互联「下载配置」与对端「上传配置」入站这两条写入绕过了它，列表就一直停在旧值，
  /// 杀后台重进才看得到新配置。表级变更流是 drift 自带的唯一真相，比在每个写入点
  /// 记得通知一遍可靠。
  Stream<void> watchProfilesChanged() =>
      _db.tableUpdates(TableUpdateQuery.onTable(_db.profiles)).map((_) {});

  Future<ProfileRow?> getProfileById(int id) => _db.getProfileById(id);

  /// 激活身份与整套实时设置是一个提交单元。事务内读取身份决定快照归属，
  /// 其它进程不能在检查后换掉实时设置。界面刷新在事务成功后另做。
  Future<T> inProfileTransaction<T>(Future<T> Function() action) =>
      _db.transaction<T>(action);

  Future<int> getActiveProfileId() async {
    final raw = await _db.getPref('active_profile_id');
    return raw != null ? (int.tryParse(raw) ?? -1) : -1;
  }

  Future<void> setActiveProfileId(int id) =>
      _db.setPref('active_profile_id', id.toString());

  /// 「绑定切换前」用户自己选的那份配置（见 [kProfileFallbackIdPrefKey]）。
  /// null = 当前激活配置就是用户自己选的，没有处于「绑定临时生效」状态。
  Future<int?> getFallbackProfileId() async {
    final raw = await _db.getPref(kProfileFallbackIdPrefKey);
    return raw == null ? null : int.tryParse(raw);
  }

  Future<void> setFallbackProfileId(int? id) => id == null
      ? _db.deletePref(kProfileFallbackIdPrefKey)
      : _db.setPref(kProfileFallbackIdPrefKey, id.toString());

  /// 新建一份 Profile。已迁移成组合格式的库里它是什么都没拆的普通组合（全部继承默认组合；
  /// 调用方随后的 [snapshotCurrentSettings] 会把此刻生效值与默认组合不同的叶子拆进来）。
  Future<int> createProfile(String name) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final bool comboWorld = await combos.defaultComboId() != null;
    final id = await _db.insertProfile(
      ProfilesCompanion.insert(name: name, createdAt: now, updatedAt: now),
    );
    if (comboWorld) {
      await combos.saveDocument(id, ComboDocument.empty);
    }
    return id;
  }

  Future<void> renameProfile(int id, String name) =>
      _db.updateProfileName(id, name);

  /// [id] 承载着共享复习库（删了所有没拆独立库的组合的复习就没了，见
  /// [ProfileHostsSharedSrsLibraryException]）。共享库还没定时 false（迁移待定：照旧按配置删）。
  Future<bool> hostsSharedSrsLibrary(int id) async =>
      (await loadComboSrsLibraries(_db)).hostsSharedLibrary(id);

  /// 删一份 Profile。承载共享复习库的那份不删，抛 [ProfileHostsSharedSrsLibraryException]。
  Future<void> deleteProfile(int id) =>
      inProfileTransaction(() => _deleteProfile(id));

  Future<void> _deleteProfile(int id) async {
    final count = await _db.countProfiles();
    if (count <= 1) return;
    if (await hostsSharedSrsLibrary(id)) {
      throw ProfileHostsSharedSrsLibraryException(id);
    }

    final activeId = await getActiveProfileId();
    final String? deletedUid = await _profileUidOrNull(id);
    // 删的是默认组合：先把接班的那份提升成默认、其余组合改基到它（生效值不变），再删。
    // 接班 = 激活配置（它不是被删的那份时），否则最早建的另一份。
    int? successor;
    if (id == await combos.defaultComboId()) {
      if (activeId != id && await _db.getProfileById(activeId) != null) {
        successor = activeId;
      } else {
        for (final ProfileRow p in await _db.getAllProfiles()) {
          if (p.id != id) {
            successor = p.id;
            break;
          }
        }
      }
      if (successor != null) {
        await _promoteToDefault(successor, previousDefaultId: id);
      }
    }
    await _db.deleteProfile(id);
    if (deletedUid != null) {
      await _db.deletePrefs(<String>[
        for (final String prefix in perProfileDeviceLocalPrefs.values)
          '$prefix$deletedUid',
      ]);
    }

    if (activeId == id) {
      final remaining = await _db.getAllProfiles();
      if (remaining.isNotEmpty) {
        final int next = successor ?? remaining.first.id;
        await setActiveProfileId(next);
        await applyProfile(next);
      }
    }
  }

  Future<void> _snapshotIfActive(int profileId) =>
      inProfileTransaction(() async {
        if (profileId == await getActiveProfileId()) {
          await snapshotCurrentSettings(profileId);
        }
      });

  /// 显式把实时设置存到目标（包括刚创建的副本）。按活跃身份保存时，必须在
  /// 同一事务内决定归属，不能从可能已过时的界面状态取得 id。
  Future<void> snapshotCurrentSettings(int profileId) async {
    if (profileId <= 0) return;

    await _parkPerProfileDeviceLocalPrefs(profileId);

    final Map<SettingKey, String> current = await currentSettings();
    // 服务器词典的快照键带 host 键（`<HostIdentity.key>/<真名>`，按 host 记账，批 3 B5）：
    // 读快照与写入之间配对写口若把 host 键并走（学到 hostId 等），写入会把刚并好的键换回
    // 旧键、旧键成为孤儿。这一类在写入的库事务里按目录行重读（同一个库上的事务互斥，读到
    // 的就是写入时的规范键）；组合行也在同一个事务里读，判格式与写回看到的是同一份。
    await _db.transaction<void>(() async {
      current
        ..removeWhere(
          (SettingKey k, String _) =>
              k.category == ProfileKeys.categoryRemoteDictionaryMeta,
        )
        ..addAll(await _remoteDictionaryMetaSettings());
      final Map<SettingKey, String> rows = await combos.rowsOf(profileId);
      final DecodedComboRows decoded = decodeComboRows(combos.tree, rows);
      if (ComboRepository.isSplitDocument(decoded)) {
        // 组合格式（只存被拆叶子）：活偏好 = 默认组合 + 它的拆分，写回时只记相对默认组合不同的
        // 叶子（原来拆了的保持拆分）——绝不能把差异文档覆盖成全量快照。
        final int? defaultId = await combos.defaultComboId();
        if (defaultId != null && defaultId != profileId) {
          await combos.saveDocument(
            profileId,
            rebaseComboDocument(
              tree: combos.tree,
              existing: decoded.document,
              base: await _defaultComboValues(defaultId),
              effective: current,
            ),
            role: decoded.role!,
          );
          return;
        }
      }
      // 全量快照（默认组合 / 存量快照）：组合格式元数据行（`role` / `srs_shared_uid`）原样留着。
      await _db.replaceProfileSettings(profileId, <ProfileSettingsCompanion>[
        for (final MapEntry<SettingKey, String> e in <SettingKey, String>{
          ...current,
          for (final MapEntry<SettingKey, String> r in rows.entries)
            if (r.key.category == kComboSyntheticCategory) r.key: r.value,
        }.entries)
          ProfileSettingsCompanion.insert(
            profileId: profileId,
            category: e.key.category,
            key: e.key.key,
            value: e.value,
          ),
      ]);
    });
  }

  /// 激活配置（默认组合）此刻的全量设置，即 [snapshotCurrentSettings] 写进快照的那一份；
  /// [categories] 非 null 时只读这些 category（[ComboRepository.resolve] 只关心制卡字段时用）。
  Future<Map<SettingKey, String>> currentSettings({
    Set<String>? categories,
  }) async {
    bool wants(String category) =>
        categories == null || categories.contains(category);
    final Map<SettingKey, String> out = <SettingKey, String>{};

    // Anki settings (Drift `anki_settings` row via the repository store)
    if (wants(ProfileKeys.categoryAnki)) {
      final ankiSettings = await _ankiRepo.loadSettings();
      for (final entry in ProfileKeys.ankiSettingsToMap(ankiSettings).entries) {
        out[SettingKey(ProfileKeys.categoryAnki, entry.key)] = entry.value;
      }
    }

    // ALL Drift prefs (excluding app-state keys)
    if (wants(ProfileKeys.categoryPref)) {
      for (final entry in (await _db.getAllPrefs()).entries) {
        if (ProfileKeys.isExcludedPref(entry.key)) continue;
        out[SettingKey(ProfileKeys.categoryPref, entry.key)] = entry.value;
      }
    }

    // TODO-1077: dictionary enable-list / order / source / language visibility
    // live in the standalone `dictionary_metadata` table, not in prefs, so they
    // were previously shared across all profiles. Snapshot one row per
    // dictionary (key = dictionary name) into the dedicated
    // [ProfileKeys.categoryDictionaryMeta] category so they follow the profile.
    if (wants(ProfileKeys.categoryDictionaryMeta)) {
      for (final DictionaryMetaRow row
          in await _db.getAllDictionaryMetadata()) {
        out[SettingKey(ProfileKeys.categoryDictionaryMeta, row.name)] =
            _encodeDictionaryMeta(row);
      }
    }

    // v153：服务器托管词典的顺序 / 开关同理属于配置。目录行本身（host 上有哪些）是
    // 全局事实，只快照配置拥有的两列；暂时没参与查词的 host（关掉 / 未连上）的行也
    // 快照，否则切回来时它们的设置就丢了。
    if (wants(ProfileKeys.categoryRemoteDictionaryMeta)) {
      out.addAll(await _remoteDictionaryMetaSettings());
    }
    return out;
  }

  /// 服务器词典目录行里属于配置的两列（顺序 / 开关），键 `<host 键>/<真名>`。
  Future<Map<SettingKey, String>> _remoteDictionaryMetaSettings() async =>
      <SettingKey, String>{
        for (final RemoteDictionaryMetaRow row
            in await _db.getAllRemoteDictionaryMetadata())
          SettingKey(
            ProfileKeys.categoryRemoteDictionaryMeta,
            remoteDictionaryProfileKey(row.hostId, row.name),
          ): jsonEncode(<String, Object>{
            'order': row.order,
            'hidden': row.hidden,
          }),
      };

  Future<void> applyProfile(int profileId) async {
    // A non-positive (sentinel) id has no snapshot rows, so the prune step
    // below would delete EVERY non-excluded live pref — silent settings wipe.
    // Ids are always >= 1, so guard the sentinel instead of nuking prefs.
    if (profileId <= 0) return;

    // 组合格式（只存被拆叶子）：应用的是它在默认组合之上的生效值，不是它那几行——否则下面的
    // prune 会删掉所有没拆的设置。全量快照（默认组合 / 存量快照）照旧整份应用。
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(profileId),
    );
    final _DecodedProfileSnapshot snapshot =
        ComboRepository.isSplitDocument(decoded)
        ? _decodeSettings(
            await _effectiveOverDefault(profileId, decoded.document),
          )
        : _decodeSnapshot(await _db.getProfileSettings(profileId));
    final Map<String, String> ankiMap = snapshot.ankiMap;
    final Map<String, String> prefMap = snapshot.prefMap;
    final Map<String, DictionaryMetadataCompanion> dictMetaMap =
        snapshot.dictMetaMap;
    final bool hasDictMeta = snapshot.hasDictMeta;
    final Map<String, RemoteDictionaryProfileColumns> remoteDictMetaMap =
        snapshot.remoteDictMetaMap;

    // Wrap DB writes in transaction for consistency
    await _db.transaction(() async {
      final Map<String, String> currentPrefs = await _db.getAllPrefs();
      await _db.deletePrefs(<String>[
        for (final String key in currentPrefs.keys)
          if (!ProfileKeys.isExcludedPref(key) && !prefMap.containsKey(key))
            key,
      ]);
      // BUG-1994: profile 只拥有「怎么排、开不开」，**不拥有「装了哪些」**。
      //
      // TODO-1077 原来的做法是「快照即真相」：upsert 快照里的每一行，再删掉快照
      // 没有的 live 行（照抄上面 pref 的 prune）。那等于把「这本词典启用中」编码
      // 成「元数据行存在」，可这一行同时还承载「这本词典已安装」这个**全局**事实
      // ——两个正交语义挤进同一个存在性判据。后果是在 A 里导入的词典，切到更早
      // 建的 B 时被当成「B 没启用它」而整行删掉，B 的词典库里直接消失（明镜/牛津
      // 只差一个「在 B 建立之前还是之后导入」）。开关和顺序本来就是行内的列
      // （hiddenLanguagesJson / order），行的存在性根本不该再兼任开关。
      //
      // 所以：不再 prune，只把 profile 拥有的四列写回**已存在**的行。
      //
      // 更新命中 0 行 = 快照有这个名字、库里没有这一行。这里有两种真实成因，靠
      // 「磁盘上有没有 `dictionaryResourceDirectory/<name>/`」区分——**元数据行在
      // 不在**从来就不是「装没装」的判据（那正是本 bug 的病根）：
      //   * 目录不存在 → 词典真的被删了，快照比库旧。跳过，绝不 insert（插进去
      //     就是一行没有磁盘目录的幽灵元数据）。
      //   * 目录还在   → 这一行是被旧版本的 prune 删掉的**真行**，词典还躺在磁盘
      //     上。按快照整行补回来。旧实现里这条自愈是 `upsertDictionaryMeta` 顺带
      //     给的（用户报告 T5「切回 A 牛津又出现」），一并砍掉会把「切回去就有」
      //     变成「永远没有」——升级时正停在受害 profile 的用户直接永久丢失。
      //     never break userspace：自愈保留，只是判据从「快照即真相」换成磁盘。
      // `hasDictMeta` 保留：前 TODO-1077 的旧快照没有 dictionary_meta 行，跳过整
      // 段即可，不能被误当成「没有词典」。
      if (hasDictMeta) {
        final Map<String, DictionaryMetaRow> liveDictRows =
            <String, DictionaryMetaRow>{
              for (final DictionaryMetaRow r
                  in await _db.getAllDictionaryMetadata())
                r.name: r,
            };
        for (final MapEntry<String, DictionaryMetadataCompanion> entry
            in dictMetaMap.entries) {
          final DictionaryMetadataCompanion companion = entry.value;
          final int updated = await _db.applyDictionaryMetaProfileColumns(
            name: entry.key,
            order: companion.order.value,
            hiddenLanguagesJson: companion.hiddenLanguagesJson.value,
            collapsedLanguagesJson: companion.collapsedLanguagesJson.value,
            expandedLanguagesJson: companion.expandedLanguagesJson.value,
            languageOverride: companion.languageOverride.value,
            metadataJson: _metadataWithProfileKanjiPartSettings(
              liveDictRows[entry.key]?.metadataJson,
              companion.metadataJson.value,
            ),
          );
          if (updated == 0 &&
              (_isDictionaryInstalled?.call(entry.key) ?? false)) {
            await _db.upsertDictionaryMeta(companion);
          }
        }
      }
      // v153：服务器托管词典只写回**已有**目录行的顺序 / 开关。命中 0 行 = 本机目录
      // 里没有这本（host 换了 / 配置来自别的设备 / 目录还没拉过）：跳过，绝不插行——
      // 目录只由刷新建立，快照不知道 host 上有什么。这本之后在刷新里第一次出现时，
      // 对账插行会先读激活配置的这份快照（BUG-4693，见
      // `RemoteDictionaryCatalogService.reconcileHost`），所以配置的选择不必等到下一次
      // 切换才生效；之后再应用同一配置写的是同一对值，不会互相打架。快照里没有的
      // 目录行保持 live 值（与本机词典同口径）。
      for (final RemoteDictionaryProfileColumns columns
          in remoteDictMetaMap.values) {
        await _db.setRemoteDictionaryProfileColumns(
          hostId: columns.hostId,
          name: columns.name,
          order: columns.order,
          hidden: columns.hidden,
        );
      }
      await _restorePerProfileDeviceLocalPrefs(profileId);
      await _db.setPrefs(prefMap);
      // TODO-855：换快照本身就要让 :popup 等别的进程整表重新对账。逐键写入口只按键类别
      // 抬 prefs_version（F5 第一步），换进来的快照可能一个设置键都没写（空快照、只删不写、
      // 与当前值全同），所以这里显式发一次「快照已替换」，与逐键的抬法无关。
      await _db.signalPrefsSnapshotReplaced();
      // 生产环境的 AnkiSettingsStore 使用同一 Drift 库。连同词典、偏好和
      // prefs_version 一起提交，写入失败时整笔回滚。
      if (ankiMap.isNotEmpty) {
        final current = await _ankiRepo.loadSettings();
        final updated = ProfileKeys.mapToAnkiSettings(ankiMap, current);
        await _ankiRepo.saveSettings(updated);
      }
    });
  }

  /// 复制一份 Profile。组合格式的库里副本是普通组合：源是组合 → 同样的拆分；源是默认组合 →
  /// 什么都不拆（全部继承默认，即此刻与源相同）；源是残留的存量快照 → 相对默认组合的差异。
  /// 默认组合只能有一份，副本绝不带走 `role = default`。
  Future<int> copyProfile(int sourceId, String newName) async {
    final int? defaultId = await combos.defaultComboId();
    final newId = await createProfile(newName);
    if (defaultId == null) {
      final sourceSettings = await _db.getProfileSettings(sourceId);
      final copies = sourceSettings
          .map(
            (s) => ProfileSettingsCompanion.insert(
              profileId: newId,
              category: s.category,
              key: s.key,
              value: s.value,
            ),
          )
          .toList();
      await _db.replaceProfileSettings(newId, copies);
    } else {
      final DecodedComboRows decoded = decodeComboRows(
        combos.tree,
        await combos.rowsOf(sourceId),
      );
      await combos.saveDocument(
        newId,
        ComboRepository.isSplitDocument(decoded)
            ? decoded.document
            : sourceId == defaultId
            ? ComboDocument.empty
            : diffAgainstDefaults(
                tree: combos.tree,
                defaults: await _defaultComboValues(defaultId),
                snapshot: decoded.values,
              ),
      );
    }
    // 设备本地的按配置键不在快照里，单独跟着复制：副本一开始与源配置用同一个声音。
    final String? sourceUid = await _profileUidOrNull(sourceId);
    if (sourceUid != null) {
      final String newUid = await _db.profileUidOf(newId);
      await _db.setPrefs(<String, String>{
        for (final String prefix in perProfileDeviceLocalPrefs.values)
          '$prefix$newUid': ?await _db.getPref('$prefix$sourceUid'),
      });
    }
    return newId;
  }

  /// 按配置记、但只留在本机的偏好（拍板台 olNAZUnEy6，方案 A）：live 键 → 停放键前缀（后缀 = profile uid）。
  ///
  /// live 键本身是设备本地的（[ProfileKeys.isExcludedPref]），不进快照、切配置时也不被剪掉；全部读取方只读
  /// live 键，代表**当前激活配置**的选择。各配置自己的值停放在「前缀 + uid」下：
  /// * 切走（[snapshotCurrentSettings]）时把 live 值停放到这份配置名下（没写过 = 空串，「没选过」）；
  /// * 切入（[applyProfile]）时把停放值换回 live 键；没停放过的配置（升级前建的 / 新建的）不动 live 值，
  ///   即沿用切换前的选择——现有全局值就是每个配置的初始值，不需要一次性迁移；
  /// * 非激活配置的只读视图（[loadSettingsView]：浏览器扩展 / 互联选了别的配置）取停放值。
  ///
  /// 页面背景图片同理（[kPageBackdropProfileParkedPrefKeyPrefixes]）：文件只在本机，换配置要换图。
  ///
  /// 兜底声音的值多半指向本机朗读声音预设（`tts_voice_presets` 设备本地），带到别的设备只会指向不存在的
  /// 预设，所以不走快照 / 导出 / 同步，只在本机按配置记。
  static const Map<String, String>
  perProfileDeviceLocalPrefs = <String, String>{
    kMiningTtsFallbackVoicePref: kMiningTtsFallbackVoiceProfilePrefKeyPrefix,
    kTtsLanguageVoicesPref: kTtsLanguageVoicesParkedPrefix,
    kSentenceTtsVoicePref: kSentenceTtsVoiceParkedPrefix,
    kSentenceTtsLanguageVoicesPref: kSentenceTtsLanguageVoicesParkedPrefix,
    // 页面背景图片（与取色缓存）：样式随快照走，图片文件只在本机，按配置停放。
    ...kPageBackdropProfileParkedPrefKeyPrefixes,
  };

  /// 配置的 uid；配置行已不存在时 null。
  Future<String?> _profileUidOrNull(int profileId) async {
    if (profileId <= 0) return null;
    if (await _db.getProfileById(profileId) == null) return null;
    return _db.profileUidOf(profileId);
  }

  /// 把 [perProfileDeviceLocalPrefs] 的 live 值停放到 [profileId] 名下（live 没有 = 空串）。
  ///
  /// 给了 [values]（live 键 → 原始编码值，null = 空串）时只停放这几个键、用给定的值而不是
  /// live 值：作品会话内写随作品走的停放键（[writeWorkScopedPref]）。
  Future<void> _parkPerProfileDeviceLocalPrefs(
    int profileId, {
    Map<String, String?>? values,
  }) async {
    final String? uid = await _profileUidOrNull(profileId);
    if (uid == null) return;
    final Map<String, String> changed = <String, String>{};
    for (final MapEntry<String, String> e
        in perProfileDeviceLocalPrefs.entries) {
      if (values != null && !values.containsKey(e.key)) continue;
      final String value = values != null
          ? values[e.key] ?? ''
          : await _db.getPref(e.key) ?? '';
      final String parkedKey = '${e.value}$uid';
      if (await _db.getPref(parkedKey) == value) continue;
      changed[parkedKey] = value;
    }
    await _db.setPrefs(changed);
  }

  /// 把 [profileId] 名下停放的值换回 live 键：空串 = 那份配置没选过，删掉 live 键；没停放过 = 不动。
  Future<void> _restorePerProfileDeviceLocalPrefs(int profileId) async {
    final String? uid = await _profileUidOrNull(profileId);
    if (uid == null) return;
    final List<String> cleared = <String>[];
    final Map<String, String> restored = <String, String>{};
    for (final MapEntry<String, String> e
        in perProfileDeviceLocalPrefs.entries) {
      final String? parked = await _db.getPref('${e.value}$uid');
      if (parked == null) continue;
      if (parked.isEmpty) {
        cleared.add(e.key);
      } else {
        restored[e.key] = parked;
      }
    }
    await _db.deletePrefs(cleared);
    await _db.setPrefs(restored);
  }

  /// 全部媒体类型绑定的**裸串视图**（key = [ProfileMediaKind.dbValue]；DB 列
  /// 接受任意串，历史行可能含旧值域，原样透传不丢行）。
  Future<Map<String, int>> getAllMediaTypeBindings() async {
    final rows = await _db.getAllMediaTypeProfiles();
    return {for (final r in rows) r.mediaType: r.profileId};
  }

  Future<void> setMediaTypeBinding(ProfileMediaKind mediaType, int profileId) =>
      _db.setMediaTypeProfile(mediaType.dbValue, profileId);

  Future<void> removeMediaTypeBinding(ProfileMediaKind mediaType) =>
      _db.deleteMediaTypeProfile(mediaType.dbValue);

  /// 全部语言绑定（key = **归一化后**的语言标签，如 `ja` / `zh-Hant`）。
  ///
  /// 读侧也过一次 [normalizeLanguageBinding]：存量行理论上都是写侧归一过的，
  /// 但 DB 是自由文本列，手工改库 / 旧备份导入都可能塞进未归一的键。读侧再归一
  /// 一次让它们至少能被 UI 看见并改掉，而不是变成一行永远命不中的幽灵绑定。
  /// 归一后为空的行（`und` / 垃圾串）直接丢弃——它们不对应任何可路由的语言。
  Future<Map<String, int>> getAllLanguageBindings() async {
    final rows = await _db.getAllLanguageProfiles();
    final Map<String, int> out = <String, int>{};
    for (final r in rows) {
      final String key = normalizeLanguageBinding(r.languageTag);
      if (key.isEmpty) continue;
      out[key] = r.profileId;
    }
    return out;
  }

  /// 绑定一种内容语言到某 Profile。[languageTag] 可以是任意形态的 BCP-47 串，
  /// 落库前统一归一；归一后为空（语言不可识别）时不写入。
  Future<void> setLanguageBinding(String languageTag, int profileId) async {
    final String key = normalizeLanguageBinding(languageTag);
    if (key.isEmpty) return;
    await _db.setLanguageProfile(key, profileId);
  }

  Future<void> removeLanguageBinding(String languageTag) async {
    final String key = normalizeLanguageBinding(languageTag);
    if (key.isEmpty) return;
    await _db.deleteLanguageProfile(key);
  }

  Future<int?> getBookProfileId(String bookUid) async {
    final row = await _db.getBookProfile(bookUid);
    return row?.profileId;
  }

  /// 把作品 [bookUid] 绑到 [profileId]。原来挂的是作品上直接拆出的匿名组合时，它已没人用，删掉。
  Future<void> setBookProfile(String bookUid, int profileId) async {
    final int? previous = await getBookProfileId(bookUid);
    await _db.setBookProfile(bookUid, profileId);
    if (previous != null && previous != profileId) {
      await _dropOrphanWorkLocalCombo(previous);
    }
  }

  /// 撤掉作品 [bookUid] 的绑定（跟随默认）。原来挂的匿名组合一并删掉。
  Future<void> removeBookProfile(String bookUid) async {
    final int? previous = await getBookProfileId(bookUid);
    await _db.deleteBookProfile(bookUid);
    if (previous != null) await _dropOrphanWorkLocalCombo(previous);
  }

  /// 反馈 kEFPY4cuKZ：作品会话期间对作品级键（[key]，`preferences` 表键）的写入落到
  /// [profileId] 这份组合上（[raw] 为 null = 在这一层设为「未设置」）。目标组合由会话按叶子
  /// 来源选（[WorkProfileSession.targetProfileIdFor]）。
  ///
  /// [profileId] 此刻就是激活配置（默认组合，会话期间用户手动切到了它）时写 live 偏好——
  /// 激活配置的真值在 live 表里，切走时才快照；写快照会在下次切走时被 live 值覆盖掉。否则经
  /// [ComboRepository.writeSettings] 写进它自己的行，下次打开这类作品时生效。全局偏好绝不碰。
  ///
  /// 按配置停放的设备本地键（[perProfileDeviceLocalPrefs]，作品会话接管的那些见
  /// `WorkProfileScope.workParkedDeviceLocalPrefKeys`）不进组合：非激活配置写它的停放键
  /// （[raw] 为 null = 停放空串，即「这份配置没选过」），与切配置时的停放 / 换回同一口径。
  Future<void> writeWorkScopedPref(
    int profileId,
    String key,
    String? raw,
  ) async {
    if (perProfileDeviceLocalPrefs.containsKey(key) &&
        profileId != await getActiveProfileId()) {
      await _parkPerProfileDeviceLocalPrefs(
        profileId,
        values: <String, String?>{key: raw},
      );
      return;
    }
    if (profileId == await getActiveProfileId()) {
      if (raw == null) {
        await _db.deletePref(key);
      } else {
        await _db.setPref(key, raw);
      }
      return;
    }
    await combos.writeSettings(profileId, <SettingKey, String?>{
      SettingKey(ProfileKeys.categoryPref, key): raw,
    });
  }

  /// 作品会话期间对 Anki 制卡设置的写入：[ankiMap]（[ProfileKeys.ankiSettingsToMap] 形的一部分，
  /// 配置拥有的字段）落到 [profileId] 这份组合上。与 [writeWorkScopedPref] 同一判据：
  /// [profileId] 此刻就是激活配置时叠到 live Anki 设置上。
  Future<void> writeWorkScopedAnkiSettings(
    int profileId,
    Map<String, String> ankiMap,
  ) async {
    if (profileId == await getActiveProfileId()) {
      final AnkiSettings current = await _ankiRepo.loadSettings();
      await _ankiRepo.saveSettings(
        ProfileKeys.mapToAnkiSettings(ankiMap, current),
      );
      return;
    }
    await combos.writeSettings(profileId, <SettingKey, String?>{
      for (final MapEntry<String, String> e in ankiMap.entries)
        SettingKey(ProfileKeys.categoryAnki, e.key): e.value,
    });
  }

  /// 制卡叶子的 key 只落在这两个 category（`fushi_settings_tree.dart` 的登记），现读 Anki 字段
  /// 时只解析它们，省掉词典元数据。
  static const Set<String> _miningCategories = <String>{
    ProfileKeys.categoryAnki,
    ProfileKeys.categoryPref,
  };

  /// 作品会话现读绑定层 [layers] 解析出的 Anki 字段（[ProfileKeys.ankiSettingsToMap] 形）；null =
  /// 制卡叶子全部继承默认组合，Anki 设置照旧读 live。每次现读持久层：Android 弹窗进程与主进程
  /// 各有一份会话，任一边写进组合的改动另一边下次读就看得到，读改写不会拿旧内存值覆盖对方。
  Future<Map<String, String>?> readWorkScopedAnki(
    Map<ComboScope, int> layers,
  ) async {
    final ResolvedComboStack stack = await combos.resolve(
      layers,
      categories: _miningCategories,
    );
    return workAnkiOverridesOf(stack);
  }

  /// [stack] 里制卡链要接管的 Anki 字段：任一认领 Anki 字段的叶子（[_ankiLeafIds]）来自绑定层
  /// 时，取全部解析出的 Anki 字段（继承默认的那几组就是 live 值）；全部继承默认时 null（读 live，
  /// 与旧版「绑定配置快照里没有 Anki 字段」同一处理）。
  static Map<String, String>? workAnkiOverridesOf(ResolvedComboStack stack) {
    if (!_ankiLeafIds.any((String l) => stack.sourceProfileIdOf(l) != null)) {
      return null;
    }
    return <String, String>{
      for (final MapEntry<SettingKey, String> e
          in stack.settings.values.entries)
        if (e.key.category == ProfileKeys.categoryAnki) e.key.key: e.value,
    };
  }

  /// 认领 Anki 字段的叶子（`fushi_settings_tree_test.dart` 守卫保证 Anki 快照字段只落在制卡叶子）。
  /// 从设置树的登记派生、不另列清单：树上新开一个认领 Anki 字段的叶子（如卡型）作品会话就跟着
  /// 接管，不会因为这里漏列而让那一层的拆分在制卡时静默不生效。
  static final List<String> _ankiLeafIds = <String>[
    for (final SettingsNode leaf in fushiSettingsTree.leaves)
      if (leaf.matchers.any(
        (SettingKeyMatcher m) => m.category == ProfileKeys.categoryAnki,
      ))
        leaf.id,
  ];

  /// 一部作品的绑定层：作品（`book_profiles`）/ 媒体类型（`media_type_profiles`）/ 内容语言
  /// （`language_profiles`）各自命中的 Profile。不回落到激活配置（它是最底层的默认组合，
  /// [ComboRepository.resolve] 自己会补）。
  ///
  /// [languageTag] 传原始内容语言串即可（内部归一）。**为空 / 不可识别时整层跳过**。调用方绝不
  /// 应为了「填一个值」而把全局默认内容语言喂进来：那会让所有未标注条目一起路由到同一个
  /// Profile，且用户改一次全局默认就整批跳档——那不是按语言绑定，是多了一个全局开关。
  Future<Map<ComboScope, int>> resolveBindingLayers({
    required String? bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) async {
    final Map<ComboScope, int> layers = <ComboScope, int>{};
    if (bookUid != null) {
      final int? bookProfileId = await getBookProfileId(bookUid);
      if (bookProfileId != null) layers[ComboScope.work] = bookProfileId;
    }
    if (mediaType != null) {
      final mtRow = await _db.getMediaTypeProfile(mediaType.dbValue);
      if (mtRow != null) layers[ComboScope.mediaType] = mtRow.profileId;
    }
    final String languageKey = normalizeLanguageBinding(languageTag);
    if (languageKey.isNotEmpty) {
      final langRow = await _db.getLanguageProfile(languageKey);
      if (langRow != null) layers[ComboScope.language] = langRow.profileId;
    }
    return layers;
  }

  /// 绑定层里优先级最高的那份 Profile，没有绑定时回落激活配置：**作品 > 媒体类型 > 语言 >
  /// 激活**（组合模型的生效顺序，拍板台 design-combo-node-split；旧版是语言高于媒体类型）。
  ///
  /// 只给「整份选一个配置」的调用方用（浏览器扩展按「浏览器」媒体类型绑定选配置）；作品会话
  /// 逐叶子解析全部绑定层（[resolveBindingLayers] + [ComboRepository.resolve]），不挑一份。
  Future<int> resolveProfileId({
    required String? bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) async =>
      (await resolveBoundProfileId(
        bookUid: bookUid,
        languageTag: languageTag,
        mediaType: mediaType,
      )) ??
      await getActiveProfileId();

  /// [resolveProfileId] 的绑定部分：只返回**绑定命中**的最高层 Profile，没命中返回 null
  /// （不回落到激活配置）。
  Future<int?> resolveBoundProfileId({
    required String? bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) async {
    final Map<ComboScope, int> layers = await resolveBindingLayers(
      bookUid: bookUid,
      languageTag: languageTag,
      mediaType: mediaType,
    );
    for (final ComboScope scope in ComboScope.bindingLayers) {
      final int? id = layers[scope];
      if (id != null) return id;
    }
    return null;
  }

  // ── 导出 / 导入（单 Profile JSON 序列化）────────────────────────────

  /// 判断一个 pref key 是否不属于 Profile，导出时必须剔除：凭据 / 设备本地
  /// （`PrefRedactionPolicy.isDeviceLocalOrCredential`，构造期断言保证它们都不随
  /// Profile）之外，还有同步 / 互联开关这类设备通道键（BUG-5990）。
  ///
  /// 判定与快照 / 剪枝 / 解码同源（[ProfileKeys.isExcludedPref]）：非激活 Profile 直读
  /// 已有快照，修复前存下的快照行里可能还带着后来才排除的键，apply 不会写回它们，
  /// 分享 JSON 也不该带出去。此前这里是一份独立实现，兜底被
  /// `if (!lower.startsWith('sync_')) return false;` 锁死在 `sync_` 家族，于是
  /// `media_source_secret_*`（SFTP/FTP 密码 + 私钥 PEM）、`qb_connection_config`
  /// （明文密码）与 `*_api_key` 全部漏网 —— 分享一个 Profile 就把它们一起送出去。
  static bool _isOutsideProfilePref(String key) =>
      ProfileKeys.isExcludedPref(key);

  /// 把单个 Profile 序列化成可分享的 JSON 字符串。
  ///
  /// - 激活 Profile：先 [snapshotCurrentSettings]（autosnapshot）把当前活的
  ///   偏好写进快照再读，保证导出的是最新状态。
  /// - 非激活 Profile：直读其已有快照，**不** snapshot（否则会用当前活偏好
  ///   污染那个 Profile 的快照）。
  /// - 凭据红线：导出前按 [_isOutsideProfilePref] 剔除全部凭据 / 设备本地 /
  ///   设备通道 key（白名单为主、LIKE 兜底），绝不让 base64 凭据进文件。
  /// - 字体路径（A1）：把 `font_catalog` / 旧 shadow 列表里指向本机
  ///   `custom_fonts/` 的绝对路径剥成相对（rebase 到空根），导到别的设备时
  ///   该字体文件缺失则优雅降级（条目在、文件找不到、加载器跳过），不泄漏
  ///   本机目录结构、也不会指向不存在的绝对路径。[fontsRootDirectory] 为 null
  ///   （未知字体根）时跳过剥离，原样导出。
  ///
  /// 返回带缩进的 JSON 字符串。调用方负责落盘 / 分享。
  Future<String> exportProfileToJson(
    int profileId, {
    String? fontsRootDirectory,
  }) async {
    final ProfileRow? profile = await _db.getProfileById(profileId);
    if (profile == null) {
      throw ProfileImportException('profile $profileId not found');
    }

    await _snapshotIfActive(profileId);

    // 组合格式的库：导出这份配置的**生效值全量**（组合 = 默认组合 + 它的拆分）+ 它单独设置了
    // 哪些叶子（分享 JSON v2）——别的设备导入时按自己的默认组合重新 diff，生效值全量保证不会把
    // 差异文档误当全量、把没拆的设置全剪掉。组合格式元数据与复习库归属（本机复习数据的安排）
    // 不出本机。
    final int? defaultId = await combos.defaultComboId();
    final List<String> splitNodes = defaultId == null
        ? const <String>[]
        : sharedSplitNodesOf(
            combos.tree,
            await _currentDocumentOf(profileId, defaultId: defaultId),
          );
    final List<({String category, String key, String value})> rows =
        defaultId == null
        ? <({String category, String key, String value})>[
            for (final ProfileSettingRow r in await _db.getProfileSettings(
              profileId,
            ))
              (category: r.category, key: r.key, value: r.value),
          ]
        : <({String category, String key, String value})>[
            for (final MapEntry<SettingKey, String> e
                in (await _effectiveValuesOf(profileId)).entries)
              if (e.key.category != kComboSyntheticCategory)
                (category: e.key.category, key: e.key.key, value: e.value),
          ];

    final List<ProfileSettingEntry> settings = <ProfileSettingEntry>[];
    for (final ({String category, String key, String value}) row in rows) {
      // 凭据红线：唯一前置防线，剔除全部不随 Profile 的 key（含凭据 / 设备本地）。
      if (row.category == ProfileKeys.categoryPref &&
          _isOutsideProfilePref(row.key)) {
        continue;
      }
      // 服务器词典的配置行 key 是 `<host 身份键>/<真名>`；学不到 hostId 的老 host 的身份键
      // 是服务器地址（[HostIdentity.isAddressDerivedKey]），导出会把地址带出本机——剔掉。
      // 真 hostId 不透明，照常导出。
      if (row.category == ProfileKeys.categoryRemoteDictionaryMeta) {
        final String? hostId = remoteDictionaryHostIdOfProfileKey(row.key);
        if (hostId == null || HostIdentity.isAddressDerivedKey(hostId)) {
          continue;
        }
      }
      settings.add(
        ProfileSettingEntry(
          category: row.category,
          key: row.key,
          value: _exportFontPathStrippedValue(
            category: row.category,
            key: row.key,
            value: row.value,
            fontsRootDirectory: fontsRootDirectory,
          ),
        ),
      );
    }

    return encodeProfileDocument(
      profileName: profile.name,
      schemaVersion: _db.schemaVersion,
      settings: settings,
      splitNodes: splitNodes,
    );
  }

  /// A1 字体路径剥离：把字体配置 JSON 里指向本机 `custom_fonts/` 的绝对路径
  /// 剥成相对（rebase 到空根）。非字体 key 原样返回。
  String _exportFontPathStrippedValue({
    required String category,
    required String key,
    required String value,
    required String? fontsRootDirectory,
  }) {
    if (fontsRootDirectory == null) return value;
    if (category != ProfileKeys.categoryPref) return value;
    if (key == _fontCatalogPrefKey) {
      return rebaseFontCatalogJson(value, fontsRootDirectory, '');
    }
    if (_legacyFontPrefKeys.contains(key)) {
      return rebaseFontListJson(value, fontsRootDirectory, '');
    }
    return value;
  }

  /// 字体配置的持久化 key（与 backup_service 同一组值；那边因 const 上下文
  /// 保留字面量并由 `db_source_pref_key_test` 锁一致）。这里经单一真相编码器
  /// [dbSourcePrefKey] 生成，不再硬编码 `src:reader_fushi:` 格式。
  static final String _fontCatalogPrefKey = dbSourcePrefKey(
    kReaderSourcePersistedKey,
    'font_catalog',
  );
  static final List<String> _legacyFontPrefKeys = <String>[
    dbSourcePrefKey(kReaderSourcePersistedKey, 'custom_fonts'),
    dbSourcePrefKey(kReaderSourcePersistedKey, 'app_ui_fonts'),
    dbSourcePrefKey(kReaderSourcePersistedKey, 'dict_fonts'),
    dbSourcePrefKey(kReaderSourcePersistedKey, 'video_sub_fonts'),
    dbSourcePrefKey(kReaderSourcePersistedKey, 'game_lookup_fonts'),
    dbSourcePrefKey(kReaderSourcePersistedKey, 'floating_lyric_fonts'),
    dbSourcePrefKey(kReaderSourcePersistedKey, 'srs_card_fonts'),
  ];

  /// 解析并校验一个导出 JSON 字符串。坏文件 / 魔数不符 / 版本不兼容 / 结构非法
  /// 一律抛 [ProfileImportException]（**在写 DB 之前**）。
  ProfileExport parseProfileExport(String json) => parseProfileDocument(json);

  /// 旧版（`schemaVersion` < 183，缺字段的更老文件同样）导出的 Profile 文档里，本地发音库偏好
  /// （[kLocalAudioPathPrefKeys]）记的是源设备上 v182 形态的绝对路径，复制模式的副本还在
  /// support 顶层。入站时按 v182 → v183 的同一份规则换成库内形态（[V182LocalAudioCopies]：
  /// 判根后 support 顶层的副本指库目录，别处记的同名副本按本机磁盘认）——v183 库段与宿主
  /// 步骤 `d2/layout_app` 只改了本机库，步骤完成之后进来的旧文档（Profile JSON 导入、旧版
  /// 对端经互联传来的配置）不经这里就会指到已被搬走的旧落点。
  ///
  /// 只换这几个键：别的路径类偏好照旧在套用 Profile 时经偏好写入边界判根（字体路径导出时
  /// 被剥成相对，有自己的还原，不能先当绝对路径判根）。值解不开时整份拒绝
  /// （[ProfileImportException]，写库之前）。
  ProfileExport _withV183LocalAudioPaths(ProfileExport export) {
    if (export.schemaVersion >= kBatch3SchemaVersion) return export;
    final Map<String, PathValueShape> shapes = pathPrefShapesOf(
      kFushiPrefRegistry,
    );
    if (!export.settings.any(
      (ProfileSettingEntry e) =>
          e.category == ProfileKeys.categoryPref &&
          kLocalAudioPathPrefKeys.contains(e.key) &&
          shapes.containsKey(e.key),
    )) {
      return export;
    }
    final V182LocalAudioCopies copies =
        V182LocalAudioCopies.scanRegisteredSupport();
    final List<ProfileSettingEntry> settings = <ProfileSettingEntry>[];
    for (final ProfileSettingEntry e in export.settings) {
      final PathValueShape? shape = shapes[e.key];
      if (e.category != ProfileKeys.categoryPref ||
          shape == null ||
          !kLocalAudioPathPrefKeys.contains(e.key)) {
        settings.add(e);
        continue;
      }
      try {
        settings.add(
          ProfileSettingEntry(
            category: e.category,
            key: e.key,
            value: copies.storeV182PrefValue(shape, e.value),
          ),
        );
      } on UnstorablePathValueException catch (error) {
        throw ProfileImportException('undecodable ${e.key}: $error');
      }
    }
    return ProfileExport(
      profileName: export.profileName,
      formatVersion: export.formatVersion,
      schemaVersion: export.schemaVersion,
      settings: settings,
    );
  }

  /// 从导出 JSON 导回一个 Profile。
  ///
  /// 解析 + 校验阶段任何问题都在写 DB 前抛 [ProfileImportException]（事务零
  /// 破坏）。校验通过后：
  /// - [ProfileImportMode.createNew]（默认）：新建一个 Profile，名取自文件，
  ///   重名自动加后缀。
  /// - [ProfileImportMode.overwrite]：用文件内容覆盖 [targetProfileId] 指向的
  ///   已有 Profile 的设置（[replaceProfileSettings] 已是事务）；若覆盖的是当前
  ///   激活 Profile，调用方需再 [applyProfile] 让其立即生效。
  ///
  /// 返回写入的 Profile id。
  Future<int> importProfileFromJson(
    String json, {
    ProfileImportMode mode = ProfileImportMode.createNew,
    int? targetProfileId,
  }) async {
    final ProfileExport parsed = _withV183LocalAudioPaths(
      parseProfileExport(json),
    );
    // 组合格式元数据 / 复习库归属是本机的安排，不从文件进来（本机导出也不带它们）。
    final ProfileExport export = ProfileExport(
      profileName: parsed.profileName,
      formatVersion: parsed.formatVersion,
      schemaVersion: parsed.schemaVersion,
      settings: <ProfileSettingEntry>[
        for (final ProfileSettingEntry e in parsed.settings)
          if (e.category != kComboSyntheticCategory) e,
      ],
      splitNodes: parsed.splitNodes,
    );
    final int? defaultId = await combos.defaultComboId();

    switch (mode) {
      case ProfileImportMode.createNew:
        if (defaultId == null) return importProfileDocumentAsNew(_db, export);
        // 组合格式的库：文件是生效值全量（v1 是整份快照），落成相对本机默认组合的差异（新的
        // 普通组合）；v2 里对方单独设置的叶子保持单独设置。新行与它的设置在一个事务里落库：
        // 表变更监听方（常驻的配置列表）不会看到一份还没有设置的配置。
        final ComboDocument document = comboDocumentFromShared(
          tree: combos.tree,
          localDefaults: await _defaultComboValues(defaultId),
          values: await _importedValues(export),
          splitNodes: export.splitNodes ?? const <String>[],
        );
        return _db.transaction(() async {
          final int now = DateTime.now().millisecondsSinceEpoch;
          final int id = await _db.insertProfile(
            ProfilesCompanion.insert(
              name: await uniqueProfileName(_db, export.profileName),
              createdAt: now,
              updatedAt: now,
            ),
          );
          await combos.saveDocument(id, document);
          return id;
        });
      case ProfileImportMode.overwrite:
        if (targetProfileId == null) {
          throw ProfileImportException(
            'overwrite mode requires targetProfileId',
          );
        }
        final ProfileRow? target = await _db.getProfileById(targetProfileId);
        if (target == null) {
          throw ProfileImportException(
            'overwrite target $targetProfileId not found',
          );
        }
        // 覆盖激活配置后调用方会 [applyProfile]，它会把停放值换回 live 键；导入文件不带
        // 设备本地键，所以先把激活配置当前的 live 选择停放下来，免得换回切走那一刻的旧值。
        if (targetProfileId == await getActiveProfileId()) {
          await _parkPerProfileDeviceLocalPrefs(targetProfileId);
        }
        final DecodedComboRows targetRows = decodeComboRows(
          combos.tree,
          await combos.rowsOf(targetProfileId),
        );
        if (defaultId != null &&
            ComboRepository.isSplitDocument(targetRows) &&
            defaultId != targetProfileId) {
          // 覆盖一个组合：文件内容落成相对默认组合的差异；复习库归属（本机安排）保留。
          final ComboDocument imported = comboDocumentFromShared(
            tree: combos.tree,
            localDefaults: await _defaultComboValues(defaultId),
            values: await _importedValues(export),
            splitNodes: export.splitNodes ?? const <String>[],
          );
          final Map<String, Map<SettingKey, String>>? library =
              targetRows.document.splits[FushiComboNode.srsLibrary] == null
              ? null
              : <String, Map<SettingKey, String>>{
                  FushiComboNode.srsLibrary:
                      targetRows.document.splits[FushiComboNode.srsLibrary]!,
                };
          await combos.saveDocument(
            targetProfileId,
            ComboDocument(<String, Map<SettingKey, String>>{
              ...imported.splits,
              ...?library,
            }),
            role: targetRows.role!,
          );
          return targetProfileId;
        }
        // 整份快照（默认组合 / 存量快照）：组合格式元数据行留着，默认组合不因覆盖丢掉身份。
        await _db
            .replaceProfileSettings(targetProfileId, <ProfileSettingsCompanion>[
              ...profileSettingCompanions(export.settings, targetProfileId),
              for (final MapEntry<SettingKey, String> r in (await combos.rowsOf(
                targetProfileId,
              )).entries)
                if (r.key.category == kComboSyntheticCategory)
                  ProfileSettingsCompanion.insert(
                    profileId: targetProfileId,
                    category: r.key.category,
                    key: r.key.key,
                    value: r.value,
                  ),
            ]);
        return targetProfileId;
    }
  }

  // ── TODO-1077 dictionary_metadata snapshot serialization ────────────

  /// [applyProfile] 与 [loadSettingsView] 共用的快照解码：按类别拆成 Anki / 偏好 /
  /// 词典元数据三份，旧类别（legacy dictionary / reader）并进偏好。
  _DecodedProfileSnapshot _decodeSnapshot(List<ProfileSettingRow> rows) =>
      _decodeSettings(<SettingKey, String>{
        for (final ProfileSettingRow row in rows)
          SettingKey(row.category, row.key): row.value,
      });

  /// [_decodeSnapshot] 的本体，输入是 (category, key) → value（组合解析结果同形）。
  _DecodedProfileSnapshot _decodeSettings(Map<SettingKey, String> settings) {
    final ankiMap = <String, String>{};
    final prefMap = <String, String>{};
    // TODO-1077: snapshot rows for the dictionary_metadata table. `hasDictMeta`
    // distinguishes "profile has no dictionary_meta snapshot at all" (old
    // snapshot, pre-TODO-1077) from "profile intentionally has zero
    // dictionaries". Only the latter may prune the live table; the former MUST
    // be left untouched so a switch never wipes the shared dictionary config.
    final Map<String, DictionaryMetadataCompanion> dictMetaMap =
        <String, DictionaryMetadataCompanion>{};
    bool hasDictMeta = false;
    final Map<String, RemoteDictionaryProfileColumns> remoteDictMetaMap =
        <String, RemoteDictionaryProfileColumns>{};
    for (final MapEntry<SettingKey, String> entry in settings.entries) {
      final ({String category, String key, String value}) row = (
        category: entry.key.category,
        key: entry.key.key,
        value: entry.value,
      );
      switch (row.category) {
        case ProfileKeys.categoryAnki:
          ankiMap[row.key] = row.value;
        case ProfileKeys.categoryPref:
          prefMap[row.key] = row.value;
        case ProfileKeys.categoryDictionaryMeta:
          hasDictMeta = true;
          final DictionaryMetadataCompanion? companion = _decodeDictionaryMeta(
            row.key,
            row.value,
          );
          // Defensive: a single corrupt row degrades gracefully (skipped)
          // instead of aborting the whole profile-apply (mirrors the Anki
          // fieldMappings try/catch, HBK-AUDIT-043).
          if (companion != null) dictMetaMap[row.key] = companion;
        case ProfileKeys.categoryRemoteDictionaryMeta:
          // 坏行跳过（同上），不中断整次应用。
          final RemoteDictionaryProfileColumns? columns =
              decodeRemoteDictionaryProfileColumns(row.key, row.value);
          if (columns != null) remoteDictMetaMap[row.key] = columns;
        // Legacy categories from old snapshots
        case ProfileKeys.categoryDictionary:
          prefMap[row.key] = row.value;
        case ProfileKeys.categoryReader:
          // 旧快照里 reader 偏好按 MediaSource 命名空间还原；用单一真相编码器
          // 而非硬编码 `src:reader_fushi:` 猜下层私有 key 格式（[dbSourcePrefKey]）。
          prefMap[dbSourcePrefKey(kReaderSourcePersistedKey, row.key)] =
              row.value;
        default:
          break;
      }
    }

    // BUG-1019: old snapshots (taken before a key entered the exclusion list,
    // e.g. override_title://*; the v182 audiobook_* rows were deleted by the v183
    // `i2/state` segment) may still carry excluded keys. Apply must neither
    // restore those stale values (a months-old value overwriting the live one)
    // nor delete the live rows (the prune loop below already skips excluded
    // keys) — so drop them from the restore map here. Same single source of
    // truth as snapshot/prune: [ProfileKeys.isExcludedPref].
    prefMap.removeWhere(
      (String key, String _) => ProfileKeys.isExcludedPref(key),
    );
    return (
      ankiMap: ankiMap,
      prefMap: prefMap,
      dictMetaMap: dictMetaMap,
      hasDictMeta: hasDictMeta,
      remoteDictMetaMap: remoteDictMetaMap,
    );
  }

  /// [loadSettingsView] 从 live `preferences` 表直接取值（而不是从配置快照取）的键：不随配置走的
  /// 设备本地 / 凭据 / 状态键（[ProfileKeys.isExcludedPref]，含 Anki 设置整份 JSON）。其余键的值
  /// 只来自配置快照——App 激活配置改它们不影响别的配置的视图（视图缓存据此判断要不要重建）。
  static bool settingsViewReadsLivePref(String key) =>
      ProfileKeys.isExcludedPref(key);

  /// 反馈 biLEesNqWb：**只读**解析 [profileId] 的快照，得到「现在切到它会生效的整份
  /// 设置」（[ProfileSettingsView]），不写任何表、不动激活配置。配置不存在返回 null。
  ///
  /// 合成规则逐条对齐 [applyProfile]（两者共用 [_decodeSnapshot]）：
  /// * 偏好：live 里设备本地键（[ProfileKeys.isExcludedPref]）保留，其余键只取快照——
  ///   [applyProfile] 正是「删掉快照里没有的非排除键、写入快照键」；
  /// * 词典：live 行为底，快照里有同名行时换上配置拥有的列（顺序 / 隐藏 / 折叠 / 展开 /
  ///   语言覆盖 / 混合词典汉字部分开关）；没有 dictionary_meta 快照的老配置保持 live。
  ///   [applyProfile] 对「快照有、库里没有但磁盘还在」的行会自愈回插，视图不做——
  ///   App 自己的词典列表里也没有那一行，引擎加载的词典集合与之一致；
  /// * Anki：快照有 Anki 字段时 [ProfileKeys.mapToAnkiSettings] 叠在 live 设置上。
  ///
  /// 调用方若发现 [profileId] 就是激活配置，应直接用 live 状态：激活配置的快照只在
  /// 切走时才刷新，比 live 旧。
  Future<ProfileSettingsView?> loadSettingsView(int profileId) async {
    if (profileId <= 0) return null;
    final ProfileRow? profile = await _db.getProfileById(profileId);
    if (profile == null) return null;
    // 组合格式（只存被拆叶子）的 Profile：视图 = 它在默认组合之上的生效值。存量整份快照照旧
    // 直接用快照（与解析结果逐键一致，见 [ComboRepository] 的库文档）。
    if (await combos.isComboFormat(profileId)) {
      final ResolvedComboStack stack = await combos.resolve(<ComboScope, int>{
        ComboScope.mediaType: profileId,
      });
      return _viewFromSettings(
        profile: profile,
        snapshot: _decodeSettings(stack.settings.values),
        ankiSnapshot: workAnkiOverridesOf(stack) ?? const <String, String>{},
      );
    }
    final _DecodedProfileSnapshot snapshot = _decodeSnapshot(
      await _db.getProfileSettings(profileId),
    );
    return _viewFromSettings(
      profile: profile,
      snapshot: snapshot,
      ankiSnapshot: snapshot.ankiMap,
    );
  }

  /// 作品会话的分层视图：按绑定层 [layers] 逐叶子解析（作品 → 媒体类型 → 语言 → 默认），
  /// 用与 [loadSettingsView] 同一套合成规则做成只读视图。没有不同于默认组合（激活配置）的
  /// 绑定层时返回 null——作品没有自己的设置，读写都直达全局。
  ///
  /// 视图的 `profileId` / 名字取优先级最高的那层（诊断与查词缓存命名空间用；缓存键还带词典
  /// 过滤指纹，层组合不同、词典结果不同时不会撞）。按配置停放的设备本地键同样取那一层。
  Future<WorkComboView?> loadWorkComboView(Map<ComboScope, int> layers) async {
    final ResolvedComboStack stack = await combos.resolve(layers);
    final int? topId = stack.topProfileId;
    if (topId == null) return null;
    final ProfileRow? top = await _db.getProfileById(topId);
    if (top == null) return null;
    final Map<String, String>? anki = workAnkiOverridesOf(stack);
    final ProfileSettingsView view = await _viewFromSettings(
      profile: top,
      snapshot: _decodeSettings(stack.settings.values),
      ankiSnapshot: anki ?? const <String, String>{},
    );
    return WorkComboView(stack: stack, view: view);
  }

  /// [profile] 的只读视图：设置值来自 [snapshot]（存量快照或组合解析结果），合成规则见
  /// [loadSettingsView]。[ankiSnapshot] 是视图声明「自己拥有」的 Anki 字段（作品会话据此决定
  /// 接不接管 Anki 设置）。
  Future<ProfileSettingsView> _viewFromSettings({
    required ProfileRow profile,
    required _DecodedProfileSnapshot snapshot,
    required Map<String, String> ankiSnapshot,
  }) async {
    final Map<String, String> prefs = <String, String>{
      for (final MapEntry<String, String> e
          in (await _db.getAllPrefs()).entries)
        if (settingsViewReadsLivePref(e.key)) e.key: e.value,
      ...snapshot.prefMap,
    };
    // 按配置记的设备本地键：视图要的是这份配置自己的值（停放值），不是激活配置的 live 值；
    // 没停放过的配置切过去会沿用 live 值（[applyProfile]），视图同口径保留 live。
    final String uid = await _db.profileUidOf(profile.id);
    for (final MapEntry<String, String> e
        in perProfileDeviceLocalPrefs.entries) {
      final String? parked = prefs['${e.value}$uid'];
      if (parked == null) continue;
      if (parked.isEmpty) {
        prefs.remove(e.key);
      } else {
        prefs[e.key] = parked;
      }
    }

    final List<DictionaryMetaRow> liveRows = await _db
        .getAllDictionaryMetadata();
    final List<DictionaryMetaRow> rows = !snapshot.hasDictMeta
        ? liveRows
        : <DictionaryMetaRow>[
            for (final DictionaryMetaRow live in liveRows)
              _withProfileDictionaryColumns(
                live,
                snapshot.dictMetaMap[live.name],
              ),
          ];
    // 服务器托管词典：live 目录行换上快照里的顺序 / 开关（与 [applyProfile] 同一组列），
    // 只留此刻参与查词的 host（与 DictionaryRepository 同一判据）。
    final List<RemoteDictionaryMetaRow> remoteRows = <RemoteDictionaryMetaRow>[
      for (final RemoteDictionaryMetaRow live
          in await _db.getAllRemoteDictionaryMetadata())
        _withProfileRemoteDictionaryColumns(
          live,
          snapshot.remoteDictMetaMap[remoteDictionaryProfileKey(
            live.hostId,
            live.name,
          )],
        ),
    ];
    final Set<String> lookupHosts = remoteDictionaryLookupHostIdsOf(
      await SyncRepository(_db).getHostIdentityBook(),
    );

    final AnkiSettings liveAnki = await _ankiRepo.loadSettings();
    final AnkiSettings anki = snapshot.ankiMap.isEmpty
        ? liveAnki
        : ProfileKeys.mapToAnkiSettings(snapshot.ankiMap, liveAnki);

    return ProfileSettingsView(
      profileId: profile.id,
      profileName: profile.name,
      prefsMap: prefs,
      prefs: PreferencesRepository.readOnlySnapshot(_db, prefs),
      ankiSettings: anki,
      dictionaries: DictionaryRepository.dictionariesFromRows(rows),
      remoteDictionaries: DictionaryRepository.remoteDictionariesFromRows(
        remoteRows,
        lookupHosts,
      ),
      ankiSnapshot: ankiSnapshot,
    );
  }

  /// [live] 目录行换上快照里配置拥有的顺序 / 开关；快照没有这一行时原样返回。
  static RemoteDictionaryMetaRow _withProfileRemoteDictionaryColumns(
    RemoteDictionaryMetaRow live,
    RemoteDictionaryProfileColumns? columns,
  ) => columns == null
      ? live
      : live.copyWith(order: columns.order, hidden: columns.hidden);

  /// [live] 行换上快照 [companion] 里配置拥有的列（与 [applyProfile] 的
  /// `applyDictionaryMetaProfileColumns` 同一组列）；没有快照行时原样返回。
  static DictionaryMetaRow _withProfileDictionaryColumns(
    DictionaryMetaRow live,
    DictionaryMetadataCompanion? companion,
  ) {
    if (companion == null) return live;
    return live.copyWith(
      order: companion.order.value,
      hiddenLanguagesJson: companion.hiddenLanguagesJson.value,
      collapsedLanguagesJson: companion.collapsedLanguagesJson.value,
      expandedLanguagesJson: companion.expandedLanguagesJson.value,
      languageOverride: Value<String?>(companion.languageOverride.value),
      metadataJson:
          _metadataWithProfileKanjiPartSettings(
            live.metadataJson,
            companion.metadataJson.value,
          ) ??
          live.metadataJson,
    );
  }

  /// Serialize one `dictionary_metadata` row into the JSON value stored in a
  /// profile_settings row (key = dictionary name). Carries every profile-owned
  /// column: order, formatKey (source), type, and the language-visibility /
  /// metadata JSON blobs (kept as raw strings — they are already JSON).
  String _encodeDictionaryMeta(DictionaryMetaRow row) {
    return jsonEncode(<String, dynamic>{
      'order': row.order,
      'formatKey': row.formatKey,
      'type': row.type,
      'metadataJson': row.metadataJson,
      'hiddenLanguagesJson': row.hiddenLanguagesJson,
      'collapsedLanguagesJson': row.collapsedLanguagesJson,
      'expandedLanguagesJson': row.expandedLanguagesJson,
      'languageOverride': row.languageOverride,
    });
  }

  /// live 行的 metadataJson 换上快照里混合词典汉字部分的开关 / 位置
  /// （[kDictKanjiPartSettingKeys]）后的 JSON；无需改写时回 null（= 不写该列）。
  ///
  /// metadataJson 其余键是安装事实（重导 / 在线更新整份重建），profile 不回写；
  /// 但这两项是与 hiddenLanguages / order 同级的用户设置——不跟 profile 的话，
  /// 在一个 profile 里关掉混合词典的汉字卡，所有 profile 都一起关了，而它的术语
  /// 部分却按 profile 各自开关。快照里没有这两个键 = 该 profile 用默认值。
  static String? _metadataWithProfileKanjiPartSettings(
    String? liveMetadataJson,
    String snapshotMetadataJson,
  ) {
    if (liveMetadataJson == null) return null;
    final Object? live;
    final Object? snapshot;
    try {
      live = jsonDecode(liveMetadataJson);
      snapshot = jsonDecode(snapshotMetadataJson);
    } on FormatException {
      // 损坏的 JSON 不在这里修：live 行由词典仓库读取时处理，这里只是不碰它。
      return null;
    }
    if (live is! Map || snapshot is! Map) return null;
    final Map<dynamic, dynamic> liveMap = live;
    final Map<String, String> wanted = kanjiPartSettingsIn(<String, String>{
      for (final MapEntry<dynamic, dynamic> e in snapshot.entries)
        if (e.key is String && e.value is String)
          e.key as String: e.value as String,
    });
    final bool unchanged = kDictKanjiPartSettingKeys.every(
      (String key) => liveMap[key] == wanted[key],
    );
    if (unchanged) return null;
    return jsonEncode(<String, dynamic>{
      for (final MapEntry<dynamic, dynamic> e in liveMap.entries)
        if (!kDictKanjiPartSettingKeys.contains(e.key)) '${e.key}': e.value,
      ...wanted,
    });
  }

  /// Decode a snapshot dictionary-meta value back into an upsert companion.
  /// Returns null (skip the row) on any malformed data — a single bad row must
  /// not abort the whole profile-apply (mirrors [ProfileKeys] Anki parsing,
  /// HBK-AUDIT-043). [name] is the profile_settings key (dictionary name / PK).
  DictionaryMetadataCompanion? _decodeDictionaryMeta(
    String name,
    String value,
  ) {
    try {
      final dynamic decoded = jsonDecode(value);
      if (decoded is! Map) return null;
      final Object? rawOrder = decoded['order'];
      final int order = rawOrder is int
          ? rawOrder
          : int.tryParse('$rawOrder') ?? 0;
      String asString(Object? v, String fallback) => v is String ? v : fallback;
      return DictionaryMetadataCompanion(
        name: Value(name),
        formatKey: Value(asString(decoded['formatKey'], '')),
        order: Value(order),
        type: Value(asString(decoded['type'], 'term')),
        metadataJson: Value(asString(decoded['metadataJson'], '{}')),
        hiddenLanguagesJson: Value(
          asString(decoded['hiddenLanguagesJson'], '[]'),
        ),
        collapsedLanguagesJson: Value(
          asString(decoded['collapsedLanguagesJson'], '[]'),
        ),
        // 旧快照没有这个键 → '[]' = 全部「继承」= 与 BUG-2158 之前的行为一致。
        expandedLanguagesJson: Value(
          asString(decoded['expandedLanguagesJson'], '[]'),
        ),
        // null（未指定）是合法值，不能像上面几个那样塞空串默认值——空串会让
        // effectiveSourceLanguage 的「非空即用户指定」判据失真。
        languageOverride: Value(
          decoded['languageOverride'] is String
              ? decoded['languageOverride'] as String
              : null,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  /// 同一个库上在跑的 [ensureDefaultProfile]（按库对象分组：仓储有多个实例共用
  /// 一个库）。它是「先查有没有、没有就建 Default」：两路并发（视图模型首次加载 +
  /// 控制通道 / AI 的 reload）会都看见空表、都去建，第二路撞 `profiles.name` 唯一
  /// 约束（BUG-3784）。并发调用合并到同一次。
  static final Expando<Future<void>> _ensuringDefault = Expando<Future<void>>(
    'ensureDefaultProfile',
  );

  Future<void> ensureDefaultProfile() {
    final Future<void>? running = _ensuringDefault[_db];
    if (running != null) return running;
    final Future<void> ensuring = _ensureDefaultProfile().whenComplete(
      () => _ensuringDefault[_db] = null,
    );
    _ensuringDefault[_db] = ensuring;
    return ensuring;
  }

  Future<void> _ensureDefaultProfile() async {
    await inProfileTransaction(() async {
      final existing = await _db.getAllProfiles();
      if (existing.isEmpty) {
        final id = await createProfile('Default');
        await setActiveProfileId(id);
        await snapshotCurrentSettings(id);
      } else {
        final activeId = await getActiveProfileId();
        final valid = existing.any((p) => p.id == activeId);
        if (!valid) {
          await setActiveProfileId(existing.first.id);
          await applyProfile(existing.first.id);
        }
      }
    });
    // 组合归一失败（迁移备份写不了、落库出错……）时库原样（备份先于改写、改写在一个事务里），
    // 存量整份快照的读写路径照常可用：记进错误日志、下次启动再试，不让一次可选的格式升级把
    // 启动（`AppModel` 初始化等这一步）卡成每次都失败。
    try {
      await normalizeCombos();
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ProfileRepository.normalizeCombos',
        e,
        stack,
      );
    }
  }

  // ── 组合编辑（拍板台 design-combo-node-split 阶段 6）────────────────

  /// 配置列表里列出的 Profile：不含作品上直接拆出的匿名组合（`role = work_local`，只挂在那部
  /// 作品上，在作品的「作品配置」里管理）。
  Future<List<ProfileRow>> getListedProfiles() => listedComboProfiles(_db);

  /// 组合 [profileId] 此刻的差异文档。激活配置按活偏好改基（活偏好里的改动在切走前还没写回
  /// 它的行，[snapshotCurrentSettings] 写回时也是这个结果）；默认组合为空文档。
  Future<ComboDocument> _currentDocumentOf(
    int profileId, {
    required int defaultId,
  }) async {
    if (profileId == defaultId) return ComboDocument.empty;
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(profileId),
    );
    final Map<SettingKey, String> base = await _defaultComboValues(defaultId);
    if (!ComboRepository.isSplitDocument(decoded)) {
      // 存量整份快照（组合格式的库里只在归一之前短暂存在）：读时 diff。
      return diffAgainstDefaults(
        tree: combos.tree,
        defaults: base,
        snapshot: decoded.values,
      );
    }
    if (profileId != await getActiveProfileId()) return decoded.document;
    return rebaseComboDocument(
      tree: combos.tree,
      existing: decoded.document,
      base: base,
      effective: await currentSettings(),
    );
  }

  /// 组合编辑页的数据：[profileId] 的拆分状态与它在默认组合之上的生效值。库还不是组合格式
  /// （迁移前）或 Profile 不存在时 null。
  Future<ComboEditorData?> loadComboEditor(int profileId) async {
    final ProfileRow? profile = await _db.getProfileById(profileId);
    final int? defaultId = await combos.defaultComboId();
    if (profile == null || defaultId == null) return null;
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(profileId),
    );
    final ComboRole role = profileId == defaultId
        ? ComboRole.defaults
        : decoded.role ?? ComboRole.named;
    final ComboScope scope = comboEditScopeOf(role);
    final ComboDocument document = await _currentDocumentOf(
      profileId,
      defaultId: defaultId,
    );
    final ResolvedSettings effective = resolveCombos(
      tree: combos.tree,
      defaults: await _defaultComboValues(defaultId),
      layers: <ComboLayer>[
        if (role != ComboRole.defaults)
          ComboLayer(
            scope: scope,
            comboRef: await _db.profileUidOf(profileId),
            document: document,
          ),
      ],
    );
    final ProfileRow? defaultRow = await _db.getProfileById(defaultId);
    return ComboEditorData(
      profile: profile,
      role: role,
      scope: scope,
      document: document,
      effective: effective,
      active: profileId == await getActiveProfileId(),
      defaultName: defaultRow?.name ?? '',
    );
  }

  /// 组合按哪一层判「这个叶子能不能单独设置」：作品上直接拆出的匿名组合只挂在作品上；普通组合
  /// 可以绑在任何一层，按「所有叶子都能拆」的那层（与应用 / 导出整份配置同一口径），挂到作品
  /// 上时越层的拆分由解析器忽略并在作品的生效值表里列出。
  static ComboScope comboEditScopeOf(ComboRole role) =>
      role == ComboRole.workLocal ? ComboScope.work : ComboScope.mediaType;

  /// 编辑页「单独设置」：把节点 [nodeId]（叶子或子组）在组合 [profileId] 上拆出来，复制此刻的
  /// 生效值（之后改值就只改这一份）。子组 = 其下能在这一层拆的叶子全拆。复习库归属不走这里
  /// （[splitComboSrsLibrary] / 合并进共享库）。
  ///
  /// [profileId] 是激活配置时先把活偏好写回它（拆分以此刻的生效值为准），值不变，不用重新应用。
  Future<void> splitComboNode(int profileId, String nodeId) async {
    final ({ComboDocument document, ComboRole role, int defaultId}) target =
        await _editableCombo(profileId);
    final ComboScope scope = comboEditScopeOf(target.role);
    final ResolvedSettings effective = resolveCombos(
      tree: combos.tree,
      defaults: await _defaultComboValues(target.defaultId),
      layers: <ComboLayer>[
        ComboLayer(
          scope: scope,
          comboRef: await _db.profileUidOf(profileId),
          document: target.document,
        ),
      ],
    );
    ComboDocument next = target.document;
    for (final SettingsNode leaf in _editableLeavesUnder(nodeId, scope)) {
      next = splitNode(
        tree: combos.tree,
        document: next,
        nodeId: leaf.id,
        scope: scope,
        effective: effective,
      );
    }
    if (next.splits.length == target.document.splits.length) return;
    await combos.saveDocument(profileId, next, role: target.role);
  }

  /// 编辑页「恢复继承」：撤掉节点 [nodeId]（叶子或子组）在组合 [profileId] 上的拆分。复习库归属
  /// 不走这里（独立库要经「合并进共享库」才能回到共享）。返回 true = [profileId] 是激活配置且
  /// 真的撤了拆分，调用方要 [applyProfile] 让活偏好换成继承来的值。
  Future<bool> restoreComboNode(int profileId, String nodeId) async {
    final ({ComboDocument document, ComboRole role, int defaultId}) target =
        await _editableCombo(profileId);
    final ComboDocument next = _withoutLeavesUnder(target.document, nodeId);
    if (next.splits.length == target.document.splits.length) return false;
    await combos.saveDocument(profileId, next, role: target.role);
    return profileId == await getActiveProfileId();
  }

  /// [document] 撤掉 [nodeId] 下可比较叶子的拆分（复习库归属保留）。
  ComboDocument _withoutLeavesUnder(ComboDocument document, String nodeId) {
    final Set<String> drop = <String>{
      for (final SettingsNode leaf in combos.tree.leavesUnder(nodeId))
        if (leaf.diffable) leaf.id,
    };
    return ComboDocument(<String, Map<SettingKey, String>>{
      for (final MapEntry<String, Map<SettingKey, String>> e
          in document.splits.entries)
        if (!drop.contains(e.key)) e.key: e.value,
    });
  }

  /// 编辑页「拆成独立复习库」：组合 [profileId] 之后制卡 / 导入 / 复习落它自己的集合（uid =
  /// 它的 `profiles.uid`），沿用实体归属闸。默认组合承载共享库，不能拆。
  Future<void> splitComboSrsLibrary(int profileId) async {
    final ({ComboDocument document, ComboRole role, int defaultId}) target =
        await _editableCombo(profileId);
    await combos.saveDocument(
      profileId,
      ComboDocument(<String, Map<SettingKey, String>>{
        ...target.document.splits,
        FushiComboNode.srsLibrary: <SettingKey, String>{
          const SettingKey(kComboSyntheticCategory, kComboSrsLibraryKey):
              kComboSrsLibraryOwn,
        },
      }),
      role: target.role,
    );
  }

  /// 编辑口共用：[profileId] 必须是组合格式库里的非默认组合；激活配置先把活偏好写回它。
  Future<({ComboDocument document, ComboRole role, int defaultId})>
  _editableCombo(int profileId) async {
    final int? defaultId = await combos.defaultComboId();
    if (defaultId == null || defaultId == profileId) {
      throw StateError('profile $profileId is not an editable combo');
    }
    await _snapshotIfActive(profileId);
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(profileId),
    );
    if (!ComboRepository.isSplitDocument(decoded)) {
      throw StateError('profile $profileId is not in combo format');
    }
    return (
      document: decoded.document,
      role: decoded.role!,
      defaultId: defaultId,
    );
  }

  /// 节点 [nodeId] 下编辑页能拆的叶子：在 [scope] 层可拆、且是可比较的设置（合成的复习库归属
  /// 有自己的入口）。
  List<SettingsNode> _editableLeavesUnder(String nodeId, ComboScope scope) =>
      <SettingsNode>[
        for (final SettingsNode leaf in combos.tree.leavesUnder(nodeId))
          if (leaf.diffable && leaf.splittableAt.contains(scope)) leaf,
      ];

  /// 作品「作品配置」里的生效值表：作品 [bookUid]（媒体类型 [mediaType]、内容语言
  /// [languageTag]）逐叶子的生效值与来源层 / 来源组合，外加作品层挂的是哪份组合。
  Future<WorkComboTable> loadWorkComboTable({
    required String bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) async {
    final Map<ComboScope, int> layers = await resolveBindingLayers(
      bookUid: bookUid,
      languageTag: languageTag,
      mediaType: mediaType,
    );
    final ResolvedComboStack stack = await combos.resolve(layers);
    final int? defaultId = await combos.defaultComboId();
    final int? workId = layers[ComboScope.work];
    ComboRole? workRole;
    if (workId != null) {
      workRole = workId == defaultId
          ? ComboRole.defaults
          : decodeComboRows(combos.tree, await combos.rowsOf(workId)).role;
    }
    return WorkComboTable(
      stack: stack,
      profiles: <int, ProfileRow>{
        for (final ProfileRow p in await _db.getAllProfiles()) p.id: p,
      },
      workProfileId: workId,
      workRole: workRole,
      comboFormat: defaultId != null,
    );
  }

  /// 作品上直接「单独设置」节点 [nodeId]：作品层还没挂组合时新建一个只挂在这部作品上的匿名组合
  /// （名字取 [anonymousName]，重名加后缀）并绑上；复制这部作品此刻的生效值（含媒体类型 / 语言层）。
  /// 只拆作品层可拆的叶子。作品层挂的是普通组合（别的作品也可能用它）时不在这里改，抛
  /// [StateError]——去组合编辑页改。
  Future<void> splitWorkNode({
    required String bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
    required String nodeId,
    required String anonymousName,
  }) async {
    if (await combos.defaultComboId() == null) {
      throw StateError('combo format not ready');
    }
    final Map<ComboScope, int> layers = await resolveBindingLayers(
      bookUid: bookUid,
      languageTag: languageTag,
      mediaType: mediaType,
    );
    final int? workId = layers[ComboScope.work];
    ComboDocument document = ComboDocument.empty;
    if (workId != null) {
      final DecodedComboRows decoded = decodeComboRows(
        combos.tree,
        await combos.rowsOf(workId),
      );
      if (decoded.role != ComboRole.workLocal) {
        throw StateError('work $bookUid is bound to a shared combo');
      }
      document = decoded.document;
    }
    final ResolvedComboStack stack = await combos.resolve(layers);
    ComboDocument next = document;
    for (final SettingsNode leaf in _editableLeavesUnder(
      nodeId,
      ComboScope.work,
    )) {
      next = splitNode(
        tree: combos.tree,
        document: next,
        nodeId: leaf.id,
        scope: ComboScope.work,
        effective: stack.settings,
      );
    }
    if (next.splits.length == document.splits.length) return;
    await _db.transaction(() async {
      int id = workId ?? 0;
      if (workId == null) {
        final int now = DateTime.now().millisecondsSinceEpoch;
        id = await _db.insertProfile(
          ProfilesCompanion.insert(
            name: await uniqueProfileName(_db, anonymousName),
            createdAt: now,
            updatedAt: now,
          ),
        );
        await _db.setBookProfile(bookUid, id);
      }
      await combos.saveDocument(id, next, role: ComboRole.workLocal);
    });
  }

  /// 作品上「恢复继承」节点 [nodeId]（只对作品上的匿名组合）。全部恢复后匿名组合没用了：撤掉
  /// 绑定并删掉它，作品回到跟随默认。
  Future<void> restoreWorkNode({
    required String bookUid,
    required String nodeId,
  }) async {
    final int? workId = await getBookProfileId(bookUid);
    if (workId == null) return;
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(workId),
    );
    if (decoded.role != ComboRole.workLocal) {
      throw StateError('work $bookUid is bound to a shared combo');
    }
    final ComboDocument next = _withoutLeavesUnder(decoded.document, nodeId);
    if (next.splits.length == decoded.document.splits.length) return;
    if (next.splits.isEmpty) {
      await removeBookProfile(bookUid);
      return;
    }
    await combos.saveDocument(workId, next, role: ComboRole.workLocal);
  }

  /// 作品上的匿名组合「存成组合」：改名为 [name]（重名加后缀）并列进配置列表，别的作品 / 媒体
  /// 类型 / 语言就能绑它。作品照旧挂着它。返回存成的 Profile id；作品没挂匿名组合时 null。
  Future<int?> saveWorkComboAs({
    required String bookUid,
    required String name,
  }) async {
    final int? workId = await getBookProfileId(bookUid);
    if (workId == null) return null;
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(workId),
    );
    if (decoded.role != ComboRole.workLocal) return null;
    final ProfileRow? row = await _db.getProfileById(workId);
    final String unique = row != null && row.name == name
        ? name
        : await uniqueProfileName(_db, name);
    await _db.transaction(() async {
      await _db.updateProfileName(workId, unique);
      await combos.saveDocument(workId, decoded.document);
    });
    return workId;
  }

  // ── 组合编辑的撤销快照（操作目录的 AI 写操作必须可撤销，设计 §5）─────────

  /// 只还原指定节点下这次实际增减的叶子。叶子的值也参与比对，后续编辑
  /// 过的拆分不能因「恢复继承」而丢失。未涉及的节点始终取事务内的现值。
  ComboDocument? _mergedSplits(
    String node,
    ComboDocument current,
    ComboDocument before,
    ComboDocument expected,
  ) {
    if (!combos.tree.contains(node)) return null;
    final Map<String, Map<SettingKey, String>> merged =
        <String, Map<SettingKey, String>>{...current.splits};
    for (final SettingsNode leaf in combos.tree.leavesUnder(node)) {
      if (!leaf.diffable || leaf.id == FushiComboNode.srsLibrary) continue;
      final Map<SettingKey, String>? initial = before.splits[leaf.id];
      final Map<SettingKey, String>? after = expected.splits[leaf.id];
      if (mapEquals(initial, after)) continue;
      if (!mapEquals(current.splits[leaf.id], after)) return null;
      if (initial == null) {
        merged.remove(leaf.id);
      } else {
        merged[leaf.id] = initial;
      }
    }
    return ComboDocument(merged);
  }

  /// null 表示冲突；成功时返回是否需要重新应用激活配置。
  Future<bool?> restoreComboFields(
    int id,
    String node,
    ComboDocument before,
    ComboDocument expected,
  ) => inProfileTransaction(() async {
    if (await getProfileById(id) == null ||
        await combos.defaultComboId() == id) {
      return null;
    }
    final ComboDocument? merged = _mergedSplits(
      node,
      await comboSplitsOf(id),
      before,
      expected,
    );
    if (merged == null) return null;
    return replaceComboSplits(id, merged);
  });

  Future<bool> restoreWorkComboFields(
    String book,
    String node,
    WorkComboSnapshot before,
    WorkComboSnapshot expected,
  ) => inProfileTransaction(() async {
    final WorkComboSnapshot current = await workComboSnapshotOf(book);
    if (current.sharedProfileId != null ||
        before.sharedProfileId != null ||
        expected.sharedProfileId != null ||
        current.workLocalProfileId != expected.workLocalProfileId) {
      return false;
    }
    final ComboDocument? merged = _mergedSplits(
      node,
      current.workLocalDocument ?? ComboDocument.empty,
      before.workLocalDocument ?? ComboDocument.empty,
      expected.workLocalDocument ?? ComboDocument.empty,
    );
    if (merged == null) return false;
    if (merged.splits.isEmpty && before.workLocalProfileId == null) {
      if (current.workLocalName != expected.workLocalName) return false;
      return restoreWorkComboSnapshot(
        book,
        const WorkComboSnapshot.followDefault(),
      );
    }
    final int? id = current.workLocalProfileId ?? before.workLocalProfileId;
    if (id == null) return false;
    return restoreWorkComboSnapshot(
      book,
      WorkComboSnapshot.workLocal(
        profileId: id,
        name: current.workLocalName ?? before.workLocalName ?? '',
        document: merged,
      ),
    );
  });

  /// 组合 [profileId] 此刻的拆分（激活配置按活偏好改基，与编辑页看到的一致）。撤销用：执行前抓、
  /// 撤销时经 [replaceComboSplits] 整份换回，恢复继承丢掉的单独设置值也回得来。
  Future<ComboDocument> comboSplitsOf(int profileId) async {
    final int? defaultId = await combos.defaultComboId();
    if (defaultId == null) throw StateError('combo format not ready');
    return _currentDocumentOf(profileId, defaultId: defaultId);
  }

  /// 把组合 [profileId] 的拆分整份换回 [document]（[comboSplitsOf] 抓的快照）。复习库归属保留它
  /// 此刻的（独立库只能经合并回到共享库，撤销不碰它）。返回 true = [profileId] 是激活配置，调用方
  /// 要 [applyProfile] 让活偏好换成换回后的值。
  Future<bool> replaceComboSplits(int profileId, ComboDocument document) async {
    final ({ComboDocument document, ComboRole role, int defaultId}) target =
        await _editableCombo(profileId);
    final Map<SettingKey, String>? srs =
        target.document.splits[FushiComboNode.srsLibrary];
    await combos.saveDocument(
      profileId,
      ComboDocument(<String, Map<SettingKey, String>>{
        for (final MapEntry<String, Map<SettingKey, String>> e
            in document.splits.entries)
          if (e.key != FushiComboNode.srsLibrary) e.key: e.value,
        FushiComboNode.srsLibrary: ?srs,
      }),
      role: target.role,
    );
    return profileId == await getActiveProfileId();
  }

  /// 作品 [bookUid] 作品层此刻的状态（撤销作品上的直接拆分 / 恢复用）：跟随默认、挂普通组合，
  /// 或挂作品上的匿名组合（连同它的名字与拆分）。
  Future<WorkComboSnapshot> workComboSnapshotOf(String bookUid) async {
    final int? workId = await getBookProfileId(bookUid);
    if (workId == null) return const WorkComboSnapshot.followDefault();
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(workId),
    );
    if (decoded.role != ComboRole.workLocal) {
      return WorkComboSnapshot.shared(workId);
    }
    return WorkComboSnapshot.workLocal(
      profileId: workId,
      name: (await _db.getProfileById(workId))?.name ?? '',
      document: decoded.document,
    );
  }

  /// 把作品 [bookUid] 的作品层换回 [before]（[workComboSnapshotOf] 抓的快照）。只撤作品上的匿名组合
  /// 这一种改动：此刻作品层挂的是别的普通组合（之后被手动改绑过）时不动，返回 false（被后来的
  /// 改动取代）。匿名组合在「全部恢复」时已被删掉的，按快照的名字与拆分重建并绑回。
  Future<bool> restoreWorkComboSnapshot(
    String bookUid,
    WorkComboSnapshot before,
  ) async {
    final WorkComboSnapshot now = await workComboSnapshotOf(bookUid);
    if (now.sharedProfileId != null &&
        now.sharedProfileId != before.sharedProfileId) {
      return false;
    }
    switch (before) {
      case WorkComboSnapshot(sharedProfileId: final int id):
        if (now.sharedProfileId == id) return true;
        await setBookProfile(bookUid, id);
        return true;
      case WorkComboSnapshot(workLocalDocument: final ComboDocument document):
        final int? keep = now.workLocalProfileId;
        await _db.transaction(() async {
          int id = keep ?? 0;
          if (keep == null) {
            final int nowMs = DateTime.now().millisecondsSinceEpoch;
            id = await _db.insertProfile(
              ProfilesCompanion.insert(
                name: await uniqueProfileName(_db, before.workLocalName ?? ''),
                createdAt: nowMs,
                updatedAt: nowMs,
              ),
            );
            await _db.setBookProfile(bookUid, id);
          }
          await combos.saveDocument(id, document, role: ComboRole.workLocal);
        });
        return true;
      default:
        if (now.workLocalProfileId != null) await removeBookProfile(bookUid);
        return true;
    }
  }

  /// [profileId] 是作品上的匿名组合、且已不挂在任何作品 / 媒体类型 / 语言上时删掉它（它不出现在
  /// 配置列表里，留着就是看不见的孤儿）。
  Future<void> _dropOrphanWorkLocalCombo(int profileId) async {
    if (!(await workLocalComboIds(_db)).contains(profileId)) return;
    final bool stillBound =
        (await _db.getAllBookProfiles()).any(
          (BookProfileRow r) => r.profileId == profileId,
        ) ||
        (await getAllMediaTypeBindings()).containsValue(profileId) ||
        (await getAllLanguageBindings()).containsValue(profileId);
    if (stillBound) return;
    await deleteProfile(profileId);
  }

  // ── 组合格式（拍板台 design-combo-node-split 阶段 3）────────────────

  /// 把库里的 Profile 归一成「唯一默认组合 + 其余只存被拆叶子的组合」，并定复习库归属
  /// （design-srs-shared-library §4.2）。规划见引擎 [planComboMigration]；这里负责读输入、
  /// 先把激活配置快照成最新、写迁移备份、事务内落库、记迁移报告。
  ///
  /// 幂等：已经是唯一默认 + 组合格式、复习库也定过时只读两行就返回。旧备份恢复 / 合并导入
  /// 带进来的存量快照、两份默认组合，下一次调用都会收敛。只在主进程做（辅助进程只读，见
  /// [_normalizesCombos]）。
  ///
  /// 失败（备份写不了 / 落库出错）整体不改，异常抛给调用方；下次启动再试。
  Future<void> normalizeCombos() async {
    if (!_normalizesCombos) return;
    final List<ProfileRow> profiles = await _db.getAllProfiles();
    if (profiles.isEmpty) return;
    final Map<int, String> roles = await _db.profileSettingValuesOf(
      kComboSyntheticCategory,
      kComboRoleKey,
    );
    final List<int> defaults = <int>[
      for (final MapEntry<int, String> e in roles.entries)
        if (e.value == ComboRole.defaults.wire) e.key,
    ];
    final bool settingsPending =
        defaults.length != 1 ||
        profiles.any((ProfileRow p) => !roles.containsKey(p.id));
    final Map<int, String> sharedUids = await _db.profileSettingValuesOf(
      kComboSyntheticCategory,
      kComboSrsSharedUidKey,
    );
    final bool srsDecided = defaults.any(sharedUids.containsKey);
    if (!settingsPending && srsDecided) return;

    final int activeId = await getActiveProfileId();
    // 默认组合（多半就是激活配置）要是最新的活偏好。
    if (settingsPending && profiles.any((ProfileRow p) => p.id == activeId)) {
      await _snapshotIfActive(activeId);
    }
    final List<ComboMigrationProfile> inputs = <ComboMigrationProfile>[
      for (final ProfileRow p in profiles)
        ComboMigrationProfile(
          id: p.id,
          uid: await _db.profileUidOf(p.id),
          name: p.name,
          rows: await combos.rowsOf(p.id),
        ),
    ];
    Set<String>? srsUidsWithData;
    final ComboSrsUserDataProbe? probe = _srsUserData;
    if (!srsDecided && inputs.length > 1 && probe != null) {
      try {
        srsUidsWithData = await probe(<String>[
          for (final ComboMigrationProfile p in inputs) p.uid,
        ]);
      } on Object catch (e) {
        // 复习库此刻读不了：设置照常迁移，复习库归属留到下次。
        debugPrint('[profile] combo migration: srs probe failed: $e');
      }
    }
    final int? fallbackId = await getFallbackProfileId();
    final ComboMigrationPlan plan = planComboMigration(
      tree: combos.tree,
      profiles: inputs,
      preferredDefaultIds: <int>[?fallbackId, activeId],
      bindings: ComboMigrationBindings(
        mediaType: await getAllMediaTypeBindings(),
        language: await getAllLanguageBindings(),
        work: <String, int>{
          for (final BookProfileRow r in await _db.getAllBookProfiles())
            r.bookKey: r.profileId,
        },
      ),
      srsUidsWithData: srsUidsWithData,
    );
    if (plan.isNoop) return;
    // 改写存量快照前先把原样整份落盘（撤销途径）；写不了就整个不改。
    if (plan.report != null) await _writeComboMigrationBackup(inputs);
    await _db.transaction(() async {
      for (final MapEntry<int, Map<SettingKey, String>> e
          in plan.rewrites.entries) {
        await _db.replaceProfileSettings(e.key, <ProfileSettingsCompanion>[
          for (final MapEntry<SettingKey, String> r in e.value.entries)
            ProfileSettingsCompanion.insert(
              profileId: e.key,
              category: r.key.category,
              key: r.key.key,
              value: r.value,
            ),
        ]);
      }
    });
    final ComboMigrationReport? report = plan.report;
    if (report != null) {
      await _db.setPref(
        kComboMigrationReportPrefKey,
        jsonEncode(report.toJson()),
      );
      await _db.setPref(
        kComboMigrationNoticePendingPrefKey,
        PrefCodec.encode(true),
      );
    } else if (plan.srs != null) {
      // 复习库结论晚于设置迁移定下：补进已有的报告（报告还没提示过就一起提示）。
      final ComboMigrationReport? stored = await loadComboMigrationReport();
      if (stored != null) {
        await _db.setPref(
          kComboMigrationReportPrefKey,
          jsonEncode(stored.withSrs(plan.srs!).toJson()),
        );
      }
    }
  }

  /// 本库最近一次组合迁移的报告；没有 / 读不懂时 null。
  Future<ComboMigrationReport?> loadComboMigrationReport() async {
    final String? raw = await _db.getPref(kComboMigrationReportPrefKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final Object? json = jsonDecode(raw);
      return json is Map<String, Object?>
          ? ComboMigrationReport.tryParse(json)
          : null;
    } on FormatException {
      return null;
    }
  }

  /// 报告还没提示过时取出并清掉「待提示」标记（标记先清再显示：显示途中被杀不会再弹一遍）。
  Future<ComboMigrationReport?> takePendingComboMigrationReport() async {
    final String? pending = await _db.getPref(
      kComboMigrationNoticePendingPrefKey,
    );
    if (pending == null) return null;
    await _db.deletePref(kComboMigrationNoticePendingPrefKey);
    if (!PrefCodec.decode<bool>(pending, false)) return null;
    return loadComboMigrationReport();
  }

  /// 迁移前把每份 Profile 的原行（按 [_isOutsideProfilePref] 剔掉凭据 / 设备本地 / 设备通道偏好）
  /// 写成一个 JSON 文件。
  Future<void> _writeComboMigrationBackup(
    List<ComboMigrationProfile> profiles,
  ) async {
    final Future<Directory> Function()? dirOf = _comboMigrationBackupDirectory;
    if (dirOf == null) return;
    final Directory dir = await dirOf();
    await dir.create(recursive: true);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final File file = File(
      '${dir.path}${Platform.pathSeparator}combo_$now.json',
    );
    final String body = const JsonEncoder.withIndent(' ').convert(
      <String, Object?>{
        'createdAt': now,
        'schemaVersion': _db.schemaVersion,
        'profiles': <Object?>[
          for (final ComboMigrationProfile p in profiles)
            <String, Object?>{
              'id': p.id,
              'uid': p.uid,
              'name': p.name,
              'rows': <Object?>[
                for (final MapEntry<SettingKey, String> r in p.rows.entries)
                  if (!(r.key.category == ProfileKeys.categoryPref &&
                      _isOutsideProfilePref(r.key.key)))
                    <String>[r.key.category, r.key.key, r.value],
              ],
            },
        ],
      },
    );
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(body, flush: true);
    await tmp.rename(file.path);
  }

  /// 默认组合 [defaultId] 此刻的全量值：它是激活配置时是活偏好，否则是它的行。
  Future<Map<SettingKey, String>> _defaultComboValues(int defaultId) async =>
      defaultId == await getActiveProfileId()
      ? currentSettings()
      : _storedComboValues(defaultId);

  /// [profileId] 行里的设置值（去掉组合格式元数据；旧 category 已归一）。
  Future<Map<SettingKey, String>> _storedComboValues(int profileId) async =>
      decodeComboRows(combos.tree, await combos.rowsOf(profileId)).values;

  /// 组合 [profileId]（文档 [document]）在默认组合之上的生效值（应用 / 导出用）。库里暂时没有
  /// 默认组合（坏状态，下一次 [normalizeCombos] 会补）时以活偏好为底——宁可沿用，不剪光。
  Future<Map<SettingKey, String>> _effectiveOverDefault(
    int profileId,
    ComboDocument document,
  ) async {
    final int? defaultId = await combos.defaultComboId();
    final Map<SettingKey, String> base = defaultId == null
        ? await currentSettings()
        : await _defaultComboValues(defaultId);
    return resolveCombos(
      tree: combos.tree,
      defaults: base,
      layers: <ComboLayer>[
        ComboLayer(
          // 激活 / 导出的是整份配置：所有叶子都能拆的层。
          scope: ComboScope.mediaType,
          comboRef: await _db.profileUidOf(profileId),
          document: document,
        ),
      ],
    ).values;
  }

  /// [profileId] 这份配置的生效值全量：激活配置 = 活偏好；组合 = 默认之上的解析值；全量快照
  /// （默认组合 / 存量快照）= 它的行。
  Future<Map<SettingKey, String>> _effectiveValuesOf(int profileId) async {
    if (profileId == await getActiveProfileId()) return currentSettings();
    final DecodedComboRows decoded = decodeComboRows(
      combos.tree,
      await combos.rowsOf(profileId),
    );
    if (!ComboRepository.isSplitDocument(decoded)) return decoded.values;
    return _effectiveOverDefault(profileId, decoded.document);
  }

  /// 导入文件里的设置值（准入过滤 + 旧 category 归一），diff 用。
  Future<Map<SettingKey, String>> _importedValues(ProfileExport export) async {
    final Map<SettingKey, String> modern = <SettingKey, String>{};
    final Map<SettingKey, String> legacy = <SettingKey, String>{};
    for (final ProfileSettingEntry e in export.settings) {
      if (!isAcceptedProfileSettingEntry(e)) continue;
      final SettingKey raw = SettingKey(e.category, e.key);
      final SettingKey k = normalizeLegacySettingKey(raw);
      (identical(k, raw) ? modern : legacy)[k] = e.value;
    }
    return _reconcileStoredAnkiIds(<SettingKey, String>{...legacy, ...modern});
  }

  /// 把 [newDefaultId] 提升成默认组合（原默认 [previousDefaultId] 要被删掉）：新默认的行 = 它
  /// 此刻的生效值全量；其余组合改基到新默认（[rebaseComboDocument]，生效值不变）；共享复习库
  /// 指向的是被删那份时改指新默认。
  Future<void> _promoteToDefault(
    int newDefaultId, {
    required int previousDefaultId,
  }) async {
    final Map<SettingKey, String> oldBase = await _defaultComboValues(
      previousDefaultId,
    );
    final DecodedComboRows oldDefault = decodeComboRows(
      combos.tree,
      await combos.rowsOf(previousDefaultId),
    );
    final Map<SettingKey, String> newBase = <SettingKey, String>{
      for (final MapEntry<SettingKey, String> e in (await _effectiveValuesOf(
        newDefaultId,
      )).entries)
        if (e.key.category != kComboSyntheticCategory) e.key: e.value,
    };
    final Map<int, (ComboDocument, ComboRole)> rebased =
        <int, (ComboDocument, ComboRole)>{};
    for (final ProfileRow p in await _db.getAllProfiles()) {
      if (p.id == newDefaultId || p.id == previousDefaultId) continue;
      final DecodedComboRows d = decodeComboRows(
        combos.tree,
        await combos.rowsOf(p.id),
      );
      if (!ComboRepository.isSplitDocument(d)) continue;
      final ResolvedSettings effective = resolveCombos(
        tree: combos.tree,
        defaults: oldBase,
        layers: <ComboLayer>[
          ComboLayer(
            scope: ComboScope.mediaType,
            comboRef: await _db.profileUidOf(p.id),
            document: d.document,
          ),
        ],
      );
      rebased[p.id] = (
        rebaseComboDocument(
          tree: combos.tree,
          existing: d.document,
          base: newBase,
          effective: effective.values,
        ),
        d.role!,
      );
    }
    final String previousUid = await _db.profileUidOf(previousDefaultId);
    final String? oldShared = oldDefault.srsSharedUid;
    final String shared = oldShared == null || oldShared == previousUid
        ? await _db.profileUidOf(newDefaultId)
        : oldShared;
    await _db.transaction(() async {
      for (final MapEntry<int, (ComboDocument, ComboRole)> e
          in rebased.entries) {
        await combos.saveDocument(e.key, e.value.$1, role: e.value.$2);
      }
      await _db.replaceProfileSettings(newDefaultId, <ProfileSettingsCompanion>[
        for (final MapEntry<SettingKey, String> r in <SettingKey, String>{
          ...newBase,
          const SettingKey(kComboSyntheticCategory, kComboRoleKey):
              ComboRole.defaults.wire,
          const SettingKey(kComboSyntheticCategory, kComboSrsSharedUidKey):
              shared,
        }.entries)
          ProfileSettingsCompanion.insert(
            profileId: newDefaultId,
            category: r.key.category,
            key: r.key.key,
            value: r.value,
          ),
      ]);
      // 原默认的 role 行先撤掉：删除前的这一刻库里也只有一份默认。
      await _db.deleteProfileSetting(
        previousDefaultId,
        kComboSyntheticCategory,
        kComboRoleKey,
      );
    });
  }
}

/// [ProfileRepository._decodeSnapshot] 的结果。
typedef _DecodedProfileSnapshot = ({
  Map<String, String> ankiMap,
  Map<String, String> prefMap,
  Map<String, DictionaryMetadataCompanion> dictMetaMap,
  bool hasDictMeta,
  Map<String, RemoteDictionaryProfileColumns> remoteDictMetaMap,
});

/// 作品会话的分层解析结果（[ProfileRepository.loadWorkComboView]）。
class WorkComboView {
  const WorkComboView({required this.stack, required this.view});

  /// 逐叶子的生效值与来源（写入按叶子来源路由，见 `WorkProfileSession`）。
  final ResolvedComboStack stack;

  /// 解析结果做成的只读设置视图（查词过滤 / 作品级键 / Anki 字段取它）。
  final ProfileSettingsView view;
}

/// 组合编辑页的数据（[ProfileRepository.loadComboEditor]）。
class ComboEditorData {
  const ComboEditorData({
    required this.profile,
    required this.role,
    required this.scope,
    required this.document,
    required this.effective,
    required this.active,
    required this.defaultName,
  });

  final ProfileRow profile;

  /// [ComboRole.defaults] = 默认组合（所有叶子都有值，没有继承 / 拆分可言）。
  final ComboRole role;

  /// 判「能不能在这里单独设置」用的层（[ProfileRepository.comboEditScopeOf]）。
  final ComboScope scope;

  /// 单独设置的叶子（激活配置已按活偏好改基）。
  final ComboDocument document;

  /// 默认组合之上的生效值与每个叶子的来源。
  final ResolvedSettings effective;

  /// 是不是激活配置（此刻在设置里改的就是它）。
  final bool active;

  /// 默认组合的名字（「继承自 …」）。
  final String defaultName;

  bool get isDefault => role == ComboRole.defaults;

  /// 这个组合拆出了独立复习库。
  bool get ownSrsLibrary =>
      document.splits[FushiComboNode.srsLibrary]?[const SettingKey(
        kComboSyntheticCategory,
        kComboSrsLibraryKey,
      )] ==
      kComboSrsLibraryOwn;
}

/// 作品层的一份快照（[ProfileRepository.workComboSnapshotOf]）：三种之一——跟随默认、挂普通组合
/// [sharedProfileId]、挂作品上的匿名组合（[workLocalProfileId] + 名字 + 拆分）。
class WorkComboSnapshot {
  const WorkComboSnapshot.followDefault()
    : sharedProfileId = null,
      workLocalProfileId = null,
      workLocalName = null,
      workLocalDocument = null;

  const WorkComboSnapshot.shared(int profileId)
    : sharedProfileId = profileId,
      workLocalProfileId = null,
      workLocalName = null,
      workLocalDocument = null;

  const WorkComboSnapshot.workLocal({
    required int profileId,
    required String name,
    required ComboDocument document,
  }) : sharedProfileId = null,
       workLocalProfileId = profileId,
       workLocalName = name,
       workLocalDocument = document;

  final int? sharedProfileId;
  final int? workLocalProfileId;
  final String? workLocalName;
  final ComboDocument? workLocalDocument;
}

/// 作品的「最终生效值」表（[ProfileRepository.loadWorkComboTable]）。
class WorkComboTable {
  WorkComboTable({
    required this.stack,
    required Map<int, ProfileRow> profiles,
    required this.workProfileId,
    required this.workRole,
    required this.comboFormat,
  }) : profiles = Map<int, ProfileRow>.unmodifiable(profiles);

  /// 逐叶子的生效值与来源；来源组合经 [ResolvedComboStack.sourceProfileIdOf] 换成 Profile。
  final ResolvedComboStack stack;

  /// id → Profile（显示来源组合的名字）。
  final Map<int, ProfileRow> profiles;

  /// 作品层挂的 Profile；null = 跟随默认。
  final int? workProfileId;

  /// 作品层那份的角色（[ComboRole.workLocal] = 作品上直接拆出的匿名组合，可在这里直接拆 /
  /// 恢复）；[workProfileId] 为 null 时 null。
  final ComboRole? workRole;

  /// 库已是组合格式（迁移前不提供直接拆分）。
  final bool comboFormat;

  /// 作品上能不能直接拆 / 恢复：作品层空着（第一次拆会新建匿名组合），或挂的就是匿名组合。
  bool get canEditOnWork =>
      comboFormat && (workProfileId == null || workRole == ComboRole.workLocal);
}

/// 撤销以主库中的持久化身份和内容为准。指纹只存摘要，不把配置值或本机路径交给模型。
extension ProfileUndoSnapshot on ProfileRepository {
  Future<String?> profileUndoSignature(int id) async {
    final ProfileRow? row = await getProfileById(id);
    if (row == null) return null;
    final int active = await getActiveProfileId();
    final String uid = await _db.profileUidOf(id);
    final Map<String, String> prefs = await _db.getAllPrefs();
    final List<String> values = <String>[
      for (final ProfileSettingRow r in await _db.getProfileSettings(id))
        jsonEncode(<String>['stored', r.category, r.key, r.value]),
      if (active == id)
        for (final MapEntry<SettingKey, String> e
            in (await currentSettings()).entries)
          jsonEncode(<String>['live', e.key.category, e.key.key, e.value]),
      for (final MapEntry<String, String> e
          in ProfileRepository.perProfileDeviceLocalPrefs.entries)
        jsonEncode(<String?>[
          'device',
          e.key,
          prefs[active == id ? e.key : '${e.value}$uid'],
        ]),
      for (final BookProfileRow r in await _db.getAllBookProfiles())
        if (r.profileId == id) jsonEncode(<String>['book', r.bookKey]),
      for (final MapEntry<String, int> e
          in (await getAllMediaTypeBindings()).entries)
        if (e.value == id) jsonEncode(<String>['media', e.key]),
      for (final MapEntry<String, int> e
          in (await getAllLanguageBindings()).entries)
        if (e.value == id) jsonEncode(<String>['language', e.key]),
    ]..sort();
    return sha256
        .convert(
          utf8.encode(
            jsonEncode(<Object?>[
              uid,
              row.name,
              row.createdAt,
              row.updatedAt,
              active,
              await getFallbackProfileId(),
              values,
            ]),
          ),
        )
        .toString();
  }
}
