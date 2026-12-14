# 复习历史捐赠（给 anki-rwkv）

所有者 2026-11-26 拍板；上游作者（JSchoreels，anki-rwkv，Discord @SoundJona）已书面同意格式与用途。
上游页面：https://jschoreels.github.io/anki-rwkv/donations.html

## 目标

复习量够的用户在 SRS 首页看到一条可关闭的横幅，自愿把复习历史捐给 anki-rwkv 训练调度模型。
文件先传到我们自己的 `rank.fushi.moe`（R2），所有者给作者一个长期有效、可吊销的私有 feed 链接（2026-11-27 起；原先是每月一个 30 天快照批次，作者要每 30 分钟自动拉，快照拉了也不变、撤回最长等一个月，改成实时清单）；不走 Dropbox。

## 已拍板的取舍

| 项 | 决定 |
|---|---|
| 门槛 | 当前 profile 评分复习 ≥ **1000** 次，且最早一次复习距今 ≥ **14** 天 |
| 平台 | iOS 不加（判据写进 `fushi/lib/src/models/store_compliance.dart`：`srsDonationAvailableOn({required bool isIOS}) => !isIOS`，消费端不写 `Platform.isIOS`） |
| 共享范围 | Fushi + anki-rwkv，可共享给 Open Spaced Repetition 成员仅作研究，永不公开 |
| 卡面内容 | **一律不含**（2026-12 起）：捐赠文件是 Anki 研究数据集 `.revlog`，只有复习记录与卡片 / 牌组 id。此前（2026-11-26～12）的 .apkg 可选带词头 + 读音，收集方来信改为只收 `.revlog`（不含任何内容，除非 100% 确定不受版权保护），所有者拍板去掉「包含我学的单词」 |
| 投递 | 一个用户一个文件，同一捐赠 ID 重传覆盖旧文件；一个长期私有 feed 链接，清单实时 |
| 撤回 | 用户随时在设置里撤回：我们删文件，ID 立即出现在 feed 清单的撤回列表里，作者下次拉取时删除 |
| 里程碑 | kaguya bot 每小时轮询公开统计接口 GET /v1/srs-donations/stats，第一次 ≥30 人时在群里 @所有者（fushi-bot PR #16） |

同意文案（英文原文，作者给定；各语言翻译保持同义）：

> Your review history will be used to train spaced-repetition models published under the MIT license. The files are kept by Fushi and anki-rwkv and may be shared with members of the Open Spaced Repetition project for research only; they are never published or shared outside it.

## 捐赠身份

- `donorId = hex(sha256("fushi-srs-donation-id:" + profileUid))` 取前 32 个十六进制字符。
- `donorKey = hex(sha256("fushi-srs-donation-key:" + profileUid))`（64 个十六进制字符），作上传 / 查询 / 撤回的 Bearer 凭据；服务端只存 `sha256(donorKey)`。
- 同一 profile 在任何设备上算出同一对，重传自然覆盖。已知取舍：拿到该用户带 fushi-ext 的导出包（含 profileUid）的人能替他覆盖 / 撤回捐赠，危害只限于此，接受。

## 捐赠文件格式（`packages/fushi_engine/lib/srs/apkg/srs_donation_export.dart`）

2026-12 起是 Anki 的研究数据集 `.revlog`：文件内容就是 protobuf `anki.stats.Dataset` 的 `encode_to_vec()` 字节，无额外文件头，
与 Anki `Collection::export_dataset`（ankitects/anki `rslib/src/scheduler/fsrs/params.rs`）写出的同一格式；消息定义见
`proto/anki/stats.proto`（`RevlogEntry` / `CardEntry` / `DeckEntry` / `Dataset`）。编码在 `srs_revlog_dataset.dart`，与 prost 逐字节相同
（黄金字节测试 `srs_revlog_dataset_test.dart`）。

**编码放 Dart 不放 Rust**：行数据由 Dart 的 .apkg 导出器（`srs_apkg_export.dart` `_Exporter`）按现有 Fushi→Anki 映射算出（复习库读接口
本身是 Rust 核心之上的 Dart 封装），protobuf 只是几十行的线性序列化；放 Rust 要么把每行再跨一次 FFI（违反「FFI 禁止逐行跨边界」），
要么把整套 Fushi→Anki 映射在 Rust 再写一份（两套口径）。整个导出在后台 isolate 里跑。

数据与 .apkg 导出同一份映射（`buildSrsRevlogDataset` → `_Exporter.dataset()`，与 `run()` 共用 `_collect` / `_ankiOrd` / `_confIdOf` /
`_revlogRows`）：

1. **范围**：当前 profile 全部牌组里至少一张卡有 `SrsLogKind.review` 日志的笔记；这些笔记的全部可见卡（模板已删的除外）进 `cards`。
2. **revlogs**：只取 `SrsLogKind.review`（手动改期 / 重排与 Fushi 内部事件不进）；`id` 是原始 `occurredAt`（撞号 +1 ms），从 Anki 导入的
   日志保留原 Anki 时间戳；`taken_millis` 写真实用时，**不做 60 s 截断**；`button_chosen` / `interval` / `last_interval` / `ease_factor` /
   `review_kind` 与 .apkg 的 revlog 表各列同值（`interval` 负数 = 秒）；再按 Anki 的数据集口径过滤
   `(ease between 1 and 4) or (ease = 0 and factor = 0)`，按 `(cid, id)` 排序；`usn` 恒 0。
3. **cards**：`id` / `note_id` / `deck_id` / `template_idx`（= cards.ord）/ `notetype_id`（= 笔记类型 ankiNum），按 id 排序。
4. **decks**：进包卡片的牌组及其全部祖先 + 默认牌组（id 1）；`parent_id` 是直接父牌组（顶层 0），`preset_id` = .apkg 的 `conf`。
5. **next_day_at**：「今天」之后那一天的开始时刻（秒），即 Anki `timing_today().next_day_at`。
6. **不再有**：词头 / 读音（`SrsApkgRedaction`，.apkg 脱敏模式，随之删除）。

**附加文件**（2026-12，用户拍板「.revlog 保持纯标准 Anki Dataset 不加私有字段，另附一个小的附加文件」）：`Dataset` 放不下的来源、
翻面前用时、日界与 app 版本放进 `<donorId>.extras.json.gz`（`encodeSrsDonationExtras`）。与 `.revlog` 出自同一次 `_Exporter.dataset()`
（同一组 `_RevlogRow`，同过滤、同排序），逐条对齐：

```json
{"format":"fushi-srs-donation-extras","version":1,"appVersion":"…","exportedAt":<ms>,"utcOffsetMin":540,"rolloverHour":4,
 "nextDayAt":<s>,"originNames":["fushi","anki"],"revlogs":{"id":[…],"origin":[0,1,…],"questionMs":[1234,null,…]}}
```

- **格式取 gzip + 列存 JSON**：收集方是 Python 生态，`json.load(gzip.open(f))` 一行读出、不需要 schema；列存不重复写键名，来源用
  `originNames` 下标，gzip 再压掉重复的小整数，30 万条 revlog 约 2 MB（测试有上限断言）。protobuf 能再小一点，但没有官方 schema，
  收集方得另拿我们的 .proto，不值。
- 时区只有 UTC 偏移（`utcOffsetMin`，`SrsDayContext`）：复习库不存 IANA 名，日界也只按偏移算。
- `questionMs` 没记的是 null（从 Anki 导入的、部分旧版 Fushi 的复习）。

公开 API（Dart）：

```dart
class SrsDonationCounts { final int reviewCount; final int cardCount; final DateTime? firstReviewAt; }
typedef SrsDonationPreview = SrsDonationCounts;
Future<SrsRevlogDatasetExport> buildSrsRevlogDataset(SrsDbStore store);  // srs_apkg_export.dart：dataset + 对齐的 extras + 日界
Future<SrsDonationPreview> previewSrsDonation({required SrsDbStore store});
Future<SrsDonationCounts> exportSrsDonationFile({required SrsDbStore store, required File file,
    required File extrasFile, required String appVersion});
Uint8List encodeSrsDonationExtras(SrsRevlogDatasetExport export, {required String appVersion, required int exportedAtMs});
({String donorId, String donorKey}) srsDonationIdentity(String profileUid);
```

产品代码走对应的 `…InBackground`（守卫 `srs_whole_library_export_off_ui_isolate_guard_test.dart`）。上传头里的复习数 / 卡片数取导出回的数量。

## 服务端（`services/leaderboard/src/srs_donations.js`）

存储：R2 `MEDIA` 桶键 `srs-donations/<donorId>.<format>`（`revlog` 或旧的 `apkg`），附加文件是同一 donorId 的第二个对象 `srs-donations/<donorId>.extras.json.gz`；D1 迁移 `0027_srs_donations.sql` + `0029_srs_donation_feeds.sql` + `0033_srs_donation_format.sql` + `0034_srs_donation_extras.sql`：
- `srs_donations(donor_id TEXT PRIMARY KEY, key_hash TEXT NOT NULL, bytes INTEGER, reviews INTEGER, cards INTEGER, app_version TEXT, created_at INTEGER, updated_at INTEGER, format TEXT NOT NULL DEFAULT 'apkg', extras_bytes INTEGER, extras_updated_at INTEGER)`（后两列可空：NULL = 没有附加文件）
- `srs_donation_withdrawals(donor_id TEXT PRIMARY KEY, withdrawn_at INTEGER NOT NULL)`：长期保留，重新捐赠时删掉该行
- `srs_donation_feeds(id INTEGER PRIMARY KEY, label TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE, created_at INTEGER NOT NULL, revoked_at INTEGER)`：token 明文只在签发时给一次
- （0027 的 `srs_donation_batches` 与 `reported_batch` 列由 0029 删除）
- `media_usage.donation_bytes INTEGER NOT NULL DEFAULT 0`（同迁移加列，捐赠专用配额池）

接口：
- `PUT /v1/srs-donations/:donorId`，`Authorization: Bearer <donorKey>`，body = 捐赠文件原始字节（`application/octet-stream`，流式写 R2），头 `x-donation-format`（新客户端 `revlog`；不带 = 旧客户端的 `apkg`，过渡期照收；其他值 400 `bad_format`）/ `x-donation-reviews` / `x-donation-cards` / `x-donation-app-version`。校验：donorId 32 位小写 hex、key 64 位 hex、魔数（apkg：zip `PK\x03\x04`，否则 415 `not_a_zip`；revlog：首字节是 `Dataset` 字段 tag `0x0a/0x12/0x1a/0x20`，否则 415 `not_a_revlog`）、大小 ≤ 64 MiB；同一 donorId 换格式重传，成功后删掉旧格式的 R2 对象（带单词的旧 .apkg 被替换掉）；已有记录时 key_hash 必须一致，否则 403。按 donorId 每小时 2 次、按 IP 日字节额度（`budget.js` 口径）；R2 字节占捐赠专用配额池（`media_usage.donation_bytes`，`DONATION_QUOTA_BYTES` 默认 2 GiB，满了 `507 donation_quota`；迁移 0027）。曾撤回的 ID 重新捐赠：删掉它的撤回记录（新文件在 feed 清单里取代它，作者按 updatedAt 换新）。→ `200 {donated: true, reviews, cards, updatedAt, format}`（与 GET 同一形状，2026-11-27 起；此前只回 `updatedAt`，客户端显示「捐出 0 次」）。
  `.revlog` 重传时旧附加文件删掉、两列清空（它对齐的是旧 `.revlog`）。
- `PUT /v1/srs-donations/:donorId/extras`（Bearer，2026-12）：body = 附加文件（gzip，魔数 `1f 8b`，否则 415 `not_gzip`；≤ 16 MiB），头 `x-donation-revlog-updated-at` = 它对齐的那份 `.revlog` 的 `updatedAt`（缺 / 坏 400 `bad_revlog_updated_at`）。没有 `.revlog` 捐赠 409 `no_revlog`；`updatedAt` 对不上（已重传 / 撤回）409 `revlog_changed`（写完 R2 再按同一条件更新行，期间变了的删掉刚写的对象）。每 donorId 每小时 4 次，IP 日额度与配额池同上。→ 状态（同 GET）。
- `GET /v1/srs-donations/:donorId`（Bearer）→ `200 {donated, reviews, cards, updatedAt, format, extrasBytes?, extrasUpdatedAt?}`（有附加文件才带后两项），无记录 `{donated: false}`。
- `DELETE /v1/srs-donations/:donorId`（Bearer）→ 删 R2（含附加文件）+ 行，写撤回记录 → `200 {donated: false}`。无记录也 200（幂等）。
- 管理（`checkBasicAuth`）：`POST /v1/admin/srs-donations/feeds` body `{label}` 签发 feed（随机 32 字节 token，库里只存 sha256，不过期）→ `{id, label, createdAt, url, token}`；`DELETE /v1/admin/srs-donations/feeds/:id` 吊销（幂等）；`GET /v1/admin/srs-donations` 列统计与全部 feed。
- feed 下载（凭 token，无其他认证；吊销后 404）：`GET /d/srs-donations/<token>/` → 实时 JSON 清单 `{format: 'fushi-srs-donation-feed', version: 1, files: [{donorId, format, reviews, cards, bytes, updatedAt, etag, url, extrasUrl?, extrasBytes?, extrasEtag?}], withdrawn: [{donorId, withdrawnAt}], withdrawnUrl}`，带 ETag、`If-None-Match` 命中 304；`GET /d/srs-donations/<token>/<donorId>.<format>`（扩展名须与该捐赠的 format 一致，否则 404；清单里的 `format` 字段与 url 扩展名 2026-12 起加，清单 version 仍是 1）→ `Content-Disposition: attachment`、`application/octet-stream`，ETag = `"<updatedAt>-<bytes>"`（304 不读 R2）；`GET /d/srs-donations/<token>/<donorId>.extras.json.gz`（附加文件，`application/gzip`，ETag = `"x<extrasUpdatedAt>-<extrasBytes>"`；没有 404）；`GET /d/srs-donations/<token>/withdrawn.txt`（带 ETag）。已撤回的文件 404。管理统计不变（只按捐赠文件算）。
- 公开统计：`GET /v1/srs-donations/stats`（无鉴权、`no-store`，其他方法 405）→ `200 {donors, reviews}`（捐赠者数 / 复习条数合计，无记录各为 0）。30 人提醒由所有者本地的 kaguya bot 轮询它完成，服务端无 webhook。
- 脚本 `services/leaderboard/scripts/srs_donation_feed.mjs`：`create <label>` 签发并打印链接、`revoke <id>` 吊销、`stats`（默认）看统计。

## 客户端（`fushi/lib/src/srs/donation/`）

- 资格：`srsDonationAvailable`（store_compliance）且门槛满足且用户没选「不再提示」。
- 横幅：SRS 首页顶部一条卡片（公共组件、两套设计系统、带 `FushiStaggeredEntrance` / `FushiPressScale` 动效），按钮「了解并捐赠」「以后再说」（30 天后再出现）「不再提示」。已捐过：复习数比上次捐赠多 ≥ max(1000, 50%) 且距上次 ≥ 30 天时，横幅改为「更新捐赠」。
- **旧格式提示**（2026-12）：服务端 GET 回 `format: 'apkg'`（旧的带单词的包）时，横幅改为「捐赠已改成只含复习记录」，只提示一次（偏好 `srs_donation_reformat_prompted`），不受「以后再说」/「不再提示」挡；「更新捐赠」进捐赠页并直接开始重传（一键替换），「以后再说」关掉它。服务端确认不是旧格式后也记下已处理，选了「不再提示」的人以后不必再为它 GET。捐赠页状态行同样注明旧格式。
- 捐赠页（对话框或全屏页均可，走公共组件）：说明包含什么（复习时间、评分、用时与间隔，卡片 / 牌组 id，下一个学习日的开始时刻）与不包含什么（任何卡面内容、标签、牌组与笔记类型名、媒体）；同意文案；统计（复习数 / 卡片数）；「只含复习记录，不含任何卡面内容」说明行（2026-12 起去掉「包含我学的单词」开关与词表预览，偏好 `srs_donation_include_words` / `srs_donation_excluded` 废弃）；显示捐赠 ID 前 8 位；确认后后台 isolate 导出到临时文件 → PUT 上传（进度 + 失败重试按钮，不自动重试）→ PUT 附加文件 → 用回的状态更新 `srsDonationStatusProvider`。「包含」说明里有一行讲附加文件（`srs_donation_includes_extras`）。
- **附加文件补传**（2026-12）：附加文件上传失败不算捐赠失败，文件拷到支持目录 `srs_donation_pending/<donorId>-<revlog updatedAt>.extras.json.gz`；之后每次 `srsDonationStatusProvider` 取到状态时，服务端是 `.revlog` 而没有附加文件（`needsExtras`）且 updatedAt 对得上就补传（`retrySrsDonationPendingExtras`），对不上 / 服务端已有 / 409 就删掉；新一次捐赠与撤回也删掉。
- **捐赠状态只认服务端**（2026-11-27）：「捐没捐过 / 捐了多少 / 何时」由 `srsDonationStatusProvider`（GET，按 profileUid 派生的身份）提供，本机不存镜像——身份跨设备共享，镜像在另一台设备上必然缺失（电脑上捐了、手机上照样弹「了解并捐赠」）。横幅先过本机门（平台 / 不再提示 / 以后再说 / 1000 次 14 天），门开了才 GET；状态未知不出横幅。旧偏好 `srs_donation_last_at` / `srs_donation_last_reviews` 已废弃。
- 设置：SRS 设置页一项「复习历史捐赠」：状态（GET）、更新捐赠、撤回（确认框 → DELETE）。
- i18n 一律 `dart fushi/tool/i18n_sync.dart --add`，键前缀 `srs_donation_`。

## 给作者的数据说明

`docs/srs-donation-data-format.md`（英文）：`.revlog` 各字段的来源与口径、与 Anki 原生的差异（Fushi FSRS 调度、`ease_factor` / `interval` 的来源、`review_kind` 映射、duration 未截断）、去重依据、feed 与撤回清单，以及过渡期的旧 `.apkg`。
