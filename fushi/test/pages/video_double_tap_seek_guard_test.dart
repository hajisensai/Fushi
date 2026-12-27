import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

import 'video_fushi_page_source_corpus.dart';

/// 源码守卫 (TODO-172/BUG-230 + TODO-173/BUG-231)。
///
/// media_kit 控制条 / 竖滑手势 / 双击分区都跑不了 headless（与
/// `video_orientation_fullscreen_guard_test.dart` 同范式：屏幕方向 / 全屏路由 /
/// hover / tap 手势无法在 widget 测试里真实驱动），故用静态扫描守卫钉住三件事：
///
/// 172: `_mobileControlsTheme` 显式把 `verticalGestureSensitivity` 设成 > media_kit
///      默认 100 的常量（亮度/音量竖滑灵敏度降下来），桌面无此手势不设。
/// 173: `_handleVideoPointerUp` 双击命中后按 `event.position` 的 dx 分区
///      （`_handleDoubleTapSeek`），左/右区 seek/跳句、**中带保留 BUG-221 的暂停/全屏**；
///      `_handleDoubleTapSeek` 读取 [doubleTapSeekSeconds] 配置 + 用 globalToLocal 拿
///      本地 dx + 调既有 seek/跳句原语；设置面板有「双击快进步长」行。
/// 源码扫描的归一化：压掉全部空白，并把 tall-style 拆行补出来的尾随逗号
/// （`,)`）收回 `)`。钉调用形态本身，不钉它当天被 dart format 排成什么样。
String _flat(String v) =>
    v.replaceAll(RegExp(r'\s+'), '').replaceAll(',)', ')');

void main() {
  late String pageSrc;
  // TODO-590 batch11：两套 controls 主题已搬到 controls_theme.part.dart，针对主题方法体
  // 的断言改读「合并语料」（主壳 + 全部 part）；仍在主壳的 _handleVideoPointerUp /
  // _handleDoubleTapSeek / 静态常量断言继续读单文件 pageSrc。
  late String pageCorpus;
  // 阶段B：「双击快进步长」行声明移入 settings_schema_video.dart
  // （'video.playback.double_tap'），sheet 只投影 schema，故守卫改读 schema 源。
  late String schemaSrc;

  setUpAll(() {
    pageSrc = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();
    pageCorpus = readVideoFushiSource();
    schemaSrc = File(
      'lib/src/settings/settings_schema_video.dart',
    ).readAsStringSync();
  });

  String bodyFromBrace(String source, int start, int braceStart, String label) {
    int depth = 0;
    for (int i = braceStart; i < source.length; i++) {
      final String ch = source[i];
      if (ch == '{') depth++;
      if (ch == '}') {
        depth--;
        if (depth == 0) return source.substring(start, i + 1);
      }
    }
    fail('方法体大括号未闭合: $label');
  }

  /// 取一个方法体（含起始签名行到匹配的收尾大括号），大括号配对避免误截嵌套闭包。
  /// [signature] 须以 `{` 结尾（函数体起始花括号即签名最后一个字符）。
  String methodBody(String source, String signature) {
    final int start = source.indexOf(signature);
    expect(start, greaterThanOrEqualTo(0), reason: '找不到方法签名: $signature');
    final int braceStart = start + signature.length - 1;
    return bodyFromBrace(source, start, braceStart, signature);
  }

  /// 按「方法名前缀 [namePrefix]（如 `bool _foo(`）」定位起点，再向后找参数列表收尾
  /// 后函数体起始的第一个 `{`，避免 dart format 把参数折行后单行签名匹配不到。
  /// 仅用于参数列表本身不含 `{` 的方法（命名参数 `{}` 会误命中）。
  String methodBodyByName(String source, String namePrefix) {
    final int start = source.indexOf(namePrefix);
    expect(start, greaterThanOrEqualTo(0), reason: '找不到方法名前缀: $namePrefix');
    final int braceStart = source.indexOf('{', start);
    expect(
      braceStart,
      greaterThanOrEqualTo(0),
      reason: '找不到函数体起始 {: $namePrefix',
    );
    return bodyFromBrace(source, start, braceStart, namePrefix);
  }

  group('TODO-172/BUG-230: 竖滑灵敏度降下来', () {
    test('常量 _videoVerticalGestureSensitivity 存在且 > media_kit 默认 100', () {
      // 初值按语法树取（注释掉的同名诱饵不算；找不到 / 多处直接 fail）。
      expect(
        numericValue(
          DartSource.file(
            'lib/src/pages/implementations/video_fushi_page.dart',
          ).initializer('_videoVerticalGestureSensitivity'),
        ),
        greaterThan(100.0),
        reason: 'verticalGestureSensitivity 必须 > 默认 100 才更不敏感（值越大越钝）',
      );
    });

    test('_mobileControlsTheme 把该常量传给 MaterialVideoControlsThemeData', () {
      final String body = methodBodyByName(
        pageCorpus,
        'MaterialVideoControlsThemeData _mobileControlsTheme(',
      );
      // TODO-590 batch11：搬进 controls_theme.part 后，static const 引用全限定为
      // `_VideoFushiPageState._videoVerticalGestureSensitivity`（extension 不能裸名解析
      // host class 的 static 成员）；全限定后超 80 列被 dart format 折成两行，故分段断言
      // `verticalGestureSensitivity:` 命名参数 + 其取值是该全限定 static const。
      expect(
        body.contains('verticalGestureSensitivity:') &&
            body.contains(
              '_VideoFushiPageState._videoVerticalGestureSensitivity,',
            ),
        isTrue,
        reason: '移动控制条主题必须设 verticalGestureSensitivity（TODO-172）',
      );
    });

    test('桌面 _desktopControlsTheme 只为触屏竖滑设同一灵敏度常量（鼠标无此手势）', () {
      // 2026-10-05：桌面触屏（Surface）复用移动端竖滑口径，fork 的
      // TouchSwipeGestureLayer 只认 touch / stylus 指针；灵敏度取同一常量。
      final String body = methodBodyByName(
        pageCorpus,
        'MaterialDesktopVideoControlsThemeData _desktopControlsTheme(',
      );
      expect(
        body.contains('verticalGestureSensitivity:') &&
            body.contains(
              '_VideoFushiPageState._videoVerticalGestureSensitivity,',
            ),
        isTrue,
        reason: '桌面触屏竖滑必须与移动端同一灵敏度常量',
      );
      expect(
        body.contains('touchVolumeGesture: _asbConfig.volumeSwipeGesture'),
        isTrue,
        reason: '桌面触屏竖滑音量受同一用户开关控制',
      );
    });
  });

  group('TODO-173/BUG-231: 双击左右快进 + 中带保留暂停/全屏', () {
    test('_handleVideoPointerUp 双击命中后先按 dx 分区（早返回），再走平台分流', () {
      // 三个 indexOf 互相比较先后，整段切到同一个归一化空间里偏移才可比。
      final String body = _flat(
        methodBody(
          pageSrc,
          'void _handleVideoPointerUp(PointerUpEvent event) {',
        ),
      );
      final int seekIdx = body.indexOf(
        _flat('_handleDoubleTapSeek(controlsContext, event.position)'),
      );
      expect(
        seekIdx,
        greaterThanOrEqualTo(0),
        reason: '双击命中后必须先尝试 _handleDoubleTapSeek 左右分区（命中则早返回）',
      );
      final int handledReturnIdx = body.indexOf(
        _flat('if (doubleTapHandled) return;'),
        seekIdx,
      );
      expect(
        handledReturnIdx,
        greaterThan(seekIdx),
        reason: '_handleDoubleTapSeek 命中左/右区后必须早返回',
      );
      // 分区判定必须排在平台分流（BUG-221 暂停/全屏）之前。
      final int platformBranch = body.indexOf(
        _flat('resolveVideoDoubleTapCenterAction('),
      );
      expect(
        platformBranch,
        greaterThan(seekIdx),
        reason: '左右分区早返回必须排在平台暂停/全屏分流之前（中带才落到分流）',
      );
    });

    test('中带按平台 + 指针类型分流（移动 / 桌面触屏 playOrPause，桌面鼠标全屏）—不破坏 149', () {
      // 2026-10-05：桌面触屏（Surface）双击落空改为与移动端一致的播放/暂停，判据收进
      // 纯函数 resolveVideoDoubleTapCenterAction（行为由
      // test/media/video/video_double_tap_center_action_test.dart 逐项覆盖），这里只钉
      // 页面把三个输入如实喂进去、并把两种动作落到既有原语上。
      final String body = _flat(
        methodBody(
          pageSrc,
          'void _handleVideoPointerUp(PointerUpEvent event) {',
        ),
      );
      expect(
        body.contains(
          _flat(
            'resolveVideoDoubleTapCenterAction('
            'desktopControls: _isDesktopVideoControls,'
            'touchLikePointer: isTouchLikePointerKind(event.kind),'
            'doubleTapTogglesPlayback: _asbConfig.doubleTapTogglesPlayback',
          ),
        ),
        isTrue,
        reason: '中带分流必须按平台、指针类型与双击暂停开关判定',
      );
      final int fullscreenCase = body.indexOf(
        'caseVideoDoubleTapCenterAction.toggleFullscreen:',
      );
      final int playbackCase = body.indexOf(
        'caseVideoDoubleTapCenterAction.togglePlayback:',
      );
      expect(fullscreenCase, greaterThanOrEqualTo(0));
      expect(playbackCase, greaterThan(fullscreenCase));
      expect(
        body.indexOf(
          _flat('_toggleVideoFullscreen(controlsContext)'),
          fullscreenCase,
        ),
        lessThan(playbackCase),
        reason: '全屏分支必须切 _toggleVideoFullscreen',
      );
      expect(
        body.indexOf(
          _flat(
            'unawaited(_controller?.playOrPause() ?? '
            'Future<void>.value());',
          ),
          playbackCase,
        ),
        greaterThan(playbackCase),
        reason: '播放分支必须 = playOrPause（149 双击暂停不破坏）',
      );
    });

    test('_handleDoubleTapSeek 读配置 + globalToLocal 拿 dx 三等分 + 调既有原语', () {
      final String body = methodBodyByName(
        pageSrc,
        'bool _handleDoubleTapSeek(',
      );
      // 读双击行为配置。
      expect(
        body.contains('_asbConfig.doubleTapSeekSeconds'),
        isTrue,
        reason: '必须读 doubleTapSeekSeconds 配置驱动分区行为',
      );
      // 0=关：整体跳过分区（向后兼容默认，双击仍走暂停/全屏）。
      expect(
        body.contains('if (action == 0) return false;'),
        isTrue,
        reason: '配置 0=关时必须早返回 false（交回平台分流，不分区）',
      );
      // 用本地坐标拿 dx + 宽度分区（globalToLocal）。
      expect(
        body.contains('globalToLocal(globalPosition).dx'),
        isTrue,
        reason: '必须用 globalToLocal 把双击点换本地 dx',
      );
      expect(
        body.contains('resolveVideoDoubleTapZone(') &&
            body.contains('percent: _asbConfig.doubleTapZonePercent'),
        isTrue,
        reason: '分区必须走纯函数 resolveVideoDoubleTapZone 并读用户选的宽度',
      );
      // 中带落空 → 交回平台分流。
      expect(
        body.contains('if (zone == VideoDoubleTapZone.center) return false;'),
        isTrue,
        reason: '中带（既非左也非右）必须返回 false 交回平台分流',
      );
      // 字幕模式调跳句、秒数模式调相对 seek（复用既有原语，不重造）。
      expect(
        body.contains('_skipCueAndPokeControls(forward: forward)'),
        isTrue,
        reason: '字幕模式必须调既有 _skipCueAndPokeControls 跳句',
      );
      expect(
        body.contains('_seekRelative(deltaMs)'),
        isTrue,
        reason: '秒数模式必须调既有 _seekRelative 相对快进/快退',
      );
      // 字幕哨兵走具名常量，不用裸 magic number。
      expect(
        body.contains('VideoAsbplayerConfig.kDoubleTapSubtitle'),
        isTrue,
        reason: '字幕哨兵必须用具名常量 kDoubleTapSubtitle',
      );
    });

    test('schema 有「双击快进步长」行（video.playback.double_tap）并投影进 playback 分类', () {
      // 阶段B：行声明移入 settings_schema_video.dart，面板按 VideoPlacement 投影
      // 渲染；守卫改锁 schema 声明（保护不变：有该行、写 doubleTapSeekSeconds、
      // 字幕哨兵用具名常量、经双路写穿即时回调 + 落盘）。
      final int start = schemaSrc.indexOf("id: 'video.playback.double_tap'");
      expect(
        start,
        greaterThanOrEqualTo(0),
        reason: '缺双击快进步长行声明 video.playback.double_tap',
      );
      final int end = schemaSrc.indexOf("id: '", start + 1);
      expect(end, greaterThan(start));
      final String body = schemaSrc.substring(start, end);
      expect(
        body.contains('VideoPlacement(group: VideoGroup.playback'),
        isTrue,
        reason: '双击快进步长行必须投影进播放页面板 playback 分类',
      );
      expect(
        body.contains('doubleTapSeekSeconds:'),
        isTrue,
        reason: 'onChanged 必须 copyWith(doubleTapSeekSeconds:) 落盘',
      );
      expect(
        body.contains('commitVideoAsbConfig('),
        isTrue,
        reason: '必须经 commitVideoAsbConfig 双路写穿（host 即时回调 / 无 host 落 pref）',
      );
      expect(
        body.contains('VideoAsbplayerConfig.kDoubleTapSubtitle'),
        isTrue,
        reason: '字幕选项必须用具名哨兵常量',
      );
    });
  });

  group('点击画面播放/暂停开关（tapTogglesPlayback）与双击暂停开关', () {
    // 钉源码不变量：
    // ① 桌面 theme 写 `playAndPauseOnTap: _asbConfig.tapTogglesPlayback`（不得回到
    //    硬编码 `playAndPauseOnTap: true`）；
    // ② 触屏双击中带的暂停由**独立的** `doubleTapTogglesPlayback` 门控，不再读
    //    鼠标单击那个 `tapTogglesPlayback`（BUG-3310：配置跨设备同步，电脑关单击暂停
    //    会把手机双击暂停一起静默关掉）；
    // ③ 两个开关在 schema 各有一行并经 `commitVideoAsbConfig` 落盘；单击开关只在
    //    桌面可见（移动端单击从不改播放态，露出来是假开关）。
    test('桌面 theme 的 playAndPauseOnTap 读用户配置，不硬编码 true', () {
      final String body = methodBody(
        pageCorpus,
        'MaterialDesktopVideoControlsThemeData _desktopControlsTheme(',
      );
      expect(
        body.contains('playAndPauseOnTap: _asbConfig.tapTogglesPlayback'),
        isTrue,
        reason: '桌面单击暂停必须由 _asbConfig.tapTogglesPlayback 驱动',
      );
      expect(
        body.contains('playAndPauseOnTap: true'),
        isFalse,
        reason: '不得把桌面单击暂停写死为 true（用户关不掉）',
      );
    });

    test('双击中带的播放/暂停只受双击开关门控，不读鼠标单击开关（BUG-3310）', () {
      // 门控已收进 resolveVideoDoubleTapCenterAction（开关关 → none，鼠标全屏分支
      // 排在门控之前），纯函数测试逐项覆盖；这里钉页面传入的是双击开关。
      final String body = methodBody(
        pageSrc,
        'void _handleVideoPointerUp(PointerUpEvent event) {',
      );
      expect(
        body.contains(
          'doubleTapTogglesPlayback: _asbConfig.doubleTapTogglesPlayback',
        ),
        isTrue,
        reason: '中带暂停必须受 doubleTapTogglesPlayback 门控',
      );
      expect(
        body.contains('_asbConfig.tapTogglesPlayback'),
        isFalse,
        reason: 'BUG-3310：双击判定不得再读跨设备同步的鼠标单击开关',
      );
    });

    test('schema 有「双击画面播放/暂停」行并经双路写穿落盘、全平台可见', () {
      final int start = schemaSrc.indexOf(
        "id: 'video.playback.double_tap_toggles_playback'",
      );
      expect(
        start,
        greaterThanOrEqualTo(0),
        reason: '缺双击暂停开关行 video.playback.double_tap_toggles_playback',
      );
      final int end = schemaSrc.indexOf("id: '", start + 1);
      expect(end, greaterThan(start));
      final String body = schemaSrc.substring(start, end);
      expect(
        body.contains('VideoPlacement(group: VideoGroup.playback'),
        isTrue,
      );
      expect(
        body.contains('doubleTapTogglesPlayback:'),
        isTrue,
        reason: 'onChanged 必须 copyWith(doubleTapTogglesPlayback:) 落盘',
      );
      expect(body.contains('commitVideoAsbConfig('), isTrue);
      // 移动端与桌面触屏都真实生效，不得按平台隐藏。
      expect(body.contains('visible:'), isFalse);
    });

    test('schema 有「点击画面播放/暂停」行并经双路写穿落盘', () {
      final int start = schemaSrc.indexOf(
        "id: 'video.playback.tap_toggles_playback'",
      );
      expect(
        start,
        greaterThanOrEqualTo(0),
        reason: '缺点击画面播放/暂停开关行 video.playback.tap_toggles_playback',
      );
      final int end = schemaSrc.indexOf("id: '", start + 1);
      expect(end, greaterThan(start));
      final String body = schemaSrc.substring(start, end);
      expect(
        body.contains('VideoPlacement(group: VideoGroup.playback'),
        isTrue,
        reason: '该行必须投影进播放页面板 playback 分类',
      );
      expect(
        body.contains('tapTogglesPlayback:'),
        isTrue,
        reason: 'onChanged 必须 copyWith(tapTogglesPlayback:) 落盘',
      );
      expect(
        body.contains('commitVideoAsbConfig('),
        isTrue,
        reason: '必须经 commitVideoAsbConfig 双路写穿（host 即时回调 / 无 host 落 pref）',
      );
      // BUG-3310：只管桌面鼠标单击，移动端无任何效果 → 只在桌面可见。
      expect(
        body.contains('visible: (_) => isDesktopPlatform'),
        isTrue,
        reason: '鼠标单击开关在移动端是假开关，必须只在桌面可见',
      );
    });
  });

  group('issue #1525: 竖滑调亮度 / 音量手势开关', () {
    // 竖滑手势跑不了 headless，钉两条源码不变量：① 移动 theme 的 volumeGesture /
    // brightnessGesture 读用户配置（不得回到硬编码 true / 只看 canControl）；② schema
    // 两行经 commitVideoAsbConfig + copyWith 落盘、仅移动端可见。
    test('_mobileControlsTheme 两个竖滑手势读 _asbConfig 开关', () {
      final String body = _flat(
        methodBodyByName(
          pageCorpus,
          'MaterialVideoControlsThemeData _mobileControlsTheme(',
        ),
      );
      expect(
        body.contains('volumeGesture:_asbConfig.volumeSwipeGesture,'),
        isTrue,
        reason: '右半区竖滑调音量必须受 volumeSwipeGesture 开关控制',
      );
      expect(
        body.contains(
          'brightnessGesture:_brightness.canControl'
          '&&_asbConfig.brightnessSwipeGesture,',
        ),
        isTrue,
        reason: '左半区竖滑调亮度必须同时受平台能力与 brightnessSwipeGesture 开关控制',
      );
      expect(
        body.contains('volumeGesture:true'),
        isFalse,
        reason: '不得把音量竖滑写死为开（用户关不掉）',
      );
    });

    for (final (String id, String field) in <(String, String)>[
      ('video.playback.brightness_swipe_gesture', 'brightnessSwipeGesture'),
      ('video.playback.volume_swipe_gesture', 'volumeSwipeGesture'),
    ]) {
      test('schema 行 $id 经双路写穿落盘、仅移动端可见', () {
        final int start = schemaSrc.indexOf("id: '$id'");
        expect(start, greaterThanOrEqualTo(0), reason: '缺设置行 $id');
        final int end = schemaSrc.indexOf("id: '", start + 1);
        expect(end, greaterThan(start));
        final String body = schemaSrc.substring(start, end);
        expect(
          body.contains('VideoPlacement(group: VideoGroup.playback'),
          isTrue,
          reason: '该行必须投影进播放页面板 playback 分类',
        );
        expect(body.contains('.$field'), isTrue, reason: 'value 必须读 $field');
        expect(
          body.contains('copyWith($field: value)'),
          isTrue,
          reason: 'onChanged 必须 copyWith($field:) 落盘',
        );
        expect(
          body.contains('commitVideoAsbConfig('),
          isTrue,
          reason: '必须经 commitVideoAsbConfig 双路写穿（host 即时回调 / 无 host 落 pref）',
        );
        expect(
          body.contains('visible: (_) => isMobilePlatform'),
          isTrue,
          reason: '桌面控制条没有竖滑手势，桌面显示是假开关',
        );
      });
    }
  });
}
