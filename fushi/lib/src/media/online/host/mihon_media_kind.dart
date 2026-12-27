/// 一个扩展 APK 承载的媒体种类。
///
/// Mihon（漫画）与 Aniyomi（视频）扩展共用 APK 打包、仓库索引格式、宿主运行时与
/// 安装/信任/偏好基础设施，只在 manifest feature（`tachiyomi.extension` /
/// `tachiyomi.animeextension`）与源接口（`Source` / `AnimeSource`）上分岔。
/// 持久化值 [dbValue] 落 `manga_extension_stores` / `manga_extensions` /
/// `manga_online_sources` 三表的 `media_kind` 列（v107），表名冻结不追改。
enum MihonMediaKind {
  manga('manga'),
  anime('anime');

  const MihonMediaKind(this.dbValue);

  final String dbValue;

  static MihonMediaKind fromDbValue(String? value) => switch (value) {
    'anime' => MihonMediaKind.anime,
    _ => MihonMediaKind.manga,
  };

  /// 桌面 sidecar `/inspect` 与 Android `inspectExtension` 回传的 `kind`。
  static MihonMediaKind fromInspectionJson(Object? value) =>
      fromDbValue(value?.toString());

  /// 本生态可安装的 extensions-lib 版本标签（`MihonExtensionInspection.libVersion`）。
  ///
  /// 漫画：Mihon 1.4 / 1.6。视频：Aniyomi **14 / 15 / 16 / 17**——桌面 sidecar 与
  /// Android 宿主编入的 `animesource` ABI（`third_party/m_extension_server/overlay`）是
  /// lib 14、16、17 的并集：老构造 `Video(url, quality, videoUrl, …)` +
  /// `getVideoList(episode)`、lib 16 的 `Video(videoUrl, videoTitle, resolution, …)` +
  /// Hoster API + `SEpisode.fillermark` / `SAnime.fetch_type`、lib 17 的 `memo` +
  /// 合并式 `getAnimeEpisodeUpdate` + `HttpServer` 同时存在（扩展按 JVM 描述符链接，
  /// sidecar 的 `AnimeExtensionAbiTest` 拿真 APK 的 dex 引用逐条钉死）。yuzono / Anikku
  /// 仓库里 versionName 仍写 14 的 APK，dex 实际编译目标已是 lib 16 面（实测
  /// KickAssAnime 在纯 lib 14 宿主上 `NoSuchMethodError: Video.getVideoTitle()`），所以
  /// 版本标签本身从不决定能不能播；只有 14..17 之外的世代才拒。
  List<String> get supportedLibVersions => switch (this) {
    MihonMediaKind.manga => const <String>['1.4', '1.6'],
    MihonMediaKind.anime => const <String>['14', '15', '16', '17'],
  };
}
