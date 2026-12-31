// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        VariableDeclarationList,
        VariableDeclaration,
        CompilationUnit,
        MethodDeclaration,
        Expression,
        PrefixExpression,
        PostfixExpression,
        SimpleIdentifier;
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:test/test.dart';

import '../../../helpers/dart_decl_ast.dart';
import '../../../helpers/source_corpus.dart';

/// 架构重构 H2 的守卫：「现在是哪一程起播」是 [VideoEpisodeSession] 对象，本集状态挂在
/// 会话的 `VideoEpisodeState` 上。再往视频页加一个手工比较的换集计数器、或把本集状态
/// 加回页面 State 再去换集处补一行复位，就红。
///
/// 「一程沿调用链传下去、下层不读当前一程」由 fushi_lints 规则
/// `fushi_episode_session_threading` 按解析出的 getter 与形参类型认
/// （`packages/fushi_lints/lib/src/rules/episode_session_threading.dart`）。
void main() {
  final Directory partsDir = Directory(
    'lib/src/pages/implementations/video_fushi',
  );
  final List<File> pageFiles = <File>[
    File('lib/src/pages/implementations/video_fushi_page.dart'),
    for (final FileSystemEntity e in partsDir.listSync())
      if (e is File && e.path.endsWith('.dart')) e,
  ];
  final String all = pageFiles.map((File f) => f.readAsStringSync()).join('\n');

  test('换集计数器 _episodeLoadSeq 已删，lib/ 里不再出现', () {
    final List<String> hits = <String>[];
    for (final SourceFile entity in dartSourcesUnder('lib')) {
      if (entity.text.contains('_episodeLoadSeq')) {
        hits.add(entity.path);
      }
    }
    expect(
      hits,
      isEmpty,
      reason: '用 _episodeSlot.current 拿这一程，await 后问 isCurrent',
    );
  });

  final DartSource video = DartSource.files(
    pageFiles.map((File f) => f.path).toList(),
  );

  test('每个起播入口都自己开一程；开一程的地方是登记清单', () {
    // 起播入口 → 它在函数体里开的那一程。新增一条起播路径：在入口开一程并登记到这里；
    // 不开就复用了上一程（上一集在途的任务不作废、本集状态不换新）。
    const Map<String, String> entries = <String, String>{
      '_init': '_episodeSlot.open(',
      '_relinkMissingResource': '_episodeSlot.open(',
      '_openRemoteEpisode': '_episodeSlot.open(',
      '_bindWebEpisode': '_episodeSlot.open(',
    };
    entries.forEach((String signature, String open) {
      expect(
        open.allMatches(video.bodyCode(signature)).length,
        1,
        reason: '$signature 应恰好开一程',
      );
    });
    expect(
      '_episodeSlot.open('.allMatches(all).length,
      entries.length,
      reason: '开新一程的调用点变了：对照上面的入口清单',
    );
    // 同一集重载（换档 / 换线路 / 断流换线路）只有一个入口，经槽位按发起时那一程续。
    expect(
      '_episodeSlot.reload('
          .allMatches(video.bodyCode('_reloadRemoteEpisode'))
          .length,
      1,
    );
    expect('_episodeSlot.reload('.allMatches(all).length, 1);
    expect('_episodeSlot.renew()'.allMatches(all).length, 1);
    expect('_episodeSlot.close()'.allMatches(all).length, 1);
  });

  test('已收进 VideoEpisodeState 的本集状态不再是页面字段，也没有逐字段复位', () {
    final String state = File(
      'lib/src/media/video/session/video_episode_session.dart',
    ).readAsStringSync();
    for (final String field in <String>[
      'remoteSubtitlePath',
      'remoteSidecarSubtitles',
      'remoteSidecarSubtitlePaths',
      'remoteSubtitleUserDismissed',
      'youtubeVariants',
      'selectedYoutubeVariantIndex',
      'youtubeVariantsDefaultIndex',
      'youtubeVariantsAudioUrl',
      'youtubeVariantsLoading',
      'youtubeVariantsResolved',
      'importedSubtitleSources',
      'remoteEmbeddedSubtitleTracks',
      'remoteStreamIsOriginalContainer',
      'remoteSourceRequiresDolbyVisionReshape',
      'hlsMasterUri',
      'hlsVariants',
      'selectedHlsVariantIndex',
      'streamExternalAudioTracks',
      'separatedAudioFallbackUrl',
    ]) {
      expect(
        RegExp('\\b$field\\b').hasMatch(state),
        isTrue,
        reason: '$field 应在 VideoEpisodeState',
      );
      expect(
        RegExp('(?<![\\w.])_$field\\b').hasMatch(all),
        isFalse,
        reason: '$field 不得再作为页面 State 的字段出现',
      );
    }
    // 起播处不手写复位：新一程 = 新状态对象。
    final load = video.body('_loadRemoteStream');
    final int run = callsNamed(load, 'runLoad')
        .firstWhere(
          (Expression call) =>
              call.toSource().startsWith('_separatedAudio.runLoad'),
        )
        .offset;
    final Set<String> resets = <String>{
      for (final String receiver in <String>['_episode', 'seq.state'])
        for (final String reset in <String>[
          'remoteSubtitlePath = null',
          'remoteSidecarSubtitlePaths.clear()',
          'remoteSubtitleUserDismissed = false',
          'youtubeVariantsResolved = false',
          'selectedYoutubeVariantIndex = -1',
        ])
          '$receiver.$reset',
    };
    for (final Expression e in nodesOf<Expression>(load)) {
      if (e.offset < run) expect(resets, isNot(contains(e.toSource())));
    }
  });

  test('视频页不再有手工比较的任务计数器：只认最后一次的任务走 VideoEpisodeTask', () {
    // 页面上以 Seq / Generation / Epoch 结尾的整数字段。没有例外：远端流的身份是
    // [RemotePlaybackInstance]（属于开出它的那一程，停止上报 / 释放各认领一次），
    // 不再是整数实例号。
    const Map<String, String> allowed = <String, String>{};
    final RegExp counter = RegExp(
      r'^_\w*(?:Seq|Generation|Epoch|Token|Serial|Nonce)$',
    );
    final List<VariableDeclarationList> lists = [
      for (final CompilationUnit unit in video.units)
        for (final VariableDeclarationList list
            in nodesOf<VariableDeclarationList>(unit))
          if (list.type?.toSource() == 'int') list,
    ];
    final Set<String> found = {
      for (final VariableDeclarationList list in lists)
        for (final VariableDeclaration v in list.variables)
          if (counter.hasMatch(v.name.lexeme)) v.name.lexeme,
      for (final CompilationUnit unit in video.units)
        for (final MethodDeclaration method in nodesOf<MethodDeclaration>(unit))
          if (method.returnType?.toSource() == 'int' &&
              counter.hasMatch(method.name.lexeme))
            method.name.lexeme,
    };
    expect(
      found.difference(allowed.keys.toSet()),
      isEmpty,
      reason: '新增了手工代际计数器：在 VideoEpisodeTaskKind 里加一项，用 beginTask / isCurrent',
    );
    expect(
      allowed.keys.toSet().difference(found),
      isEmpty,
      reason: '计数器已删：把它从这张清单里一起删掉',
    );
    // 「先记下一个整数，await 后再比」这种写法本身不许出现在视频页（上面的例外按名字放行）。
    final Set<String> captured = <String>{};
    for (final VariableDeclarationList list in lists.where(
      (list) => list.isFinal,
    )) {
      for (final VariableDeclaration variable in list.variables) {
        final Expression? value = switch (variable.initializer) {
          PrefixExpression e when e.operator.lexeme == '++' => e.operand,
          PostfixExpression e when e.operator.lexeme == '++' => e.operand,
          final Expression? other => other,
        };
        if (value is SimpleIdentifier && counter.hasMatch(value.name)) {
          captured.add(value.name);
        }
      }
    }
    expect(captured.difference(allowed.keys.toSet()), isEmpty);
  });

  test('每个 VideoEpisodeTaskKind 都有人开工，也都有人问它还是不是最后一次', () {
    final String session = File(
      'lib/src/media/video/session/video_episode_session.dart',
    ).readAsStringSync();
    final Set<String> kinds = <String>{
      for (final VideoEpisodeTaskKind kind in VideoEpisodeTaskKind.values)
        kind.name,
    };
    expect(kinds, isNotEmpty);
    for (final String kind in kinds) {
      expect(
        RegExp(
          '(?:_episodeSlot|session)\\.beginTask\\(\\s*VideoEpisodeTaskKind\\.$kind\\b',
        ).hasMatch(all),
        isTrue,
        reason: '$kind 没有开工点：删掉这个枚举项',
      );
    }
    // 票只能沿参数传：没有「此刻有效的那一张」的入口，借到的会是别人刚开的（BUG-6968）。
    for (final String type in <String>[
      'VideoEpisodeTask',
      'VideoTrackTicket',
      'VideoTrackChoice',
      'VideoTrackRestore',
      'VideoTrackRestores',
    ]) {
      expect(
        RegExp(
          '^  $type\\??(?: get)? (?!beginTask\\b|chooseTrack\\b|restoreTracks\\b)[a-z]\\w*(?:\\(| =>)',
          multiLine: true,
        ).allMatches(session).map((RegExpMatch m) => m[0]),
        isEmpty,
        reason: '会话库里不得有别的成员交出一张 $type',
      );
    }
    // 任务票只能由槽位 / 一程自己发：没有公开构造函数。
    expect(session, contains('VideoEpisodeTask._(this._session, this.kind);'));
    expect(
      session,
      contains(
        'VideoEpisodeSession._(this._slot, this.identity, this.state, this._content);',
      ),
    );
    expect(session, contains('RemotePlaybackInstance._(this.session'));
  });
}
