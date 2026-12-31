## BUG-7023 · 有声书往回跳后一直是 1 倍速，倍速按钮却还显示原来的倍速
- **报告**：2026-12-31（应用内反馈 Ia3Xu5Vq0y；拍板台补充：默认已经关了仍会遇到，「应该是开关问题」）。BUG-6791 的后续。
- **真实性**：✅ 真 bug，两处。
  - 开关：BUG-6791 只把偏好的默认改成关（`fushi/lib/src/prefs/app_pref_keys.dart:164` `kAudiobookRelistenNormalSpeedPref`），设置行自己写死的出厂默认还是开（修前 `fushi/lib/src/settings/settings_schema_listening.dart:149-153` `defaultValue: true`）。全新安装时这一行就显示「已改过」，点「恢复默认」反而把开关打开，并从此当成用户手动开过。这是据代码确认的缺陷；反馈人的开关是不是这样开的没有证据。
  - 重听：`fushi/lib/src/media/audiobook/audiobook_controller.dart` `_trackRelisten` 把「听回最初离开的位置」当终点，跳得越远慢得越久（最长两分钟内容），期间继续往回跳还会延后；而界面只显示选定倍速，看起来就是倍速丢了。
- **[x] ① 已修复**
  - 设置行的出厂默认直接引用偏好登记，不再写第二份。同类盘点（四个平台全部设置行）另查出一处：没打开过书时正文字号读到 20、设置行默认写 22（`reader_fushi_source.dart` `readerFontSize` 自己写了一份 20），两处都改为引用 `ReaderSettings.defaultFontSize`。
  - 重听只慢放跳到的那一句，句末恢复选定倍速；拿不到句子范围时不降速。慢放期间所有显示倍速的地方（播放面板、歌词界面、漫画朗读条、伴屏）写成「1.0× → 1.95×」。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/audiobook_relisten_speed_test.dart`（句末恢复、连续回跳、没有句子不降速）、`lyrics_speed_panel_test.dart`（两套外观的显示）、`fushi/test/settings/settings_catalog_export_test.dart`「全新安装：没有一行设置显示已改过」（全部平台、全部设置行的出厂默认与读取端核对）。
- **备注**：测试用假音频后端，没有在真实设备上听过。
