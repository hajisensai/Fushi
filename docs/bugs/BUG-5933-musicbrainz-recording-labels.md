## BUG-5933 · MusicBrainz 录音详情请求因 labels 返回 HTTP 400
- **报告**：2026-12-03（[GitHub #4858](https://github.com/hajisensai/Fushi/issues/4858)）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/music/metadata/musicbrainz_provider.dart:209` 将发行查询的 `labels` 字段传给录音接口。用报告中的《Flower of Life》录音实测，原请求返回 HTTP 400，移除此字段后返回 HTTP 200 及曲名、艺人和发行版本。
- **[x] ① 已修复** — 从 `fetchRecording` 的 `inc` 中移除 `labels`。发行查询通过 `_releaseInc` 请求厂牌数据。提交 `795e3932a763`。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/music/metadata/music_metadata_test.dart` 的 MBID 识别测试检查录音请求的 `inc`。修复前因 `labels` 断言失败，修复后 6 项定向测试通过。
