/// 更新检查 / 下载 / 安装的统一入口（barrel library，TODO-584 拆分）。
///
/// 本文件本身只声明 `library` + 4 个 `part`，零逻辑——所有实现按职责分到 4 个
/// part 文件，共享本库的 import 与私有作用域（`part of` 语义，私有符号如
/// `_DownloadOverlay` 跨 part 互相可见，对外 API、测试可见性导出、
/// `package:fushi/src/utils/misc/update_checker.dart` import 路径全部零变化）：
///   * 传输层（网络 / 下载 / 竞速选源 / 取消令牌）是独立的无 UI 库 [update_transfer.dart]，
///     本库 import 并原样 export 它。
///   * [update_checker_release.dart]  —— [UpdateChecker] 门面 + release 检查 / 版本比较 / 通道匹配。
///   * [update_checker_ui.dart]       —— 对话框（[UpdateAvailableDialog] 等）+ 下载进度遮罩 + 字节/速度格式化。
///   * [update_checker_headless.dart] —— 下载会话（浮层 + 取消，本机 UI 流与远程触发共用）+ 不经对话框的更新入口 [HeadlessUpdateFlow]（互联 host 远程更新）。
library;

export 'package:fushi/src/utils/misc/update_transfer.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart'
    show NativeLibraryUnavailableError;
import 'package:fushi_core/fushi_core.dart' show kFushiDbSchemaVersion;
import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart' as legacy show Theme;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:fushi/src/startup/user_exit_gate.dart';
import 'package:fushi/src/utils/misc/flatpak_updater.dart'
    show describeManagedInstallFailure;
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/updates/update_manifest_signature.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart'
    show DownloadResumeOutcome;
import 'package:fushi/src/utils/misc/update_handoff.dart';
import 'package:fushi/src/utils/misc/update_landing.dart';
import 'package:fushi/src/utils/misc/update_transfer.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
// 代理解析层（applyAppProxy / normalizeUserProxyHostPort 等）已提取为独立库
// `src/utils/net/app_proxy.dart`（BUG-1348）：part 契约禁止 part 内 import，而同步层也要
// 用同一套代理出口，故它不能再住在 net part 里。这里不单独 import——utils.dart 已经
// re-export 它（再写一条会触发 unnecessary_import，CI 把 warning 当致命）。
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_markdown_body.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/update_check_cache.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

part 'update_checker_release.dart';
part 'update_checker_ui.dart';
part 'update_checker_headless.dart';
