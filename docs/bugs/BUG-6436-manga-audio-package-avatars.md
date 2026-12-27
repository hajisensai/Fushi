## BUG-6436 · 有声漫画包带了角色头像的记录却不带图片
- **报告**：2026-12-24（做 `.fushi-audiobook` 规格时查出，见 `docs/specs/2026-12-24-audiobook-sentence-storage-and-package.md` §3）
- **真实性**：✅ 真 bug，三处（行号按修复前）：
  - 导出 `manga_audio_package_export.dart:118` 把 `profile.voices` 整个写出，头像记录带着源设备的文件名与 bookKey，图片没有任何代码打包。
  - 导入合并 `mergeImportedSeriesProfile`（引擎 `manga_audio_package.dart`）逐字段并声音指派，漏了 `avatars`：另一台设备上连记录都没有。
  - 撤销用的 `_replaceProfile`（`manga_audio_package_import.dart` 末尾）逐字段手抄档案，同样漏了 `avatars`。
- **[x] ① 已修复** — 头像的打包 / 导入做成漫画包与有声书包共用的一份实现（引擎 `cast_avatar_package.dart` + app 同名文件）：图片进 `cast/avatars/`，记录换成包内写法；没一起导出的卷记书名与内容标识、对上之前不参与选择；合并时本机优先。撤销改用与字段放在一起的 `SeriesCastProfile.assignFrom`，并删掉导入带来的图片。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/tts/cast/cast_avatar_package_test.dart`；`fushi/test/media/manga/audio/manga_audio_package_roundtrip_test.dart` 的「角色头像」组（往返、撤销、旧包、恶意包）与「落库中途出错」。
- **备注**：格式见 `docs/specs/2026-11-23-manga-audio-export-package.md` §10。未在真机上复测。
