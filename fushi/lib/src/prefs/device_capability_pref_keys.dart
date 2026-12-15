/// 「取决于这台设备有什么」的偏好：一类登记，一处声明（拍板台 pr5045b，#5022 / #5045）。
///
/// 判据：值只有放在**这台设备**的引擎 / 模型 / 硬件 / 显示器上才有意义——选的 OCR 引擎
/// （`paired_host` 只在配过对的 client 上有、`external_mokuro` 只在桌面有）、本机下载的
/// 模型、按核数 / 内存定的并行度、硬件解码与 HDR 输出、低内存模式、探到的 libmpv 能力，
/// 以及按本机显示器像素存的窗口矩形。这些键以前只在 `kKnownPreferenceKeys` 里登记了名字，
/// 按普通设置随 Profile、随设置同步、随备份走：手机上选的「已配对主机」同步到当主机的
/// 电脑上，电脑 OCR 就报「没有可用引擎」，电脑改回又同步回手机。
///
/// 策略一律 [PrefPolicy.deviceVisible]：不随 Profile、不跨设备同步、任何备份类别组合下
/// 都不出境、导入时保留本机值（与 `mine_to_server` 同一条出口规则，#5045）；值本身不是
/// 机密，ctl / AI 助手照常读写（所以不是 [PrefPolicy.local]，那会把值打码）。
///
/// 不在这里的边界：画质 / 口味类（mpv 着色器启用集、网页超分档位、玻璃画质）各设备都能
/// 跑、是用户口味，照旧随 Profile；已在别处登记成设备本地的同类键（音乐输出设备、字幕
/// MOSS 后端、悬浮字幕窗口矩形……）留在原登记处。
///
/// 按类守卫：`test/prefs/device_capability_pref_keys_test.dart`。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart'
    show kDefaultMangaOcrLocalModel;
import 'package:fushi/src/lookup/gal_hook_text_style_presets.dart'
    show kGalHookTextStylePresetsPref;
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart'
    show kDefaultMangaOcrEnginePreference;
import 'package:fushi/src/media/video/video_hdr_output.dart'
    show VideoHdrOutputMode, kVideoHdrOutputPref;

/// 这一类的全部登记（经 `fushi_pref_registry.dart` 汇入 `kFushiPrefRegistry`）。
final List<PrefKeyDef> kDeviceCapabilityPrefKeyDefs = <PrefKeyDef>[
  // ── OCR：引擎是否可用取决于本机 ──────────────────────────────────────
  // 漫画 / 全局 OCR 引擎：`paired_host` 只在配了对的 client 上有，`external_mokuro` 只在
  // 桌面有，本机模型要本机下载过。
  PrefKey<String>(
    'manga_ocr_engine_preference',
    defaultValue: kDefaultMangaOcrEnginePreference.key,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  // 桌面截屏识字的引擎（'' = 跟随上一项）：系统 OCR 在 Linux 上没有。
  const PrefKey<String>(
    'screen_ocr.engine',
    defaultValue: '',
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  // 本机 OCR 模型：只有这台设备下载过的才跑得起来。
  PrefKey<String>(
    'manga_ocr_local_model',
    defaultValue: kDefaultMangaOcrLocalModel.key,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  // 引擎选「已配对主机」时点名主机跑的模型：指的是这台设备配对的那台主机。
  const PrefKey<String>(
    'manga_ocr_paired_host_model',
    defaultValue: '',
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  // 跨书 OCR 并行任务数：合适的值取决于本机核数与内存。
  const PrefKey<int>(
    'manga_ocr_parallel_tasks',
    defaultValue: 0,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),

  // ── 播放：本机解码 / 显示能力 ────────────────────────────────────────
  // 硬件解码：驱动 / 解码器坏掉的设备上要关，别的设备照样该开。
  const PrefKey<bool>(
    'player_hardware_acceleration',
    defaultValue: true,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  // HDR 输出：取决于这台机器的显示器与系统 HDR 开关。
  PrefKey<String>(
    kVideoHdrOutputPref,
    defaultValue: VideoHdrOutputMode.auto.storageValue,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  // 随包 libmpv 有没有 Lua：播过一次视频后探到的本机事实，不是设置。
  const PrefKey<String>(
    'video_mpv_lua_capability',
    defaultValue: 'unknown',
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.state,
  ),

  // ── 本机资源档位 ─────────────────────────────────────────────────────
  // 低内存模式：给内存小的设备开的，带到内存充足的设备上只会白白收紧缓存。
  const PrefKey<bool>(
    'low_memory_mode',
    defaultValue: false,
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),

  // ── 本机显示器几何 ───────────────────────────────────────────────────
  // galgame Hook 台词窗的矩形：本机像素坐标，与悬浮字幕窗口矩形同类（那条已是设备本地）。
  const PrefKey<String>(
    'gal_hook_text_window_rect',
    defaultValue: '',
    policy: PrefPolicy.deviceVisible,
    kind: PrefKind.setting,
  ),
  // galgame Hook 台词窗的样式方案簿：游戏绑定按本机 exe 路径记，换一台设备对不上。
  kGalHookTextStylePresetsPref,
];
