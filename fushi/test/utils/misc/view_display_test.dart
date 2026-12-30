// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

// tests-for-changes: ci/patches/hosted/liquid_glass_widgets-1.30.0/**

import 'dart:io';
import 'dart:ui' show Display, FlutterView, FragmentProgram, PlatformDispatcher;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/web_video_hosting_default.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';
import 'package:fushi/src/utils/misc/view_display.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show
        AdaptiveLiquidGlassLayer,
        GlassAdaptiveScope,
        GlassQuality,
        LiquidGlassLayer;
// 库不导出渲染对象；要读的是它最后拿到的刷新率。
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/liquid_glass_layer.dart'
    show RenderLiquidGlassLayer;
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/engine/multi_shader_builder.dart'
    show MultiShaderBuilder;
import 'package:material_ui/material_ui.dart';

import '../../helpers/product_source_roots.dart';
import '../../helpers/source_corpus.dart';
import '../../helpers/source_mask.dart';
import '../../helpers/unlisted_display_view.dart';

/// BUG-6232：读「窗口在哪块显示器上」只经 `view_display.dart`（玻璃库不能反向依赖 app，
/// 补丁在库内另有一份同语义的 `lib/src/utils/view_display.dart`）。
void main() {
  final FakeDisplay small = FakeDisplay(
    size: const Size(1920, 1080),
    refreshRate: 75,
  );
  final FakeDisplay large = FakeDisplay(
    size: const Size(3840, 2160),
    refreshRate: 144,
  );
  Display missing() => const <int, Display>{}[0]!;

  test('查得到就用视图自己的显示器，不看别的', () {
    final _FakeView view = _FakeView(() => small, <Display>[large, small]);
    expect(displayOfView(view), same(small));
    expect(displayRefreshRateOfView(view), 75);
    expect(displaySizeOfView(view), const Size(1920, 1080));
  });

  test('查不到（release 空断言 / debug assert）退到最大的已知显示器', () {
    for (final Display Function() read in <Display Function()>[
      missing,
      () => throw AssertionError(),
    ]) {
      final _FakeView view = _FakeView(read, <Display>[small, large]);
      expect(displayOfView(view), same(large));
      expect(displayRefreshRateOfView(view), 144);
      expect(displaySizeOfView(view), const Size(3840, 2160));
    }
  });

  test('一块显示器都不知道：60 Hz、零尺寸', () {
    final _FakeView view = _FakeView(missing, const <Display>[]);
    expect(displayOfView(view), isNull);
    expect(displayRefreshRateOfView(view), kFallbackDisplayRefreshRate);
    expect(displaySizeOfView(view), Size.zero);
    expect(displayRefreshRateOfView(null), kFallbackDisplayRefreshRate);
  });

  test('无效刷新率按 60 Hz', () {
    for (final double rate in <double>[0, -1, double.nan, double.infinity]) {
      final FakeDisplay display = FakeDisplay(
        size: const Size(1, 1),
        refreshRate: rate,
      );
      expect(
        displayRefreshRateOfView(_FakeView(() => display, <Display>[display])),
        kFallbackDisplayRefreshRate,
      );
    }
  });

  test('无关异常不吞', () {
    final _FakeView view = _FakeView(
      () => throw StateError('unrelated'),
      <Display>[small],
    );
    expect(() => displayOfView(view), throwsStateError);
  });

  // 滚轮用例放在这里而不是 smooth_wheel_scroll_scope_test.dart：那份按平台分支，调度器只派给
  // Windows 节点；这个根因与平台无关，任何节点都该能验。
  for (final UnlistedDisplayMode mode in UnlistedDisplayMode.values) {
    group('窗口所在显示器不在引擎显示器表里（${mode.name}）', () {
      testWidgets('滚轮照常补间到位', (WidgetTester tester) async {
        final ScrollController controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          View(
            view: UnlistedDisplayView(tester.view, mode: mode),
            child: MaterialApp(
              builder: (BuildContext context, Widget? child) =>
                  SmoothWheelScrollScope(child: child!),
              home: ListView(
                controller: controller,
                children: const <Widget>[SizedBox(height: 30000)],
              ),
            ),
          ),
          wrapWithView: false,
        );

        Future<void> tick() async {
          await tester.sendEventToBinding(
            const PointerScrollEvent(
              position: Offset(20, 20),
              scrollDelta: Offset(0, 120),
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }

        await tick();
        await tester.pump(const Duration(milliseconds: 40));
        expect(tester.takeException(), isNull);
        expect(
          controller.offset,
          allOf(greaterThan(0.0), lessThan(120.0)),
          reason: '仍走补间，不是退回瞬移',
        );
        await tick();
        await tester.pumpAndSettle();
        expect(controller.offset, 240);
      });

      testWidgets('网页视频播放方式预判取已知显示器', (WidgetTester tester) async {
        final Size known = tester.view.platformDispatcher.displays.single.size;
        late double webVideoHeight;
        await tester.pumpWidget(
          View(
            view: UnlistedDisplayView(tester.view, mode: mode),
            child: Builder(
              builder: (BuildContext context) {
                webVideoHeight = webVideoDisplayHeightPx(context);
                return const SizedBox.shrink();
              },
            ),
          ),
          wrapWithView: false,
        );
        expect(known.isEmpty, isFalse);
        expect(webVideoHeight, known.height);
      });

      testWidgets('高级档玻璃层照常建出来，刷新率取已知显示器', (WidgetTester tester) async {
        // 测试引擎不是 Impeller，不打开这个开关就建不到真机走的那棵树。
        LiquidGlassLayer.debugShaderFilterSupported = true;
        addTearDown(() => LiquidGlassLayer.debugShaderFilterSupported = null);
        // 库在 FLUTTER_TEST 下按「测的是库自己」取不带包前缀的着色器名，应用里要补上。
        MultiShaderBuilder.debugAssetLoaderForTesting = (String key) =>
            FragmentProgram.fromAsset('packages/liquid_glass_widgets/$key');
        addTearDown(MultiShaderBuilder.resetForTesting);
        final TestDisplay known = tester.platformDispatcher.displays.single
          ..refreshRate = 144;
        addTearDown(known.resetRefreshRate);
        const Key content = ValueKey<String>('glass-content');
        await tester.pumpWidget(
          View(
            view: UnlistedDisplayView(tester.view, mode: mode),
            child: const MaterialApp(
              home: AdaptiveLiquidGlassLayer(
                quality: GlassQuality.premium,
                child: SizedBox(key: content),
              ),
            ),
          ),
          wrapWithView: false,
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(content), findsOneWidget);
        expect(
          tester.allRenderObjects
              .whereType<RenderLiquidGlassLayer>()
              // 不带渲染对象的组件会报出同一个下层对象。
              .toSet()
              .single
              .displayRefreshRate,
          144,
        );
      });

      testWidgets('GlassAdaptiveScope 挂载与窗口度量变化都不抛', (
        WidgetTester tester,
      ) async {
        const Key content = ValueKey<String>('scoped-content');
        await tester.pumpWidget(
          View(
            view: UnlistedDisplayView(tester.view, mode: mode),
            child: const MaterialApp(
              home: GlassAdaptiveScope(child: SizedBox(key: content)),
            ),
          ),
          wrapWithView: false,
        );
        expect(tester.takeException(), isNull);
        tester.binding.handleMetricsChanged();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(content), findsOneWidget);
      });
    });
  }

  group('守卫：不直接读 FlutterView.display', () {
    // 接收者是视图（view / views.first / implicitView / View.of(...) …），或读的是
    // Display 才有的字段。
    final RegExp directRead = RegExp(
      r'(?:[vV]iew|\bviews\s*\.\s*(?:first|last|single)(?:OrNull)?'
      r'|\bView\s*\.\s*(?:of|maybeOf)\s*\([^()]*\))\s*[?!]?\s*\.\s*display\b'
      r'|\.\s*display\s*\.\s*(?:refreshRate|devicePixelRatio|size)\b',
    );

    test('正则认得出历史上的全部写法，不误伤同名字段', () {
      for (final String bad in <String>[
        'View.maybeOf(context)?.display.refreshRate',
        'views\n          .firstOrNull\n          ?.display\n          .refreshRate',
        'view.display.size',
        'View.of(context).display',
        'final Display d = implicitView!.display;',
      ]) {
        expect(directRead.hasMatch(bad), isTrue, reason: bad);
      }
      for (final String ok in <String>[
        'row.display',
        'SrsVisualSize.display',
        'style.display == SrsHtmlDisplay.none',
        'view.displayFeatures',
        'dispatcher.displays',
      ]) {
        expect(directRead.hasMatch(ok), isFalse, reason: ok);
      }
    });

    test('产品代码只有 view_display.dart 读它', () {
      final List<String> offenders = <String>[
        for (final SourceFile file in productDartSources())
          if (directRead.hasMatch(file.maskedCode)) file.path,
      ];
      expect(
        offenders,
        <String>['lib/src/utils/misc/view_display.dart'],
        reason:
            '显示器不在引擎的表里时 FlutterView.display 会抛，改用 displayOfView / '
            'displayRefreshRateOfView / displaySizeOfView',
      );
    });

    test('打过补丁的玻璃库只有它自己的 view_display.dart 读它', () {
      // 扫编进 app 的完整副本（上游归档 + 补丁），不只扫补丁目录：上游没被补丁盖住的文件、
      // 升级后新出现的裸读也要红。
      const String root =
          '../.dart_tool/fushi_patched/liquid_glass_widgets/lib';
      final List<File> sources = <File>[
        for (final File f in Directory(
          root,
        ).listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart')) f,
      ];
      expect(sources.length, greaterThan(100), reason: '扫描面空了');
      final List<String> offenders = <String>[
        for (final File f in sources)
          if (directRead.hasMatch(maskCommentsAndStrings(f.readAsStringSync())))
            f.path.replaceAll(r'\', '/').substring(root.length + 1),
      ];
      expect(
        offenders,
        <String>['src/utils/view_display.dart'],
        reason:
            '升级 liquid_glass_widgets 后把新的裸读一并换成库内的 displayRefreshRateOfView'
            '（ci/patches/hosted/liquid_glass_widgets-<版本>/）',
      );
    });
  });
}

class _FakeView extends Fake implements FlutterView {
  _FakeView(this._read, List<Display> displays)
    : platformDispatcher = _FakeDispatcher(displays);

  final Display Function() _read;

  @override
  final PlatformDispatcher platformDispatcher;

  @override
  Display get display => _read();
}

class _FakeDispatcher extends Fake implements PlatformDispatcher {
  _FakeDispatcher(this.displays);

  @override
  final List<Display> displays;
}
