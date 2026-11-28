/// 更新检查 / 下载 / 安装的统一入口（barrel library，TODO-584 拆分）。
///
/// 本文件本身只声明 `library` + 4 个 `part`，零逻辑——所有实现按职责分到 4 个
/// part 文件，共享本库的 import 与私有作用域（`part of` 语义，私有符号如
/// `_DownloadOverlay` 跨 part 互相可见，对外 API、测试可见性导出、
/// `package:fushi/src/utils/misc/update_checker.dart` import 路径全部零变化）：
///   * [update_checker_net.dart]     —— URL 候选 / 多镜像回退 / 系统代理 / 网络失败分类（纯网络层）。
///   * [update_checker_download.dart] —— 下载引擎：多线程分片 / 续传 / 校验 / staging / 元数据（最大整族）。
///   * [update_checker_race.dart]     —— 候选并发探针竞速选源 + 首字节超时（TODO-683，从下载 part 拆出避免越线）。
///   * [update_checker_release.dart]  —— [UpdateChecker] 门面 + release 检查 / 版本比较 / 通道匹配。
///   * [update_checker_ui.dart]       —— 对话框（[UpdateAvailableDialog] 等）+ 下载进度遮罩 + 字节/速度格式化。
///   * [update_checker_headless.dart] —— 下载会话（浮层 + 取消，本机 UI 流与远程触发共用）+ 不经对话框的更新入口 [HeadlessUpdateFlow]（互联 host 远程更新）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart' show kFushiDbSchemaVersion;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart' as legacy show Theme;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:fushi/src/platform/mobile/android_download_keep_alive.dart';
import 'package:fushi/src/platform/mobile/download_keep_alive_hub.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/mac_update_handoff.dart';
import 'package:fushi/src/utils/misc/flatpak_updater.dart'
    show describeManagedInstallFailure;
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi/src/utils/misc/update_handoff.dart';
import 'package:fushi/src/utils/misc/update_landing.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/net/github_mirrors.dart';
// 代理解析层（applyAppProxy / normalizeUserProxyHostPort 等）已提取为独立库
// `src/utils/net/app_proxy.dart`（BUG-1348）：part 契约禁止 part 内 import，而同步层也要
// 用同一套代理出口，故它不能再住在 net part 里。这里不单独 import——utils.dart 已经
// re-export 它（再写一条会触发 unnecessary_import，CI 把 warning 当致命）。
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/update_check_cache.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

part 'update_checker_net.dart';
part 'update_checker_download.dart';
part 'update_checker_race.dart';
part 'update_checker_release.dart';
part 'update_checker_version.dart';
part 'update_checker_ui.dart';
part 'update_checker_headless.dart';
