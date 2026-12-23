## BUG-6388 · 桌面端 Mihon 漫画源：解密 / 拼图页图打不开（AndroidCompat 缺 android.graphics 成员）
- **报告**：2026-12-22（修 BUG-6386 后用真扩展走全流程时发现）
- **真实性**：✅ 真 bug。不少站点把页图切块打乱，扩展取回后用 `android.graphics` 裁开重拼。桌面端跑扩展的 sidecar 靠 AndroidCompat 提供这些类，而 `third_party/m_extension_server/upstream_src/AndroidCompat/src/main/java/android/graphics/Bitmap.java:121` 起只有两种 `createBitmap`，没有由像素数组建图的重载；dex 按描述符链接，编译期看不出来，一开章节才抛 `NoSuchMethodError`，图片代理回 500，阅读器退到「本章尚未下载」。拿 keiyoushi 当前全部 1732 个 APK 的引用表对照，这是一类问题：
  - 完全缺失 24 个成员，其中 `Rect.set(int, int, int, int)` 有 90 个扩展在用；
  - `RectF` / `Matrix` / `ColorMatrix` 落到 android-jar 桩，一构造就抛 `Stub!`；
  - 已有的实现里：`Canvas.drawBitmap` 的源矩形传 null 会空指针、越界会抛异常；`Rect(Rect)` 把新对象赋给自己，恒为空；调色板 PNG 解码后仍是调色板图，画不上别的颜色；`decodeByteArray` 忽略 offset / length。
- **[x] ① 已修复** — overlay 里补齐 `Bitmap` / `BitmapFactory` / `Canvas` / `Rect`，新增 `RectF` / `Matrix` / `ColorFilter` / `ColorMatrix` / `ColorMatrixColorFilter`。涉及 117 个扩展。桌面三端共用同一份 sidecar。
- **[x] ② 已加自动化测试** — `AndroidGraphicsAbiTest`：1732 个 APK 引用的每个 `android.graphics` 成员都要存在且不是只抛 `Stub!` 的桩，例外连同原因写在 `android-graphics-known-gaps.txt`，补上了却没删也红；`PageImageTest`：15 条逐像素行为测试。
- **备注**：仍缺、已登记在 known gaps 里的：往页图上写字（`Paint.measureText` 等文字绘制）、PDF 章节（`PdfRenderer`，6 个扩展）、扩展自己的 Android 弹窗。2026-12-22 在 Linux 桌面 app 上用真扩展复测原始失败路径：章节打开，页图完整、拼块无错位。Windows / macOS 没有单独开 app 复测。
