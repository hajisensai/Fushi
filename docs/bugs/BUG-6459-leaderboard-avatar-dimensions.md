## BUG-6459 · 排行榜头像能传几十 KB 却声明上万像素见方的图
- **报告**：2026-12-24（代码审查，https://github.com/hajisensai/Fushi/issues/5737）
- **真实性**：✅ 真 bug（服务端用测试复现；客户端内存占用按解码尺寸推算，没有实测）。`services/leaderboard/src/media.js` 的 `setAvatar` 只看魔数与 64 KB 上限；反馈截图（`acceptableDimensions`）与封面（`COVER_MAX_EDGE`）都查了宽高，头像漏了。客户端头像 / 封面也没有解码上限，封面地址还可能指向外部图床。
- **[x] ① 已修复** — 服务端：头像按文件头里的宽高判，单边超过 512（App 恒传 ≤ 384 的正方形）或读不出宽高回 415 `bad_image_dimensions`，不写 R2、不动现有头像。客户端：头像最多解成 384×384、封面 480×720，只缩不放。
- **[x] ③ 复审补修（2026-12-25）** — 上面的检查对 JPEG 可绕过：`feedback_guard.js` 的 `imageDimensions` 遇到 `FF 00` 按长度整段跳过，libjpeg 把它当垃圾字节续扫，两边读到不同的 SOF，64 KB 的文件声明 64×64、实际解出 16000×16000。现在 SOF 之前只认带长度的已知段，其余一律当读不出（415）；反馈截图用同一个函数，一并修好。存量头像：`/img` 出图前再判一次宽高，不合格回 404，边缘缓存键带规则版本，旧缓存不命中；管理端加 `POST /admin/api/accounts/:id/clear-avatar`。客户端：`LeaderboardMediaImage` 在解像素之前看原图尺寸，头像超过 1024×1024、封面超过 1600 万像素就不解，显示占位。
- **[x] ② 已加自动化测试** — `services/leaderboard/test/lifecycle.test.js`、`services/leaderboard/test/feedback_guard.test.js`、`fushi/test/leaderboard_ui/leaderboard_ui_test.dart`。
- **备注**：服务端部分需要部署 Worker 才生效。
