import 'package:analyzer_testing/analysis_rule/analysis_rule.dart'
    show PackageBuilder;
import 'package:fushi_lints/src/ledger/ledger.dart';
import 'package:fushi_lints/src/ledger/playback_play_sites.dart';
import 'package:fushi_lints/src/ledger/seek_landing_guess.dart';
import 'package:fushi_lints/src/ledger/seek_target_projection.dart';
import 'package:fushi_lints/src/rules/episode_session_threading.dart';
import 'package:fushi_lints/src/rules/playback_play_sites.dart';
import 'package:fushi_lints/src/rules/seek_landing_guess.dart';
import 'package:test/test.dart'
    show contains, expect, isEmpty, isFalse, isNot, isTrue, test;

import 'rule_test_base.dart';

// 架构重构播放内核三条规则（H2 / H4 / H6）的单测：类型按仓库里的真实路径摆，
// 规则按解析出的元素判定。

const String _sessionLib =
    'lib/src/media/video/session/video_episode_session.dart';
const String _sessionSrc = '''
final class CurrentSessionDerived { const CurrentSessionDerived._(); }
const CurrentSessionDerived currentSessionDerived = CurrentSessionDerived._();
class VideoEpisodeState { String? path; }
class VideoEpisodeSession { final VideoEpisodeState state = VideoEpisodeState(); }
class VideoEpisodeTask {
  VideoEpisodeTask._(this._session);
  final VideoEpisodeSession _session;
  VideoEpisodeSession get session => _session;
}
class VideoEpisodeSlot {
  VideoEpisodeSession? _current;
  @currentSessionDerived
  VideoEpisodeSession get current => _current ?? VideoEpisodeSession();
  @currentSessionDerived
  VideoEpisodeTask beginTask(int kind) {
    final VideoEpisodeSession session = current;
    final VideoEpisodeTask task = VideoEpisodeTask._(session);
    return task;
  }
  @currentSessionDerived
  VideoEpisodeTask currentTask(int kind) => beginTask(kind);
  VideoEpisodeSession open() => _current = VideoEpisodeSession();
  bool get opened => _current != null;
}
''';

const String _markerLib = 'lib/src/media/playback/starts_playback.dart';
const String _markerSrc = '''
final class StartsPlayback { const StartsPlayback._(); }
const StartsPlayback startsPlayback = StartsPlayback._();
final class PlaybackGate { const PlaybackGate._(); }
const PlaybackGate playbackGate = PlaybackGate._();
final class PlayIntentState { const PlayIntentState._(); }
const PlayIntentState playIntentState = PlayIntentState._();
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
  @startsPlayback
  Future<void> loadWeb() async {}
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
import 'package:fushi_core/src/utils/seek_target.dart';

class SeekRequest {
  SeekRequest(this.targetMs);
  @seekTarget
  final int targetMs;
}
class SeekTracker {
  SeekRequest? _inFlight;
  SeekRequest? get inFlight => _inFlight;
  @seekTarget
  int? get inFlightTargetMs => _inFlight?.targetMs;
  @bestKnownPosition
  int reconcile(int rawMs) => _inFlight?.targetMs ?? rawMs;
}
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
    // 第三方播放器按「库 × 类 × 方法」认：用同名的包摆出它们出声的 API。
    final PackageBuilder justAudio = newPackage('just_audio');
    final PackageBuilder mediaKit = newPackage('media_kit');
    super.setUp();
    justAudio.addFile('lib/just_audio.dart', '''
class AudioPlayer {
  Future<void> play() async {}
  Future<void> pause() async {}
}
''');
    mediaKit.addFile('lib/media_kit.dart', '''
class Player {
  Future<void> play() async {}
  Future<void> playOrPause() async {}
  Future<void> open(Object media, {bool play = true}) async {}
  PlayerStream get stream => PlayerStream();
}
class PlayerStream {
  Stream<bool> get playing => const Stream<bool>.empty();
}
''');
    writePackageFile(_markerLib, _markerSrc);
    writePackageFile(_videoLib, _videoSrc);
  }
}

class _SeekTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SeekLandingGuessRule();
    // 「在途 seek 的目标」标记按真实的库 URI 认（fushi_core）。
    final PackageBuilder core = newPackage('fushi_core');
    super.setUp();
    core.addFile('lib/src/utils/seek_target.dart', _seekTargetMarkers);
    writePackageFile(_trackerLib, _trackerSrc);
  }
}

class _ProjectionTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SeekTargetProjectionRule();
    final PackageBuilder core = newPackage('fushi_core');
    super.setUp();
    core.addFile('lib/src/utils/seek_target.dart', _seekTargetMarkers);
    writePackageFile(_trackerLib, _trackerSrc);
  }
}

/// 复审的原样复现：投影写在 fushi_audio 里 `fushi_seek_landing_guess` 作用域外的文件。
class _ProjectionAudioTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_audio';

  @override
  void setUp() {
    rule = SeekTargetProjectionRule();
    final PackageBuilder core = newPackage('fushi_core');
    super.setUp();
    core.addFile('lib/src/utils/seek_target.dart', _seekTargetMarkers);
  }
}

const String _seekTargetMarkers = '''
final class SeekTarget { const SeekTarget._(); }
const SeekTarget seekTarget = SeekTarget._();
final class BestKnownPosition { const BestKnownPosition._(); }
const BestKnownPosition bestKnownPosition = BestKnownPosition._();
''';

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
  c.loadWeb();
${'  c.play();\n' * n}}
''';

/// 「目标只按标记认」的共用样例：seek 规则查使用点，投影规则查声明处。
const String _marksOnlySrc = '''
import 'package:fushi_core/src/utils/seek_target.dart';

final class AudioSeekInFlight {
  const AudioSeekInFlight(this.fileIndex, this.positionMs);
  @seekTarget
  final int fileIndex;
  @seekTarget
  final int positionMs;
}
abstract interface class Facts {
  AudioSeekInFlight? get seekInFlight;
  int get positionMs;
}
class Coordinator {
  Coordinator(this._facts);
  final Facts _facts;
  bool get seekInFlight => _facts.seekInFlight != null;
  @seekTarget
  int? get _targetA => _facts.seekInFlight?.positionMs;
  @seekTarget
  int _targetB() => _facts.seekInFlight!.positionMs;
  int get _live => _facts.positionMs;
  int? get _unmarked => _facts.seekInFlight?.positionMs;
  int get _probeBest => _facts.seekInFlight?.positionMs ?? _facts.positionMs;
  int get _probeCond =>
      seekInFlight ? _facts.seekInFlight!.positionMs : _facts.positionMs;
  @bestKnownPosition
  int get best => _targetA ?? _live;
  bool a(int posMs) => posMs < (_targetA ?? 0) - 300;
  bool b(int posMs) => posMs >= _targetB() - 300;
  bool c(int posMs) => posMs.compareTo(_facts.seekInFlight!.positionMs) < 0;
  bool d(int posMs) {
    if (_facts.seekInFlight case AudioSeekInFlight(:final int positionMs)) {
      return posMs < positionMs - 300;
    }
    return false;
  }
  bool e(int posMs) {
    final AudioSeekInFlight(:positionMs) = _facts.seekInFlight!;
    return posMs >= positionMs;
  }
  bool inline(int posMs) {
    final int lo = _facts.seekInFlight?.positionMs ?? _facts.positionMs;
    return seekInFlight && posMs >= lo - 300;
  }
  bool viaUnmarked(int posMs) =>
      seekInFlight && (posMs >= _probeBest - 300 || posMs >= _probeCond - 300);
  bool viaBest(int posMs) => posMs < best - 300;
  bool live(int posMs) => posMs.compareTo(_live) < 0 || posMs < _live - 300;
}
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
    // 自拟变体（复审没列）：经值返回方法、字段快照、await 前造好的闭包读当前一程。
    'afterAwait_valueMethod_fieldSnapshot_closureCall_reported':
        (_SessionTest t) async {
          const String src = '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  VideoEpisodeSession? _snapshot;
  VideoEpisodeState _stateOf() => slot.current.state;
  void remember() {
    _snapshot = slot.current;
  }
  Future<void> load(Future<void> f) async {
    final void Function() write = () => _stateOf().path = 'closure';
    await f;
    _stateOf().path = 'method';
    _snapshot?.state.path = 'field';
    write();
  }
}
''';
          final String path = t.writePackageFile(_page, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lint(src.indexOf("_stateOf().path = 'method'"), 10),
            t.lint(src.indexOf("_snapshot?.state.path = 'field'"), 9),
            t.lint(src.indexOf('write();'), 7),
          ]);
        },
    // 边界与不算派生值的：无返回值的副作用 helper、异步操作入口、别的库的字段经
    // session.state 读、字段里存的是读当前一程的闭包（调用时才读）。
    'voidHelper_asyncEntry_foreignField_closureField_clean':
        (_SessionTest t) async {
          final String path = t.writePackageFile(_page, '''
import '../../media/video/session/video_episode_session.dart';

class Guard {
  Guard(this.current);
  final VideoEpisodeSession Function() current;
}
class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  late final Guard _guard = Guard(() => slot.current);
  VideoEpisodeState get _episode => slot.current.state;
  void _touch() => _episode.path = 'touch';
  Future<String?> query() async => _episode.path;
  Future<void> load(Future<void> f) async {
    final VideoEpisodeSession session = slot.current;
    _episode.path = 'before';
    await f;
    _touch();
    await query();
    session.state.path = session.state.path;
    _guard.current;
  }
}
''');
          await t.assertNoDiagnosticsInFile(path);
        },
    // 复审变异 E1：任务票绑在当前一程上，await 之后经 beginTask / currentTask 现开
    // 的票（及其 `.session`）读写，与读 current 同样会写到新一集上。入口处开好的票
    // 留在局部变量里，await 之后经它读写是对的。
    'reviewMutation_taskTicketAfterAwait_reported': (_SessionTest t) async {
      const String src = '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  Future<void> load(Future<void> f) async {
    final VideoEpisodeTask seq = slot.beginTask(1);
    await f;
    seq.session.state.path = 'ok';
    slot.beginTask(1).session.state.path = 'late';
    slot.currentTask(2).session.state.path = 'late2';
  }
}
''';
      final String path = t.writePackageFile(_page, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'slot.beginTask(1)', occurrence: 1),
        t.lintAt(src, 'slot.currentTask(2)'),
      ]);
    },
    // 自拟变体：形参里已有一程还现开任务票；经同步 helper 返回的票在 await 之后读
    // （helper 的返回值读了派生成员，进不动点）。
    'taskTicket_withSessionParameter_and_viaHelper_reported':
        (_SessionTest t) async {
          const String src = '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  VideoEpisodeTask _ticket() => slot.currentTask(3);
  void apply(VideoEpisodeSession session) {
    slot.beginTask(4);
  }
  Future<void> load(Future<void> f) async {
    await f;
    _ticket().session.state.path = 'late';
  }
}
''';
          final String path = t.writePackageFile(_page, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'slot.beginTask(4)'),
            t.lint(src.indexOf('_ticket().session'), 9),
          ]);
        },
    // 标记集合的闭合：会话库里返回值来自 `_current`（经局部变量 / 别的派生成员）、
    // 返回类型带着一程的公开成员必须带标记；带标记的必须是这样的成员。返回 bool 的、
    // 开新一程的（`open` 的返回值不读 `_current`）不算。
    'markerClosure_unmarkedDerived_and_staleMarker_reported':
        (_SessionTest t) async {
          const String src = '''
final class CurrentSessionDerived { const CurrentSessionDerived._(); }
const CurrentSessionDerived currentSessionDerived = CurrentSessionDerived._();
class VideoEpisodeState { String? path; }
class VideoEpisodeSession { final VideoEpisodeState state = VideoEpisodeState(); }
class VideoEpisodeTask {
  VideoEpisodeTask._(this._session);
  final VideoEpisodeSession _session;
  VideoEpisodeSession get session => _session;
}
class VideoEpisodeSlot {
  VideoEpisodeSession? _current;
  @currentSessionDerived
  VideoEpisodeSession get current => _current ?? VideoEpisodeSession();
  VideoEpisodeTask latest() => VideoEpisodeTask._(current);
  VideoEpisodeSession snapshot() {
    final VideoEpisodeSession? s = _current;
    return s!;
  }
  @currentSessionDerived
  VideoEpisodeSession fresh() => VideoEpisodeSession();
  VideoEpisodeSession open() => _current = VideoEpisodeSession();
  bool get opened => _current != null;
}
''';
          final String path = t.writePackageFile(_sessionLib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            _wholeLine(t, src, 'VideoEpisodeTask latest()'),
            t.lint(
              src.indexOf('VideoEpisodeSession snapshot()'),
              src.indexOf('return s!;\n  }') +
                  'return s!;\n  }'.length -
                  src.indexOf('VideoEpisodeSession snapshot()'),
            ),
            t.lint(
              src.indexOf(
                '@currentSessionDerived\n  VideoEpisodeSession fresh',
              ),
              src.indexOf(
                    'VideoEpisodeSession();\n  VideoEpisodeSession open',
                  ) +
                  'VideoEpisodeSession();'.length -
                  src.indexOf(
                    '@currentSessionDerived\n  VideoEpisodeSession fresh',
                  ),
            ),
          ]);
        },
    // async 成员返回的是 await 之后某一刻的值（类型是 Future，不带一程）：不要求带
    // 标记；带了反而报「去掉标记」。
    'markerClosure_asyncMember_notDerived': (_SessionTest t) async {
      const String src = '''
final class CurrentSessionDerived { const CurrentSessionDerived._(); }
const CurrentSessionDerived currentSessionDerived = CurrentSessionDerived._();
class VideoEpisodeState { String? path; }
class VideoEpisodeSession { final VideoEpisodeState state = VideoEpisodeState(); }
class VideoEpisodeSlot {
  VideoEpisodeSession? _current;
  @currentSessionDerived
  VideoEpisodeSession get current => _current ?? VideoEpisodeSession();
  Future<VideoEpisodeSession> later() async => current;
  @currentSessionDerived
  Future<VideoEpisodeSession> marked() async => current;
}
''';
      final String path = t.writePackageFile(_sessionLib, src);
      final int marked = src.indexOf(
        '@currentSessionDerived\n  Future<VideoEpisodeSession> marked',
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(marked, src.indexOf('current;\n}', marked) + 8 - marked),
      ]);
    },
    'markerClosure_mockSessionLibrary_clean': (_SessionTest t) async {
      await t.assertNoDiagnosticsInFile(
        t.writePackageFile(_sessionLib, _sessionSrc),
      );
    },
    // 真实代码里的形状（片段导出：第一次按只标起点，分支里 await 探 host 后 return）：
    // await 所在分支必定 return，分支之后开任务票不算 await 之后；分支不 return、或
    // return 只在一半路径上时照报。
    'afterAwait_inExitingBranch_clean_nonExiting_reported':
        (_SessionTest t) async {
          const String src = '''
import '../../media/video/session/video_episode_session.dart';

class Page {
  final VideoEpisodeSlot slot = VideoEpisodeSlot();
  bool marking = false;
  Future<void> toggle(Future<bool> probe) async {
    if (!marking) {
      if (!await probe) return;
      marking = true;
      return;
    }
    slot.currentTask(1).session.state.path = 'ok';
  }
  Future<void> half(Future<bool> probe) async {
    if (!marking) {
      if (await probe) return;
      marking = true;
    }
    slot.currentTask(2).session.state.path = 'late';
  }
}
''';
          final String path = t.writePackageFile(_page, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'slot.currentTask(2)'),
          ]);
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
    'closure_unmarkedWrapper_privateChain_tearOffGetter_reported':
        (_PlayTest t) async {
          // 评审变异：控制器实现文件里不计数的内部出声，经没标记的非私有方法暴露出去
          // ——直接包一层、经私有 helper 链、经 getter 交出 tear-off。私有 helper 自己
          // 不报（外面调不到）。
          const String src = '''
import '../playback/starts_playback.dart';

class VideoPlayerController {
  @startsPlayback
  Future<void> play() async {}
  Future<void> seekAndResume() async { await play(); }
  Future<void> reload() => _kick();
  Future<void> _kick() => _kick2();
  Future<void> _kick2() => play();
  Future<void> Function() get resumer => play;
  Future<void> _quiet() async { await play(); }
  Future<void> pause() async {}
}
''';
          final String path = t.writePackageFile(_videoLib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            _wholeLine(t, src, 'Future<void> seekAndResume'),
            _wholeLine(t, src, 'Future<void> reload'),
            _wholeLine(t, src, 'Future<void> Function() get resumer'),
          ]);
        },
    'closure_markedOverridesUnmarkedInterface_reported': (_PlayTest t) async {
      // 评审变异：带标记的实现覆写了没标记的接口方法，经接口类型调用就漏数。
      const String src = '''
import '../playback/starts_playback.dart';

abstract interface class Port {
  Future<void> start();
}
class VideoPlayerController implements Port {
  @startsPlayback
  Future<void> play() async {}
  @override
  @startsPlayback
  Future<void> start() async {}
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      final int at = src.indexOf('  @override') + 2;
      final int end = src.indexOf('Future<void> start() async {}') + 29;
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(at, end - at),
      ]);
    },
    'closure_variants_topLevelChain_static_setter_constructor_reported':
        (_PlayTest t) async {
          // 自拟变体：经顶层私有函数链出声的方法、静态方法、setter、构造函数、
          // 非私有顶层函数——标记挂不上或没挂，都是没人数的出声入口。
          const String src = '''
import '../playback/starts_playback.dart';

Future<void> _boot(VideoPlayerController c) => _boot2(c);
Future<void> _boot2(VideoPlayerController c) => c.play();
Future<void> bootAll(VideoPlayerController c) => _boot(c);
class VideoPlayerController {
  VideoPlayerController.autoplay() { play(); }
  @startsPlayback
  Future<void> play() async {}
  Future<void> warmUp() => _boot(this);
  static Future<void> starter(VideoPlayerController c) => c.play();
  set autoplay(bool v) { if (v) play(); }
}
''';
          final String path = t.writePackageFile(_videoLib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            _wholeLine(t, src, 'Future<void> bootAll'),
            _wholeLine(t, src, 'VideoPlayerController.autoplay()'),
            _wholeLine(t, src, 'Future<void> warmUp'),
            _wholeLine(t, src, 'static Future<void> starter'),
            _wholeLine(t, src, 'set autoplay'),
          ]);
        },
    'closure_markedOverride_ofMarked_and_privateOnly_clean':
        (_PlayTest t) async {
          // 自拟变体（反例）：覆写带标记的父类方法不必重复标；私有构造 / 私有 helper
          // 不暴露；只调 pause 的公开方法不出声。
          const String src = '''
import '../playback/starts_playback.dart';

abstract class Base {
  @startsPlayback
  Future<void> start();
}
class VideoPlayerController extends Base {
  VideoPlayerController._() { _go(); }
  @startsPlayback
  Future<void> play() async {}
  @override
  Future<void> start() => _go();
  Future<void> _go() => play();
  Future<void> stop() => pause();
  Future<void> pause() async {}
}
''';
          await t.assertNoDiagnosticsInFile(t.writePackageFile(_videoLib, src));
        },
    // 复审变异：有声书控制器里经私有 helper 调 just_audio `AudioPlayer.play` 的公开
    // 入口（setReaderVisible / 插图停留计时器 / 试听收尾）没标记——底集原先只锚在
    // media_kit 上，它们 0 诊断。
    'reviewMutation_justAudioViaPrivateHelper_reported': (_PlayTest t) async {
      const String src = '''
import 'dart:async';

import 'package:just_audio/just_audio.dart';

import '../playback/starts_playback.dart';

class AudiobookPlayerController {
  final AudioPlayer _player = AudioPlayer();
  @startsPlayback
  Future<void> play() => _activateMainPlayer();
  Future<void> _activateMainPlayer() => _player.play();
  void setReaderVisible(bool visible) { if (visible) _activateMainPlayer(); }
  void triggerImagePause() { Timer(const Duration(seconds: 1), () => _activateMainPlayer()); }
  Future<void> stopClip() async { await _player.pause(); }
}
''';
      final String path = t.writePackageFile(
        'lib/src/media/audiobook/audiobook_controller.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        _wholeLine(t, src, 'void setReaderVisible'),
        _wholeLine(t, src, 'void triggerImagePause'),
      ]);
    },
    'thirdParty_justAudio_and_mediaKitOpen_counted_playFalse_clean':
        (_PlayTest t) async {
          const String src = '''
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart' as mk;

void f(AudioPlayer a, mk.Player p) {
  a.play();
  a.pause();
  p.open('x', play: false);
  p.open('y');
  p.open('z', play: true);
}
''';
          final String path = t.writePackageFile(_outside, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lint(src.indexOf('a.play') + 2, 4),
            t.lint(src.indexOf("p.open('y')") + 2, 4),
            t.lint(src.indexOf("p.open('z'") + 2, 4),
          ]);
        },
    // 接口分派：实现了本包里没标记的抽象声明（端口）、调用时就出声的方法（直接或经
    // 私有 helper，计数的调用也算）——经端口类型调用就绕过了计数，端口必须标。有方法体
    // 的父类方法（框架钩子的基类）与只在闭包里出声的方法不算。
    'interfaceDispatch_unmarkedPort_reported_concreteBase_and_closure_clean':
        (_PlayTest t) async {
          const String src = '''
import '../../media/video/video_player_controller.dart';

abstract interface class Port { Future<void> go(); }
abstract class BaseState { void initState() {} }
class Direct implements Port {
  Direct(this.c);
  final VideoPlayerController c;
  @override
  Future<void> go() => c.play();
}
class ViaHelper implements Port {
  ViaHelper(this.c);
  final VideoPlayerController c;
  @override
  Future<void> go() => _kick();
  Future<void> _kick() => c.togglePlayPause();
}
class Page extends BaseState {
  Page(this.c);
  final VideoPlayerController c;
  @override
  void initState() { c.resumePlayback(); }
  Future<void> Function() later() => () => c.play();
}
''';
          final String path = t.writePackageFile(_outside, src);
          final int direct = src.indexOf('  @override') + 2;
          final int viaHelper = src.indexOf('  @override', direct) + 2;
          const String directEnd = 'Future<void> go() => c.play();';
          const String helperEnd = 'Future<void> go() => _kick();';
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lint(direct, src.indexOf(directEnd) + directEnd.length - direct),
            t.lint(src.indexOf('c.play()') + 2, 4),
            t.lint(
              viaHelper,
              src.indexOf(helperEnd) + helperEnd.length - viaHelper,
            ),
            t.lintAt(src, 'togglePlayPause'),
            t.lintAt(src, 'resumePlayback'),
            t.lint(src.lastIndexOf('c.play()') + 2, 4),
          ]);
        },
    // 自拟变体（反例）：端口实现只是把会出声的私有方法当回调挂上（tear-off），调用
    // 端口方法本身不出声——与闭包同属「交给别人稍后调」。挂回调处的计数调用照常计数。
    'interfaceDispatch_tearOffCallbackWiring_clean': (_PlayTest t) async {
      const String src = '''
import '../../media/video/video_player_controller.dart';

abstract interface class Port { Future<void> devices(); }
class Wiring implements Port {
  Wiring(this.c);
  final VideoPlayerController c;
  void Function()? onPts;
  @override
  Future<void> devices() async { _wire(); }
  void _wire() { onPts = _kick; }
  void _kick() { c.play(); }
}
''';
      final String path = t.writePackageFile(_outside, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('c.play()') + 2, 4),
      ]);
    },
    // 出声开关（`@playbackGate`）：开关实参是 false、或原样传下去的播放意图
    // （`@playIntentState`，含经 final 局部变量 / `||` / `&&`）就不出声；true、取反、
    // 别的表达式照常计数。复审变异：音乐后端端口 `openPair(play: …)` 经接口分派出声。
    'gate_falseAndIntentState_clean_trueAndOther_counted': (_PlayTest t) async {
      const String src = '''
import '../../media/playback/starts_playback.dart';

abstract interface class MusicOutputBackend {
  @startsPlayback
  Future<void> openPair(int item, {@playbackGate required bool play});
}
class Engine {
  Engine(this.b);
  final MusicOutputBackend b;
  @playIntentState
  bool _playing = false;
  bool _other = false;
  Future<void> reopen() async {
    final bool was = _playing;
    await b.openPair(1, play: false);
    await b.openPair(2, play: _playing);
    await b.openPair(3, play: was || false);
    await b.openPair(4, play: _other && _playing);
    await b.openPair(5, play: true);
    await b.openPair(6, play: !_playing);
    await b.openPair(7, play: _other);
  }
}
''';
      final String path = t.writePackageFile(_outside, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('openPair(5'), 8),
        t.lint(src.indexOf('openPair(6'), 8),
        t.lint(src.indexOf('openPair(7'), 8),
      ]);
    },
    // 私有 helper 带出声开关：`_open(play: wasPlaying)`（保持原播放态）不让外层方法
    // 成为出声方法；`_open(play: true)` 照算（控制器实现文件里没标记就报）。
    'gate_privateHelper_statePreserving_clean_true_reported':
        (_PlayTest t) async {
          const String src = '''
import '../playback/starts_playback.dart';

class VideoPlayerController {
  @playIntentState
  bool _playing = false;
  @startsPlayback
  Future<void> play() async {}
  Future<void> _open({@playbackGate required bool play}) async {
    if (play) await this.play();
  }
  Future<void> seek() async {
    final bool wasPlaying = _playing;
    await _open(play: wasPlaying);
  }
  Future<void> skip() => _open(play: true);
}
''';
          final String path = t.writePackageFile(_videoLib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            _wholeLine(t, src, 'Future<void> skip()'),
          ]);
        },
    'interfaceDispatch_markedPort_clean': (_PlayTest t) async {
      const String src = '''
import '../playback/starts_playback.dart';

abstract interface class Port {
  @startsPlayback
  Future<void> go();
}
class VideoPlayerController implements Port {
  @startsPlayback
  Future<void> play() async {}
  @override
  Future<void> go() => play();
}
''';
      await t.assertNoDiagnosticsInFile(t.writePackageFile(_videoLib, src));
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
      // 这个文件登记了 loadWeb 与 play 各一处：两条都过期。
      final String path = t.writePackageFile(_part, 'void f() {}\n');
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.staleAllowance(),
        t.staleAllowance(),
      ]);
    },
    // 复审 wave1g 变异：「正在取流」被当成播放意图——`_resolving` 不跟着播放态走（不
    // 出声的打开、打开中被按了暂停也是 true）。没标意图的字段进开关照常计数。
    'intent_unmarkedFlag_inGate_counted': (_PlayTest t) async {
      const String src = '''
import '../playback/starts_playback.dart';

class VideoPlayerController {
  @playIntentState
  bool _playing = false;
  bool _resolving = false;
  @startsPlayback
  Future<void> play() async {}
  Future<void> _open({@playbackGate required bool play}) async {
    if (play) await this.play();
  }
  Future<void> reopen() => _open(play: _playing || _resolving);
  Future<void> keep() => _open(play: _playing);
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        _wholeLine(t, src, 'Future<void> reopen()'),
      ]);
    },
    // 同一个变异的另一半：把 `@playIntentState` 标在不跟着播放态走的状态上——规则核实
    // 被标状态的写入，打开时不论出不出声都置 true 的那次写红。
    'intent_markedFlag_writtenTrueOutsideStart_reported': (_PlayTest t) async {
      const String src = '''
import '../playback/starts_playback.dart';

class VideoPlayerController {
  @playIntentState
  bool _resolving = false;
  @startsPlayback
  Future<void> play() async {}
  Future<void> _open({@playbackGate required bool play}) async {
    _resolving = true;
    if (play) await this.play();
    _resolving = false;
  }
  Future<void> seek() => _open(play: false);
  Future<void> reopen() => _open(play: _resolving);
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_resolving = true'),
      ]);
    },
    // 核实通过的写法：false、自己的出声开关形参（打开在途的意图 `_openIntent = play`）、
    // `@startsPlayback` 方法体里改写意图、开关为真的分支里（`if (play) { _playing =
    // true; }`）、确定出声之后（`await p.play(); _playing =
    // true;`）、播放器报的状态（后端事件流经私有处理函数 + switch pattern、media_kit
    // `stream.playing` 经闭包）；暂停时两个被标字段在同一个块里一起回落；被标 getter 由
    // 它们经 `||` 组成；带开关的 `_open` 只在开关 / 落定时的意图为真时出声。
    'intent_verifiedWrites_clean': (_PlayTest t) async {
      const String src = '''
import 'package:media_kit/media_kit.dart';
import '../playback/starts_playback.dart';

abstract interface class Backend {
  @startsPlayback
  Future<void> go();
  Stream<BackendEvent> get events;
}
sealed class BackendEvent {}
final class BackendPlaying extends BackendEvent {
  BackendPlaying(this.playing);
  final bool playing;
}
class VideoPlayerController {
  VideoPlayerController(this.b, this.p) {
    b.events.listen(_onEvent);
    p.stream.playing.listen((bool v) {
      _mirrored = v;
    });
  }
  final Backend b;
  final Player p;
  @playIntentState
  bool _playing = false;
  @playIntentState
  bool _openIntent = false;
  @playIntentState
  bool _mirrored = false;
  bool _resolving = false;
  int _gen = 0;
  @playIntentState
  bool get _intent => _playing || _openIntent;
  void _drop() {
    _playing = false;
    _openIntent = false;
  }
  @startsPlayback
  Future<void> play() async {
    if (_resolving) {
      _openIntent = true;
      return;
    }
    await p.play();
    _playing = true;
  }
  Future<void> pause() async {
    _drop();
  }
  Future<void> _open({@playbackGate required bool play}) async {
    final int gen = ++_gen;
    _openIntent = play;
    _resolving = true;
    bool sound = false;
    try {
      await p.open(1, play: play);
    } finally {
      if (gen == _gen) {
        sound = _openIntent;
        _resolving = false;
        _openIntent = false;
      }
    }
    if (play) {
      _playing = true;
    } else if (sound) {
      await p.play();
      _playing = true;
    }
  }
  void _onEvent(BackendEvent e) {
    switch (e) {
      case BackendPlaying(:final bool playing):
        _playing = playing;
    }
  }
  Future<void> reopen() => _open(play: _intent);
  Future<void> seek() => _open(play: _mirrored && _playing);
}
''';
      await t.assertNoDiagnosticsInFile(t.writePackageFile(_videoLib, src));
    },
    // 播放意图只有一份、按键那一刻同步写（复审 wave1j）：打开把开关写成持续的意图
    // （`_wantPlay = play`，不在落定时清掉——落定后它就是「在播」的意图），暂停 / 停止
    // 写回 false。开关为真即这次调用出声，所以按开关写意图与写在 `if (play)` 分支里同一
    // 口径，核实通过。
    'intent_gateWrittenAsPersistentIntent_clean': (_PlayTest t) async {
      const String src = '''
import 'package:media_kit/media_kit.dart';
import '../playback/starts_playback.dart';

class VideoPlayerController {
  VideoPlayerController(this.p);
  final Player p;
  bool _sounding = false;
  @playIntentState
  bool _wantPlay = false;
  @playIntentState
  bool get playIntent => _wantPlay;
  @startsPlayback
  Future<void> play() async {
    _wantPlay = true;
    await p.play();
    _sounding = true;
  }
  Future<void> pause() async {
    _wantPlay = false;
    _sounding = false;
  }
  Future<void> _open({@playbackGate required bool play}) async {
    _wantPlay = play;
    await p.open(1, play: play);
  }
  Future<void> seek() => _open(play: false);
  Future<void> requality() => _open(play: playIntent);
  bool get sounding => _sounding;
}
''';
      await t.assertNoDiagnosticsInFile(t.writePackageFile(_videoLib, src));
    },
    // 意图跟着播放器自己报的播放态走（没有命令在途时，系统控制中心暂停 / 线控）：值是
    // 后端事件流里的字段，写在比较它与当前意图的条件分支里，仍是播放器报的状态。复审
    // wave1j 返修时的变异：字段的文档注释引用了事件处理函数（`[_onEvent]`），值流曾把
    // 它当成 tear-off 到别处、处理函数的形参来源判成未知而误报。
    'intent_followsReportedInBranch_clean': (_PlayTest t) async {
      const String src = '''
import '../playback/starts_playback.dart';

abstract interface class Backend {
  @startsPlayback
  Future<void> go();
  Stream<BackendEvent> get events;
}
sealed class BackendEvent {}
final class BackendPlaying extends BackendEvent {
  BackendPlaying(this.playing);
  final bool playing;
}
class VideoPlayerController {
  VideoPlayerController(this.make);
  final Backend Function() make;
  Backend? _b;
  int _inFlight = 0;
  int _gen = 0;
  bool _sounding = false;
  /// 没有命令在途时跟着后端走（[_onEvent]）：文档注释里的引用不是 tear-off。
  @playIntentState
  bool _wantPlay = false;
  Backend _ensure() {
    final Backend? existing = _b;
    if (existing != null) return existing;
    final Backend created = make();
    _b = created;
    created.events.listen(_onEvent);
    return created;
  }
  void pause() {
    _wantPlay = false;
  }
  void _onEvent(BackendEvent event) {
    switch (event) {
      case BackendPlaying(:final bool playing):
        final bool follow = _inFlight == 0 && _wantPlay != playing;
        if (_sounding == playing && !follow) return;
        _sounding = playing;
        if (follow) {
          _gen++;
          _wantPlay = playing;
        }
    }
  }
  Backend get backend => _ensure();
  int get gen => _gen;
}
''';
      await t.assertNoDiagnosticsInFile(t.writePackageFile(_videoLib, src));
    },
    // 复审 wave1h 变异：开关写成的意图 `_openPlays = play` 在暂停时没回落（只清了
    // `_playing`），原位重开拿它当开关——用户暂停后换音质照样出声。按「同一对象的被标
    // 字段在转移点一起回落」报在暂停那一处。
    'intent_gateIntent_notDroppedOnPause_reported': (_PlayTest t) async {
      const String src = '''
import 'package:media_kit/media_kit.dart';
import '../playback/starts_playback.dart';

class VideoPlayerController {
  VideoPlayerController(this.p);
  final Player p;
  @playIntentState
  bool _playing = false;
  @playIntentState
  bool _openPlays = false;
  Future<void> pause() async {
    _playing = false;
  }
  Future<void> stop() async {
    _playing = false;
    _openPlays = false;
  }
  Future<void> _open({@playbackGate required bool play}) async {
    _openPlays = play;
    await p.open(1, play: play);
    if (play) _playing = true;
  }
  Future<void> seek() => _open(play: false);
  Future<void> requality() => _open(play: _openPlays);
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('_playing = false;\n  }\n  Future<void> stop'), 16),
      ]);
    },
    // 出声之后写真、却从没有一处写回 false：播完 / 暂停后它仍读作「在播」。
    'intent_neverFalls_reported': (_PlayTest t) async {
      const String src = '''
import 'package:media_kit/media_kit.dart';
import '../playback/starts_playback.dart';

class VideoPlayerController {
  VideoPlayerController(this.p);
  final Player p;
  @playIntentState
  bool _on = false;
  @startsPlayback
  Future<void> play() async {
    await p.play();
    _on = true;
  }
  Future<void> _open({@playbackGate required bool play}) =>
      p.open(1, play: play);
  Future<void> reopen() => _open(play: _on);
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_on = true'),
      ]);
    },
    // 播放态转移点（暂停）只让 `_playing` 回落、漏了在途打开的意图：同一个对象上的
    // 被标字段要在同一个块里一起回落。
    'intent_transitionMissesOtherMarked_reported': (_PlayTest t) async {
      const String src = '''
import 'package:media_kit/media_kit.dart';
import '../playback/starts_playback.dart';

class VideoPlayerController {
  VideoPlayerController(this.p);
  final Player p;
  @playIntentState
  bool _playing = false;
  @playIntentState
  bool _openIntent = false;
  @startsPlayback
  Future<void> play() async {
    _openIntent = true;
  }
  Future<void> pause() async {
    _playing = false;
  }
  Future<void> _open({@playbackGate required bool play}) async {
    _openIntent = play;
    try {
      await p.open(1, play: play);
    } finally {
      _openIntent = false;
    }
    if (play) _playing = true;
  }
  Future<void> reopen() => _open(play: _playing || _openIntent);
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('_playing = false;\n  }'), 16),
      ]);
    },
    // 出声开关的契约：带开关的函数调用时只在开关（或本对象播放意图）为真时出声。把
    // 开关传下去、包在开关 / 意图为真的分支里的过；开关旁边另起一次无条件出声、按别的
    // 状态出声的报。挂上的回调（定时器 / 事件监听）由别人稍后触发，与接口分派同口径不看。
    'gateContract_ungatedStart_reported': (_PlayTest t) async {
      const String src = '''
import 'dart:async';
import 'package:media_kit/media_kit.dart';
import '../playback/starts_playback.dart';

class VideoPlayerController {
  VideoPlayerController(this.p);
  final Player p;
  @playIntentState
  bool _playing = false;
  bool _other = false;
  Future<void> _passes({@playbackGate required bool play}) =>
      p.open(1, play: play);
  Future<void> _byGate({@playbackGate required bool play}) async {
    if (play) await p.play();
  }
  Future<void> _byIntent({@playbackGate required bool play}) async {
    if (_playing && _other) await p.play();
  }
  Future<void> _leaks({@playbackGate required bool play}) async {
    await p.open(1, play: play);
    await p.play(); // leak-unconditional
  }
  Future<void> _byOther({@playbackGate required bool play}) async {
    if (_other) await p.play(); // leak-other
  }
  Future<void> _wire({@playbackGate required bool play}) async {
    Timer(Duration.zero, () => p.play());
  }
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('p.play(); // leak-unconditional') + 2, 4),
        t.lint(src.indexOf('p.play(); // leak-other') + 2, 4),
      ]);
    },
    // 核实不通过：闭包里稍后写 true（不在确定出声之后）、公开 setter 的形参、别的
    // （不会出声的）对象上的状态、被标 getter 里混进没标的状态。
    'intent_unverifiedWrites_reported': (_PlayTest t) async {
      const String src = '''
import 'dart:async';
import '../playback/starts_playback.dart';

class Other {
  bool busy = false;
}
class VideoPlayerController {
  VideoPlayerController(this.other);
  final Other other;
  @playIntentState
  bool _playing = false;
  bool _resolving = false;
  @playIntentState
  bool get _intent => _playing || _resolving;
  @startsPlayback
  Future<void> play() async {
    Timer(Duration.zero, () {
      _playing = true;
    });
  }
  void setPlaying(bool v) {
    _playing = v;
  }
  void copy() {
    _playing = other.busy;
  }
  bool get wanted => _intent;
}
''';
      final String path = t.writePackageFile(_videoLib, src);
      final int getter = src.indexOf('@playIntentState\n  bool get _intent');
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(getter, src.indexOf(';', getter) + 1 - getter),
        t.lintAt(src, '_playing = true'),
        t.lintAt(src, '_playing = v'),
        t.lintAt(src, '_playing = other.busy'),
      ]);
    },
    // 开关实参按共用的局部值流求来源：record 解构、switch 表达式、条件表达式、私有
    // 函数形参（按本库调用点的实参）都展开；别的对象上的播放意图不算「自己保持现状」。
    'gate_valueFlow_patternsSwitchRecordParams': (_PlayTest t) async {
      const String src = '''
import '../../media/playback/starts_playback.dart';

abstract interface class MusicOutputBackend {
  @startsPlayback
  Future<void> openPair(int item, {@playbackGate required bool play});
}
class Other {
  @playIntentState
  bool playing = false;
}
class Engine {
  Engine(this.b, this.o);
  final MusicOutputBackend b;
  final Other o;
  @playIntentState
  bool _playing = false;
  int k = 0;
  Future<void> reopen() async {
    final (bool p, int _) = (_playing, 1);
    await b.openPair(1, play: p);
    final bool s = switch (k) { 0 => false, _ => _playing };
    await b.openPair(2, play: s);
    await b.openPair(3, play: k > 0 ? _playing : false);
    final bool u = switch (k) { 0 => false, _ => true };
    await b.openPair(4, play: u);
    await b.openPair(5, play: o.playing);
    await _keep(_playing);
    await _force(true);
  }
  Future<void> _keep(bool v) => b.openPair(6, play: v);
  Future<void> _force(bool v) => b.openPair(7, play: v);
}
''';
      final String path = t.writePackageFile(_outside, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lint(src.indexOf('openPair(4'), 8),
        t.lint(src.indexOf('openPair(5'), 8),
        t.lint(src.indexOf('openPair(7'), 8),
      ]);
    },
  });

  defineRuleTests<_SeekTest>(_SeekTest.new, <String, RuleCase<_SeekTest>>{
    // 复审变异（PR #4733）：在途目标经端口 getter / 控制器的 getter 投影出来再和位置比，
    // 「读的是 getter、不是记下的字段」不能让它逃掉——目标按 `@seekTarget` 认。只拿目标
    // 去报位置（不做算术 / 比较）、和未加标记的实时位置比都不报。
    'seekTarget_projectedThroughPort_reported_reportOnly_clean':
        (_SeekTest t) async {
          const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';
import '../video/seek_tracker.dart';

final class AudioSeekInFlight {
  const AudioSeekInFlight(this.fileIndex, this.positionMs);
  @seekTarget
  final int fileIndex;
  @seekTarget
  final int positionMs;
}
abstract interface class Facts {
  AudioSeekInFlight? get seekInFlight;
  int get positionMs;
}
class Coordinator {
  Coordinator(this._facts, this._tracker);
  final Facts _facts;
  final SeekTracker _tracker;
  AudioSeekInFlight? get _pending => _facts.seekInFlight;
  @bestKnownPosition
  int get effectiveMs => _facts.seekInFlight?.positionMs ?? _facts.positionMs;
  void tick(int posMs) {
    final AudioSeekInFlight? g = _facts.seekInFlight;
    if (g != null && posMs < g.positionMs - 300) return;
    if (posMs < _facts.seekInFlight!.positionMs - 300) return;
    final int t = _pending?.positionMs ?? 0;
    if (posMs == t) return;
    final SeekRequest? r = _tracker.inFlight;
    if (r != null && (posMs - r.targetMs).abs() < 300) return;
    if (posMs >= (_tracker.inFlightTargetMs ?? 0)) return;
    if (posMs < _facts.positionMs - 300) return;
    if (_tracker.reconcile(posMs) > 0) return;
  }
}
''';
          final String path = t.writePackageFile(
            'lib/src/media/audiobook/x.dart',
            src,
          );
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'g.positionMs'),
            t.lintAt(src, '_facts.seekInFlight!.positionMs'),
            t.lint(src.indexOf('posMs == t') + 'posMs == '.length, 1),
            t.lintAt(src, '(posMs - r.targetMs).abs()'),
            t.lintAt(src, 'r.targetMs'),
            t.lintAt(src, '(_tracker.inFlightTargetMs ?? 0)'),
          ]);
        },
    // 复审变异（PR #4733 第二、三轮）：目标**只按标记认**，不沿未标记的返回值展开、
    // 不从返回表达式的形状推断。标了 `@seekTarget` 的投影 getter / 方法、num 的
    // `compareTo`、pattern 解构（`if-case` / 解构声明）、局部变量里混进实时位置兜底
    // 的内联写法，再和位置比都报 trackerTargetArithmetic；经未标记 getter 的使用点
    // 不报——那一半由 fushi_seek_target_projection 在声明处报（见本文件末尾）。标了
    // `@bestKnownPosition` 的最佳已知位置、和实时位置比的都不报。
    'seekTarget_marksOnly_unmarkedProjection_reported': (_SeekTest t) async {
      const String src = _marksOnlySrc;
      final String path = t.writePackageFile(
        'lib/src/media/audiobook/y.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '(_targetA ?? 0)'),
        t.lintAt(src, '_targetB() - 300', length: '_targetB()'.length),
        t.lintAt(
          src,
          '_facts.seekInFlight!.positionMs) < 0',
          length: '_facts.seekInFlight!.positionMs'.length,
        ),
        t.lintAt(src, 'positionMs - 300', length: 'positionMs'.length),
        t.lint(
          src.indexOf('posMs >= positionMs;') + 'posMs >= '.length,
          'positionMs'.length,
        ),
        t.lintAt(src, 'lo - 300', length: 'lo'.length),
      ]);
    },
    // 复审 nit（PR #4733 第九轮）：存进变量 / 字段的闭包标了 `@seekTarget`，调用它
    // （`f()`）再和位置比，与读标记字段同样按目标查。
    'seekTarget_markedClosureCall_reported': (_SeekTest t) async {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

final class S {
  const S(this.positionMs);
  @seekTarget
  final int positionMs;
}
class C {
  C(this._s);
  final S _s;
  @seekTarget
  late final int Function() _target = () => _s.positionMs;
  bool a(int posMs) {
    @seekTarget
    final int Function() f = () => _s.positionMs;
    return posMs < f() - 300 || posMs < _target() - 300;
  }
}
''';
      final String path = t.writePackageFile(
        'lib/src/media/audiobook/z.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'f() - 300', length: 'f()'.length),
        t.lintAt(src, '_target() - 300', length: '_target()'.length),
      ]);
    },
    // 复审第十一轮：目标换型（`toDouble()`）、包进 Duration（构造 / `inMilliseconds`）
    // 再比，与直接比同一判定；标了 `@seekTarget` 的闭包工厂，直接调用（`mk(s)()`）或经
    // 局部变量转一手（`final g = mk(s); g()`）再比，同样按目标查。
    'seekTarget_conversions_and_closureFactory_reported': (_SeekTest t) async {
      t.patchSdkForDuration();
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

final class S {
  const S(this.positionMs);
  @seekTarget
  final int positionMs;
}
@seekTarget
int Function() mk(S s) => () => s.positionMs;
bool a(S s, int posMs) => posMs < s.positionMs.toDouble() - 300;
bool b(S s, Duration pos) =>
    pos < Duration(milliseconds: s.positionMs) - const Duration(seconds: 1);
bool c(S s, int posMs) =>
    posMs < Duration(milliseconds: s.positionMs).inMilliseconds - 300;
bool d(S s, int posMs) {
  final int Function() g = mk(s);
  return posMs < mk(s)() - 300 || posMs < g() - 300;
}
''';
      final String path = t.writePackageFile(
        'lib/src/media/audiobook/w.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 's.positionMs.toDouble()'),
        t.lintAt(
          src,
          'Duration(milliseconds: s.positionMs) -',
          length: 'Duration(milliseconds: s.positionMs)'.length,
        ),
        t.lintAt(src, 'Duration(milliseconds: s.positionMs).inMilliseconds'),
        t.lintAt(src, 'mk(s)() - 300', length: 'mk(s)()'.length),
        t.lintAt(src, 'g() - 300', length: 'g()'.length),
      ]);
    },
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
    // 审查变异：有声书的写法——从记下的记录里取目标再减具名常量（经局部别名）。容差
    // 做成带常量默认值的参数、目标以形参传进的纯函数是跨函数边界（记下的目标在调用
    // 方），不报；有声书已整段改为 SeekTracker，由行为测试守。
    'oneSidedTolerance_recordTarget_reported_paramTargetBoundary_clean':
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
            t.lintAt(src, 'rawMs < target.positionMs - _kToleranceMs'),
          ]);
        },
    // 局部数据流：值经局部变量、条件表达式、dart:math max / min 流到判据处，与
    // 直接写在一处由同一条判据认出（自拟变体，不在复审清单里）。
    'dataFlow_localAliasDistance_and_branchLocals_reported':
        (_SeekTest t) async {
          const String src = '''
class Guess {
  int _target = 0;
  bool landed(int pos) {
    final int d = pos - _target;
    return d.abs() < 300;
  }
  bool near(int pos, int t) {
    final int a = pos - t;
    final int b = t - pos;
    return (pos > t ? a : b) < 300;
  }
}
''';
          final String path = t.writePackageFile(_seekFile, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'd.abs()'),
            t.lintAt(src, 'pos > t ? a : b'),
          ]);
        },
    'dataFlow_localAliasBound_and_gapAgainstMargin_reported':
        (_SeekTest t) async {
          const String src = '''
const int _kTol = 300;
class Guess {
  int _targetMs = 0;
  bool reached(int pos) {
    final int lo = _targetMs - _kTol;
    return pos >= lo;
  }
  bool close(int pos) => _targetMs - pos < 300;
}
''';
          final String path = t.writePackageFile(_seekFile, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'pos >= lo'),
            t.lintAt(src, '_targetMs - pos < 300'),
          ]);
        },
    'dataFlow_clampedCountdown_ternaryAndMax_reported': (_SeekTest t) async {
      const String src = '''
import 'dart:math';

class Guess {
  int _grace = 3;
  int _settle = 3;
  void tick() {
    _grace = _grace > 0 ? _grace - 1 : 0;
    _settle = max(0, _settle - 1);
  }
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '_grace = _grace > 0 ? _grace - 1 : 0'),
        t.lintAt(src, '_settle = max(0, _settle - 1)'),
      ]);
    },
    // 时钟读数与记下的时间戳都经局部别名；时钟经本文件 getter 间接读。位置差与常量比
    // 不是时间寿命（被减数没读时钟）。
    'dataFlow_localTimestampLifetime_reported_positionDelta_clean':
        (_SeekTest t) async {
          const String src = '''
class Guess {
  int _startedAtMs = 0;
  int _lastPosMs = 0;
  int get _clockMs => DateTime.now().millisecondsSinceEpoch;
  bool expired() {
    final int nowMs = _clockMs;
    final int t0 = _startedAtMs;
    return nowMs - t0 > 1500;
  }
  bool jumped(int pos) {
    final int delta = pos - _lastPosMs;
    return delta > 5000;
  }
}
''';
          final String path = t.writePackageFile(_seekFile, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'nowMs - t0 > 1500'),
          ]);
        },
    // 收紧的三处（数据流放大后暴露的同类误报）：和 0 / Duration.zero 比的符号判断、
    // 只读属性（String.length、记下的对象上的实时 getter）、没有记下目标的「x ± 余量」
    // 游标夹取。
    'signCheck_syntheticGetter_and_marginCursor_clean': (_SeekTest t) async {
      final String path = t.writePackageFile(_seekFile, '''
const int _kChunk = 40;
class Item { int startMs = 0; }
class Live { int get positionMs => 0; }
class Guess {
  int _lastMs = 0;
  int clampToItem(int pos, Item item) {
    final int relative = pos - item.startMs;
    return relative < 0 ? 0 : relative;
  }
  bool forward(int pos) {
    final int delta = pos - _lastMs;
    return delta <= 0;
  }
  bool shortExt(String name, int dot) => name.length - dot <= 8;
  final Live _live = Live();
  bool liveGap(int pos) => _live.positionMs - pos < 300;
  int window(int end, int total, {int chunk = _kChunk}) {
    int loadEnd = end + chunk;
    if (loadEnd > total) loadEnd = total;
    return loadEnd;
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 链表游标 `n = n.next`：值来源经接收者回到自己，展开必须收敛（count_sites 在真实
    // 代码上撞过栈溢出）。
    'dataFlow_selfReferentialReceiver_terminates': (_SeekTest t) async {
      final String path = t.writePackageFile(_seekFile, '''
class Node { Node? next; int startMs = 0; }
class Guess {
  Node? _head;
  bool near(int pos) {
    Node? n = _head;
    while (n != null && n.next != null) {
      n = n.next;
    }
    final Node? last = n;
    return last != null && last.startMs - pos < 0;
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'dataFlow_localCursor_and_unrelatedStore_clean': (_SeekTest t) async {
      final String path = t.writePackageFile(_seekFile, '''
class Guess {
  int _count = 0;
  final List<int> items = <int>[];
  bool f(int n, int index) {
    int i = n;
    i = i - 1;
    _count = n - 1;
    final int last = items.length - 1;
    return index >= last;
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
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
    // 复审变异 S1：余量在写字段时就加上，比较在别的方法里——值来源跟着字段在本库里
    // 的赋值走，与写在一处由同一条 toleranceWindow 判据认出（字面量与 const 两种余量）。
    'reviewMutation_fieldMarginAcrossMethods_reported': (_SeekTest t) async {
      const String src = '''
const int kTol = 300;
class Guess {
  bool _seeking = false;
  int _landedFrom = 0;
  int _landedTo = 0;
  void seek(int target) {
    _seeking = true;
    _landedFrom = target - 300;
    _landedTo = target + kTol;
  }
  void onPos(int pos) {
    if (_seeking && pos >= _landedFrom) _seeking = false;
    if (pos <= _landedTo) _seeking = false;
  }
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'pos >= _landedFrom'),
        t.lintAt(src, 'pos <= _landedTo'),
      ]);
    },
    // 共用局部值流的同类变体：记下的目标经私有 helper 的形参（按本库调用点的实参）、
    // 经 record 解构流进比较，与写在一处由同一条 toleranceWindow 判据认出。
    'valueFlow_privateParamAndRecord_reported': (_SeekTest t) async {
      const String src = '''
class Guess {
  int _target = 0;
  bool _seeking = false;
  void seek(int t) {
    _target = t;
    _seeking = true;
  }
  void onPos(int pos) {
    if (_near(pos, _target)) _seeking = false;
    final (int lo, int _) = (_target - 300, 0);
    if (pos >= lo) _seeking = false;
  }
  bool _near(int pos, int target) => pos >= target - 300;
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'pos >= lo'),
        t.lintAt(src, 'pos >= target - 300'),
      ]);
    },
    // 复审变异 S2：以常量时长构造的计时器到点清掉记下的目标（时间寿命）；自拟变体：
    // Future.delayed 回调、await Future.delayed 之后在同一块里改写。只改写布尔量的
    // 显隐计时器、非常量时长不算。
    'reviewMutation_timerLifetime_reported_boolAndVariableDelay_clean':
        (_SeekTest t) async {
          const String src = '''
import 'dart:async';

const Duration _kGrace = Duration(milliseconds: 500);
class Guess {
  int? _pendingTarget;
  Duration? _landed;
  bool _visible = true;
  Timer? _grace;
  void arm(int target) {
    _pendingTarget = target;
    _grace = Timer(const Duration(milliseconds: 800), () => _pendingTarget = null);
    Future<void>.delayed(_kGrace, () { _landed = null; });
    Timer(const Duration(seconds: 2), () => _visible = false);
    Timer(Duration(milliseconds: target), () => _pendingTarget = null);
  }
  Future<void> settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _pendingTarget = null;
  }
}
''';
          final String path = t.writePackageFile(_seekFile, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              'Timer(const Duration(milliseconds: 800), () => _pendingTarget = null)',
            ),
            t.lint(
              src.indexOf('Future<void>.delayed(_kGrace'),
              src.indexOf('_landed = null; })') +
                  '_landed = null; })'.length -
                  src.indexOf('Future<void>.delayed(_kGrace'),
            ),
            t.lintAt(
              src,
              'await Future<void>.delayed(const Duration(milliseconds: 300))',
            ),
          ]);
        },
    // 复审变异 S3：截止时刻（时钟读数 + 常量）写进字段，别处拿时钟读数与它比。
    'reviewMutation_deadlineAcrossMethods_reported': (_SeekTest t) async {
      const String src = '''
class Guess {
  int _deadlineMs = 0;
  int _startedMs = 0;
  void arm() {
    _deadlineMs = DateTime.now().millisecondsSinceEpoch + 800;
    _startedMs = DateTime.now().millisecondsSinceEpoch;
  }
  bool expired() => DateTime.now().millisecondsSinceEpoch > _deadlineMs;
  bool started(int pos) => pos > _startedMs;
}
''';
      final String path = t.writePackageFile(_seekFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'DateTime.now().millisecondsSinceEpoch > _deadlineMs'),
      ]);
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

  // `fushi_seek_target_projection`：返回值读了在途目标的可调用体必须标记，作用域是全部
  // 挂载包（跟着标记走，不跟着 seek 规则的播放路径作用域走）。
  test('投影检查的作用域是全部挂载包，没有豁免；seek 规则不再兼管', () {
    expect(SeekTargetProjection.ledger.coversEveryMount, isTrue);
    expect(SeekTargetProjection.ledger.allowances, isEmpty);
    expect(
      SeekLandingGuess.ledger.kinds,
      isNot(contains(SeekTargetProjection.unmarkedTargetProjection)),
    );
  });

  defineRuleTests<_ProjectionTest>(
    _ProjectionTest.new,
    <String, RuleCase<_ProjectionTest>>{
      // 未标记的纯投影、`target ?? live`、`seekInFlight ? target : live` 在声明处报；
      // 标了 `@seekTarget` / `@bestKnownPosition`（有实时位置兜底）的、返回 bool 的不报。
      'unmarkedProjection_declarationSite_reported': (_ProjectionTest t) async {
        const String src = _marksOnlySrc;
        final String path = t.writePackageFile(
          'lib/src/media/audiobook/y.dart',
          src,
        );
        ExpectedDiagnostic body(String getter) {
          final int at = src.indexOf('$getter =>') + getter.length + 1;
          return t.lint(at, src.indexOf(';', at) + 1 - at);
        }

        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          body('_unmarked'),
          body('_probeBest'),
          body('_probeCond'),
        ]);
      },
      // 投影放在 seek 规则作用域外的文件里照样报（复审第九轮的缺口）。
      'unmarkedProjection_outsideSeekScope_reported':
          (_ProjectionTest t) async {
            const String src = '''
import '../media/video/seek_tracker.dart';

int lowOf(SeekTracker t) => t.inFlightTargetMs ?? 0;
int? targetOf(SeekRequest? r) => r?.targetMs;
''';
            final String path = t.writePackageFile(
              'lib/src/utils/seek_probe.dart',
              src,
            );
            expect(
              SeekLandingGuess.ledger.appliesTo(
                'fushi/lib/src/utils/seek_probe.dart',
              ),
              isFalse,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, '=> t.inFlightTargetMs ?? 0;'),
              t.lintAt(src, '=> r?.targetMs;'),
            ]);
          },
      // 真实的 `SeekTracker.reconcile`（标 `@bestKnownPosition`，有实时位置兜底）不报。
      'bestKnownPosition_withLiveFallback_clean': (_ProjectionTest t) async {
        final String path = t.writePackageFile(_trackerLib, _trackerSrc);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[]);
      },
    },
  );

  defineRuleTests<_ProjectionAudioTest>(
    _ProjectionAudioTest.new,
    <String, RuleCase<_ProjectionAudioTest>>{
      // 复审第九轮的原样探针：作用域外文件里的扩展 getter / 顶层函数、标错成
      // `@bestKnownPosition` 的纯目标（含在目标上做算术）、存进字段 / 局部变量的闭包都报；
      // 标了 `@seekTarget` 的、有实时位置兜底的 `@bestKnownPosition`（`??` 与块体多 return）、
      // 直接当实参传走的闭包不报。复审第十一轮：`?? -1` / `?? 0` 的常量哨兵不算兜底，
      // 标成 `@bestKnownPosition` 照样报标错；返回闭包的工厂（箭头体 / 块体）未标记报，
      // 标了 `@seekTarget` 或有实时位置兜底的 `@bestKnownPosition` 工厂不报。
      'projection_inOutOfScopeAudioFile_reported':
          (_ProjectionAudioTest t) async {
            const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

final class AudioSeekInFlight {
  const AudioSeekInFlight(this.positionMs);
  @seekTarget
  final int positionMs;
}
extension ZzProbe on AudioSeekInFlight {
  int get zzLowMs => positionMs;
  @seekTarget
  int get zzMarkedMs => positionMs;
}
int zzTargetOf(AudioSeekInFlight s) => s.positionMs;
class Probe {
  Probe(this._seek, this._live);
  final AudioSeekInFlight? _seek;
  final int _live;
  @bestKnownPosition
  int get mislabel => _seek!.positionMs;
  @bestKnownPosition
  int get mislabelArith => _seek!.positionMs + 0;
  @bestKnownPosition
  int get best => _seek?.positionMs ?? _live;
  @bestKnownPosition
  int bestBlock() {
    final AudioSeekInFlight? s = _seek;
    if (s != null) return s.positionMs;
    return _live;
  }
  late final int Function() closure = () => _seek!.positionMs;
  @seekTarget
  late final int Function() markedClosure = () => _seek!.positionMs;
  bool use(int posMs) {
    final int Function() f = () => _seek!.positionMs;
    return posMs < f() - 300;
  }
  Iterable<int> mapIt(List<AudioSeekInFlight> xs) =>
      xs.map((AudioSeekInFlight s) => s.positionMs);
  @bestKnownPosition
  int get sentinelNeg => _seek?.positionMs ?? -1;
  @bestKnownPosition
  int get sentinelZero => _seek?.positionMs ?? 0;
  int Function() factory() => () => _seek!.positionMs;
  int Function() factoryBlock() {
    return () {
      return _seek!.positionMs;
    };
  }
  @seekTarget
  int Function() markedFactory() => () => _seek!.positionMs;
  @bestKnownPosition
  int Function() bestFactory() => () => _seek?.positionMs ?? _live;
}
''';
            final String path = t.writePackageFile(
              'lib/src/audiobook/zz_probe_ext.dart',
              src,
            );
            const String closureBody = '=> _seek!.positionMs';
            ExpectedDiagnostic block(String start) {
              final int at = src.indexOf('{', src.indexOf(start));
              final int end = src.indexOf('\n  }\n', at) + '\n  }'.length;
              return t.lint(at, end - at);
            }

            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, '=> positionMs;'),
              t.lintAt(src, '=> s.positionMs;'),
              t.lintAt(src, '$closureBody;'),
              t.lintAt(src, '=> _seek!.positionMs + 0;'),
              t.lintAt(src, closureBody, occurrence: 2),
              t.lintAt(src, closureBody, occurrence: 4),
              t.lintAt(src, '=> _seek?.positionMs ?? -1;'),
              t.lintAt(src, '=> _seek?.positionMs ?? 0;'),
              t.lintAt(src, '=> () => _seek!.positionMs;'),
              block('factoryBlock()'),
            ]);
          },
    },
  );
}

/// [src] 里从 [start] 开头、到那一行行尾（不含换行）的整个声明。
ExpectedDiagnostic _wholeLine(FushiRuleTest t, String src, String start) {
  final int at = src.indexOf(start);
  final int end = src.indexOf('\n', at);
  return t.lint(at, end - at);
}
