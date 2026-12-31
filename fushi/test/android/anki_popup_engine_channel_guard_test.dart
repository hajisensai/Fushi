import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// BUG-865：副引擎（`:popup` 查词 / 第二块屏面板 / 无界面复习写入）上制卡走 anki 通道，
/// 副引擎没有 Activity，`AnkiChannelHandler` 以 `(applicationContext, null)` 注册。
///
/// 「副引擎注册了 anki 通道」已由通道清单生成的 `FushiEngineChannels` 绑定接口在编译期
/// 保证（`SecondaryEngineChannelBindings.bindAnki`），这里只守剩下的运行期行为：activity
/// 为 null 时权限弹窗必须跳过，否则 `ActivityCompat.requestPermissions` 对 null NPE。
void main() {
  // Tests run with CWD = `fushi/`.
  final File ankiHandler = File(
    'android/app/src/main/java/app/fushi/reader/AnkiChannelHandler.java',
  );

  test(
    'AnkiChannelHandler degrades the permission prompt without an Activity',
    () {
      final String src = ankiHandler.readAsStringSync();
      final String compact = methodBody(
        src,
        'private void requestAnkidroidPermissions(',
      ).replaceAll(RegExp(r'\s+'), ' ');

      // 权限弹窗路径必须对 activity==null 优雅降级（不能对 null 调 requestPermission）。
      //
      // 判据钉的是**危险调用点本身**，不是某一种写法：`requestPermission(activity, …)`
      // 之前必须先出现 activity 的 null 门。两种等价形状都算数 ——
      //   * 包裹式 `if (activity != null) { … requestPermission(activity …) }`
      //   * 早退式 `if (activity == null) { … return; }`（BUG-2098 起用这种）
      // 只断言其中一种字面量，换个等价写法就会假红（BUG-2098 就撞过一次）；
      // 只断言「文件里有 activity 判断」又太松，判断可能落在别的方法里。
      final int callAt = compact.indexOf('requestPermission(activity');
      expect(
        callAt,
        greaterThan(0),
        reason:
            'BUG-865 锚点不在了：找不到 requestPermission(activity …) 调用点，'
            '先修锚点再改断言',
      );
      final int early = compact.indexOf('if (activity == null)');
      final int wrapped = compact.indexOf('if (activity != null)');
      expect(
        (early >= 0 &&
                early < callAt &&
                balancedBlockFrom(compact, early).contains('return;') &&
                early + balancedBlockFrom(compact, early).length <= callAt) ||
            (wrapped >= 0 &&
                wrapped < callAt &&
                balancedBlockFrom(
                  compact,
                  wrapped,
                ).contains('requestPermission(activity')),
        isTrue,
        reason:
            'BUG-865: activity==null（副 engine）时权限弹窗须跳过，否则 '
            'ActivityCompat.requestPermissions 对 null NPE。',
      );
    },
  );
}
