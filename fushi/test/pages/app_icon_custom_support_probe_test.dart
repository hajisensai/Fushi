import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/miscellaneous_settings_page.dart'
    show AppIconPresetGrid;
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/utils/misc/app_icon_apply.dart'
    show appIconCustomSupported, loadAppIconCustomSupport;
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';

/// BUG-5869 / BUG-5870：「能否自定义应用图标」的探测挂在 `AppIconPresetGrid.initState`
/// 上，Windows 分支没有 await，探测结果在父级 build 期同步写进全局
/// [appIconCustomSupported]，监听它的分组脚注 builder 被构建期标脏
/// （`setState() or markNeedsBuild() called during build`）。
///
/// 根本解：探测收进启动装配（`main.dart`，runApp 之前探一次），widget 只读不探。
/// 用 [debugHostPlatformOverride] 把宿主钉成 Windows，任何宿主上都走那条同步分支。
void main() {
  setUp(() => debugHostPlatformOverride = HostPlatform.windows);
  tearDown(() => debugHostPlatformOverride = null);

  testWidgets('mounting the app icon grid under a listener of the capability '
      'never publishes it during build', (WidgetTester tester) async {
    final MemoryHost host = await openMemoryHost(tester: tester);
    int notifications = 0;
    void onChanged() => notifications++;
    appIconCustomSupported.addListener(onChanged);
    addTearDown(() => appIconCustomSupported.removeListener(onChanged));

    await tester.pumpWidget(
      memoryHostScope(
        host,
        MaterialApp(
          home: Scaffold(
            // 与「外观 › 应用图标」分组同形：父级监听能力判据，网格在它的子树里挂载。
            body: ValueListenableBuilder<bool>(
              valueListenable: appIconCustomSupported,
              builder: (BuildContext context, bool supported, Widget? _) =>
                  Column(
                    children: <Widget>[
                      Text('custom: $supported'),
                      const Expanded(child: AppIconPresetGrid()),
                    ],
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(notifications, 0, reason: '网格只读 appIconCustomSupported，探测归启动装配');
  });

  test(
    'the startup probe publishes the capability (Windows: always)',
    () async {
      expect(await loadAppIconCustomSupport(), isTrue);
      expect(appIconCustomSupported.value, isTrue);
    },
  );
}
