/// 自更新的传输层（不含 UI）：更新检查的多镜像请求与失败分类、安装包下载（staging /
/// 元数据 / promote）、候选竞速选源、下载取消令牌。
///
/// 与 [update_checker.dart]（门面 + 对话框 + 进度遮罩 + 无头更新入口）分库：这里不 import
/// 任何 UI 包（`update_transfer_layering_guard_test.dart` 守着），传输本身交给
/// `fushi_engine` 的通用下载引擎（ResumableDownloader / SegmentedDownloader），release
/// 模型与版本判据在 `package:fushi_engine/updates/release_model.dart`。
///   * [update_checker_net.dart]      —— URL 候选 / 多镜像回退 / 系统代理 / 网络失败分类。
///   * [update_checker_download.dart] —— 下载外层：staging / 元数据 / promote / 旧包回收判据。
///   * [update_checker_race.dart]     —— 候选并发探针竞速选源 + 首字节超时 + 取消令牌。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256File;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/platform/mobile/android_download_keep_alive.dart';
import 'package:fushi/src/platform/mobile/download_keep_alive_hub.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/net/github_mirrors.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/utils/misc/download_plan.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:fushi_engine/utils/misc/segmented_downloader.dart';
import 'package:fushi_engine/utils/misc/sha256_digest.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';

part 'update_checker_net.dart';
part 'update_checker_download.dart';
part 'update_checker_race.dart';
