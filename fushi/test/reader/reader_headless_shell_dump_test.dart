import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/reader_engine_js_fixture.dart';
import '../helpers/reader_engine_sources.dart';

/// 产物目录：`FUSHI_READER_SHELL_OUT`，不设是系统临时目录（探针从那里读）。设了它，heavy.dart 就让这次留在本机。
String _outDir() =>
    Platform.environment['FUSHI_READER_SHELL_OUT'] ?? Directory.systemTemp.path;

/// 无头复现辅助（TODO-1229 / BUG-594）：把**真实**分页 / 连续横排 mode 的引擎 JS（core +
/// mode 文件，见 `assets/reader_engine/manifest.json`）写到系统 temp，
/// 供 `tool/reader_pitch_headless/*.mjs`（headless Chrome）注入真 shell 复现章首插图跳变。
///
/// CI 跑不到真 WebView，故真实渲染层的「初始落插图页后被重锚二次跳到首文本」只能靠 headless
/// Chrome + 本 dump 复现。生成后跑：
///   FUSHI_READER_SHELL_OUT=<系统临时目录> flutter test test/reader/reader_headless_shell_dump_test.dart   # 生成 shell 到 temp
///   node tool/reader_pitch_headless/chapter_start_reanchor_probe.mjs # 复现/验证
///
/// 产物文件（systemTemp）：fushi_shell_paginated.html / fushi_shell_continuous.html
/// （另写 fushi_shell_fwd.html / fushi_shell_bwd.html 兼容既有 matrix_probe.mjs）。
/// 本测试永远 pass——它只是把真 shell 落盘，不断言渲染行为（那由 headless probe 断言）。
void main() {
  test('dump paginated + continuous horizontal shell to systemTemp', () {
    final String paginated = readerEngineModeJs(ReaderViewMode.paginated);
    final String continuous = readerEngineModeJs(ReaderViewMode.continuous);
    final String tmp = _outDir();
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      File(
        '$tmp/fushi_full_engine_${mode.storedName}.js',
      ).writeAsStringSync(ReaderEngineBundle.source(mode));
    }
    File('$tmp/fushi_shell_paginated.html').writeAsStringSync(paginated);
    File('$tmp/fushi_shell_continuous.html').writeAsStringSync(continuous);
    File('$tmp/fushi_shell_fwd.html').writeAsStringSync(paginated);
    File('$tmp/fushi_shell_bwd.html').writeAsStringSync(paginated);
    // BUG-2205：shell 已改成运行时工厂（`window.__fushiShells.<mode>(C)`），裸 shell 无法
    // 自举；另写完整引擎产物（含学习单位 JS + `__fushiInstallShell`），探针按真实装配
    // 顺序 `__fushiInstallShell(C)` 安装后自动 boot initialize。
    File(
      '$tmp/fushi_engine_paginated.html',
    ).writeAsStringSync(readerEngineShellScript(ReaderViewMode.paginated));
    File(
      '$tmp/fushi_engine_continuous.html',
    ).writeAsStringSync(readerEngineShellScript(ReaderViewMode.continuous));
    expect(paginated.contains('window.fushiReader'), isTrue);
    expect(continuous.contains('window.fushiReader'), isTrue);
  });

  // 竖排三种 view mode 的**生产**装配，供 `tcy_style_change_probe.mjs` 在真 Chromium 里走
  // 真实的「首次布局 → 揭幕 → 换样式」路径（BUG-6194）。每个 mode 一份
  // fushi_style_change_vertical_<mode>.json：
  // - bridge / engine：注入批的事件发送口与完整引擎源码（生产 evaluateJavascript 的同一份）；
  // - config：引擎 config（`readerEngineFixtureConfig`，探针只改视口尺寸）；
  // - baseCss：`ReaderContentStyles.css` 的基线；
  // - changes：只差一项设置（字号 / 主题 / 上边距）的 CSS 各配一条生产换样式调用
  //   （`beginStyleReanchorInvocation`）；commit 是随后的 `commitStyleReanchorInvocation`。
  test(
    'dump production vertical style-change fixtures to systemTemp',
    () async {
      final String tmp = _outDir();
      for (final ReaderViewMode mode in ReaderViewMode.values) {
        final FushiDatabase db = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(db.close);
        final ReaderSettings settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setWritingMode('vertical-rl');
        await settings.setViewMode(mode);
        final String baseCss = ReaderContentStyles.css(settings: settings);
        expect(baseCss, contains('vertical-rl'));
        final Map<String, String> changes = <String, String>{};
        void record(String name) {
          final String css = ReaderContentStyles.css(settings: settings);
          expect(css, isNot(baseCss), reason: '$name must change the css');
          changes[name] = ReaderPaginationScripts.beginStyleReanchorInvocation(
            jsonEncode(css),
          );
        }

        await settings.setFontSize(settings.fontSize + 4);
        record('font');
        await settings.setFontSize(settings.fontSize - 4);
        await settings.setTheme('dark-theme');
        record('theme');
        await settings.setTheme('light-theme');
        await settings.setMarginTop(settings.marginTop + 4);
        record('margin');
        File(
          '$tmp/fushi_style_change_vertical_${mode.storedName}.json',
        ).writeAsStringSync(
          jsonEncode(<String, Object>{
            'bridge': webViewEventBridgeScript(),
            'engine': ReaderEngineBundle.source(mode),
            'config': readerEngineFixtureConfig(mode).toJson(),
            'baseCss': baseCss,
            'changes': changes,
            'commit': ReaderPaginationScripts.commitStyleReanchorInvocation(),
          }),
        );
      }
    },
  );
}
