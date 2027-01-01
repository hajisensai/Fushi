// 视频车道「高级制卡」接线守卫。
//
// 对话框以 `releaseWhenPayloadConsumed: true` 回点弹窗「+」：宿主在**首个 await 之前**
// 同步读完制卡上下文，桥就允许对话框关窗，onClosed 随即归还试听借走的播放头、释放
// 锁帧 / 缓冲副本。所以覆盖项与锁帧必须在同步前缀里读——放到任何 await 之后，读到的
// 就是关窗后的状态（覆盖项丢失、截到试听挪过去的画面）。media_kit 在 headless 测试里
// 起不来，这条时序只能在源码层咬住。

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import 'video_fushi_page_source_corpus.dart';

/// [body]（已掩掉注释）里 [needle] 出现在第一个 `await` 之前。
void _expectBeforeFirstAwait(String body, String needle, String reason) {
  final String code = maskComments(body);
  final int at = code.indexOf(needle);
  expect(at, greaterThanOrEqualTo(0), reason: '找不到 $needle');
  final int firstAwait = code.indexOf(RegExp(r'\bawait\b'));
  if (firstAwait >= 0) {
    expect(at, lessThan(firstAwait), reason: reason);
  }
}

void main() {
  late String src;
  setUpAll(() => src = readVideoFushiSource());

  test('本机制卡 / 覆盖：覆盖项在首个 await 之前读取并落到最终区间', () {
    // 入口按画面来源分流（BUG-5839）：弹窗入口 → `_driver.<op>` → 本机播放器驱动 →
    // `_<op>FromPlayerMedia`。整条链在入口的同步前缀里：入口在首个 await 之前就转给驱动，
    // 驱动是表达式体直转（没有 await），覆盖项在实现的首个 await 之前读——三段都咬住，
    // 「首个 await 之前」才对整条链成立。
    final DartSource page = DartSource.files(videoFushiPageFiles());
    for (final (String operation, String driverName) in <(String, String)>[
      ('Mine', 'mineEntry'),
      ('Update', 'updateEntry'),
    ]) {
      final String entry = 'Future<MinePopupResult> _on${operation}EntryImpl(';
      _expectBeforeFirstAwait(
        methodBody(src, entry),
        '_driver.$driverName(',
        '$entry：必须在首个 await 之前把字段交给驱动',
      );
      // 锁定本机驱动的实现，形参改名不影响守卫，漏传句柄或调换顺序仍会失败。
      final MethodDeclaration driver =
          page.declaration(driverName, owner: '_PlayerVideoPlaybackDriver')
              as MethodDeclaration;
      final List<FormalParameter> parameters = driver.parameters!.parameters;
      expect(parameters, hasLength(2));
      final String arguments = parameters
          .map((FormalParameter parameter) {
            final String name = parameter.name!.lexeme;
            return parameter.isNamed ? '$name: $name' : name;
          })
          .join(', ');
      final String impl =
          '_${driverName.replaceFirst('Entry', 'FromPlayerMedia')}';
      expect(driver.body.isAsynchronous, isFalse);
      expect(driver.body, isA<ExpressionFunctionBody>());
      final ExpressionFunctionBody forward =
          driver.body as ExpressionFunctionBody;
      expect(
        sameCode(forward.expression.toSource(), '_state.$impl($arguments)'),
        isTrue,
        reason: '本机播放器驱动必须同步原样转交所有参数到 $impl',
      );
      final String signature = 'Future<MinePopupResult> $impl(';
      final String body = methodBody(src, signature);
      _expectBeforeFirstAwait(
        body,
        'MiningRequestOverrides.readFrom(',
        '$signature：覆盖项必须在首个 await 之前同步读取',
      );
      final String compact = compactCode(maskComments(body));
      expect(
        compact,
        contains(
          'AdvancedMineFields.inputsOf<_VideoMiningInputs>(fields)??'
          '_captureMiningInputs(overrides);',
        ),
        reason: '$signature：用提交那一刻冻结的输入，不回读宿主',
      );
      expect(compact, contains('overrides:overrides,'));
    }
  });

  test('冻结输入：偏移 / 封面帧加在宿主算好的最终区间上，且是同步取的', () {
    final String capture = maskComments(
      methodBody(src, '_VideoMiningInputs? _captureMiningInputs('),
    );
    expect(capture, isNot(contains('await ')));
    expect(
      compactCode(capture),
      contains(
        compactCode(
          'applyVideoMiningOverrides( _resolveVideoMiningRange(controller), '
          'overrides, )',
        ),
      ),
    );
  });

  test('遥控制卡：手机带来的覆盖项同样在首个 await 之前读取', () {
    final String body = methodBody(
      src,
      'Future<Map<String, Object?>> _mineRemoteVideoCue(',
    );
    // 请求解析（含覆盖项）收进三处遥控绑定共用的同步函数 parseVideoRemoteMineRequest
    // （BUG-3878）：它返回值不是 Future、内部直接 MiningRequestOverrides.readFrom，见
    // video_remote_binding_support_test 的行为测试。这里咬住调用点仍在首个 await 之前。
    _expectBeforeFirstAwait(
      body,
      'parseVideoRemoteMineRequest(',
      '遥控制卡：覆盖项必须在 await _mineVideoCard 之前读取',
    );
    expect(
      compactCode(maskComments(body)),
      contains('finalMiningRequestOverrides?overrides=parsed.overrides;'),
    );
  });

  test('_mineVideoCard：锁帧 / 省略标记都在同步前缀里冻结', () {
    final String body = methodBody(
      src,
      'Future<MinePopupResult> _mineVideoCard(',
    );
    // _mineVideoCard 体里先定义了几个 async 闭包（含 await，但不在同步前缀里执行），
    // 所以这里的「同步前缀」以入队点 `ImmersionMiningEngine().mine(` 为界：入队之前
    // 没有任何顶层 await（既有 BUG-2634 契约），读到的都是点击当下的状态。
    final String code = maskComments(body);
    final int enqueue = code.indexOf('ImmersionMiningEngine().mine(');
    expect(enqueue, greaterThan(0));
    for (final String needle in <String>[
      'advancedSession?.lookupFrame',
      // 图片方式 / 不要音频 / 不要图片 / 打码统一经覆盖项解析口（与主机侧沉浸制卡同一个）。
      'resolveVideoMiningMediaChoice(',
      'advancedSession?.takeSnapshotCovering(',
    ]) {
      final int at = code.indexOf(needle);
      expect(at, greaterThanOrEqualTo(0), reason: '找不到 $needle');
      expect(at, lessThan(enqueue), reason: '$needle 必须在入队前同步读取');
    }
    final String compact = compactCode(maskComments(body));
    // 卡图字幕与画面时刻由提交那一刻冻结好传进来：组包之后才取，弹窗早关了、视频已续播，
    // 取到的是后来那句。
    expect(compact, isNot(contains('_snapshotMiningSubtitles(')));
    expect(compact, isNot(contains('controller.positionMs')));
    expect(compact, contains('requiredMiningStillOverlay?stillOverlay,'));
    final String captured = compactCode(
      maskComments(
        methodBody(src, '_VideoMiningInputs? _captureMiningInputs('),
      ),
    );
    expect(
      captured,
      contains('_snapshotMiningSubtitles(controller,range.stillFrameAtMs)'),
    );
    expect(captured, contains('viewedAtMs:_viewedFrameMs(controller)'));
    expect(compact, contains('omitAudio:omitAudio,'));
    expect(compact, contains('omitCover:omitCover,'));
    expect(compact, contains('stillOverlay:overlay,'));
    expect(
      compact,
      contains(
        'controller.screenshot(includePlayerSubtitles:_prefs.videoMiningScreenshotSubtitles',
      ),
    );
    // 不要图片时不启动现场截图。
    expect(compact, contains('forceSubtitleStart||omitCover'));
    // 不再直接读设置值当图片方式（覆盖项会被绕开）。
    expect(
      compact,
      isNot(contains('finalVideoMiningImageModeimageMode=forceSubtitleStart')),
    );
  });

  test('视频制卡静图仅在开启截图字幕时冻结并叠加相应帧的字幕', () {
    final String snapshot = compactCode(
      maskComments(
        methodBody(src, 'MiningStillOverlay? _snapshotMiningSubtitles('),
      ),
    );
    expect(
      snapshot,
      contains('if(!_prefs.videoMiningScreenshotSubtitles)returnnull;'),
    );
    expect(
      snapshot,
      contains(
        '_composeSubtitleFrame(bytes,currentFrame?current:anchor,renderer,',
      ),
    );
  });

  test('对话框打开时在任何 await 之前锁住查词画面', () {
    final String body = methodBody(
      src,
      'Future<AdvancedMiningSections> _buildAdvancedMiningSectionsImpl(',
    );
    _expectBeforeFirstAwait(body, '.screenshot(', '锁帧必须在任何试听之前（同步前缀里）启动');
    expect(
      compactCode(maskComments(body)),
      contains(
        'controller.screenshot(includePlayerSubtitles:_prefs.videoMiningScreenshotSubtitles',
      ),
    );
    _expectBeforeFirstAwait(
      body,
      '_advancedMiningSession = session;',
      '会话必须在同步前缀里挂上，确认制卡时才读得到',
    );
  });

  test('试听 / 区间描述与写卡同源', () {
    final String window = compactCode(
      maskComments(
        methodBody(src, 'AdvancedMiningAudioWindow? _videoMiningAudioWindow('),
      ),
    );
    expect(
      window,
      contains(
        compactCode(
          'applyVideoMiningOverrides( _resolveVideoMiningRange(controller),',
        ),
      ),
      reason: '描述区间必须与写卡调同一对函数',
    );
    final String preview = maskComments(
      methodBody(src, 'Future<RangePlayback?> _previewVideoMiningAudio('),
    );
    expect(preview, contains('_videoMiningAudioWindow('));
    // 交回区间播放的句柄：对话框的试听按钮在播完 / 被打断时据此复位（FDN66-xurt）。
    expect(preview, contains('return controller.previewRangeMs('));
    // 旧「调整上下文」试听也改走同一个最终区间（BUG-3350：曾按 cue 边界放、缺首尾留白）。
    expect(
      maskComments(
        methodBody(src, 'Future<bool> _previewSentenceContextAudio('),
      ),
      contains('_previewVideoMiningAudio('),
    );
    expect(src, isNot(contains('_replaySubtitleSpan(')));
  });

  test('遥控试听与遥控写卡同一个窗口（含首尾留白）', () {
    final String code = compactCode(maskComments(src));
    expect(
      code,
      contains('previewAudio:(VideoRemoteCueanchor,intstartMs,intendMs)async{'),
    );
    expect(
      compactCode(
        maskComments(
          methodBody(src, 'Future<Map<String, Object?>> _mineRemoteVideoCue('),
        ),
      ),
      contains('_remoteVideoMiningWindow('),
    );
    expect(code, contains('stopAudio:controller.stopPlayRange,'));
  });

  test('对话框关闭：释放会话，还回试听前的位置与播放状态（拍板台 1svmxWOCYT）', () {
    final String body = maskComments(
      methodBody(src, 'Future<void> _closeAdvancedMiningSession('),
    );
    expect(body, contains('session.release();'));
    // 位置归控制器记（用户手动定位过就保留），不再一律跳回查词位置、停在那里。
    expect(body, contains('controller.endRangePreview()'));
    expect(body, isNot(contains('seekMs(')));
    // 播放状态归播放占用记：试听前按住，关闭时放手。
    expect(
      compactCode(body),
      contains('_playbackHolds.release(PlaybackHoldReason.dialog,'),
    );
    expect(
      compactCode(
        maskComments(
          methodBody(src, 'Future<RangePlayback?> _previewVideoMiningAudio('),
        ),
      ),
      contains('_playbackHolds.acquire(PlaybackHoldReason.dialog,pause:true);'),
    );
    // 「查词时画面」取查词那一刻的位置。
    expect(
      maskComments(methodBody(src, 'Future<int> _lookupAt(')),
      contains('_lastLookupPositionMs = controller.positionMs;'),
    );
  });

  test('贴右面板打开时播放区让到左边（拍板台 1svmxWOCYT-preview）', () {
    // 本机、网页、蓝光受限、没有字幕：四处分区都声明「画面要看得见」。
    expect(
      RegExp(
        r'\bAdvancedMiningSections\(',
      ).allMatches(maskComments(src)).length,
      'onSidePanelChanged: _onAdvancedMiningPanelChanged'
          .allMatches(maskComments(src))
          .length,
    );
    // 窗口与全屏共用的唯一布局入口外面包着让位行，宽度与面板同一个函数。
    final String layout = compactCode(
      maskComments(methodBody(src, 'Widget _videoWithSubtitlePanel(')),
    );
    expect(layout, contains('return_withAdvancedMiningDock('));
    expect(
      layout,
      contains('_subtitleListVisible.value&&!docked'),
      reason: '字幕列表 / 聊天栏让位，画面不被两列夹成一条',
    );
    final String dock = compactCode(
      maskComments(methodBody(src, 'Widget _withAdvancedMiningDock(')),
    );
    expect(dock, contains('width:readerSideSheetWidth('));
  });
}
