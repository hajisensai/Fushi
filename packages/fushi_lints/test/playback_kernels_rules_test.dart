import 'package:fushi_lints/src/rules/episode_session_threading.dart';
import 'package:fushi_lints/src/rules/playback_play_sites.dart';
import 'package:fushi_lints/src/rules/seek_landing_guess.dart';

import 'rule_test_base.dart';

// 架构重构播放内核三条规则（H2 / H4 / H6）的单测：类型按仓库里的真实路径摆，
// 规则按解析出的元素判定。

const String _sessionLib =
    'lib/src/media/video/session/video_episode_session.dart';
const String _sessionSrc = '''
class VideoEpisodeSession {}
class VideoEpisodeSlot {
  VideoEpisodeSession get current => VideoEpisodeSession();
  VideoEpisodeSession open() => VideoEpisodeSession();
}
''';

const String _videoLib = 'lib/src/media/video/video_player_controller.dart';
const String _videoSrc = '''
class VideoPlayerController {
  Future<void> play() async {}
  Future<bool> resumePlayback() async => true;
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
const String _part =
    'lib/src/pages/implementations/video_fushi/remote_control.part.dart';
const String _outside = 'lib/src/pages/implementations/other_page.dart';

void main() {
  defineRuleTests<_SessionTest>(
    _SessionTest.new,
    <String, RuleCase<_SessionTest>>{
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
      'readWithSessionParameter_reported_evenInClosure':
          (_SessionTest t) async {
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
      'otherCurrentGetter_clean': (_SessionTest t) async {
        final String path = t.writePackageFile(_page, '''
import '../../media/video/session/video_episode_session.dart';

class Other { VideoEpisodeSession get current => VideoEpisodeSession(); }
void load(VideoEpisodeSession session) {}
void f(Other o, VideoEpisodeSession session) => load(o.current);
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );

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
    'outsideScope_clean': (_PlayTest t) async {
      final String path = t.writePackageFile(_outside, '''
import '../../media/video/video_player_controller.dart';

void f(VideoPlayerController c) => c.play();
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'allowance_exact_clean': (_PlayTest t) async {
      final String path = t.writePackageFile(_part, '''
import '../../../media/video/video_player_controller.dart';

void f(VideoPlayerController c) {
  c.play();
  c.play();
  c.play();
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'allowance_exceeded_reportsAll': (_PlayTest t) async {
      const String src = '''
import '../../../media/video/video_player_controller.dart';

void f(VideoPlayerController c) {
  c.play();
  c.play();
  c.play();
  c.play();
}
''';
      final String path = t.writePackageFile(_part, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        for (int i = 0; i < 4; i++)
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
      final String path = t.writePackageFile(_page, src);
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
      final String path = t.writePackageFile(_page, src);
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
      final String path = t.writePackageFile(_page, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '((pos - target)).abs()'),
      ]);
    },
    'eventFabrication_and_sourceImpl_reported': (_SeekTest t) async {
      const String src = '''
import '../../media/video/seek_tracker.dart';

class FakeBackend implements SeekEventSource {
  final Object e = const SeekBackendEvent.landed();
}
''';
      final String path = t.writePackageFile(_page, src);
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
