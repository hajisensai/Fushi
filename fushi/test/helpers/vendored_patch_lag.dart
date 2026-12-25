import 'dart:convert';
import 'dart:io';

/// 配方里已有、随包二进制还没带上的补丁（`tool/ffmpeg-unified/vendored_patch_lag.json`）。
///
/// 补丁先于重编产物合入时登记在这里；产物重新 vendor 后必须删掉对应条目
/// （`test/build/vendored_patch_lag_guard_test.dart` 两个方向都查）。
Map<String, dynamic> vendoredPatchLag() =>
    jsonDecode(
          File(
            '../tool/ffmpeg-unified/vendored_patch_lag.json',
          ).readAsStringSync(),
        )
        as Map<String, dynamic>;

/// [recipe]（`ffmpeg` / `libbluray`）在 [platform] 的随包产物里还缺的补丁文件名。
Set<String> laggingPatches(String recipe, String platform) =>
    ((vendoredPatchLag()[recipe] as Map<String, dynamic>)[platform]
            as List<dynamic>)
        .cast<String>()
        .toSet();
