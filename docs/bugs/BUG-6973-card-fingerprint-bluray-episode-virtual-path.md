## BUG-6973 · card-fingerprint-bluray-episode-virtual-path
- **报告**：2026-12-31（用户：导出卡片失败「Video source identity could not be verified: FileSystemException: Card source video is missing, path = '…/BDMV/PLAYLIST/00002.p06.mpls'」）
- **真实性**：✅ 真 bug。按集切开的蓝光分集路径 `00002.p06.mpls` 是虚拟路径（`bluray_episode.dart`），磁盘上真实存在的是 `00002.mpls`。`packages/fushi_engine/lib/media/video/video_source_fingerprint.dart` `_statLocal` 直接 `File(path).stat()`，恒为不存在 → 抛「Card source video is missing」→ `immersion_mining_engine.dart` `_mineNow` 中止整张卡。DVD title（`TITLE_nn.dvdtitle`）同样中招。
  同类（对虚拟成员路径裸 stat / exists）：
  1. `local_library_host_service/videos.part.dart` `_existingEpisodeFile` / `_videoFileFacts`：互联 host 对分集一律答「文件不在」，远端取流、裁音频、指纹都 404，清单缺文件名。
  2. `video_subtitle_source.dart` `probeEmbeddedSubtitleTracks` 报缺文件；`embeddedSubtitleCacheDir` 退回只含文件名的键，各盘的 `00001.p01` 共用一个缓存目录。
  3. `audio_energy_probe.dart` `extractAudioEnergyEnvelope` 返回空包络（自动对轴 / 波形不可用）。
  4. `video_fushi/advanced_mining.part.dart` 高级制卡的缩略图没有输入。
  5. `interconnect_graphic_subtitle_export.dart` `_export` 整轨图形字幕返回 null。
- **[x] ① 已修复** — 上述各处一律经 `video_member_file.dart`（`videoMemberPresencePath` / `hasLocalMediaFile`）换成背后真实文件再判。指纹取背后文件的 SHA-256，与整卷 `.mpls` 原有口径一致，旧卡片的指纹不变；哪一集由库 uid 区分。host 的弹幕指纹改按 `hasLocalSingleMediaFile` 判，不对 `.mpls` 索引算无意义的值。
- **[x] ② 已加自动化测试** — `video_source_fingerprint_test.dart`、`fushi_library_host_service_video_test.dart`、`video_subtitle_source_test.dart` 各加 BUG-6973 用例；守卫 `video_member_file_exists_guard_test.dart` 把 `File(videoPath).stat*` 也纳入禁止写法。
- **备注**：第 3、4、5 处没有单独的行为用例（3、5 由守卫的 stat 判据覆盖）。
