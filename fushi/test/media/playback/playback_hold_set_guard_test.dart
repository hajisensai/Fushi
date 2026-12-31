// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_corpus.dart';
import '../../helpers/source_guard.dart';

/// 「临时按住播放」只在 [PlaybackHoldSet] 里记账（架构重构 H6）。
///
/// 原先每个会暂停播放的功能各记一个「是不是我停的」布尔量，续播时用手写谓词去组合
/// 「别人是否还按着」；新来源漏改一处就是「自己播起来」或「永远停住」（BUG-072、
/// BUG-2544、BUG-4131、BUG-4198、BUG-4907/4908）。
///
/// 守的是结构，不靠旧名字：
///
/// 1. **每种媒体的续播口是登记清单**：由 fushi_lints 规则 `fushi_playback_play_sites`
///    按解析出的方法（有声书 / 音乐引擎 / 视频控制器的 play、resumePlayback，网页页的
///    `_play`）计数，账本在 `packages/fushi_lints/lib/src/ledger/playback_play_sites.dart`；
///    新写一处「事后替用户播起来」——不管记账的变量叫什么——都要多一个调用点，于是红；
/// 2. **「记住原来在不在播 / 是谁停的」这类名字是登记清单**，新增一个就红；
/// 3. 每种媒体持有一个 [PlaybackHoldSet]，手机遥控查词经播放页自己的那一个。

const Set<String> _bannedExactIdentifiers = <String>{
  'shouldResumeAfterLookupDismiss',
  'shouldResumeAfterBackground',
  'MusicLookupPause',
  'musicLyricsShouldPauseForLookup',
};

bool _isBannedIdentifier(String name) {
  if (_bannedExactIdentifiers.contains(name)) return true;
  if (name.startsWith('_pausedFor') && name.length > '_pausedFor'.length) {
    final int codeUnit = name.codeUnitAt('_pausedFor'.length);
    return codeUnit >= 0x41 && codeUnit <= 0x5A;
  }
  return false;
}

List<String> _findRemovedPlaybackHoldPatterns(String source) {
  if (!source.contains('_pausedFor') &&
      !source.contains('shouldResumeAfter') &&
      !source.contains('MusicLookupPause') &&
      !source.contains('musicLyricsShouldPauseForLookup') &&
      !source.contains('wasPlaying')) {
    return const <String>[];
  }
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> hits = <String>[];
  for (Token t = unit.beginToken; !t.isEof; t = t.next!) {
    if (t.isKeywordOrIdentifier && _isBannedIdentifier(t.lexeme)) {
      hits.add(t.lexeme);
    }
  }
  // 「记下原来在不在播 → 暂停 → 事后照原样续播」的局部写法：
  // `bool wasPlaying = <含 isPlaying>; if (wasPlaying) [await] <...>.pause(...);`
  // 语句表有两种宿主：块与 switch 的 case 体（case 体不包 Block）。
  final List<NodeList<Statement>> statementLists = <NodeList<Statement>>[
    for (final Block block in nodesOf<Block>(unit)) block.statements,
    for (final SwitchMember member in nodesOf<SwitchMember>(unit))
      member.statements,
  ];
  for (final NodeList<Statement> stmts in statementLists) {
    for (int i = 0; i + 1 < stmts.length; i++) {
      final Statement first = stmts[i];
      final Statement second = stmts[i + 1];
      if (first is! VariableDeclarationStatement || second is! IfStatement) {
        continue;
      }
      final bool declaresWasPlaying = first.variables.variables.any(
        (VariableDeclaration v) =>
            v.name.lexeme == 'wasPlaying' &&
            v.initializer != null &&
            identifiersIn(v.initializer!).contains('isPlaying'),
      );
      if (!declaresWasPlaying) continue;
      final Expression cond = second.expression.unParenthesized;
      if (cond is! SimpleIdentifier || cond.name != 'wasPlaying') continue;
      final bool callsPause = nodesOf<MethodInvocation>(
        second.thenStatement,
      ).any((MethodInvocation call) => call.methodName.name == 'pause');
      if (callsPause) {
        hits.add('${first.toSource()} ${second.toSource()}');
      }
    }
  }
  return hits;
}

void main() {
  Map<String, String> masked() => <String, String>{
    for (final SourceFile f in dartSourcesUnder('lib'))
      f.path: maskComments(f.text.replaceAll('\r\n', '\n')),
  };

  test('已删的标志位、组合谓词与各媒体自备的小抽象不再写回来', () {
    final List<String> hits = <String>[];
    for (final SourceFile f in dartSourcesUnder('lib')) {
      for (final String hit in _findRemovedPlaybackHoldPatterns(f.text)) {
        hits.add('${f.path}: $hit');
      }
    }
    expect(hits, isEmpty);
  });

  test('「记住原来在不在播 / 是谁停的」的名字是登记清单：新增一个就红', () {
    final RegExp remembered = RegExp(
      r'\b_?\w*(?:[wW]asPlaying|[wW]erePlaying|[wW]asPaused|[sS]houldResume|'
      r'[rR]esumeAfter|[rR]esumeMain|[rR]esumeOn[A-Z]|[rR]esumeWhen|'
      r'[sS]toppedBy|[sS]toppedFor|[pP]ausedBy|[pP]ausedFor|[pP]layAfter|'
      r'[aA]utoPaused)\w*',
    );
    bool inScope(String path) =>
        path.startsWith('lib/src/media/audiobook/') ||
        path.startsWith('lib/src/media/music/') ||
        path.startsWith('lib/src/media/video/') ||
        path.startsWith('lib/src/media/manga/') ||
        path.startsWith('lib/src/media/playback/') ||
        path.startsWith('lib/src/pages/implementations/') ||
        path == 'lib/src/models/app_model.dart' ||
        path == 'lib/src/sync/video_remote_host.dart';
    // 路径 → 名字 → 它为什么不是「临时按住播放后替用户续播」的私账。
    const Map<String, Map<String, String>>
    allowed = <String, Map<String, String>>{
      'lib/src/media/playback/playback_hold_set.dart': <String, String>{
        '_wasPlaying': '内核自己观察「停 → 播」跳变',
      },
      'lib/src/media/audiobook/audiobook_controller.dart': <String, String>{
        'resumeMain':
            'stopClip 的参数：放开 PlaybackHoldReason.clipPreview 时要不要让 hold set 续播主音频',
      },
      'lib/src/pages/implementations/reader_fushi_page.dart': <String, String>{
        'resumeMain': '同上（调用参数）',
      },
      'lib/src/media/audiobook/remote/audiobookshelf_progress_sync.dart':
          <String, String>{'_wasPlaying': '上报进度用的播放态边沿，不碰播放'},
      'lib/src/media/audiobook/tts/tts_read_along.dart': <String, String>{
        '_wasPlaying': '朗读跟读的播放态边沿',
        'wasPlaying': '换音源后按原播放态重开（不是暂停后续播）',
        '_resumeAfterFailure': 'TTS 合成失败后的重试',
      },
      'lib/src/pages/implementations/reader_fushi/tts.part.dart':
          <String, String>{'wasPlaying': '换音源后按原播放态重开'},
      'lib/src/media/music/mpv_music_output_backend.dart': <String, String>{
        'wasPlaying': '换输出设备后按原播放态重开',
      },
      'lib/src/media/music/apple_music/apple_music_web_bridge.dart':
          <String, String>{'wasPlaying': 'MusicKit 状态机的边沿'},
      'lib/src/pages/implementations/video_fushi_page.dart': <String, String>{
        '_playAfterSourceReviewIfReady': '片源确认后的首次起播',
        '_resumeAfterBackgroundIfNeeded': '回前台时放开 background 持有的入口',
        'resumeOnLookupLeave': '「鼠标移开查词后续播」设置项',
        'shouldAutoResumeOnHoverLeave': '同上的判定',
      },
    };
    final List<String> unexpected = <String>[];
    final Map<String, Set<String>> seen = <String, Set<String>>{};
    masked().forEach((String path, String code) {
      if (!inScope(path)) return;
      for (final RegExpMatch m in remembered.allMatches(code)) {
        final String name = m.group(0)!;
        seen.putIfAbsent(path, () => <String>{}).add(name);
        if (!(allowed[path]?.containsKey(name) ?? false)) {
          unexpected.add('$path: $name');
        }
      }
    });
    expect(
      unexpected.toSet(),
      isEmpty,
      reason:
          '新的暂停来源加一个 PlaybackHoldReason，入口 acquire、出口 release；'
          '「要不要替用户续播」只在 PlaybackHoldSet 里判。确实不是这一类的，在清单里'
          '登记并写明理由。',
    );
    final List<String> stale = <String>[
      for (final MapEntry<String, Map<String, String>> e in allowed.entries)
        for (final String name in e.value.keys)
          if (!(seen[e.key]?.contains(name) ?? false)) '${e.key}: $name',
    ];
    expect(stale, isEmpty, reason: '清单里登记的名字已不存在，从清单删掉');
  });

  test('手机遥控查词经播放页自己的 PlaybackHoldSet', () {
    final Map<String, String> code = masked();
    final String host = code['lib/src/sync/video_remote_host.dart']!;
    expect(
      host.contains(
        'binding.lookupHolds.acquire(\n'
        '            PlaybackHoldReason.remoteLookup,\n'
        '            pause: pause,',
      ),
      isTrue,
    );
    expect(
      host.contains('PlaybackHoldReason.remoteLookup,\n      resume: resume,'),
      isTrue,
    );
    expect(
      RegExp(r'final bool resume;').hasMatch(host),
      isFalse,
      reason: '查词记录里不再自记「关的时候要不要播」',
    );
    for (final String path in <String>[
      'lib/src/pages/implementations/video_fushi/remote_control.part.dart',
      'lib/src/pages/implementations/web_video_fushi_page.dart',
    ]) {
      expect(
        code[path]!.contains('playbackHolds: _playbackHolds,'),
        isTrue,
        reason: '$path 的遥控绑定必须交出本页的 PlaybackHoldSet',
      );
    }
  });

  // BUG-4198：桌面歌词点词查词不遵守「查词时暂停」。
  group('桌面歌词点词查词的接线', () {
    String read(String p) =>
        File(p).readAsStringSync().replaceAll('\r\n', '\n');

    test('desktop lyric onLookup pauses on both lookup routes', () {
      // 音乐域（MusicHost）把「真弹出查词卡」回调交给 AppModel 的悬浮字幕查词路由；路由在
      // 全局查词卡与应用内查词卡两条路线上都先回调它，再弹卡。
      // 都按语法树取（BUG-5876）。
      final String music = read('lib/src/models/music_host.dart');
      final DartSource musicHost = DartSource.library(
        'lib/src/models/music_host.dart',
      );
      final List<Expression> surface = callsNamed(
        musicHost.namedArgument('desktop'),
        'FloatingLyricMusicSurface',
      );
      expect(surface, hasLength(1));
      // onShown 挂在 onLookup 转给路由的那次调用上（surface 子树里唯一一处）。
      expect(
        <String>[
          for (final Expression e in namedArgumentNodes(
            surface.single,
            'onShown',
          ))
            e.toSource(),
        ],
        <String>['lookupStarted'],
      );
      expect(music, contains('_musicPrefs.musicLyricsLookupPause'));
      final String app = read('lib/src/models/app_model.dart');
      final String body = DartSource.library(
        'lib/src/models/app_model.dart',
      ).bodyCode('routeFloatingLyricLookup', owner: 'AppModel');
      expect(
        'onShown?.call();'.allMatches(body).length,
        2,
        reason: '两条查词路线都要遵守「查词时暂停」',
      );
      expect(
        app,
        contains('GlobalLookupController.instance.addHiddenListener('),
      );
      expect(
        app,
        contains('FloatingLyricLookupNotifier.instance.lookupClosed'),
      );
    });

    test('global card fires hidden listeners on a desktop dismissal', () {
      // `_onOverlayHidden` 在 `finally` 之前的那一段（按语法树取，BUG-5876）。
      final DartSource ctl = DartSource.library(
        'lib/src/lookup/global_lookup_controller.dart',
      );
      final FunctionBody hidden = ctl.body(
        '_onOverlayHidden',
        owner: 'GlobalLookupController',
      );
      final List<TryStatement> tries = nodesOf<TryStatement>(
        hidden,
      ).where((TryStatement t) => t.finallyBlock != null).toList();
      expect(tries, isNotEmpty, reason: '_onOverlayHidden 应有 try/finally');
      final String body = ctl
          .code(hidden)
          .substring(0, tries.first.finallyKeyword!.offset - hidden.offset);
      final int desktop = body.indexOf("if (route.source == 'desktop')");
      expect(desktop, isNonNegative);
      expect(body.substring(desktop), contains('_hiddenListeners'));
    });

    test('in-app card announces close when its last layer is popped', () {
      final String src = read(
        'lib/src/media/audiobook/floating_lyric_lookup_host.dart',
      );
      expect(src, contains('onPop: _onPop,'));
      final String body = DartSource.library(
        'lib/src/media/audiobook/floating_lyric_lookup_host.dart',
      ).bodyCode('_onPop', owner: '_FloatingLyricLookupHostState');
      expect(body, contains('popNestedPopupAt(index, _popup)'));
      expect(body, contains('_notifier.notifyLookupClosed()'));
    });
  });

  test('各媒体的查词暂停都接在 PlaybackHoldSet 上', () {
    final Map<String, String> code = masked();
    for (final String path in <String>[
      'lib/src/pages/implementations/video_fushi_page.dart',
      'lib/src/pages/implementations/web_video_fushi_page.dart',
      'lib/src/media/music/music_session.dart',
      // 阅读器的查词暂停归有声书绑定子域（G6）。
      'lib/src/pages/implementations/reader_fushi/controllers/reader_audiobook_binding.dart',
      'lib/src/media/manga/reader/manga_lookup_pause.dart',
    ]) {
      expect(code[path], contains('PlaybackHoldSet('), reason: path);
    }
    // 音乐只有会话上那一份：歌词页、桌面歌词查词、系统音频打断共用（review-pk-h6-interrupt）。
    expect(
      code['lib/src/pages/implementations/music/music_lyrics_page.dart'],
      allOf(
        contains('musicSession.holds'),
        isNot(contains('PlaybackHoldSet(')),
      ),
    );
    expect(
      code['lib/src/models/music_host.dart'],
      allOf(contains('session.holds'), isNot(contains('PlaybackHoldSet('))),
    );
    // 系统音频打断经同一条映射记进按住集合，不再各记一个布尔量。
    for (final String path in <String>[
      'lib/src/media/music/music_session.dart',
      'lib/src/media/video/video_background_media_session.dart',
    ]) {
      expect(code[path], contains('applyAudioInterruption('), reason: path);
    }
    // 没有别的暂停来源的播放器（扩展宿主的浏览器标签页）：遥控查词自带一份。
    expect(
      code['lib/src/sync/video_remote_host.dart'],
      contains('PlaybackHoldSet('),
    );
  });

  // BUG-5934：视频页 / 网页视频页 / 手机遥控查词不看「查词时暂停」，关了照停。
  // `acquire` 的 `pause` 已改成必填（漏传编不过）；这里再守两件编译器管不到的事。
  group('查词类持有跟「查词时暂停」设置走', () {
    test('查词类来源不把 pause 写死成 true', () {
      final RegExp hardcoded = RegExp(
        r'acquire\(\s*PlaybackHoldReason\.'
        r'(?:lookup|companionLookup|remoteLookup|desktopLyricsLookup|'
        r'floatingLyricLookup)\s*,\s*'
        r'pause:\s*true',
      );
      // 路径 → 写死的次数 + 为什么这里本就该停。
      const Map<String, (int, String)> allowed = <String, (int, String)>{
        'lib/src/sync/video_remote_host.dart': (
          1,
          '_borrowPlayback：手机试听借走电脑播放器（seek / 播 / 停），开关关着开的'
              '查词在第一次试听时才真正按住，关查词时回到原位续播',
        ),
      };
      final Map<String, int> hits = <String, int>{};
      masked().forEach((String path, String code) {
        final int n = hardcoded.allMatches(code).length;
        if (n > 0) hits[path] = n;
      });
      expect(hits, <String, int>{
        for (final MapEntry<String, (int, String)> e in allowed.entries)
          e.key: e.value.$1,
      });
    });

    test('每个查词入口把设置传进 acquire', () {
      final Map<String, String> code = masked();
      // 路径 → 该处 acquire 必须带的 `pause:` 实参。
      const Map<String, String> sites = <String, String>{
        'lib/src/pages/implementations/video_fushi/lookup_favorite.part.dart':
            'pause: ReaderFushiSource.instance.pauseOnLookup',
        'lib/src/pages/implementations/web_video_fushi_page.dart':
            'pause: ReaderFushiSource.instance.pauseOnLookup',
        'lib/src/pages/implementations/reader_fushi/lookup.part.dart':
            'pause: ReaderFushiSource.instance.pauseOnLookup',
        'lib/src/media/manga/reader/manga_lookup_pause.dart': 'pause: enabled',
        'lib/src/pages/implementations/music/music_lyrics_page.dart':
            'pause: MusicPreferences(appModel.prefsRepo).musicLyricsLookupPause',
        'lib/src/models/music_host.dart':
            'pause: _musicPrefs.musicLyricsLookupPause',
        'lib/src/sync/video_remote_host.dart': 'pause: pause',
        // 有声书悬浮字幕点词：会话把注入的「查词时暂停」传给控制器，控制器原样传给 acquire。
        'lib/src/media/audiobook/audiobook_session.dart':
            'holdForFloatingLyricLookup(pause: _pauseOnLookup())',
        'lib/src/media/audiobook/audiobook_controller.dart': 'pause: pause',
        'lib/src/models/audiobook_session_host.dart':
            'pauseOnLookup: () => _context.readerPauseOnLookup',
        'lib/src/models/app_model.dart':
            'bool get readerPauseOnLookup => ReaderFushiSource.instance.pauseOnLookup',
      };
      sites.forEach((String path, String arg) {
        expect(code[path], contains(arg), reason: path);
      });
      // 手机遥控查词的开关由互联域装配注入宿主。
      expect(
        code['lib/src/sync/sync_host_assembly.dart'],
        contains(
          'pauseOnLookup: () => ReaderFushiSource.instance.pauseOnLookup',
        ),
      );
    });
  });
}
