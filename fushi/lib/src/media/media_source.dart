import 'dart:async';
import 'dart:io';

import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:network_to_file_image/network_to_file_image.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_type.dart';
import 'package:fushi_engine/media/media_pref_keys.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi_engine/media/cover_file_writer.dart'
    show CoverImageInvalidException;
import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/utils/components/cache_image_provider.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:path/path.dart' as path;
import 'package:fushi_engine/media/media_pref_keys.dart' as pref_keys;
export 'package:fushi_engine/media/media_pref_keys.dart' show dbSourcePrefKey;

/// 一个 [MediaSource] 偏好在 Drift `preferences` 表里的命名空间化 key：
/// `src:<sourceId>:<key>`。这是该格式的**单一真相源**——`MediaSource._dbPrefKey`
/// 与跨层重建旧 reader 源偏好的 [ProfileRepository.applyProfile] 都调它，避免上层
/// 服务硬编码 `src:reader_fushi:...` 字符串来猜下层私有 key 格式（历史耦合）。
///
/// ⚠️ 这是持久化 key 编码：格式绝不能变（变了即丢用户偏好，never break userspace），
/// `reader_fushi` 等历史 sourceId 是冻结值。守卫测试断言其输出逐字节等于旧字符串。

/// A source for a [MediaType] that will appear on the list of sources when
/// set as active. Handles sourcing and delivery of arguments such that the
/// [MediaType] is able to execute and launch with the proper arguments.
abstract class MediaSource {
  static final EntityWriteGate<String> _overrideWrites =
      EntityWriteGate<String>();

  /// 手选封面、刮削与还原共用同一写入口。书名只用主库事务，
  /// 避免从偏好事务内反向等待持有文件写权限的刮削任务。
  static Future<T> updateOverrides<T>(
    MediaItem item,
    Future<T> Function() write,
  ) => _overrideWrites.runReentrant(item.mediaIdentifier, write);

  /// Initialise a media source.
  MediaSource({
    required this.uniqueKey,
    required this.sourceName,
    required this.description,
    required this.mediaType,
    required this.icon,
    required this.implementsSearch,
    required this.implementsHistory,
    this.overridesAutoImage = false,
    this.overridesAutoAudio = false,
  });

  /// A unique name that allows distinguishing this type from others,
  /// particularly for the purposes of differentiating between persistent
  /// settings keys.
  final String uniqueKey;

  /// Name of the source that very shortly describes what it does.
  final String sourceName;

  /// The media type that this source is for.
  final MediaType mediaType;

  /// A longer description of what the source can do, or details left by or
  /// regarding the developer.
  final String description;

  /// An icon that will show the enhancement if activated by the user in the
  /// quick menu.
  final IconData icon;

  /// Localisations for this source, where the key is a locale tag and
  /// the value is the [sourceName] of the source. If the value for the current
  /// locale is non-null, it will be used instead of [sourceName].
  final Map<String, String> sourceNameLocalisatiton = const {};

  /// Localisations for this source, where the key is a locale tag and
  /// the value is the [description] of the enhancement. If the value for the
  /// current locale is non-null, it will be used instead of [description].
  final Map<String, String> descriptionLocalisation = const {};

  /// Whether or not this media source has a search function. If false, this
  /// media source will have an action executed by [onSearchBarTap].
  final bool implementsSearch;

  /// Whether or not this media source allows adding items to media history.
  /// Note that some media sources produce a history of media items but do
  /// not require this to be set true. For example, the reader fetches its
  /// history from a source other than the actual internal media history
  /// system provided by the media source framework. In such cases, this
  /// should be set as false. Setting this as true results to a media item
  /// being added to history when media is opened.
  final bool implementsHistory;

  /// Whether or not a media source overrides the auto image enhancement.
  /// See [generateImages].
  final bool overridesAutoImage;

  /// Whether or not a media source overrides the auto audio enhancement.
  /// See [generateAudio].
  final bool overridesAutoAudio;

  /// Shared database reference, set once by [AppModel.initialise] before
  /// any source is initialised.
  static FushiDatabase? _sharedDb;

  /// 已装载偏好缓存的独立引用（由 [AppModel._adoptLoadedPrefs] 经
  /// [retainPreferences] 交出，与 `AppModel.prefsRepo` 同寿命）。关库 / 换库途中
  /// [_sharedDb] 立即清空（停止后续 SQL 与偏好写入/重载），而 [PrefsCore.dispose]
  /// 保证已装载缓存仍可读——已挂载的查词弹窗层与页面在退出帧里重建时读到的仍是
  /// 真实用户偏好，不会误抛「在接数据库之前被读写」，也不会退回假默认值。
  static PrefsCore? _retainedPrefs;

  /// [_retainedPrefs] 所属连接的归属判据，供测试夹具调 [clearDatabase] 时一并撤干净。
  static bool Function(FushiDatabase db)? _retainedPrefsOwnedBy;

  /// Call from [AppModel.initialise] before initialising media sources.
  static void setDatabase(FushiDatabase db) => _sharedDb = db;

  /// [setDatabase] 的反向（会话关闭用）：[db] 这一代连接开始关闭时只撤活跃连接，
  /// 停止后续 SQL 与偏好写入/重载；若已经 [retainPreferences] 交出过已装载的偏好缓存，
  /// 同步读继续走它（与 `AppModel.prefsRepo` 同口径），直到下一代替换或 [releasePreferences]。
  static void detachDatabase(FushiDatabase db) {
    if (identical(_sharedDb, db)) _sharedDb = null;
  }

  /// 测试夹具的完全清理：[detachDatabase] 之外，若保留的偏好缓存也属于 [db] 则一并清掉，
  /// 避免没有走 `AppModel.dispose` 的测试把缓存漏到后续用例。
  static void clearDatabase(FushiDatabase db) {
    detachDatabase(db);
    if (_retainedPrefsOwnedBy?.call(db) ?? false) {
      _retainedPrefs = null;
      _retainedPrefsOwnedBy = null;
    }
  }

  /// 登记一份已装载的共享偏好缓存（由 `AppModel._adoptLoadedPrefs` 调用）。
  /// 没装载的 [PrefsCore] 会在入口直接抛 [PrefsNotLoadedError]。
  static void retainPreferences(
    PrefsCore prefs, {
    bool Function(FushiDatabase db)? ownedBy,
  }) {
    prefs.requireLoaded();
    _retainedPrefs = prefs;
    _retainedPrefsOwnedBy = ownedBy;
  }

  /// [retainPreferences] 的反向（`AppModel.dispose` 调用）：只清仍指向 [prefs] 的那份。
  static void releasePreferences(PrefsCore prefs) {
    if (identical(_retainedPrefs, prefs)) {
      _retainedPrefs = null;
      _retainedPrefsOwnedBy = null;
    }
  }

  /// 测试夹具判「来源偏好接没接库」（没接就由测试显式接一份内存库）。
  @visibleForTesting
  static bool get hasDatabase => _sharedDb != null;

  /// Shared database for subclasses that persist beyond the preference cache
  /// (e.g. ReaderFushiSource writing back epubBooks.author for BUG-220). Null
  /// until [setDatabase] runs in [AppModel.initialise].
  @protected
  FushiDatabase? get sharedDatabase => _sharedDb;

  /// 来源偏好的唯一缓存：共享连接的 [PrefsCore]（已叠作品级配置会话）。来源自己不存任何
  /// 副本——本类只是它上面 `src:<uniqueKey>:` 命名空间的视图，所以切 Profile、别的进程
  /// 改过、作品会话进出之后不存在「来源缓存还没刷新」这一态。
  ///
  /// 写 / 重载只走活跃连接 [_prefs]；没接数据库（[setDatabase] 之前、[detachDatabase] /
  /// [clearDatabase] 之后）直接抛，没有「落到进程内存、读默认值、写不落库」的回退分支。
  /// 测试显式 [setDatabase] 一个内存库。
  static PrefsCore get _prefs => appPrefsCore(_preferenceDatabase);

  /// 同步读入口：活跃连接优先（换代后新连接没装载前仍抛 [PrefsNotLoadedError]，绝不拿
  /// 上一代充数）；连接已开始关闭而 [AppModel.prefsRepo] 仍持有已装载快照时继续读它；
  /// 两者皆无则与 [_prefs] 同口径抛 [InvariantError]。
  static PrefsCore get _readPrefs {
    final FushiDatabase? db = _sharedDb;
    if (db != null) return appPrefsCore(db);
    final PrefsCore? retained = _retainedPrefs;
    if (retained != null) return retained;
    return _prefs;
  }

  static FushiDatabase get _preferenceDatabase {
    final FushiDatabase? db = _sharedDb;
    if (db == null) {
      throw InvariantError(
        'MediaSource 偏好在接数据库之前被读写：先 MediaSource.setDatabase(db)',
      );
    }
    return db;
  }

  /// 整表重读共享偏好缓存（绕过连接的偏好写入口、直接改了 `preferences` 行之后用）。
  static Future<void> reloadSharedPreferences() => _prefs.load();

  /// Whether or not [initialise] has been called for this source.
  bool _initialised = false;

  String _dbPrefKey(String key) => dbSourcePrefKey(uniqueKey, key);

  /// This function is run at startup. It is not called again if already run.
  ///
  /// 共享偏好缓存由 AppModel 的初始化路径先装载（各条路径都在交出已装载的偏好仓库之后
  /// 才初始化来源）：来源不问「装载了没有」、不自己装载，装载顺序错了读偏好就抛。
  Future<void> initialise() async {
    if (_initialised) {
      return;
    } else {
      await prepareResources();
      _initialised = true;
    }
  }

  /// Get the preference value for a certain parameter [key] for this source.
  T getPreference<T>({required String key, required T defaultValue}) {
    final Object? value = _readPrefs.getUntyped(_dbPrefKey(key));
    if (value is T) return value;
    if (T == double && value is int) return value.toDouble() as T;
    return defaultValue;
  }

  /// 读**已持久化**的偏好值；没有就返回 null（「未设置」这一态）。
  ///
  /// BUG-2770：同一个键要按两套默认值解读时走这里——`enable_swipe_to_close` 的鼠标半边
  /// 默认按平台（Windows/Linux false）、触摸半边默认 true。
  @protected
  T? readStoredPreference<T>(String key) {
    final Object? value = _readPrefs.getUntyped(_dbPrefKey(key));
    return value is T ? value : null;
  }

  /// [readStoredPreference] 的「按给定偏好快照读」版本：从整份偏好原始编码值 [prefs]
  /// （键同 `preferences` 表）里取本来源命名空间下的 [key]；没有 / 类型不符返回 null。
  ///
  /// 反馈 biLEesNqWb：浏览器扩展所选的配置不是激活配置时，按它的只读设置视图
  /// （`ProfileSettingsView.prefsMap`）读来源偏好，不碰本实例按激活配置装好的缓存。
  T? storedPreferenceIn<T>(Map<String, String> prefs, String key) {
    final String? raw = prefs[_dbPrefKey(key)];
    if (raw == null) return null;
    final Object? value = PrefCodec.decodeUntyped(raw);
    if (value is T) return value;
    if (T == double && value is int) return value.toDouble() as T;
    return null;
  }

  /// Set the preference [value] for a certain parameter [key] for this source.
  Future<void> setPreference<T>({required String key, required T value}) async {
    try {
      // 作品级配置会话接管的键由 [PrefsCore] 改道进会话覆盖层。
      await _prefs.setRaw(_dbPrefKey(key), PrefCodec.encode(value));
    } catch (e, stack) {
      ErrorLogService.instance.log('MediaSource.setPref', e, stack);
      debugPrint('[MediaSource] setPref write-through err: $e');
    }
  }

  /// Delete the preference for a certain parameter [key] for this source.
  Future<void> deletePreference({required String key}) async {
    try {
      await _prefs.remove(_dbPrefKey(key));
    } catch (e, stack) {
      ErrorLogService.instance.log('MediaSource.deletePref', e, stack);
      debugPrint('[MediaSource] deletePref write-through err: $e');
    }
  }

  /// Get the best localisation for the label of this media source. If there
  /// is no localisation, the fallback is [sourceName].
  String getLocalisedSourceName(AppModel appModel) {
    return sourceNameLocalisatiton[appModel.appLocale.toLanguageTag()] ??
        sourceName;
  }

  /// Get the best localisation for the description of this media source. If
  /// there is no localisation, the fallback is [description].
  String getLocalisedDescription(AppModel appModel) {
    return descriptionLocalisation[appModel.appLocale.toLanguageTag()] ??
        description;
  }

  /// If a media source requires resources to function, they can be prepared
  /// here and this function will be run once only at runtime during the
  /// initialisation step.
  Future<void> prepareResources() async {}

  /// Executed when this media source is closed. Perform this step to clean up
  /// resources or refresh media history.
  Future<void> onSourceExit({
    required AppModel appModel,
    required WidgetRef ref,
  }) async {}

  /// Get the floating search bar actions of this source when it is the active
  /// source being displayed on its respective media type tab.
  List<Widget> getActions({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    return [];
  }

  /// The widget to show when this source is launched. An optional [MediaItem]
  /// can be supplied as a launch parameter.
  ///
  /// Returns a plain [Widget] (not [BaseSourcePage]) so an implementation may
  /// wrap its page in a non-page widget (e.g. the reader wraps it in a
  /// [FushiAppUiScaleNeutralizer] so the WebView renders at native density).
  /// The only caller feeds this straight into a [WidgetBuilder], so the wider
  /// return type is contract-compatible.
  Widget buildLaunchPage({MediaItem? item, Bookmark? initialBookmarkJump});

  /// [AppModel.openMedia] 推媒体页时是否不论设计系统都按 Material 设计系统的
  /// 转场进出（`FushiMaterialTransitionPageRoute`）。默认 false：跟随当前设计系统
  /// （`adaptivePageRoute`）。
  bool get launchesWithMaterialTransition => false;

  /// If this is not null, this action is executed when the user taps on the
  /// search bar. Sources that do not have a search action should have this
  /// defined.
  Future<void> onSearchBarTap({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) async {
    appModel.openMedia(ref: ref, mediaSource: this);
  }

  /// This function can be used to clean up resources associated with a
  /// media item upon clearing it.
  Future<void> onMediaItemClear(MediaItem item) async {}

  /// Supplies a sentence that can be used for the sentence field when making
  /// a card while this source is active. Can be set with [setCurrentSentence]
  /// and [clearCurrentSentence] in a source page.
  FushiTextSelection get currentSentence => _currentSentence;
  FushiTextSelection _currentSentence = FushiTextSelection(text: '');

  /// Update the current sentence.
  void setCurrentSentence({required FushiTextSelection selection}) {
    _currentSentence = selection;
  }

  /// Clear the current sentence.
  void clearCurrentSentence() {
    _currentSentence = FushiTextSelection(text: '');
  }

  /// Full subtitle-cue text (not punctuation-segmented).
  FushiTextSelection get currentCueSentence => _currentCueSentence;
  FushiTextSelection _currentCueSentence = FushiTextSelection(text: '');

  void setCurrentCueSentence({required FushiTextSelection selection}) {
    _currentCueSentence = selection;
  }

  void clearCurrentCueSentence() {
    _currentCueSentence = FushiTextSelection(text: '');
  }

  /// This is used to hold data for generating images and audio.
  String? get currentExtraData => _currentExtraData;
  String? _currentExtraData;

  /// Set extra export data. This should be simplified in the future and be
  /// used as the main way of communicating parameters to the creator for
  /// creating override images/audio information. There should not be media
  /// source specific parameters for general functions like generating images
  /// or audio.
  void setExtraData(String? value) {
    _currentExtraData = value;
  }

  /// Clear extra export data.
  void clearExtraData() {
    _currentExtraData = null;
  }

  /// Gets whether or not a media source should currently supply images.
  bool get shouldGenerateImage => _shouldGenerateImage;
  bool _shouldGenerateImage = true;

  /// Gets whether or not a media source should currently supply audio.
  bool get shouldGenerateAudio => _shouldGenerateAudio;
  bool _shouldGenerateAudio = true;

  /// Controls whether or not a media source should currently supply images.
  void setShouldGenerateImage({required bool value}) {
    _shouldGenerateImage = value;
  }

  /// Controls whether or not a media source should currently supply audio.
  void setShouldGenerateAudio({required bool value}) {
    _shouldGenerateAudio = value;
  }

  /// Supplies a media item that can be used for tracking and updating history,
  /// as well as generating video and audio with timestamp information. This
  /// should be uniquely implemented for each source. Some sources may want
  /// to generate their media item based on current playback information or
  /// progress.
  ///
  /// HBK-AUDIT-123: the base default is an UnsupportedError rather than a bare
  /// UnimplementedError so a contract violation names the source and the method
  /// that was not overridden, instead of surfacing an opaque runtime trap.
  MediaItem get currentMediaItem => throw UnsupportedError(
    '$runtimeType does not implement currentMediaItem',
  );

  /// The body widget to show in the tab when this source's media type and this
  /// source is selected.
  ///
  /// [navigation] 是库页视图导航条（见 `MediaLibraryShell`）：实现应把它交给自己的
  /// 页面，由页面放进页头 bottom 槽。回退型来源可以忽略它——那只是没有视图切换，
  /// 不影响正确性。
  BasePage buildHistoryPage({Widget? navigation});

  /// Given a [MediaItem], return its title. Some media items may allow
  /// overriding of values for display purposes. If a source does this,
  /// override this function.
  String getDisplayTitleFromMediaItem(MediaItem item) {
    String? overrideTitle = getOverrideTitleFromMediaItem(item);
    if (overrideTitle != null) {
      return overrideTitle;
    }

    return item.title;
  }

  /// Given a [MediaItem], return its subtitle. Some media items may allow
  /// overriding of values for display purposes. If a source does this,
  /// override this function.
  String getDisplaySubtitleFromMediaItem(MediaItem item) {
    return item.mediaIdentifier;
  }

  /// Given a [MediaItem], return its thumbnail. Some media items may allow
  /// overriding of values for display purposes.
  ///
  /// [decodeWidth] 是解码宽度上限：本地文件一律经 [resizedFileImage] 按它降采样
  /// （同时登记进驱逐表，[evictLocalCoverCache] 才清得到这个宽度的键）；远端 /
  /// 内存图只在非默认宽度时套一层 [ResizeImage]。调用方**不得**在返回值外面再包
  /// [ResizeImage]——那会与内层的 [ResizeImage] 嵌套（Flutter 断言禁止），且外层
  /// 键不在驱逐表里，同路径覆盖写后仍画旧图。
  ImageProvider<Object> getDisplayThumbnailFromMediaItem({
    required AppModel appModel,
    required MediaItem item,
    String? fallbackUrl,
    bool noOverride = false,
    bool noScraped = false,
    int decodeWidth = kLocalCoverDecodePixelWidth,
  }) {
    if (!noOverride) {
      final ImageProvider<Object>? overrideThumbnail =
          getOverrideThumbnailFromMediaItem(
            appModel: appModel,
            item: item,
            decodeWidth: decodeWidth,
          );
      if (overrideThumbnail != null) {
        return overrideThumbnail;
      }
    }

    // 刮削层（书 / 漫画的每卷封面）：在用户 override 之下、内嵌封面之上。
    // `noOverride` 时仍显示——编辑弹窗的「默认图」就是不算用户覆盖时的样子。
    if (!noScraped) {
      final File? scraped = scrapedThumbnailFile(
        appModel: appModel,
        item: item,
      );
      if (scraped != null) {
        return resizedFileImage(scraped, width: decodeWidth);
      }
    }

    if (item.imageUrl != null) {
      if (item.imageUrl!.startsWith('file://')) {
        final String filePath = Uri.parse(item.imageUrl!).toFilePath();
        // BUG-959: 按物理像素上限解码，避免 EPUB 原始封面(常 1600×2400)整帧撑爆 ImageCache。
        return resizedFileImage(File(filePath), width: decodeWidth);
      } else {
        return _capNonFileThumbnail(
          AppCachedHttpImage(
            fallbackUrl ?? item.imageUrl!,
            cacheKey: item.uniqueKey,
          ),
          decodeWidth,
        );
      }
    }

    if (item.base64Image == null) {
      return MemoryImage(kTransparentImage);
    }

    UriData? data = Uri.parse(item.base64Image!).data;
    if (data != null) {
      /// A cached version of [MemoryImage] so that the image does not reload
      /// on every revisit
      return _capNonFileThumbnail(
        CacheImageProvider(item.uniqueKey, data.contentAsBytes()),
        decodeWidth,
      );
    } else {
      return MemoryImage(kTransparentImage);
    }
  }

  /// 非本地文件缩略图（远端 / 内嵌 base64）的解码上限：默认宽度保持原样返回
  /// （与历史行为一致），只有调用方要别的宽度时才套 [ResizeImage]。
  ImageProvider<Object> _capNonFileThumbnail(
    ImageProvider<Object> provider,
    int decodeWidth,
  ) => decodeWidth == kLocalCoverDecodePixelWidth
      ? provider
      : redecodedImage(provider, width: decodeWidth);

  /// Given a [MediaItem], return its thumbnail. Some media items may allow
  /// overriding of values for display purposes.
  String getThumbnailUri({
    required AppModel appModel,
    required MediaItem item,
    bool noOverride = false,
  }) {
    if (!noOverride) {
      final File? overrideFile = resolveOverrideThumbnailFile(
        appModel: appModel,
        item: item,
      );
      if (overrideFile != null) {
        return overrideFile.path;
      }
    }

    final File? scraped = scrapedThumbnailFile(appModel: appModel, item: item);
    if (scraped != null) {
      return scraped.path;
    }

    if (item.imageUrl != null) {
      return item.imageUrl!;
    }

    if (item.base64Image == null) {
      return '';
    }

    return '';
  }

  /// 刮削层封面（书 / 漫画「已获取的每卷封面」）。默认没有——只有书类源
  /// （[ReaderMediaSource]）覆写，且只查内存索引、不在 build 里逐块 stat，视频 /
  /// 音乐 / 在线漫画等其它源不多付一次文件系统调用。
  File? scrapedThumbnailFile({
    required AppModel appModel,
    required MediaItem item,
  }) => null;

  // ── override 身份（BUG-1317）─────────────────────────────────────────
  //
  // override 书名 / 封面的身份是**条目**（`mediaIdentifier`），不是「用哪个阅读器
  // 打开」。旧实现把源键烧进了两处：
  //   1. key 字符串 `override_title://<src>/<src>/<mediaId>`——源键出现两次，因为
  //      `MediaItem.uniqueKey` 自己就是 `<src>/<mediaId>`；封面同理，文件名是
  //      `'<mediaId>/<src>/override_thumbnail'.hashCode`；
  //   2. 存储命名空间——偏好落 `src:<src>:<key>`（[dbSourcePrefKey]），每个源一份
  //      独立缓存，所以光把源键从 key 字符串里拿掉并不够。
  //
  // 而一本书的 `mediaSourceIdentifier` 由 `EpubBooks.format` **现算**
  // （epub→`reader_fushi` / manga→`reader_manga` / pdf→`reader_pdf`，见
  // `ReaderFushiSource._bookToMediaItem`），三者共享同一 `hoshi://book/<bookKey>`
  // 身份。于是同一本书在「书架用真实源」与「首页 / 统计 / 通知栏用合成的 EPUB 源」
  // 两条路径上读到不同的键——改名后四处显示不一致；EPUB 转成漫画后连书架侧也读不
  // 回来，用户自定义书名与封面静默丢失。
  //
  // 修法：规范位置 = [overrideStore] 的命名空间 + 只含 `mediaIdentifier` 的键；
  // 读取期依次回退 [legacyOverrideStores] 里的旧位置，命中后**就地重写**成规范
  // 位置。零 schema 迁移、零存量丢失。清理条件：一个版本后（存量已被读取期迁走）
  // 删掉 [legacyOverrideStores] 与全部 legacy helper。

  /// override（书名 / 封面）的**存储归属源**。默认归属自己。
  ///
  /// 共享同一 `mediaIdentifier` 命名空间的源族必须统一归一个源存，否则同一条目在
  /// 不同源实例下落进不同的 `src:<sourceId>:` 偏好命名空间——见
  /// `ReaderMediaSource.overrideStore`（书族三源全归 EPUB 源）。
  MediaSource get overrideStore => this;

  /// 读取期回退位置：规范位置未命中时依次尝试的**旧**存储。
  ///
  /// 每个元素同时提供两样东西：旧偏好命名空间的宿主实例，以及旧键 / 旧封面文件名
  /// 里烧进去的那个源键（[uniqueKey]）。默认只有自己。
  List<MediaSource> get legacyOverrideStores => <MediaSource>[this];

  /// The map key used to store the override title of an item.
  ///
  /// BUG-1317：只含 `mediaIdentifier`，不含任何源键——override 跟着**条目**走。
  String getOverrideTitleKey(MediaItem item) =>
      overrideTitleKeyFor(item.mediaIdentifier);

  /// [getOverrideTitleKey] 的纯函数形态：手上只有 `mediaIdentifier`、拿不到
  /// [MediaItem] 的层（互联 host 清单、备份 / 合并的 SQL 谓词）用它，避免各自
  /// 硬编码 `override_title://` 前缀导致键形状漂移。
  static String overrideTitleKeyFor(String mediaIdentifier) =>
      pref_keys.overrideTitleKeyFor(mediaIdentifier);

  /// BUG-1317 之前的旧书名键形态（源键出现两次）。只用于读取期回退与清除。
  static String legacyOverrideTitleKey({
    required String sourceId,
    required String mediaIdentifier,
  }) => '$kOverrideTitleKeyMarker$sourceId/$sourceId/$mediaIdentifier';

  /// The map value used to store the override thumbnail of an item.
  ///
  /// BUG-1317：规范文件名只由 `mediaIdentifier` 派生。**读取请走
  /// [resolveOverrideThumbnailFile]**——直接调本函数只拿得到规范路径，看不见还没
  /// 迁移的存量旧文件。
  String getOverrideThumbnailFilename({
    required AppModel appModel,
    required MediaItem item,
  }) => _overrideThumbnailFilenameIn(appModel.thumbnailsDirectory, item);

  /// BUG-1317 之前的旧封面文件名（把源键烧进 hashCode）。只用于读取期回退与清除。
  String legacyOverrideThumbnailFilename({
    required AppModel appModel,
    required MediaItem item,
    required String sourceId,
  }) => _legacyOverrideThumbnailFilenameIn(
    appModel.thumbnailsDirectory,
    item,
    sourceId,
  );

  /// override 封面文件只住在缩略图目录下：存取它们只要这一个目录（删书收尾经
  /// [clearOverrideValues] 只收目录，不收整个宿主）。
  String _overrideThumbnailFilenameIn(
    Directory thumbnailsDirectory,
    MediaItem item,
  ) => _overrideThumbnailPath(
    thumbnailsDirectory,
    '${item.mediaIdentifier}/override_thumbnail',
  );

  String _legacyOverrideThumbnailFilenameIn(
    Directory thumbnailsDirectory,
    MediaItem item,
    String sourceId,
  ) => _overrideThumbnailPath(
    thumbnailsDirectory,
    '${item.mediaIdentifier}/$sourceId/override_thumbnail',
  );

  String _overrideThumbnailPath(Directory thumbnailsDirectory, String key) =>
      path.join(thumbnailsDirectory.path, key.hashCode.toString());

  /// Given a [MediaItem], return its override display title.
  String? getOverrideTitleFromMediaItem(MediaItem item) {
    if (!item.canEdit) {
      return null;
    }

    final String key = getOverrideTitleKey(item);
    final String? current = overrideStore.getPreference<String?>(
      key: key,
      defaultValue: null,
    );
    if (current != null) {
      return current;
    }
    return _adoptLegacyOverrideTitle(item: item, canonicalKey: key);
  }

  /// BUG-1317 读取期回退：规范键无值时依次试旧键，命中即就地重写成规范键。
  ///
  /// 重写故意不 await：本函数在 `build()` 里被同步调用，而 [setPreference] /
  /// [deletePreference] 的**内存缓存写发生在第一个 await 之前**，所以「下一次读
  /// 已命中规范键」是同步可见的；落库是写穿，失败由它们内部记日志。
  String? _adoptLegacyOverrideTitle({
    required MediaItem item,
    required String canonicalKey,
  }) {
    for (final MediaSource legacy in legacyOverrideStores) {
      final String legacyKey = legacyOverrideTitleKey(
        sourceId: legacy.uniqueKey,
        mediaIdentifier: item.mediaIdentifier,
      );
      final String? value = legacy.getPreference<String?>(
        key: legacyKey,
        defaultValue: null,
      );
      if (value == null) {
        continue;
      }
      unawaited(
        overrideStore.setPreference<String?>(key: canonicalKey, value: value),
      );
      unawaited(legacy.deletePreference(key: legacyKey));
      return value;
    }
    return null;
  }

  /// 清除一个条目的 override 书名——规范位置 **与全部旧位置**。
  ///
  /// BUG-1317：不清旧位置的话，「清除改名」会被读取期回退当成存量重新读回来
  /// （用户看到旧名复活），换新名则留下永不再读的孤儿行。
  Future<void> clearOverrideTitle(MediaItem item) =>
      _preferenceDatabase.transaction(() => _clearOverrideTitle(item));

  Future<void> _clearOverrideTitle(MediaItem item) async {
    await _prefs.remove(overrideStore._dbPrefKey(getOverrideTitleKey(item)));
    for (final MediaSource legacy in legacyOverrideStores) {
      await _prefs.remove(
        legacy._dbPrefKey(
          legacyOverrideTitleKey(
            sourceId: legacy.uniqueKey,
            mediaIdentifier: item.mediaIdentifier,
          ),
        ),
      );
    }
  }

  /// BUG-1317：返回**实际存在**的 override 封面文件，没有则 null。
  ///
  /// 命中旧文件名（源键烧进 hash）时就地 rename 成规范文件名。所有消费点——书架卡 /
  /// 编辑弹窗 / 刮削跳过判据 / [getThumbnailUri] /
  /// [getOverrideThumbnailFromMediaItem]——都必须走本入口。
  File? resolveOverrideThumbnailFile({
    required AppModel appModel,
    required MediaItem item,
  }) {
    final String canonical = getOverrideThumbnailFilename(
      appModel: appModel,
      item: item,
    );
    final File canonicalFile = File(canonical);
    if (canonicalFile.existsSync()) {
      return canonicalFile;
    }
    for (final MediaSource legacy in legacyOverrideStores) {
      final File legacyFile = File(
        legacyOverrideThumbnailFilename(
          appModel: appModel,
          item: item,
          sourceId: legacy.uniqueKey,
        ),
      );
      if (!legacyFile.existsSync()) {
        continue;
      }
      try {
        canonicalFile.parent.createSync(recursive: true);
        return legacyFile.renameSync(canonical);
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'MediaSource.adoptLegacyOverrideThumbnail',
          e,
          stack,
        );
        // rename 失败不该让封面凭空消失：仍返回旧文件，下次读再试一次。
        return legacyFile;
      }
    }
    return null;
  }

  /// 删除一个条目全部旧文件名形态的 override 封面（BUG-1317 清理）。
  void _deleteLegacyOverrideThumbnails(
    Directory thumbnailsDirectory,
    MediaItem item,
  ) {
    for (final MediaSource legacy in legacyOverrideStores) {
      final File legacyFile = File(
        _legacyOverrideThumbnailFilenameIn(
          thumbnailsDirectory,
          item,
          legacy.uniqueKey,
        ),
      );
      if (legacyFile.existsSync()) {
        legacyFile.deleteSync();
      }
    }
  }

  /// Given a [MediaItem], return its override display thumbnail.
  ImageProvider<Object>? getOverrideThumbnailFromMediaItem({
    required AppModel appModel,
    required MediaItem item,
    int decodeWidth = kLocalCoverDecodePixelWidth,
  }) {
    final File? file = resolveOverrideThumbnailFile(
      appModel: appModel,
      item: item,
    );
    if (file == null) {
      return null;
    }

    // BUG-959: 降采样解码；存在性判据保留——它区分「有无 override 封面」（同步 API，
    // 返回 null 表示无 override 由上层回落正常封面），改异步会牵动所有 build 调用点。
    return resizedFileImage(file, width: decodeWidth);
  }

  /// Given a [MediaItem], set its override display title. If the title is
  /// blank, the override title is cleared.
  Future<void> setOverrideTitleFromMediaItem({
    required MediaItem item,
    required String? title,
  }) => _preferenceDatabase.transaction(() async {
    String? value;
    if (title != null) {
      final String trimmedTitle = title.trim();
      if (trimmedTitle.isNotEmpty) {
        value = trimmedTitle;
      }
    }

    // BUG-1317: 旧位置无条件清掉再写规范位置——否则「清除改名」会被读取期回退
    // 复活成旧名，「改成新名」则留下永不再读的孤儿行。
    await _clearOverrideTitle(item);
    await _prefs.setRaw(
      overrideStore._dbPrefKey(getOverrideTitleKey(item)),
      PrefCodec.encode(value),
    );
  });

  /// 采纳**另一台设备**改的显示名，last-write-wins（BUG-1502）。返回是否真写入。
  ///
  /// 与 [setOverrideTitleFromMediaItem] 的差别就是「谁的时刻」：本地改名戳 `now`，
  /// 跨端采纳戳 **[updatedAt]（对端的时刻）**。戳 now 会让本机副本永远最新，对端
  /// 的下一次改名再也进不来——这正是 BUG-1488 留下的缺口。
  ///
  /// 裁决在 DB 层单点完成（`setPrefIfNewer`）：严格更新才写、平局保留本机、本机
  /// 无该行则无条件采纳。所以 [updatedAt] = 0（旧对端不带时刻 / v84 前的存量改名）
  /// 退化成原来的 insert-if-absent，绝不覆盖本机用户刚改的名字。
  Future<bool> adoptOverrideTitleIfNewer({
    required MediaItem item,
    required String title,
    required int updatedAt,
  }) async {
    if (!item.canEdit || title.isEmpty) return false;
    final FushiDatabase? db = _sharedDb;
    if (db == null) return false;
    final MediaSource store = overrideStore;
    final String shortKey = getOverrideTitleKey(item);
    final String dbKey = store._dbPrefKey(shortKey);
    // BUG-1317 存量：本机的名字可能还躺在旧键上，规范键行不存在。不先收敛的话
    // 下面的 LWW 会把「本机没改过名」误判成真，无条件采纳对端 → 本机改名静默丢失。
    await _convergeLegacyOverrideTitleRow(item: item, canonicalDbKey: dbKey);
    // DB 拒绝了本机就继续显示自己的名字：偏好缓存只在真写入时由连接的写入口更新。
    return db.setPrefIfNewer(
      dbKey,
      PrefCodec.encode(title),
      updatedAt: updatedAt,
    );
  }

  /// [adoptOverrideTitleIfNewer] 的前置步骤：把还留在 BUG-1317 旧键上的本机改名
  /// 就地搬到规范键，**戳 0（=「时刻未知」）**。
  ///
  /// 戳 0 而不是 `now` 是关键：搬家不是一次改名。戳 now 会让本机凭空「变新」，
  /// 把对端真正更晚的改名挡在门外；戳 0 则与对端的旧数据平局（保留本机）、输给
  /// 对端的真实新改名，恰好是这行数据应有的历史地位。
  Future<void> _convergeLegacyOverrideTitleRow({
    required MediaItem item,
    required String canonicalDbKey,
  }) async {
    final FushiDatabase? db = _sharedDb;
    if (db == null) return;
    for (final MediaSource legacy in legacyOverrideStores) {
      final String legacyShortKey = legacyOverrideTitleKey(
        sourceId: legacy.uniqueKey,
        mediaIdentifier: item.mediaIdentifier,
      );
      final String? value = legacy.getPreference<String?>(
        key: legacyShortKey,
        defaultValue: null,
      );
      if (value == null || value.isEmpty) continue;
      await db.setPrefIfNewer(
        canonicalDbKey,
        PrefCodec.encode(value),
        updatedAt: 0,
      );
      await legacy.deletePreference(key: legacyShortKey);
      return;
    }
  }

  /// Whether this source lets the user edit a [MediaItem]'s author in the edit
  /// dialog (BUG-220). Default false: the author field is hidden and
  /// [setAuthorFromMediaItem] is a no-op. Sources backing an editable author
  /// column (e.g. EPUB books) override this to true.
  bool get supportsAuthorEdit => false;

  /// Persist a [MediaItem]'s author (BUG-220). Default no-op for sources that do
  /// not support author editing; override alongside [supportsAuthorEdit] to
  /// write the author back to the underlying store. A blank/empty [author]
  /// clears it.
  Future<void> setAuthorFromMediaItem({
    required MediaItem item,
    required String? author,
  }) async {}

  /// Given a [MediaItem], set its override display thumbnail. If null, this
  /// deletes the override thumbnail.
  Future<void> setOverrideThumbnailFromMediaItem({
    required AppModel appModel,
    required MediaItem item,
    required File? file,
    required bool clearOverrideImage,
  }) => _writeOverrideThumbnail(
    appModel.thumbnailsDirectory,
    item: item,
    file: file,
    clearOverrideImage: clearOverrideImage,
  );

  /// [setOverrideThumbnailFromMediaItem] 的落盘本体：只碰缩略图目录。
  Future<void> _writeOverrideThumbnail(
    Directory thumbnailsDirectory, {
    required MediaItem item,
    required File? file,
    required bool clearOverrideImage,
  }) => updateOverrides(item, () async {
    final String filename = _overrideThumbnailFilenameIn(
      thumbnailsDirectory,
      item,
    );

    // BUG-1018 (附带): only touch the disk when there is an actual change. The
    // old unconditional createSync left a 0-byte override file behind on every
    // "save without picking a new image", and getOverrideThumbnailFromMediaItem
    // gates only on existsSync — so the cover then rendered as a broken blank.
    File thumbnailFile = File(filename);
    if (clearOverrideImage) {
      if (thumbnailFile.existsSync()) {
        thumbnailFile.deleteSync();
      }
    } else if (file != null) {
      thumbnailFile.parent.createSync(recursive: true);
      // BUG-2496：写盘走收口——它先校验「完整可解码图片」再原子写 + 驱逐。用户
      // 选到的不是图片（改了扩展名的 HTML、半截下载）时不落盘、不动旧 override，
      // 也不让「保存」整体失败：记诊断后当作没换图返回。
      try {
        await MediaCoverService.applyCoverFile(
          source: file,
          destPath: filename,
        );
      } on CoverImageInvalidException catch (e) {
        ErrorLogService.instance.logDiagnostic(
          'MediaSource.setOverrideThumbnail',
          e,
        );
        return;
      }
    } else {
      // 既没清除也没新图：磁盘未动，无需驱逐。
      return;
    }

    // BUG-1317: 无论清除还是换图，旧文件名（源键烧进 hash）都必须一起清掉——
    // 清除时留着会被 [resolveOverrideThumbnailFile] 的回退「复活」，换图时留着
    // 只是永不再读的孤儿文件。
    _deleteLegacyOverrideThumbnails(thumbnailsDirectory, item);

    // 统一封面服务不变量（P3）：override 缩略图是「同路径覆盖写/删除」——filename
    // 由 hashCode 派生、换图不换路径，而 ImageCache 按 (path, scale) 而非内容缓存
    // 解码。写/删后必须双键驱逐（裸 FileImage + resizedFileImage 的 ResizeImage 键，
    // 见 [evictLocalCoverCache]），否则书架/编辑弹窗重建仍命中旧解码，表现为
    // 「换了封面没生效」。放在这里而非上层，是让 clearOverrideValues 等所有写入方
    // 共享同一条驱逐路径。换图那条已由 applyCoverFile 结构性驱逐过；这里覆盖的是
    // 删除路径（收口只管「写盘 → 驱逐」，删除后的驱逐仍在本函数）。
    await evictLocalCoverCache(filename);
  });

  /// Used to clear override values of a [MediaItem] upon deletion.
  ///
  /// override 书名在源偏好里、override 封面文件在 [thumbnailsDirectory] 下：只收这一个目录，
  /// 互联 host 删书收尾（不持有整个宿主）也能调。
  Future<void> clearOverrideValues({
    required Directory thumbnailsDirectory,
    required MediaItem item,
  }) async {
    await clearOverrideTitle(item);
    await _writeOverrideThumbnail(
      thumbnailsDirectory,
      item: item,
      file: null,
      clearOverrideImage: true,
    );
  }

  /// If this source is non-null, this will be used as the initial function
  /// for the image field over the auto enhancement. Extra durations can be
  /// invoked and defined when initially opening the creator, to call attention
  /// to multiple durations to be used for image generation.
  Future<List<NetworkToFileImage>> generateImages({
    required AppModel appModel,
    required MediaItem item,
    String? data,
  }) {
    // HBK-AUDIT-123: gated by overridesAutoImage; a source that sets that flag
    // must override this. The UnsupportedError names the offending source so
    // the missing override is debuggable rather than an opaque trap.
    throw UnsupportedError(
      '$runtimeType set overridesAutoImage but did not override generateImages',
    );
  }

  /// If this source is non-null, this will be used as the initial function
  /// for the audio field over the auto enhancement.
  Future<File?>? generateAudio({
    required AppModel appModel,
    required MediaItem item,
    String? data,
  }) {
    // HBK-AUDIT-123: gated by overridesAutoAudio; a source that sets that flag
    // must override this. The UnsupportedError names the offending source so
    // the missing override is debuggable rather than an opaque trap.
    throw UnsupportedError(
      '$runtimeType set overridesAutoAudio but did not override generateAudio',
    );
  }

  /// This returns a list of [MediaItem], and is performed to search the media
  /// source for items.
  Future<List<MediaItem>?> searchMediaItems({
    required BuildContext context,
    required String searchTerm,
    required int pageKey,
  }) async {
    // HBK-AUDIT-123: gated by implementsSearch; a source that sets that flag
    // must override this. The UnsupportedError names the offending source so
    // the missing override is debuggable rather than an opaque trap.
    throw UnsupportedError(
      '$runtimeType set implementsSearch but did not override searchMediaItems',
    );
  }

  /// Given a search term, this source may give search suggestions. If the
  /// empty list is returned, then search history will be shown instead.
  ///
  /// HBK-AUDIT-123: suggestions are optional (an empty list already means
  /// "show history"), so the base default returns an empty list instead of
  /// throwing UnimplementedError. This removes a latent unhandled-async-error
  /// surface for any source that implements search but not suggestions.
  Future<List<String>> generateSearchSuggestions(String searchTerm) async {
    return const <String>[];
  }

  /// Aspect ratio of media items.
  double get aspectRatio;
}

/// [MediaItem] 按序列化标识回查 app 里注册的媒体类型 / 媒体源。依赖 [AppModel] 的
/// 注册表，所以住在媒体源层而不是 `media_item.dart`（后者是纯数据模型）。
extension MediaItemAppLookup on MediaItem {
  /// Get the [MediaType] from a [MediaItem] from its serialised identifier.
  MediaType getMediaType({required AppModel appModel}) {
    return appModel.mediaTypes[mediaTypeIdentifier]!;
  }

  /// Get the [MediaSource] from a [MediaItem] from its serialised identifier.
  MediaSource getMediaSource({required AppModel appModel}) {
    MediaType mediaType = getMediaType(appModel: appModel);
    return appModel.mediaSources[mediaType]![mediaSourceIdentifier]!;
  }
}
