## BUG-6399 · 切换配置后，已打开的视频页仍显示旧字幕和弹幕样式

- **报告**：2026-12-23 性能专项发现，见 [#5564](https://github.com/hajisensai/Fushi/issues/5564)。
- **真实性**：✅ 在 `6da2a1be13` 的已挂载播放页上复现。通过 `ProfileViewModel.switchProfile` 切换，偏好仓库的字幕字号由 33 变成 52，弹幕缩放由 0.8 变成 1.7，同一页面的设置面板却仍读到 33 和 0.8。
- **根因**：`fushi/lib/src/pages/implementations/video_fushi_page.dart:2705–2708,4773–4776,5099–5106,6532–6545`（修复前）只在首次读取、初始作品会话就绪或本页手动操作时更新这些值。配置写入后，`PrefsCore` 先通知生效值发生变化的键，之后 `profileSwitch` 重载的差集可能已为空。旧弹幕过滤结果也没有按新屏蔽词重算。弹幕数据本身只在起播和本页手动开关时加载，开关关着就不取，所以切到开着弹幕的配置时按钮变成「开」、画面上却没有弹幕（`fushi/lib/src/pages/implementations/video_fushi/danmaku.part.dart` 的 `_loadDanmakuForVideo`）。`_restorePagePlaybackPreferences` 起播时一次读进页面的其余设置同样没有跟随。
- **范围**：全局配置影响弹幕总开关、在线匹配开关、弹幕样式、屏蔽词、画面缩放模式、字幕外观、字幕遮蔽、asbplayer 配置（快进秒数等）、控件布局、沉浸布局、自定义按钮和窗口比例锁。倍速和音量按条目或系列记，不随配置切换。作品层在这些键中只接管字幕样式和是否尊重 ASS（`fushi/lib/src/profile/work_profile_scope.dart:268–271`）。原记录提到的 HDR 输出属于设备设置，`fushi/lib/src/prefs/device_capability_pref_keys.dart:79–85` 和 `packages/fushi_core/lib/src/prefs/pref_key.dart:148–152` 明确排除在配置之外，维持原值符合设计。
- **[x] ① 已修复** — `542e98c26f`、`37effeff18`。按实际变化的键更新播放页与独立全屏控件，只在屏蔽规则变化时重筛现有弹幕，不重新开片或回写配置。起播时缓存的全局设置收进 `_playbackPrefReaders` 一张表，起播全部读一遍，之后按变化的键重读；弹幕两个开关由 `_syncDanmakuPrefs` 统一加载或清空，本页手动开关只写偏好。离页时先移除监听，再撤作品层。
- **[x] ② 已加自动化测试** — `fushi/test/pages/video_profile_switch_test.dart` 经查词弹窗的切换入口验证同一页面来回切换、恢复已屏蔽弹幕、作品层进出、临时预览与退出清理；弹幕开关来回切换时的加载、清空与加载次数，手动绑定某集不被自动加载覆盖，以及 asbplayer 配置、控件布局、沉浸布局、自定义按钮和窗口比例锁来回跟随。
- **Windows 实播**：隔离数据根，用同一段 960×720 无声测试视频、日文 SRT 和本地 XML 弹幕做前后对照。旧代码切到 B 后，偏好已为 `fill`，播放器仍为 `contain`、白字 33、弹幕「晴天」0.8 倍。修复后同一脚本在窗口切到 B 时画面填满、黄字 52、弹幕「微风」1.7 倍。按 F 进入原生全屏后切回 A，左右黑边、白字和「晴天」均恢复。四个检查点播放器都在播放，HDR 仍为关闭。
