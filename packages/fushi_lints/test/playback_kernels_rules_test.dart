import 'package:fushi_lints/src/ledger/ledger.dart';
import 'package:fushi_lints/src/ledger/playback_play_sites.dart';
import 'package:fushi_lints/src/rules/episode_session_threading.dart';
import 'package:fushi_lints/src/rules/playback_play_sites.dart';
import 'package:fushi_lints/src/rules/seek_landing_guess.dart';

import 'rule_test_base.dart';

// 架构重构播放内核三条规则（H2 / H4 / H6）的单测：类型按仓库里的真实路径摆，
// 规则按解析出的元素判定。

const String _sessionLib =
    'lib/src/media/video/session/video_episode_session.dart';
const String _sessionSrc = '''
class VideoEpisodeState { String? path; }
class VideoEpisodeSession { final VideoEpisodeState state = VideoEpisodeState(); }
class VideoEpisodeSlot {
  VideoEpisodeSession get current => VideoEpisodeSession();
  VideoEpisodeSession open() => VideoEpisodeSession();
}
''';

const String _markerLib = 'lib/src/media/playback/starts_playback.dart';
const String _markerSrc = '''
final class StartsPlayback { const StartsPlayback._(); }
const StartsPlayback startsPlayback = StartsPlayback._();
''';

const String _videoLib = 'lib/src/media/video/video_player_controller.dart';
const String _videoSrc = '''
import '../playback/starts_playback.dart';

class VideoPlayerController {
  @startsPlayback
  Future<void> play() async {}
  @startsPlayback
  Future<bool> resumePlayback() async => true;
  @startsPlayback
  Future<void> togglePlayPause() => play();
  Future<void> pause() async {}
}
class SubController extends VideoPlayerController {
  @override
  Future<void> togglePlayPause() async {}
}
class Player {
  Future<void> play() async {}
}
''';

const String _trackerLib = 'lib/src/media/video/seek_tracker.dart';
const String _trackerSrc = '''
class SeekBackendEvent {
  const SeekBackendEvent.landed();
}
abstract interface class SeekEventSource {}
''';

class _SessionTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = EpisodeSessionThreadingRule();
    super.setUp();
    writePackageFile(_sessionLib, _sessionSrc);
  }
}

class _PlayTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = PlaybackPlaySitesRule();
    super.setUp();
    writePackageFile(_markerLib, _markerSrc);
    writePackageFile(_videoLib, _videoSrc);
  }
}

class _SeekTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SeekLandingGuessRule();
    super.setUp();
    writePackageFile(_trackerLib, _trackerSrc);
  }
}

const String _page = 'lib/src/pages/implementations/video_fushi_page.dart';

/// 账本里只登记了一种被调方法（`VideoPlayerController.play`）的文件。
const String _part =
    'lib/src/pages/implementations/video_fushi/web_source.part.dart';

/// seek 规则作用域里、账本没有豁免的文件。
const String _seekFile =
    'lib/src/pages/implementations/video_fushi/quality.part.dart';
const String _outside = 'lib/src/pages/implementations/other_page.dart';

/// 账本给 [_part] 的 `VideoPlayerController.play` 豁免数（测试跟着账走，不写死）。
final int _partVideoPlayAllowance = PlaybackPlaySites.ledger.allowances
    .firstWhere(
      (Allowance a) =>
          a.path == 'fushi/$_part' && a.kind == PlaybackPlaySites.videoPlay,
    )
    .count;

/// [n] 次 `c.play()`，每次占一行 12 个字符（`  c.play();\n`）。
String _playCalls(int n) =>
    '''
import '../../../media/video/video_player_controller.dart';

void f(VideoPlayerController c) {
${'  c.play();\n' * n}}
''';

void main() {
  defineRuleTests<_SessionTest>(_SessionTest.new, <
    String,
    RuleCase<_SessionTest>
  >{
    'currentAsArgument_reported': (_SessionTest t) async {
      const String src = '''
import '../../media/video/session/video_episode_session.dart';

void load({required VideoEpisodeSession session}) {}
void f(VideoEpisodeSlot slot) => load(session: (slot.current));
''';
      final String path = t.writePackageFile(_page, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'slot.current'),
      ]);
    },
    'positionalArgument_aliasImport_reported': (_SessionTest t) async {
      const String src = '''
import '../../media/video/session/video_episode_session.dart' as s;

void load(s.VideoEpisodeSession session) {}
void f(s.VideoEpisodeSlot slot) => load(slot.current);
''';
      final String path = t.writePackageFile(_page, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'slot.current'),
      ]);
    },
    'readWithSessionParameter_reported_evenInClosure': (_SessionTest t) async {
      const String src = '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  VideoEpisodeSession Function() apply(VideoEpisodeSession session) {
    return () => slot.current;
  }
}
''';
      final String path = t.writePackageFile(_page, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'slot.current'),
      ]);
    },
    'captureAtEntry_clean': (_SessionTest t) async {
      final String path = t.writePackageFile(_page, '''
import '../../media/video/session/video_episode_session.dart';

void load({required VideoEpisodeSession session}) {}
class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  void entry() {
    final VideoEpisodeSession session = slot.current;
    load(session: session);
    load(session: slot.open());
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'indirectGetter_withSessionParameter_reported': (_SessionTest t) async {
      const String src = '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  VideoEpisodeState get _episode => slot.current.state;
  VideoEpisodeState get _alias => _episode;
  void apply(VideoEpisodeSession session) {
    _alias.path = 'x';
  }
}
''';
      final String path = t.writePackageFile(_page, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('_alias.path'), 6),
      ]);
    },
    'afterAwait_directAndViaGetter_reported_beforeAwait_clean':
        (_SessionTest t) async {
          const String src = '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  VideoEpisodeState get _episode => slot.current.state;
  Future<void> load(Future<void> f) async {
    _episode.path = 'before';
    final VideoEpisodeSession session = slot.current;
    await f;
    session.state.path = 'ok';
    _episode.path = 'late';
    slot.current.state.path = 'late2';
  }
}
''';
          final String path = t.writePackageFile(_page, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lint(src.indexOf("_episode.path = 'late'"), 8),
            t.lintAt(src, 'slot.current', occurrence: 2),
          ]);
        },
    'afterAwait_inLoop_and_inSetStateClosure_reported': (_SessionTest t) async {
      const String src = '''
import '../../media/video/session/video_episode_session.dart';

void setState(void Function() f) => f();
class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  VideoEpisodeState get _episode => slot.current.state;
  Future<void> poll(List<Future<void>> fs) async {
    for (final Future<void> f in fs) {
      _episode.path = 'loop';
      await f;
    }
    setState(() => _episode.path = 'closure');
  }
}
''';
      final String path = t.writePackageFile(_page, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf("_episode.path = 'loop'"), 8),
        t.lint(src.indexOf("_episode.path = 'closure'"), 8),
      ]);
    },
    'syncFunction_and_closureOwnAwait_clean': (_SessionTest t) async {
      final String path = t.writePackageFile(_page, '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  VideoEpisodeState get _episode => slot.current.state;
  void sync() => _episode.path = 'x';
  Future<void> entry(Future<void> f) async {
    _episode.path = 'first';
    final Future<void> Function() later = () async {
      await f;
    };
    await later();
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'otherCurrentGetter_clean': (_SessionTest t) async {
      final String path = t.writePackageFile(_page, '''
import '../../media/video/session/video_episode_session.dart';

class Other { VideoEpisodeSession get current => VideoEpisodeSession(); }
void load(VideoEpisodeSession session) {}
void f(Other o, VideoEpisodeSession session) => load(o.current);
''');
      await t.assertNoDiagnosticsInFile(path);
    },
  });

  defineRuleTests<_PlayTest>(_PlayTest.new, <String, RuleCase<_PlayTest>>{
    'unregisteredFile_reported_callAndTearOff': (_PlayTest t) async {
      const String src = '''
import '../../../media/video/video_player_controller.dart' as v;

Future<bool> Function() f(v.VideoPlayerController? c) {
  c?.play();
  return c!.resumePlayback;
}
''';
      final String path = t.writePackageFile(
        'lib/src/pages/implementations/reader_fushi/x.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('c?.play') + 3, 4),
        t.lintAt(src, 'resumePlayback'),
      ]);
    },
    'togglePlayPauseBypass_withHeldFlag_reported': (_PlayTest t) async {
      // 评审变异：用一个「是不是我停的」布尔量记账，事后经 togglePlayPause 续播。
      const String src = '''
import '../../../media/video/video_player_controller.dart';

class Lookup {
  bool _pausedByLookup = false;
  Future<void> close(VideoPlayerController c) async {
    if (_pausedByLookup) {
      _pausedByLookup = false;
      await c.togglePlayPause();
    }
  }
}
''';
      final String path = t.writePackageFile(
        'lib/src/pages/implementations/reader_fushi/z.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'togglePlayPause'),
      ]);
    },
    'overrideOfMarkedMethod_reported_unmarkedMethod_clean':
        (_PlayTest t) async {
          const String src = '''
import '../../media/video/video_player_controller.dart';

void f(SubController c) {
  c.togglePlayPause();
  c.pause();
}
''';
          final String path = t.writePackageFile(_outside, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'togglePlayPause'),
          ]);
        },
    'controllerImplFile_uncounted': (_PlayTest t) async {
      await t.assertNoDiagnosticsInFile(
        t.writePackageFile(_videoLib, _videoSrc),
      );
    },
    'sameNameOnOtherClass_clean': (_PlayTest t) async {
      final String path = t.writePackageFile(
        'lib/src/pages/implementations/reader_fushi/y.dart',
        '''
import '../../../media/video/video_player_controller.dart';

void f(Player p) => p.play();
''',
      );
      await t.assertNoDiagnosticsInFile(path);
    },
    'anyFileUnderLib_reported': (_PlayTest t) async {
      const String src = '''
import '../../media/video/video_player_controller.dart';

void f(VideoPlayerController c) => c.play();
''';
      final String path = t.writePackageFile(_outside, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('c.play') + 2, 4),
      ]);
    },
    'allowance_exact_clean': (_PlayTest t) async {
      final String path = t.writePackageFile(
        _part,
        _playCalls(_partVideoPlayAllowance),
      );
      await t.assertNoDiagnosticsInFile(path);
    },
    'allowance_exceeded_reportsAll': (_PlayTest t) async {
      final int n = _partVideoPlayAllowance + 1;
      final String src = _playCalls(n);
      final String path = t.writePackageFile(_part, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        for (int i = 0; i < n; i++)
          t.lint(src.indexOf('c.play', 0) + 2 + i * 12, 4),
      ]);
    },
    'allowance_unused_isStale': (_PlayTest t) async {
      final String path = t.writePackageFile(_part, 'void f() {}\n');
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.staleAllowance(),
      ]);
    },
  });

  defineRuleTests<_SeekTest>(_SeekTest.new, <String, RuleCase<_SeekTest>>{
    'fieldCountdown_reported_localCursor_clean': (_SeekTest t) async {
      const String src = '''
class Guess {
  int _graceTicks = 3;
  double _carry = 1;
  void tick() {
    _graceTicks--;
    _carry -= 1;
    int i = 3;
    i--;
  }
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_graceTicks--'),
      ]);
    },
    'compoundAndPrefixCountdown_reported': (_SeekTest t) async {
      const String src = '''
int lifetime = 9;
class Box { int left = 0; }
void tick(Box b) {
  lifetime -= 1;
  --b.left;
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'lifetime -= 1'),
        t.lintAt(src, '--b.left'),
      ]);
    },
    'intDistance_reported_doubleGeometry_clean': (_SeekTest t) async {
      const String src = '''
bool landed(int pos, int target) => ((pos - target)).abs() < 300;
bool near(double a, double b) => (a - b).abs() < 1;
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '((pos - target)).abs()'),
      ]);
    },
    'reviewMutation_selfAssignCountdown_reported': (_SeekTest t) async {
      const String src = '''
class Guess {
  int _jumpGraceTicks = 16;
  void tick() {
    _jumpGraceTicks = _jumpGraceTicks - 1;
  }
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_jumpGraceTicks = _jumpGraceTicks - 1'),
      ]);
    },
    'reviewMutation_ternaryDistance_reported': (_SeekTest t) async {
      const String src = '''
bool landed(int pos, int target) =>
    (pos > target ? pos - target : target - pos) < 300;
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'pos > target ? pos - target : target - pos'),
      ]);
    },
    'reviewMutation_timestampLifetime_reported': (_SeekTest t) async {
      const String src = '''
const int _kJumpTargetLifetimeMs = 1500;
class Guess {
  int _jumpTargetAtMs = 0;
  int _nowMs() => DateTime.now().millisecondsSinceEpoch;
  bool expired() => _nowMs() - _jumpTargetAtMs > _kJumpTargetLifetimeMs;
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_nowMs() - _jumpTargetAtMs > _kJumpTargetLifetimeMs'),
      ]);
    },
    // `DateTime.difference` / `Stopwatch.elapsed*` 的分支按 dart:core 的 getter 认；
    // analyzer_testing 的模拟 SDK 没有这些成员，写不出用例，由 count_sites 在真实
    // 代码上对账（有声书控制器里的命中即此分支）。
    'incrementThenCompare_reported_plainCounter_clean': (_SeekTest t) async {
      const String src = '''
class Guess {
  int _ticks = 0;
  int _served = 0;
  void tick() {
    _ticks++;
    if (_ticks > 12) _ticks = 0;
    _served += 1;
    if (_served > 0) {}
  }
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_ticks++'),
      ]);
    },
    'oneSidedTolerance_reported_indexBound_clean': (_SeekTest t) async {
      const String src = '''
const int _kToleranceMs = 300;
class Guess {
  int _targetMs = 0;
  int _index = 0;
  final List<int> items = <int>[];
  bool reached(int posMs) => posMs >= _targetMs - _kToleranceMs;
  bool last() => _index >= items.length - 1;
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'posMs >= _targetMs - _kToleranceMs'),
      ]);
    },
    // 审查变异：有声书的写法——容差做成带常量默认值的参数的纯函数，以及从记下的
    // 记录里取目标再减具名常量。
    'oneSidedTolerance_paramMargin_and_recordTarget_reported':
        (_SeekTest t) async {
          const String src = '''
const int _kToleranceMs = 300;
class Guess {
  ({int fileIndex, int positionMs})? _restore;
  static bool reached({
    required int posMs,
    required int targetMs,
    int toleranceMs = _kToleranceMs,
  }) => posMs >= targetMs - toleranceMs;
  bool transient(int rawMs) {
    final ({int fileIndex, int positionMs})? target = _restore;
    return target != null && rawMs < target.positionMs - _kToleranceMs;
  }
  bool inRange(int a, int b, int width) => a < b + width;
}
''';
          final String path = t.writePackageFile(
            'lib/src/media/audiobook/audiobook_seek.dart',
            src,
          );
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'posMs >= targetMs - toleranceMs'),
            t.lintAt(src, 'rawMs < target.positionMs - _kToleranceMs'),
          ]);
        },
    // 字节缓冲的下标边界不算容差。（Duration 差取绝对值——歌词播放器的「到了没有」
    // ——由 analyzer_testing 的 mock SDK 测不了：它的 Duration 没有 `-`；那一处由
    // tool/count_sites.dart 在真实代码上对账。）
    'literalMarginAgainstLength_clean': (_SeekTest t) async {
      const String src = '''
class Guess {
  int _offset = 0;
  final List<int> bytes = <int>[];
  bool fits() => _offset + 8 <= bytes.length;
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertNoDiagnosticsInFile(path);
    },
    'audiobookDirectory_inScope': (_SeekTest t) async {
      const String src = '''
class Guess {
  int _graceTicks = 3;
  void tick() => _graceTicks--;
}
''';
      final String path = t.writePackageFile(
        'lib/src/media/audiobook/x.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_graceTicks--'),
      ]);
    },
    'eventFabrication_and_sourceImpl_reported': (_SeekTest t) async {
      const String src = '''
import '../../../media/video/seek_tracker.dart';

class FakeBackend implements SeekEventSource {
  final Object e = const SeekBackendEvent.landed();
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'FakeBackend'),
        t.lintAt(src, 'const SeekBackendEvent.landed()'),
      ]);
    },
    'outsideScope_clean': (_SeekTest t) async {
      final String path = t.writePackageFile(_outside, '''
class Guess {
  int _graceTicks = 3;
  void tick() => _graceTicks--;
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'allowance_exact_clean_and_stale': (_SeekTest t) async {
      final String jump = t.writePackageFile(
        'lib/src/media/video/video_jump_history.dart',
        '''
bool far(int a, int b) => (a - b).abs() > 5000;
bool same(int a, int b) => (a - b).abs() < 500;
''',
      );
      await t.assertNoDiagnosticsInFile(jump);
      final String stale = t.writePackageFile(
        'lib/src/media/video/web_video_resume.dart',
        'void f() {}\n',
      );
      await t.assertDiagnosticsInFile(stale, <ExpectedDiagnostic>[
        t.staleAllowance(),
      ]);
    },
  });
}
