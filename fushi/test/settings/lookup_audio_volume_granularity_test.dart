import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show Expression;
import 'package:drift/drift.dart' hide Expression, isNotNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/material_settings_renderer.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/shortcut_scope.dart';

/// 查词音量滑条粒度（飞书 row57「查词音量的滑条也改成和有声书音量一样的」）：
/// 旧实现 divisions: 20（0–100% 共 20 档）= 拖动和方向键都是 5% 一跳，标题无读数。
/// 新契约与有声书音量行（TODO-037 / AudiobookVolumeSlider）同款：拖动 1% 一档
/// （divisions 100），键盘/手柄左右键 5% 一步（经 SettingsSliderItem.step 与档位
/// 解耦），标题带实时百分比读数 `查词音量 (95%)`（titleReadout，裸 title 不变）。
/// 持久化 key（lookup_audio_volume）/默认值（100）/播放链路（lookupAudioVolumeGain
/// → TtsChannel）不变，由 lookup_audio_volume_settings_test +
/// lookup_audio_volume_wiring_static_test 兜底；这里验证 UI 行为层的粒度契约。
void main() {
  FushiDatabase testDb() {
    return FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
  }

  /// 从真实 schema 里取出 lookup.audio_volume 这一条（保证测的是生产配置，
  /// 不是测试自拟副本），包成单行 destination：FushiFocusRoot 内只有这一个
  /// 焦点停靠点，ensureFocus 必然落在音量滑条上。
  SettingsDestination volumeOnlyDestination(SettingsContext settingsContext) {
    final SettingsSliderItem item = buildSettingsSchema(settingsContext)
        .expand((SettingsDestination d) => d.sections)
        .expand((SettingsSection s) => s.items)
        .whereType<SettingsSliderItem>()
        .firstWhere((SettingsSliderItem i) => i.id == 'lookup.audio_volume');
    return SettingsDestination(
      id: SettingsDestinationId.lookup,
      title: t.lookup_audio_volume,
      icon: Icons.volume_up_outlined,
      sections: <SettingsSection>[
        SettingsSection(items: <SettingsItem>[item]),
      ],
    );
  }

  /// 真实管线 harness：schema item → MaterialSettingsRenderer →
  /// AdaptiveSettingsSliderRow → Slider，refresh 走 setState（与真实设置页 /
  /// 阅读器快捷设置面板同语义），读数才能实时跟随。
  Widget buildHarness(AppModel appModel) {
    final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
    return ProviderScope(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
      child: MaterialApp(
        navigatorKey: navKey,
        theme: ThemeData.light(useMaterial3: true),
        builder: (BuildContext context, Widget? child) =>
            wrapWithGlobalNavigation(
              registry: defaultShortcutRegistry(),
              navigatorKey: navKey,
              child: child!,
            ),
        home: Scaffold(
          body: FushiFocusRoot(
            child: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) {
                return StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) {
                    final SettingsContext live = SettingsContext(
                      context: context,
                      ref: ref,
                      readerSource: ReaderFushiSource.instance,
                      refresh: () => setState(() {}),
                    );
                    return const MaterialSettingsRenderer().buildDetailContent(
                      settingsContext: live,
                      destination: volumeOnlyDestination(live),
                      shrinkWrap: true,
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  late FushiDatabase db;

  setUp(() async {
    db = testDb();
    MediaSource.setDatabase(db);
    final ReaderSettings readerSettings = ReaderSettings(db);
    await readerSettings.refreshFromDb();
    ReaderFushiSource.readerSettings = readerSettings;
  });

  tearDown(() async {
    ReaderFushiSource.readerSettings = null;
    await db.close();
  });

  group('lookup audio volume slider granularity', () {
    testWidgets('drag snaps to the 1% grid, not the old 5% grid', (
      WidgetTester tester,
    ) async {
      await ReaderFushiSource.instance.setLookupAudioVolume(50);
      await tester.pumpWidget(buildHarness(AppModel(testPlatformServices())));
      await tester.pump();

      final Slider slider = tester.widget<Slider>(
        glassUnwrap<Slider>(find.byType(Slider)),
      );
      expect(slider.min, 0);
      expect(slider.max, 100);
      expect(
        slider.divisions,
        100,
        reason: '0–100% 共 100 档 = 拖动 1% 一档（旧 20 档 = 5% 太粗）',
      );

      // 行为证明：从 50% 拖 +2.5% 轨道宽，divisions=100 吸附到 51–54 之间
      // 某个非 5 倍数；旧 divisions=20 只能落 50 或 55。
      final double width = tester.getSize(find.byType(Slider)).width;
      final double trackWidth = width - 48; // Material 轨道左右各 ~24 inset
      await tester.drag(find.byType(Slider), Offset(trackWidth * 0.025, 0));
      await tester.pump();

      final int volume = ReaderFushiSource.instance.lookupAudioVolume;
      expect(volume, isNot(50), reason: '拖动确实改了音量');
      expect(volume, inInclusiveRange(51, 54));
      expect(
        volume % 5,
        isNot(0),
        reason: '落点不是 5 的倍数 ⇒ 拖动档位确实细到 1%（旧 5% 网格给不出这个值）',
      );
    });

    testWidgets('arrow keys nudge 5% per press with live title readout', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(buildHarness(AppModel(testPlatformServices())));
      await tester.pump();

      // MD3 重设计：读数不再拼进标题「标题 (100%)」，而是常驻在滑条右侧的
      // 读数槽里（AdaptiveSettingsSliderRow._buildMd3）；契约不变——行内有
      // 实时百分比读数。
      expect(find.text(t.lookup_audio_volume), findsOneWidget);
      expect(
        find.text('100%'),
        findsOneWidget,
        reason: '行内带实时百分比读数（与有声书音量行同款）',
      );

      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.byType(Slider)),
      );
      controller.ensureFocus();
      await tester.pump();
      expect(controller.activeId, isNotNull, reason: '音量行注册为单一焦点停靠点');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      // onChanged 是异步的（await setLookupAudioVolume → 事务化 setPref
      // BUG-906，比旧两次裸 await 多一个异步回合），标题实时读数经
      // notifyReaderSettingsChanged 在 await 之后重建；pumpAndSettle 排空该
      // 异步写 + 重建，单次 pump 会漏掉读数刷新（值已同步进 _cache 故不受影响）。
      await tester.pumpAndSettle();
      expect(
        ReaderFushiSource.instance.lookupAudioVolume,
        95,
        reason: '左方向键 = -5%（键步经 step 与 1% 拖动档位解耦）',
      );
      expect(find.text('95%'), findsOneWidget, reason: '实时读数跟随（没有读数细步进等于白调）');

      // clamp 在 100% 不过冲。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(ReaderFushiSource.instance.lookupAudioVolume, 100);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(ReaderFushiSource.instance.lookupAudioVolume, 95);

      // 持久化往返：新 ReaderSettings 从 DB 重读得到同一个值。
      final ReaderSettings restored = ReaderSettings(db);
      await restored.refreshFromDb();
      expect(restored.lookupAudioVolume, 95);
    });

    testWidgets('D-pad left/right adjusts by the same 5% step', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(buildHarness(AppModel(testPlatformServices())));
      await tester.pump();

      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.byType(Slider)),
      );
      controller.ensureFocus();
      await tester.pump();

      expect(
        Actions.maybeInvoke<GamepadButtonIntent>(
          controller.activeContext!,
          const GamepadButtonIntent(GamepadButton.dpadLeft),
        ),
        isTrue,
        reason: 'D-pad 左右被音量行消费（不移动焦点）',
      );
      await tester.pump();
      expect(ReaderFushiSource.instance.lookupAudioVolume, 95);

      Actions.maybeInvoke<GamepadButtonIntent>(
        controller.activeContext!,
        const GamepadButtonIntent(GamepadButton.dpadRight),
      );
      await tester.pump();
      expect(ReaderFushiSource.instance.lookupAudioVolume, 100);
    });
  });

  group('source guard (anti-regression)', () {
    test('schema keeps the fine-grained lookup volume contract', () {
      final DartSource lookupAst = DartSource.library(
        'lib/src/settings/settings_schema_lookup.dart',
      );
      final List<Expression> matches =
          callsNamed(lookupAst.unit, 'SettingsSliderItem')
              .where(
                (Expression e) => sameCode(
                  namedArgumentsOf(e)['id']?.toSource() ?? '',
                  "'lookup.audio_volume'",
                ),
              )
              .toList();
      expect(matches, hasLength(1));
      final String block = lookupAst.code(matches.single);

      expect(
        block,
        contains('divisions: 100'),
        reason: '拖动必须保持 1% 一档（与有声书音量行同款粒度）',
      );
      expect(block, contains('step: 5'), reason: '键盘/手柄步进必须保持 5%（与拖动档位解耦）');
      expect(block, contains('titleReadout: true'), reason: '标题必须保留实时百分比读数');
      expect(
        block,
        isNot(contains('divisions: 20')),
        reason: '旧的 5% 粗粒度档位不得回潮',
      );
    });

    test(
      'shared schema widget passes step + readout through to the slider row',
      () {
        // _slider 已从两个渲染器收口到共享 settings_schema_widgets（单一位置），
        // material/cupertino 都复用它，故 step/readout 接线只需在共享文件断言一次。
        final String shared = File(
          'lib/src/settings/settings_schema_widgets.dart',
        ).readAsStringSync();
        // 两种提交语义已收口到同一个有状态载体（_CommitOnReleaseSlider，BUG-3174
        // 滑条跟手），局部变量名是 item。
        expect(
          shared,
          contains('step: item.step'),
          reason: '共享 schema widget 必须把 SettingsSliderItem.step 传给滑条行',
        );
        expect(
          shared,
          contains(
            'readout: item.titleReadout ? '
            'item.label?.call(value) : null',
          ),
          reason: '共享 schema widget 必须把 titleReadout 投影成标题读数',
        );
      },
    );
  });
}
