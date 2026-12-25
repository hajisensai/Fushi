import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_guard.dart';

/// BUG-2032 接线守卫：Lua 脚本"导入了但用不了"的四条根因各自有一个接线点，
/// 任何一处被回退都会退化成静默失效，而这些接线在 widget/单元层没有可探的
/// 渲染输入（真播放器 + 真 mpv 日志），只能靠源码守卫咬住。
///
/// 注释先剥掉再匹配：注释里同一串字面量会先被 indexOf 命中，让顺序断言恒真。
void main() {
  const String controllerPath =
      'lib/src/media/video/video_player_controller.dart';
  const String schemaPath = 'lib/src/settings/settings_schema_video.dart';
  const String pagePath = 'lib/src/pages/implementations/video_fushi_page.dart';

  // 等长掩码（helpers/source_guard.dart），下标与原文一致，顺序断言可直接比较。
  String code(String path) => maskComments(File(path).readAsStringSync());

  group('VideoPlayerController', () {
    late String src;
    late DartSource ast;
    String memberBody(String name) => ast.code(ast.body(name));

    setUpAll(() {
      src = code(controllerPath);
      ast = DartSource.file(controllerPath);
    });

    test('Player 建好即订阅 mpv 日志做脚本报错归因', () {
      expect(
        src,
        contains(
          '_luaLogSub = player.stream.log.listen(_onMpvLogForLuaScripts);',
        ),
        reason: '没有日志订阅，脚本报错就回到"零诊断"',
      );
    });

    test('Player 置 null 的两处（dispose / _releaseMediaHandles）都走同一收口', () {
      // 去重集 / 状态表 / 日志订阅三者作用域都是单个 Player，漏一处就是新 Player
      // 一条 load-script 都不发、或旧 Player 的报错挂到新 Player 上。
      final String disposeBody = memberBody('dispose');
      final String releaseBody = memberBody('_releaseMediaHandles');
      expect(disposeBody, contains('_resetLuaScriptState();'));
      expect(releaseBody, contains('_resetLuaScriptState();'));
      // 不允许绕开收口直接 clear（那样状态表/订阅就漏了）。
      expect(
        RegExp(r'_loadedLuaScripts\.clear\(\);').allMatches(src).length,
        1,
        reason: '_loadedLuaScripts.clear() 只能出现在 _resetLuaScriptState 里',
      );
    });

    test('applyLuaScripts：先开文字 OSD 层再 load-script', () {
      final String body = memberBody('applyLuaScripts');
      final int osd = body.indexOf(
        '_setMpvProperties(buildLuaOsdProperties())',
      );
      final int load = body.indexOf('applyLuaScriptsToPlayer(player, fresh)');
      expect(osd, greaterThan(0), reason: '不抬 osd-level，mp.osd_message 永不可见');
      expect(
        load,
        greaterThan(osd),
        reason: 'OSD 属性必须先于 load-script，脚本初始化时的提示才画得出来',
      );
      expect(
        body,
        contains('luaScriptStates.value ='),
        reason: '下发即登记状态表，设置页才知道"本次播放已装载"',
      );
    });

    test('load()：先探 Lua 能力再装脚本，且都在 open 之前', () {
      final int probe = src.indexOf('await _probeLuaCapability();');
      final int apply = src.indexOf('await applyLuaScripts(luaScriptPaths);');
      final int open = src.indexOf('await player.open(', apply);
      expect(probe, greaterThan(0));
      expect(apply, greaterThan(probe));
      expect(
        open,
        greaterThan(apply),
        reason: 'load-script 晚于 open 会错过首个文件的 start-file/file-loaded',
      );
    });

    test('load()：ytdl 基线不看有没有用户脚本、且在 open 之前下发', () {
      // 编了 Lua 的 libmpv 自带 ytdl_hook（ytdl 默认 yes），钩子挂在 loadfile 上，
      // open 之后再关已经太迟；放进 applyLuaScripts 又会在没装脚本时被跳过。
      final int probe = src.indexOf('await _probeLuaCapability();');
      final int baseline = src.indexOf(
        'await _setMpvProperties(buildLuaHostBaselineProperties());',
      );
      final int open = src.indexOf('await player.open(', probe);
      expect(baseline, greaterThan(probe));
      expect(open, greaterThan(baseline));
      final String applyBody = memberBody('applyLuaScripts');
      expect(applyBody, isNot(contains('buildLuaHostBaselineProperties')));
    });

    // #2014：字幕由 overlay 画、libmpv sid 恒为 no，sub-text 类脚本（字幕结束暂停）
    // 永远收不到字幕。镜像轨的接线点任何一处断掉都是静默失效。
    group('Lua 字幕镜像', () {
      test('换主字幕（setCues）即重挂镜像', () {
        // 整份换装都落到 _installPrimaryCues：换源（setCues）、同源补全
        // （updateCuesInSameSource）、内封轨抽完换装（completeEmbeddedTextBridge）经
        // _replaceCues；双语拆分换档 / 拆开后重套手改经 _reinstallPrimaryCues。
        expect(
          memberBody('setCues'),
          contains('_replaceCues(cues, newSource: true);'),
        );
        for (final String entry in <String>[
          'updateCuesInSameSource',
          'completeEmbeddedTextBridge',
        ]) {
          expect(
            memberBody(entry),
            contains('_replaceCues(cues, newSource: false);'),
            reason: entry,
          );
        }
        expect(memberBody('_replaceCues'), contains('_installPrimaryCues('));
        expect(
          memberBody('setBilingualSplit'),
          contains('_reinstallPrimaryCues();'),
        );
        expect(
          memberBody('_reinstallPrimaryCues'),
          contains('_installPrimaryCues('),
        );
        expect(
          memberBody('_installPrimaryCues'),
          contains('_scheduleLuaSubtitleMirrorSync();'),
        );
        // 就地换列表（套手改）自己重挂。
        expect(
          memberBody('setCueOverrides'),
          contains('_scheduleLuaSubtitleMirrorSync();'),
        );
        // 除此之外只有 libmpv 回流逐句并入会改 _cues（回流中不挂镜像）；多出一处赋值
        // 就是新的换字幕路径，先接上重挂再改这个数。
        expect(
          RegExp(r'(?<![\w.])_cues = ').allMatches(src).length,
          5,
          reason: '字段初值 + _installPrimaryCues 两支 + setCueOverrides + 回流并入',
        );
      });

      test('中途装脚本立刻镜像当前字幕', () {
        final String fn = memberBody('applyLuaScripts');
        expect(
          fn.indexOf('_scheduleLuaSubtitleMirrorSync();'),
          greaterThan(fn.indexOf('applyLuaScriptsToPlayer(player, fresh)')),
        );
      });

      test('关字幕 no() 会把镜像一起取消选中，之后要重挂', () {
        expect(
          memberBody('selectSubtitleTrack'),
          contains("if (track.id == 'no') _scheduleLuaSubtitleMirrorSync();"),
        );
      });

      test('load()：镜像在 open 后的 setSubtitleTrack(no()) 之后才放行', () {
        final int noTrack = src.indexOf(
          'await player.setSubtitleTrack(SubtitleTrack.no());',
          src.indexOf('await player.open('),
        );
        final int ready = src.indexOf('_luaSubtitleMirrorFileReady = true;');
        expect(noTrack, greaterThan(0));
        expect(ready, greaterThan(noTrack), reason: '早于 no() 选中的镜像会被它立刻取消选中');
      });

      test('选轨 / 数轨不把镜像轨当成用户的字幕源', () {
        expect(
          RegExp(
            r"\.where\(\(SubtitleTrack t\) => t\.id != 'auto' && t\.id != 'no'\)",
          ).hasMatch(src),
          isFalse,
          reason: '裸 auto/no 过滤会把镜像轨数进真实轨，改用 _isRealSubtitleTrack',
        );
        expect(
          memberBody('_isRealSubtitleTrack'),
          contains('isLuaSubtitleMirrorTrack(t)'),
        );
      });

      test('调轴烘进镜像 SRT，并随调轴重挂（mpv 的 sub-end 不含 sub-delay）', () {
        expect(
          memberBody('_syncLuaSubtitleMirror'),
          contains('buildLuaSubtitleMirrorSrt(_cues, delayMs: _delayMs)'),
        );
        expect(
          memberBody('setDelayMs'),
          contains('_scheduleLuaSubtitleMirrorSync();'),
        );
        expect(
          src,
          contains(
            'int get _subtitleDelayMpvMs => _graphicSubtitleActive ? _delayMs : 0;',
          ),
          reason: '镜像轨若再叠 sub-delay，脚本看到的句尾会偏两倍',
        );
      });

      // BUG-3325 审查①：TS / 网络流中途动态加流时 track-list 末尾未必是刚挂的镜像，
      // 认不回 id 就摘不掉它，每次同步再挂一条，孤儿轨越积越多。
      test('sub-add select 后从当前选中轨认回镜像 id，不按 track-list 末尾认', () {
        final String fn = memberBody('_syncLuaSubtitleMirror');
        final int add = fn.indexOf("'sub-add',");
        final int read = fn.indexOf("_getMpvProperty('current-tracks/sub/id')");
        expect(add, greaterThan(0));
        expect(read, greaterThan(add));
        expect(
          fn.indexOf('resolveLuaSubtitleMirrorTrackId('),
          greaterThan(read),
        );
        expect(fn, isNot(contains('track-list/count')));
        expect(fn, isNot(contains(r'track-list/$')));
      });

      // BUG-3325 审查②：写盘中途 dispose / 换 Player，写出的 SRT 不能再挂回控制器
      // （那时已没人删它），换 Player 时旧镜像 SRT 也要删。
      test('写盘后 load 已失效就当场删掉，不挂回 _luaSubtitleMirrorFile', () {
        final String fn = memberBody('_writeLuaSubtitleMirrorFile');
        final int write = fn.indexOf('await file.writeAsString(');
        final int check = fn.indexOf(
          'if (!_isCurrentLoad(player, loadToken)) {',
          write,
        );
        final int adopt = fn.indexOf('_luaSubtitleMirrorFile = file;');
        expect(write, greaterThan(0));
        expect(check, greaterThan(write));
        expect(adopt, greaterThan(check));
        final String guardBlock = balancedBlockFrom(fn, check);
        expect(guardBlock, contains('discardLuaSubtitleMirrorFile(file)'));
      });

      test('dispose 与 _releaseMediaHandles 都删旧镜像 SRT（等 Player 释放后）', () {
        expect(
          memberBody('dispose'),
          contains('_deleteLuaSubtitleMirrorFile(after: nativeDisposal);'),
        );
        final String release = memberBody('_releaseMediaHandles');
        final int take = release.indexOf('_takeLuaSubtitleMirrorFile();');
        final int dispose = release.indexOf('await player.dispose();');
        final int discard = release.indexOf(
          'discardLuaSubtitleMirrorFile(staleMirror)',
        );
        expect(take, greaterThan(0), reason: '换 Player 不删旧镜像 SRT 会留在临时目录');
        expect(dispose, greaterThan(take), reason: '先摘所有权，免得误删新 Player 的镜像');
        expect(discard, greaterThan(dispose), reason: 'libmpv 放掉句柄前删不掉');
      });
    });
  });

  group('settings schema', () {
    late String src;
    setUpAll(() => src = code(schemaPath));

    test('导入后把目录即时装进活播放器（导入即生效）', () {
      final int importIdx = src.indexOf(
        "id: 'video.player.mpv_lua_scripts_import'",
      );
      final int dirIdx = src.indexOf("id: 'video.player.mpv_lua_scripts_dir'");
      expect(importIdx, greaterThan(0));
      expect(dirIdx, greaterThan(importIdx));
      final int changedAt = src.indexOf(
        '?.onLuaScriptsChanged?.call()',
        importIdx,
      );
      expect(
        changedAt,
        allOf(greaterThan(importIdx), lessThan(dirIdx)),
        reason: '导入后不装载 = 用户播视频什么都不发生（BUG-2032 根因②）',
      );
      final int unavailableAt = src.indexOf(
        'MpvLuaCapability.unavailable',
        importIdx,
      );
      expect(
        unavailableAt,
        allOf(greaterThan(importIdx), lessThan(dirIdx)),
        reason: '能力不可用要在副标题如实说明',
      );
    });

    test('没有单独的 Lua 启用开关：脚本目录即开关', () {
      expect(src, isNot(contains("id: 'video.player.mpv_lua_scripts',")));
      expect(src, isNot(contains('LuaScriptsEnabled')));
    });

    test('脚本状态列表项挂在 mpv 高级分区', () {
      expect(src, contains("id: 'video.player.mpv_lua_scripts_list'"));
      expect(src, contains('builder: buildVideoLuaScriptList'));
    });
  });

  group('VideoFushiPage', () {
    late String src;
    setUpAll(() => src = code(pagePath));

    test('把 controller 的脚本状态表交给设置面板 host', () {
      expect(src, contains('luaScriptStates: _controller?.luaScriptStates'));
    });

    test('脚本目录即开关：每次进入都按目录装载，导入后即时补装', () {
      expect(
        src,
        contains(
          'final List<String> luaScriptPaths = await listLuaScriptPaths();',
        ),
      );
      final int hook = src.indexOf('onLuaScriptsChanged: () async {');
      expect(hook, greaterThan(0));
      expect(
        balancedBlockFrom(src, hook),
        contains('_controller?.applyLuaScripts(await listLuaScriptPaths())'),
      );
    });

    test('load 完成后把探到的 Lua 能力落 pref', () {
      expect(
        src,
        contains(
          'appModel.prefsRepo.setVideoMpvLuaCapability(controller.luaCapability)',
        ),
      );
    });
  });
}
