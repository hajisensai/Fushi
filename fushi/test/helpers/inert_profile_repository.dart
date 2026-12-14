import 'package:fushi/src/profile/combo/combo_repository.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi_core/fushi_core.dart' show ProfileMediaKind, ProfileRow;

/// 不发任何 I/O 的配置仓库测试替身：所有方法都显式实现，**没有 `noSuchMethod` 兜底**。
///
/// 以前各测试各写一个 `implements ProfileRepository` + `noSuchMethod => super...`
/// 的桩，只覆盖当时 `ProfileViewModel` 用到的那几个方法。`ProfileRepository` 一加
/// 新方法（如作品级配置引入的 [getFallbackProfileId]），编译器不报错，运行期才在
/// `ProfileViewModel._initialLoad` 里炸 `NoSuchMethodError`，一次拖红几十个宿主
/// 页面测试。这里没有兜底：仓库再加公开方法，这个文件**编译不过**，在一处补齐即可；
/// 需要定制行为的测试 `extends InertProfileRepository` 只覆写自己关心的方法。
///
/// 默认语义：只有一份 id=1 的「Default」配置且处于激活；没有任何绑定、没有
/// 「绑定切换前」的回落配置；写操作全是空操作。
class InertProfileRepository implements ProfileRepository {
  InertProfileRepository({
    List<ProfileRow> profiles = const <ProfileRow>[
      ProfileRow(id: 1, name: 'Default', createdAt: 0, updatedAt: 0),
    ],
    int activeProfileId = 1,
  }) : _profiles = profiles,
       _activeProfileId = activeProfileId;

  final List<ProfileRow> _profiles;
  final int _activeProfileId;

  @override
  Future<List<ProfileRow>> getAllProfiles() async => _profiles;

  @override
  Stream<void> watchProfilesChanged() => const Stream<void>.empty();

  @override
  Future<ProfileRow?> getProfileById(int id) async {
    for (final ProfileRow row in await getAllProfiles()) {
      if (row.id == id) return row;
    }
    return null;
  }

  @override
  Future<T> inProfileTransaction<T>(Future<T> Function() action) => action();

  @override
  Future<int> getActiveProfileId() async => _activeProfileId;

  @override
  Future<void> setActiveProfileId(int id) async {}

  @override
  Future<int?> getFallbackProfileId() async => null;

  @override
  Future<void> setFallbackProfileId(int? id) async {}

  @override
  Future<int> createProfile(String name) async => _activeProfileId;

  @override
  Future<void> renameProfile(int id, String name) async {}

  @override
  Future<bool> hostsSharedSrsLibrary(int id) async => false;

  @override
  Future<void> deleteProfile(int id) async {}

  @override
  Future<void> snapshotCurrentSettings(int profileId) async {}

  @override
  Future<void> normalizeCombos() async {}

  @override
  Future<ComboMigrationReport?> loadComboMigrationReport() async => null;

  @override
  Future<ComboMigrationReport?> takePendingComboMigrationReport() async => null;

  @override
  Future<void> applyProfile(int profileId) async {}

  @override
  Future<int> copyProfile(int sourceId, String newName) async =>
      _activeProfileId;

  @override
  Future<Map<String, int>> getAllMediaTypeBindings() async =>
      const <String, int>{};

  @override
  Future<void> setMediaTypeBinding(
    ProfileMediaKind mediaType,
    int profileId,
  ) async {}

  @override
  Future<void> removeMediaTypeBinding(ProfileMediaKind mediaType) async {}

  @override
  Future<Map<String, int>> getAllLanguageBindings() async =>
      const <String, int>{};

  @override
  Future<void> setLanguageBinding(String languageTag, int profileId) async {}

  @override
  Future<void> removeLanguageBinding(String languageTag) async {}

  @override
  Future<int?> getBookProfileId(String bookUid) async => null;

  @override
  Future<void> setBookProfile(String bookUid, int profileId) async {}

  @override
  Future<void> removeBookProfile(String bookUid) async {}

  @override
  Future<void> writeWorkScopedPref(
    int profileId,
    String key,
    String? raw,
  ) async {}

  @override
  Future<void> writeWorkScopedAnkiSettings(
    int profileId,
    Map<String, String> ankiMap,
  ) async {}

  @override
  Future<Map<String, String>?> readWorkScopedAnki(
    Map<ComboScope, int> layers,
  ) async => null;

  @override
  ComboRepository get combos =>
      throw UnsupportedError('InertProfileRepository has no combo rows');

  @override
  Future<Map<SettingKey, String>> currentSettings({
    Set<String>? categories,
  }) async => const <SettingKey, String>{};

  @override
  Future<Map<ComboScope, int>> resolveBindingLayers({
    required String? bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) async => const <ComboScope, int>{};

  @override
  Future<WorkComboView?> loadWorkComboView(Map<ComboScope, int> layers) async =>
      null;

  @override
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

  @override
  Future<int?> resolveBoundProfileId({
    required String? bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) async => null;

  @override
  Future<String> exportProfileToJson(
    int profileId, {
    String? fontsRootDirectory,
  }) => throw UnsupportedError('InertProfileRepository does not export');

  @override
  ProfileExport parseProfileExport(String json) =>
      throw UnsupportedError('InertProfileRepository does not import');

  @override
  Future<int> importProfileFromJson(
    String json, {
    ProfileImportMode mode = ProfileImportMode.createNew,
    int? targetProfileId,
  }) => throw UnsupportedError('InertProfileRepository does not import');

  @override
  Future<ProfileSettingsView?> loadSettingsView(int profileId) async => null;

  @override
  Future<void> ensureDefaultProfile() async {}

  @override
  Future<List<ProfileRow>> getListedProfiles() => getAllProfiles();

  @override
  Future<ComboEditorData?> loadComboEditor(int profileId) async => null;

  @override
  Future<void> splitComboNode(int profileId, String nodeId) async {}

  @override
  Future<bool> restoreComboNode(int profileId, String nodeId) async => false;

  @override
  Future<void> splitComboSrsLibrary(int profileId) async {}

  @override
  Future<ComboDocument> comboSplitsOf(int profileId) async =>
      ComboDocument.empty;

  @override
  Future<bool> replaceComboSplits(
    int profileId,
    ComboDocument document,
  ) async => false;

  @override
  Future<T> inProfileTransaction<T>(Future<T> Function() action) => action();

  /// 惰性仓库没有可还原的组合：一律按「冲突」返回 null，撤销方判 superseded。
  @override
  Future<bool?> restoreComboFields(
    int id,
    String node,
    ComboDocument before,
    ComboDocument expected,
  ) async => null;

  /// 惰性仓库没有作品级组合：一律按「冲突」返回 false。
  @override
  Future<bool> restoreWorkComboFields(
    String book,
    String node,
    WorkComboSnapshot before,
    WorkComboSnapshot expected,
  ) async => false;

  @override
  Future<WorkComboSnapshot> workComboSnapshotOf(String bookUid) async =>
      const WorkComboSnapshot.followDefault();

  @override
  Future<bool> restoreWorkComboSnapshot(
    String bookUid,
    WorkComboSnapshot before,
  ) async => true;

  @override
  Future<WorkComboTable> loadWorkComboTable({
    required String bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) => throw UnsupportedError('InertProfileRepository has no combos');

  @override
  Future<void> splitWorkNode({
    required String bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
    required String nodeId,
    required String anonymousName,
  }) async {}

  @override
  Future<void> restoreWorkNode({
    required String bookUid,
    required String nodeId,
  }) async {}

  @override
  Future<int?> saveWorkComboAs({
    required String bookUid,
    required String name,
  }) async => null;
}
