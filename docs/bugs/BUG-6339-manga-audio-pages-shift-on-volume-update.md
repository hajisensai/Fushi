## BUG-6339 · 漫画卷就地更新后有声漫画的演出稿与成品仍按旧页号对页
- **报告**：2026-12-22（审查 BUG-6329 就地更新时盘点同类发现，尚无用户报告）
- **真实性**：✅ 真 bug（读代码确认，未在设备上复现）。演出稿 `<sha1>.manga-script.json`、标注失败账本、成品清单 `manga_audio/<sha1>/manifest.json` 都用「页下标 + 该页文字块下标」定位（`packages/fushi_engine/lib/tts/manga_audio/manga_audio_script.dart` 的 `MangaScriptLine.page` / `lineId`）；`relocateMangaPageAnchors`（`packages/fushi_engine/lib/media/manga/manga_volume_update.dart`）只迁进度、书签、收藏句。来源中间插一页后，后面每页的台词和声音都错开一页。「OCR 换过要重标」的判据 `mangaOcrSignature` 有引擎签名时只看签名（`manga_audio_validate.dart`），就地更新会沿用旧签名，所以也不会提示。
- **[ ] ① 未修复** — 建议：就地更新算出的 `MangaPageRelocation` 区分「内容相同」与「只是同名」两种对应，前者按新页号改写演出稿 / 账本 / 成品清单的行（`lineId` 与音频文件名随之变），后者与删掉的页连同手工改过的行怎么处理需要取舍；三份文件的目录由 app 装配（`manga_audio_stores.dart`），引擎要经宿主口拿到，并与正在跑的标注 / 生成任务互斥（`manga_audio_volume_busy.dart`）。
- **[ ] ② 未加自动化测试** —
- **备注**：跨引擎与 app、涉及用户手改内容的去留，不随 BUG-6329 的补修一起改。
