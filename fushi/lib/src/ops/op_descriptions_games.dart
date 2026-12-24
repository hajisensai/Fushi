import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart'
    show ItemScrapeStore;
import 'package:fushi_engine/mining/metadata/galgame_scrape_snapshot.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/magpie_upscaling.dart';
import 'package:fushi/src/mining/galgame_cover_lock.dart';
import 'package:fushi/src/ops/ctl_game_routes.dart';
import 'package:fushi/src/ops/game_session_undo.dart';
import 'package:fushi/src/ops/op_database_restore.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 游戏库（Galgame Hook 工作台 + 游戏条目管理）的操作描述（spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §4）。路由见
/// `ctl_game_routes.dart`：全部只在 Windows、「游戏」模块开着时可用。
///
/// 撤销形态：
/// * 条目配置（重命名 / 游玩状态 / 详情 / 启动期配置）= 快照：执行前从游戏仓储
///   读旧值，撤销在数据库事务里只还原本次修改的字段；
/// * 会话细项（线程 / 绑定窗口 / 选轨 / 排除轨 / 取音策略 / 逐句轨 / 收藏 /
///   文本处理 / 内嵌查词模式）= 会话内条件还原；
/// * 刮削落库 = 快照（源行 + 两列 + 封面备份），见 [_scrapeApplyUndo]；
/// * 启动 / 附着 / 结束会话 / 制卡 / 删除类 / 校准 = 不可逆，见各条说明。
List<OpDescription> describeGameOps(OpDescribeKit kit) {
  final GameCtlHost host = gameCtlHost(kit.context);
  OpDescription read(
    String id,
    String method,
    String pattern,
    String summary, [
    List<OpParam> params = const <OpParam>[],
  ]) => OpDescription(
    id: id,
    method: method,
    pattern: pattern,
    summary: summary,
    params: params,
  );
  OpDescription write(
    String id,
    String method,
    String pattern,
    String summary,
    List<OpParam> params,
    OpUndo undo, {
    bool confirm = false,
  }) => OpDescription(
    id: id,
    method: method,
    pattern: pattern,
    summary: summary,
    params: params,
    risk: OpRisk.write,
    confirm: confirm,
    undo: undo,
  );
  OpDescription irreversible(
    String id,
    String method,
    String pattern,
    String summary, [
    List<OpParam> params = const <OpParam>[],
  ]) => OpDescription(
    id: id,
    method: method,
    pattern: pattern,
    summary: summary,
    params: params,
    risk: OpRisk.irreversible,
  );

  return <OpDescription>[
    // ── 会话：启动 / 附着 / 结束 / 状态 ────────────────────────────────────
    read(
      'game.list',
      'GET',
      '/api/admin/game/games',
      'List games in the game library (id, title, exe path, whether it is '
          'running, language, play time).',
    ),
    // 不可逆：拉起用户磁盘上的外部程序并把随包 helper 注入游戏进程；没有路由能把
    // 外部进程「退回去」，所以每次都让用户确认，不让 AI 静默启动程序。
    irreversible(
      'game.launch',
      'POST',
      '/api/admin/game/launch',
      'Launch a game from the library and start text hook capture. Starts an '
          'external program and injects the bundled capture helper into it; '
          'replaces any running capture session after the user confirms.',
      const <OpParam>[
        OpParam.string(
          'id',
          description: 'Game id from game.list.',
          required: true,
        ),
        OpParam.userGate(
          'replace',
          description: 'User agreed to tear down the current capture session.',
        ),
      ],
    ),
    read(
      'game.window.list',
      'GET',
      '/api/admin/game/windows',
      'List capturable top-level windows (hwnd, pid, title; marks the bound '
          'window and the current game).',
    ),
    // 不可逆：把 helper 注入一个正在运行的外部进程，并替换当前捕获会话。
    irreversible(
      'game.attach',
      'POST',
      '/api/admin/game/attach',
      'Attach text hook capture to an already running game window (injects '
          'the capture helper into that process; replaces the current session). '
          'Give exactly one of hwnd / pid.',
      const <OpParam>[
        OpParam.integer(
          'hwnd',
          description: 'Window handle from game.window.list.',
        ),
        OpParam.integer(
          'pid',
          description:
              'Process id from game.window.list (must own one window).',
        ),
      ],
    ),
    // 不可逆：替换当前捕获会话（丢掉进行中的 hook / 台词缓冲 / 计时），没有路由能接回原会话。
    // 不注入游戏进程。
    irreversible(
      'game.ocr.start',
      'POST',
      '/api/admin/game/ocr/start',
      'Start OCR capture on a running game window (no injection: periodically '
          'captures the window and recognizes the dialogue box; for games '
          'hooks cannot reach). Replaces the current session unless OCR is '
          'already running on that window, in which case only the given '
          'area / binarize are applied. Area and binarize default to what was '
          'remembered for that game. Give exactly one of hwnd / pid.',
      const <OpParam>[
        OpParam.integer(
          'hwnd',
          description: 'Window handle from game.window.list.',
        ),
        OpParam.integer(
          'pid',
          description:
              'Process id from game.window.list (must own one window).',
        ),
        ..._ocrRegionParams,
        OpParam.boolean(
          'binarize',
          description:
              'Binarize before OCR (helps low-contrast or outlined text).',
        ),
      ],
    ),
    write(
      'game.ocr.region.set',
      'PUT',
      '/api/admin/game/ocr/region',
      'Change the dialogue area and/or binarize option of the running OCR '
          'capture session (remembered for that game). Give all four area '
          'values, binarize, or both.',
      const <OpParam>[
        ..._ocrRegionParams,
        OpParam.boolean(
          'binarize',
          description:
              'Binarize before OCR (helps low-contrast or outlined text).',
        ),
      ],
      gameSessionUndo(host, GameSessionSetting.ocr),
    ),
    // 不可逆：结束会话会丢掉进行中的 hook、台词缓冲与计时，没有路由能接回同一会话。
    irreversible(
      'game.stop',
      'POST',
      '/api/admin/game/stop',
      'Stop the current capture session (ends the hook, the line buffer and '
          'the play timer).',
      const <OpParam>[
        OpParam.boolean(
          'unbind',
          description: 'Also forget the bound window; default keeps it.',
        ),
      ],
    ),
    read(
      'game.status',
      'GET',
      '/api/admin/game/status',
      'Capture session status, capability stages and recent diagnostic events.',
      const <OpParam>[
        OpParam.integer(
          'events',
          description: 'How many recent events to include; default 20.',
        ),
      ],
    ),
    read(
      'game.thread.list',
      'GET',
      '/api/admin/game/threads',
      'List candidate text threads of the current session and which one is '
          'selected.',
    ),
    write(
      'game.thread.select',
      'POST',
      '/api/admin/game/threads/select',
      'Select the text thread to read dialogue from (remembered for this '
          'game), or clear the selection. Give key or clear=true.',
      const <OpParam>[
        OpParam.string('key', description: 'Thread key from game.thread.list.'),
        OpParam.boolean('clear', description: 'true = clear the selection.'),
      ],
      gameSessionUndo(host, GameSessionSetting.thread),
    ),
    read(
      'game.text',
      'GET',
      '/api/admin/game/text',
      'Read the latest dialogue lines captured in the current session.',
      const <OpParam>[
        OpParam.integer(
          'limit',
          description: 'How many recent lines; default 1.',
        ),
      ],
    ),
    // 不可逆：卡片写进 Anki（或改写 updateNoteId 那张），没有删卡 / 还原卡的路由。
    irreversible(
      'game.mine',
      'POST',
      '/api/admin/game/mine',
      'Create an Anki card from a captured line (exact line, screenshot and '
          'voice). Missing reading / glossary is filled from the dictionaries.',
      const <OpParam>[
        OpParam.string(
          'word',
          description: 'Target word (expression) for the card.',
          required: true,
        ),
        OpParam.string(
          'lineId',
          description: 'Line id from game.text; default the latest line.',
        ),
        OpParam.string('reading', description: 'Reading override.'),
        OpParam.string('glossary', description: 'Glossary override (HTML).'),
        OpParam.boolean(
          'lookup',
          description:
              'Fill missing fields from the dictionaries; default true.',
        ),
        OpParam.boolean(
          'allowDuplicate',
          description: 'Add even if Anki already has this word.',
        ),
        OpParam.integer(
          'updateNoteId',
          description:
              'Overwrite this existing Anki note instead of adding. Pass it '
              'together with updateNoteCollection (both come from an earlier '
              'mine reply); an id whose collection is missing or no longer '
              'current is refused with ANKI_TARGET_CHANGED and nothing changes.',
        ),
        OpParam.string(
          'updateNoteCollection',
          description:
              'Collection the updateNoteId belongs to (the noteCollection '
              'field of the mine reply).',
        ),
      ],
    ),

    // ── 工作台细项 ─────────────────────────────────────────────────────────
    write(
      'game.config.set',
      'PUT',
      '/api/admin/game/games/:id/config',
      'Set per-game launch options: Japanese locale emulation, Magpie window '
          'upscaling, content language. Applies on the next launch.',
      const <OpParam>[
        _gameIdParam,
        OpParam.string(
          'locale',
          description: 'Japanese locale emulation.',
          enumValues: <String>['auto', 'on', 'off'],
        ),
        OpParam.string(
          'upscaling',
          description: 'Magpie upscaling mode.',
          enumValues: <String>['auto', 'installed_only', 'off'],
        ),
        OpParam.string(
          'language',
          description: 'Content language (BCP-47, e.g. ja).',
        ),
        OpParam.boolean(
          'clearLanguage',
          description: 'true = unset the content language.',
        ),
      ],
      _entryUndo(
        kit,
        ownedFields: const <String>{'locale', 'upscaling', 'language'},
        touched: (CtlCall call) => <String>[
          if (call.body['locale'] != null) 'locale',
          if (call.body['upscaling'] != null) 'upscaling',
          if (call.body['language'] != null ||
              call.body['clearLanguage'] == true)
            'language',
        ],
        readEntry: _configFields,
      ),
    ),
    write(
      'game.window.bind',
      'POST',
      '/api/admin/game/bind',
      'Bind the capture to a window (hwnd or pid) or clear the binding. In '
          'external-window mode rebinding restarts the capture session.',
      const <OpParam>[
        OpParam.integer(
          'hwnd',
          description: 'Window handle from game.window.list.',
        ),
        OpParam.integer(
          'pid',
          description: 'Process id from game.window.list.',
        ),
        OpParam.boolean('clear', description: 'true = clear the binding.'),
      ],
      gameSessionUndo(host, GameSessionSetting.window),
    ),
    // 不可逆：没有读路由报出当前的「外部窗口模式」开关（会话 JSON 不带），
    // 执行前抓不到旧值，撤销写不回去。
    irreversible(
      'game.window-mode.set',
      'PUT',
      '/api/admin/game/window-mode',
      'Turn external-window capture mode on or off.',
      const <OpParam>[
        OpParam.boolean('enabled', description: 'true = on.', required: true),
      ],
    ),
    read(
      'game.track.list',
      'GET',
      '/api/admin/game/tracks',
      'List engine audio tracks of the session (ptr, format, energy, selected '
          '/ excluded).',
      const <OpParam>[
        OpParam.boolean(
          'refresh',
          description: 'Refresh tracks from the helper first; default true.',
        ),
      ],
    ),
    write(
      'game.track.select',
      'POST',
      '/api/admin/game/tracks/select',
      'Select the voice track used for card audio (engine hook sessions only).',
      const <OpParam>[
        OpParam.integer(
          'ptr',
          description: 'Track ptr from game.track.list.',
          required: true,
        ),
      ],
      gameSessionUndo(host, GameSessionSetting.track),
    ),
    write(
      'game.track.exclude',
      'POST',
      '/api/admin/game/tracks/exclude',
      'Exclude a track from voice capture (or include it again with '
          'excluded=false).',
      const <OpParam>[
        OpParam.integer(
          'ptr',
          description: 'Track ptr from game.track.list.',
          required: true,
        ),
        OpParam.boolean(
          'excluded',
          description: 'true = exclude (default), false = include again.',
        ),
      ],
      gameSessionUndo(host, GameSessionSetting.exclude),
    ),
    // 只导出试听文件到临时目录、可选在 app 内播放，不改任何存储数据。
    read(
      'game.track.preview',
      'POST',
      '/api/admin/game/tracks/preview',
      'Export a short preview clip of one track (optionally for one line) and '
          'optionally play it in the app.',
      const <OpParam>[
        OpParam.integer(
          'ptr',
          description: 'Track ptr from game.track.list.',
          required: true,
        ),
        OpParam.string('lineId', description: 'Line id from game.text.'),
        OpParam.boolean('play', description: 'Play the clip in the app.'),
      ],
    ),
    read(
      'game.audio.stop',
      'POST',
      '/api/admin/game/audio/stop',
      'Stop preview audio playing in the app.',
    ),
    write(
      'game.audio-policy.set',
      'PUT',
      '/api/admin/game/audio-policy',
      'Set the voice fallback policy (whether engine PCM / loopback may be used '
          'and whether mining is blocked when voice is missing).',
      const <OpParam>[
        OpParam.string(
          'policy',
          description:
              'full = resource, engine PCM or loopback; cleanOnly = no '
              'loopback (cards without voice allowed); resourceOnly = game '
              'resource only, block mining when voice is missing.',
          required: true,
          enumValues: <String>['full', 'cleanOnly', 'resourceOnly'],
        ),
      ],
      gameSessionUndo(host, GameSessionSetting.policy),
    ),
    read(
      'game.line.tracks',
      'GET',
      '/api/admin/game/lines/:id/tracks',
      'List audio tracks available for one captured line and which one it uses.',
      const <OpParam>[_lineIdParam],
    ),
    write(
      'game.line.track.set',
      'POST',
      '/api/admin/game/lines/:id/track',
      'Use another track for one line\'s voice audio.',
      const <OpParam>[
        _lineIdParam,
        OpParam.integer(
          'ptr',
          description: 'Track ptr from game.line.tracks.',
          required: true,
        ),
      ],
      gameSessionUndo(host, GameSessionSetting.lineTrack),
    ),
    read(
      'game.line.preview',
      'POST',
      '/api/admin/game/lines/:id/preview',
      'Export one line\'s voice audio to a temp file and optionally play it.',
      const <OpParam>[
        _lineIdParam,
        OpParam.boolean('play', description: 'Play it in the app.'),
      ],
    ),
    // 不可逆：finish 用补录的音频替换这句原来的语音，没有路由能换回旧音频。
    irreversible(
      'game.line.recapture',
      'POST',
      '/api/admin/game/lines/:id/recapture',
      'Re-record one line\'s voice: start, then replay the voice in the game, '
          'then finish (replaces the line audio) or discard.',
      const <OpParam>[
        _lineIdParam,
        OpParam.string(
          'action',
          description: 'start | finish | discard.',
          required: true,
          enumValues: <String>['start', 'finish', 'discard'],
        ),
      ],
    ),
    write(
      'game.line.favorite',
      'POST',
      '/api/admin/game/lines/:id/favorite',
      'Toggle the favorite mark of a captured line.',
      const <OpParam>[_lineIdParam],
      gameSessionUndo(host, GameSessionSetting.favorite),
    ),
    read(
      'game.textproc.get',
      'GET',
      '/api/admin/game/textproc',
      'Read the text processing pipeline of the selected thread.',
    ),
    write(
      'game.textproc.set',
      'PUT',
      '/api/admin/game/textproc',
      'Replace the text processing pipeline of the selected thread (steps in '
          'the format returned by game.textproc.get).',
      const <OpParam>[
        // 路由要的是「步骤对象数组」；OpParamType 还没有对象数组，暂用字符串数组
        // 描述（模型给的步骤会被路由按 kind 校验并 400 回去，见回报）。
        OpParam.stringList(
          'pipeline',
          description:
              'Pipeline steps, same shape as game.textproc.get "pipeline".',
          required: true,
        ),
      ],
      gameSessionUndo(host, GameSessionSetting.pipeline),
    ),
    // 不可逆：清掉内存里的诊断事件，没有恢复入口。
    irreversible(
      'game.events.clear',
      'POST',
      '/api/admin/game/events/clear',
      'Clear the diagnostic event log of the capture session.',
    ),
    read(
      'game.lookup-mode.get',
      'GET',
      '/api/admin/game/lookup-mode',
      'Read the in-game (attached) lookup surface mode of the current game.',
    ),
    write(
      'game.lookup-mode.set',
      'PUT',
      '/api/admin/game/lookup-mode',
      'Set the in-game lookup surface mode for the attached game.',
      const <OpParam>[
        OpParam.string(
          'mode',
          description: 'In-game lookup surface mode.',
          required: true,
          enumValues: <String>['auto', 'nativeOnly', 'attachedOnly', 'off'],
        ),
      ],
      gameSessionUndo(host, GameSessionSetting.lookup),
    ),
    // 不可逆：删除这款游戏已保存的内嵌查词校准 profile（实测几何），无法还原。
    irreversible(
      'game.lookup-profile.clear',
      'POST',
      '/api/admin/game/lookup-profile/clear',
      'Delete the saved in-game lookup calibration of the attached game.',
      const <OpParam>[
        OpParam.userGate(
          'confirm',
          description: 'User confirmed deleting the calibration.',
        ),
      ],
    ),
    read(
      'game.lookup-profile.get',
      'GET',
      '/api/admin/game/lookup-profile',
      'Read the in-game lookup state and saved calibration profile.',
    ),
    // 不可逆：实测几何写进校准 profile、覆盖同槽位旧值，没有路由能还原旧 profile；
    // 首次校准还要用户接受「左键被查词层吞掉」的风险（acceptRisk）。
    irreversible(
      'game.lookup.calibrate',
      'POST',
      '/api/admin/game/lookup-calibrate',
      'Save a measured text box geometry as the in-game lookup calibration '
          '(rect plus a cell grid or a layout object).',
      const <OpParam>[
        OpParam.string(
          'rect',
          description:
              'Text box "x,y,w,h": normalized 0-1, or pixels when px=true.',
          required: true,
        ),
        OpParam.boolean(
          'px',
          description: 'rect / grid are in screenshot pixels.',
        ),
        OpParam.boolean(
          'fromScreenshot',
          description: 'Measure against the last game.screenshot.',
        ),
        OpParam.string(
          'slot',
          description: 'Calibration slot.',
          enumValues: <String>['dialogue', 'narration'],
        ),
        OpParam.string(
          'grid',
          description: 'Cell grid "advance,lineAdvance,cellHeight,columns".',
        ),
        OpParam.object(
          'layout',
          description:
              'Full layout JSON (same as lookup-profile variants[].layout); '
              'instead of grid.',
        ),
        OpParam.number('fontSize', description: 'Font size override.'),
        OpParam.number('indent', description: 'Continuation indent in cells.'),
        OpParam.number(
          'quotedIndent',
          description: 'Continuation indent inside quotes, in cells.',
        ),
        OpParam.boolean(
          'quotedOnly',
          description: 'Only text inside quotes is dialogue.',
        ),
        OpParam.boolean(
          'explicitLineBreaks',
          description: 'The game breaks lines explicitly.',
        ),
        OpParam.userGate(
          'acceptRisk',
          description:
              'User accepted that left clicks on the lookup layer no longer '
              'reach the game.',
        ),
      ],
    ),
    // 抓游戏画面写进临时目录；故意不开放 `output`（任意路径会覆盖用户文件）。
    read(
      'game.screenshot',
      'POST',
      '/api/admin/game/screenshot',
      'Capture a screenshot of the attached game window (without Fushi '
          'overlays) to a temp PNG for calibration.',
    ),

    // ── 游戏条目管理 ───────────────────────────────────────────────────────
    write(
      'game.rename',
      'PUT',
      '/api/admin/game/games/:id/name',
      'Set a custom display name for a game, or clear it (clear=true) to use '
          'the name derived from the exe.',
      const <OpParam>[
        _gameIdParam,
        OpParam.string('name', description: 'New display name.'),
        OpParam.boolean('clear', description: 'true = remove the custom name.'),
      ],
      _entryUndo(
        kit,
        ownedFields: const <String>{'customName'},
        touched: (CtlCall call) => const <String>['customName'],
        readEntry: (GalgameEntry g, List<String> keys) => <String, Object?>{
          'customName': g.customData.name,
        },
      ),
    ),
    write(
      'game.play-status.set',
      'PUT',
      '/api/admin/game/games/:id/play-status',
      'Set the play status of a game.',
      <OpParam>[
        _gameIdParam,
        OpParam.string(
          'status',
          description: 'Play status.',
          required: true,
          enumValues: <String>[
            for (final GalgamePlayStatus s in GalgamePlayStatus.values) s.name,
          ],
        ),
      ],
      _entryUndo(
        kit,
        ownedFields: const <String>{'playStatus', 'completedAt'},
        touched: (CtlCall call) => const <String>['playStatus', 'completedAt'],
        readEntry: (GalgameEntry g, List<String> keys) => <String, Object?>{
          'playStatus': g.playStatus.name,
        },
      ),
    ),
    // 不可逆：导入封面会先删掉游戏封面目录里的旧封面文件，没有路由能找回旧图。
    irreversible(
      'game.cover.set',
      'POST',
      '/api/admin/game/games/:id/cover',
      'Replace a game\'s cover with a local image file, or auto-detect one '
          '(auto=true: cover image in the game folder, else the exe icon). '
          'The previous cover file is deleted.',
      const <OpParam>[
        _gameIdParam,
        OpParam.readPath(
          'file',
          description: 'Absolute path of an image file.',
        ),
        OpParam.boolean('auto', description: 'true = auto-detect a cover.'),
      ],
    ),
    write(
      'game.edit',
      'PUT',
      '/api/admin/game/games/:id/details',
      'Edit game details: exe path, working directory, launch arguments, '
          'summary, tags, developer, rating, review, release date, NSFW flag. '
          'Only the given fields change; list fields to empty in clear. It '
          'can change which program the game starts, so the user confirms '
          'first.',
      const <OpParam>[
        _gameIdParam,
        OpParam.execTarget('exePath', description: 'Absolute exe path.'),
        OpParam.execTarget('workdir', description: 'Working directory.'),
        OpParam.execTarget('launchArgs', description: 'Launch arguments.'),
        OpParam.string('summary', description: 'Summary text.'),
        OpParam.string('tags', description: 'Tags, comma separated.'),
        OpParam.string('developer', description: 'Developer.'),
        OpParam.number('rating', description: 'My rating 0-10.'),
        OpParam.string('review', description: 'My review.'),
        OpParam.string('releaseDate', description: 'Release date YYYY-MM-DD.'),
        OpParam.boolean('nsfw', description: 'Adult content flag.'),
        OpParam.stringList(
          'clear',
          description:
              'Fields to empty: launchArgs, summary, tags, developer, nsfw, '
              'rating, review, releaseDate.',
        ),
      ],
      _entryUndo(
        kit,
        ownedFields: _editFields.toSet(),
        touched: (CtlCall call) {
          final List<String> clear = call.stringList('clear');
          return <String>[
            for (final String f in _editFields)
              if (call.body[f] != null || clear.contains(f)) f,
          ];
        },
        readEntry: _detailFields,
      ),
      confirm: true,
    ),
    // 不可逆：从库移除条目（磁盘上的游戏文件不动）；没有「按原 id 加回」的路由，
    // 刮削资料与封面关联随条目一起丢失，选了 deleteStatistics 时统计也删除。
    irreversible(
      'game.remove',
      'DELETE',
      '/api/admin/game/games/:id',
      'Remove a game from the library (game files on disk are kept; metadata '
          'is lost). deleteStatistics=true also deletes its play statistics.',
      const <OpParam>[
        _gameIdParam,
        OpParam.boolean(
          'deleteStatistics',
          description: 'Also delete the game\'s play sessions / statistics.',
        ),
        OpParam.userGate(
          'confirm',
          description: 'User confirmed removing the game.',
        ),
      ],
    ),
    read(
      'game.session.list',
      'GET',
      '/api/admin/game/games/:id/sessions',
      'List play sessions of a game (start, end, duration).',
      const <OpParam>[
        _gameIdParam,
        OpParam.integer('limit', description: 'Page size; default 50.'),
        OpParam.integer('offset', description: 'Offset; default 0.'),
      ],
    ),
    // 不可逆：真删一条游玩会话（改变统计时长），没有恢复路由。
    irreversible(
      'game.session.delete',
      'DELETE',
      '/api/admin/game/games/:id/sessions/:sessionId',
      'Delete one play session of a game (changes play-time statistics).',
      const <OpParam>[
        _gameIdParam,
        OpParam.string(
          'sessionId',
          description: 'Session id from game.session.list.',
          required: true,
          inPath: true,
        ),
        OpParam.userGate(
          'confirm',
          description: 'User confirmed deleting the session.',
        ),
      ],
    ),
    read(
      'game.scrape.search',
      'GET',
      '/api/admin/game/games/:id/scrape',
      'Search metadata sources (VNDB etc.) for a game; returns candidate ids '
          'for game.scrape.apply.',
      const <OpParam>[
        _gameIdParam,
        OpParam.string(
          'q',
          description: 'Search text; default the game title.',
        ),
        OpParam.string(
          'source',
          description:
              'Only this metadata source; default every enabled one. igdb and '
              'steamgriddb need the user\'s own credentials in settings.',
          enumValues: gameMetadataSourceKeys,
        ),
      ],
    ),
    // 可撤销：执行前快照该源的资料行、主显示源 / 发行日与封面文件（备份），撤销
    // 精确写回（先前没有该源就删掉、封面拷回）；之后又被改过的报 superseded。
    write(
      'game.scrape.apply',
      'POST',
      '/api/admin/game/games/:id/scrape',
      'Apply a metadata candidate to a game (overwrites that source\'s '
          'snapshot, the primary source, the release date and the cover). '
          'Undo restores the previous snapshot and cover.',
      const <OpParam>[
        _gameIdParam,
        OpParam.string(
          'candidate',
          description:
              'Candidate id "<source>:<externalId>" from '
              'game.scrape.search.',
          required: true,
        ),
        OpParam.boolean(
          'keepCover',
          description:
              'Keep the current cover when the game already has one (only '
              'download the scraped cover when it has none).',
        ),
      ],
      _scrapeApplyUndo(kit),
    ),
    read(
      'game.source.list',
      'GET',
      '/api/admin/game/games/:id/sources',
      'List metadata sources saved for a game.',
      const <OpParam>[_gameIdParam],
    ),
    // 不可逆：删掉该源的资料快照，要恢复只能重新联网刮削。
    irreversible(
      'game.source.remove',
      'DELETE',
      '/api/admin/game/games/:id/sources/:source',
      'Delete one metadata source snapshot of a game.',
      const <OpParam>[
        _gameIdParam,
        OpParam.string(
          'source',
          description: 'Source key from game.source.list.',
          required: true,
          inPath: true,
        ),
      ],
    ),
  ];
}

const OpParam _gameIdParam = OpParam.string(
  'id',
  description: 'Game id from game.list.',
  required: true,
  inPath: true,
);

const OpParam _lineIdParam = OpParam.string(
  'id',
  description: 'Line id from game.text.',
  required: true,
  inPath: true,
);

/// OCR 识别区域四个参数（客户区归一化 0～1）。
const List<OpParam> _ocrRegionParams = <OpParam>[
  OpParam.number(
    'left',
    description: 'Dialogue area left edge, 0-1 of the client area width.',
  ),
  OpParam.number(
    'top',
    description: 'Dialogue area top edge, 0-1 of the client area height.',
  ),
  OpParam.number('width', description: 'Dialogue area width, 0-1.'),
  OpParam.number('height', description: 'Dialogue area height, 0-1.'),
];

/// 沿 [path] 取嵌套 Map 里的一个值；任一层不是 Map 时为 null。
Object? _field(Object? value, List<String> path) {
  Object? current = value;
  for (final String key in path) {
    if (current is! Map) return null;
    current = current[key];
  }
  return current;
}

// ── 条目快照 ──────────────────────────────────────────────────────────────

const List<String> _editFields = <String>[
  'exePath',
  'workdir',
  'launchArgs',
  'summary',
  'tags',
  'developer',
  'review',
  'rating',
  'releaseDate',
  'nsfw',
];

/// 详情字段，与路由 `_gameJson` 同口径（customData 覆盖层上的那几项）。
Map<String, Object?> _detailFields(GalgameEntry g, List<String> keys) {
  final Map<String, Object?> all = <String, Object?>{
    'exePath': g.exePath,
    'workdir': g.workdir,
    'launchArgs': g.launchArgs,
    'summary': g.customData.summary,
    'tags': g.customData.tags,
    'developer': g.customData.developer,
    'review': g.customData.userReview,
    'rating': g.customData.userRating,
    'releaseDate': g.releaseDate,
    'nsfw': g.customData.nsfw,
  };
  return <String, Object?>{for (final String k in keys) k: all[k]};
}

/// 启动期配置，与路由出参同一套归一化（未设置的空串按解析层回落值报）。
Map<String, Object?> _configFields(GalgameEntry g, List<String> keys) {
  final Map<String, Object?> all = <String, Object?>{
    'locale': galJapaneseLocaleModeToKey(
      galJapaneseLocaleModeFromKey(g.japaneseLocaleMode),
    ),
    'upscaling': magpieUpscalingModeToKey(
      magpieUpscalingModeFromKey(g.upscalingMode),
    ),
    'language': g.language,
  };
  return <String, Object?>{for (final String k in keys) k: all[k]};
}

/// 刮削落库撤销备份目录（`<thumbnails>/undo_backups/game_scrape/`，与书封面 / 视频
/// 认领撤销备份同一落点，30 天清理）。
Directory _scrapeBackupDirectory(OpDescribeKit kit) => Directory(
  p.join(
    kit.context.appModel.thumbnailsDirectory.path,
    'undo_backups',
    'game_scrape',
  ),
);

/// `game.scrape.apply` 的撤销：执行前抓快照（[captureGalgameScrapeSnapshot]），载荷
/// 带执行后状态，撤销经 [revertGalgameScrape] 判 superseded 后整块恢复，再重载仓储。
OpUndo _scrapeApplyUndo(OpDescribeKit kit) => opCustomUndo(
  ownedFields: galgameScrapeFields,
  capture: (CtlCall call) async {
    call.undoReceipt!.data[kGameScrapeJournalReceipt] = GalgameScrapeJournal(
      _scrapeBackupDirectory(kit),
    );
    return const <String, Object?>{};
  },
  payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
      gameScrapeJournalOf(call)!.toJson(),
  describe: (Map<String, Object?> payload) => payload['skip'] == true
      ? null
      : _display(<String, Object?>{
          'game': _field(payload['snapshot'], <String>['gameId']),
          'source': _field(payload['snapshot'], <String>['source']),
          'externalId': _field(payload['after'], <String>['externalId']),
        }),
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> fields,
  ) async {
    if (payload['skip'] == true) return const OpUndoOutcome.done();
    final GalgameScrapeSnapshot snapshot;
    try {
      snapshot = GalgameScrapeSnapshot.fromJson(payload['snapshot']);
    } on FormatException catch (e) {
      return OpUndoOutcome.failed('撤销载荷损坏：${e.message}');
    }
    final GalgameScrapeRevertResult result = await GalgameCoverLock.run(
      snapshot.gameId,
      () => revertGalgameScrape(
        kit.context.appModel.database,
        snapshot,
        after: GalgameScrapeAfter.fromJson(payload['after']),
        ownedFields: fields,
        itemScrapeStore: ItemScrapeStore(
          kit.context.appModel.database,
          imagesDirectory: kit.context.appModel.galgameRepo.itemImagesDirectory,
        ),
      ),
    );
    switch (result.status) {
      case GalgameScrapeRevertStatus.restored:
        await kit.context.appModel.galgameRepo.load();
        return const OpUndoOutcome.done();
      case GalgameScrapeRevertStatus.superseded:
        return OpUndoOutcome.superseded(result.message);
      case GalgameScrapeRevertStatus.failed:
        return OpUndoOutcome.failed(result.message ?? 'failed');
    }
  }),
);

/// 旧记录的键仍为 key.id / key.keys。路径快照保留逻辑路径（本机可能无法解析），
/// 游玩状态和完成时间成对还原。
OpUndo _entryUndo(
  OpDescribeKit kit, {
  required Set<String> ownedFields,
  required List<String> Function(CtlCall call) touched,
  required Map<String, Object?> Function(GalgameEntry game, List<String> keys)
  readEntry,
}) {
  Map<String, Object?> values(GalgameRow row, List<String> keys) =>
      <String, Object?>{
        ...readEntry(galgameEntryFromRow(row), keys),
        if (keys.contains('completedAt')) 'completedAt': row.completedAt,
        if (keys.contains('exePath')) 'exePath': row.exePath?.encode(),
        if (keys.contains('workdir')) 'workdir': row.workdir?.encode(),
      };
  return OpUndo(
    ownedFields: ownedFields,
    aroundRun: (Future<Object?> Function() run, Map<String, Object?> before) =>
        kit.context.appModel.database.transaction(() async {
          final Object? result = await run();
          final key = before['key']! as Map;
          final row = await kit.context.appModel.database.getGalgame(
            key['id']! as String,
          );
          if (row == null) throw const CtlFailure.notFound('游戏已不存在');
          before['new'] = values(row, opUndoStrings(key['keys']));
          return result;
        }),
    capture: (CtlCall call) async {
      final String raw = call.params['id']!;
      final String id = raw.startsWith('game:') ? raw.substring(5) : raw;
      final GalgameRow? row = await kit.context.appModel.database.getGalgame(
        id,
      );
      if (row == null) throw CtlFailure.notFound('游戏库里没有 game:$id');
      // 正向路由按缓存组装更新，先在同一事务里刷新它。
      await kit.context.appModel.galgameRepo.load();
      final List<String> keys = touched(call);
      return <String, Object?>{
        'key': <String, Object?>{'id': id, 'keys': keys},
        'old': values(row, keys),
        'storedPaths': true,
      };
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: before,
          before: _display(before['old']),
          after: _display(before['new']),
        ),
    restore: databaseRestore(
      kit,
      (
        FushiDatabase db,
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final Object? key = payload['key'];
        final Object? old = payload['old'];
        final Object? expected = payload['new'];
        if (key is! Map ||
            key['id'] is! String ||
            old is! Map ||
            expected is! Map) {
          return const OpUndoOutcome.failed('游戏条目快照不完整');
        }
        final String id = key['id']! as String;
        final List<String> keys = opUndoStrings(key['keys']);
        if (keys.isEmpty ||
            !fields.containsAll(keys) ||
            keys.any(
              (String k) => !old.containsKey(k) || !expected.containsKey(k),
            ) ||
            (keys.contains('completedAt') && !keys.contains('playStatus'))) {
          return const OpUndoOutcome.superseded('游戏条目字段不匹配');
        }
        if (!(await gameCtlHost(
          kit.context,
        ).loadGames()).any((GalgameEntry g) => g.id == id)) {
          return const OpUndoOutcome.superseded('游戏已不在库中或不可见');
        }
        final GalgameRow? row = await db.getGalgame(id);
        if (row == null) return const OpUndoOutcome.superseded();
        final bool stored = payload['storedPaths'] == true;
        final Map<String, Object?> current = stored
            ? values(row, keys)
            : readEntry(galgameEntryFromRow(row), keys);
        if (keys.any(
          (String k) => jsonEncode(current[k]) != jsonEncode(expected[k]),
        )) {
          return const OpUndoOutcome.superseded();
        }
        final patch = <String, Object?>{for (final String k in keys) k: old[k]};
        if (patch.containsKey('playStatus')) {
          final int status = GalgamePlayStatus.values
              .byName(patch['playStatus']! as String)
              .value;
          if (patch.containsKey('completedAt')) {
            await db.restoreGalgamePlayStatus(
              id,
              status,
              patch['completedAt'] as int?,
            );
          } else {
            // 旧账本没有完成时间，由原状态写口维护。
            await db.setGalgamePlayStatus(id, status);
          }
        } else {
          await _restoreEntryFields(db, row, patch, stored);
        }
        return const OpUndoOutcome.done();
      },
      afterCommit: (Map<String, Object?> payload) async {
        final GalgameRepository repo = kit.context.appModel.galgameRepo;
        await repo.load();
        final key = payload['key']! as Map;
        if (opUndoStrings(key['keys']).contains('playStatus')) {
          final String id = key['id']! as String;
          final GalgameEntry? updated = repo.byId(id);
          if (updated != null) {
            repo.onPlayStatusChanged?.call(id, updated.playStatus);
          }
        }
      },
    ),
  );
}

/// 只提交当前操作拥有的列；自定义列是 JSON，只替换指定的成员。
Future<void> _restoreEntryFields(
  FushiDatabase db,
  GalgameRow row,
  Map<String, Object?> patch,
  bool stored,
) async {
  const customKeys = <String, String>{
    'customName': 'name',
    'summary': 'summary',
    'tags': 'tags',
    'developer': 'developer',
    'review': 'userReview',
    'rating': 'userRating',
    'nsfw': 'nsfw',
  };
  Value<String?> custom = const Value.absent();
  if (patch.keys.any(customKeys.containsKey)) {
    final data = Map<String, Object?>.from(
      jsonDecode(row.customDataJson ?? '{}') as Map,
    );
    for (final MapEntry<String, Object?> e in patch.entries) {
      final String? key = customKeys[e.key];
      if (key == null) continue;
      final Object? value = e.value;
      if (value == null || (value is List && value.isEmpty)) {
        data.remove(key);
      } else {
        data[key] = value;
      }
    }
    custom = Value<String?>(data.isEmpty ? null : jsonEncode(data));
  }
  Value<T> column<T>(String name) =>
      patch.containsKey(name) ? Value<T>(patch[name] as T) : Value<T>.absent();
  Value<StoredPath?> path(String name) {
    if (!patch.containsKey(name)) return const Value.absent();
    final String? raw = patch[name] as String?;
    return Value<StoredPath?>(
      stored && raw != null
          ? StoredPath.parse(raw)
          : rootRegistry.toStoredNullable(raw),
    );
  }

  await (db.update(db.galgames)..where((t) => t.id.equals(row.id))).write(
    GalgamesCompanion(
      exePath: path('exePath'),
      workdir: path('workdir'),
      launchArgs: column('launchArgs'),
      japaneseLocaleMode: column('locale'),
      upscalingMode: column('upscaling'),
      language: column('language'),
      releaseDate: column('releaseDate'),
      customDataJson: custom,
    ),
  );
}

String? _display(Object? value) {
  if (value == null) return null;
  final String text = value is String ? value : jsonEncode(value);
  return text.length > 200 ? '${text.substring(0, 200)}…' : text;
}
