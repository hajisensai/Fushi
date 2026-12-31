// tests-for-changes: fushi/tool/site_previews/** fushi/tool/update_video/**
// 录屏装置守卫：场景登记（tool/site_previews/scenes.json）、测试里的派发、更新视频分镜三处一致。
//
// 起因：官网全貌改成离屏时在录制脚本里手写了「哪些场景要录屏」的名单，更新视频的 uv-* 不在里面，
// 两条分支合流后所有更新视频场景都被当成离屏跑，没有任何测试发现。名单收成登记文件后，
// 漏登记 / 写错名字在这里红，脚本自己也会拒跑。
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

Map<String, dynamic> _json(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

/// 派发条件里的那次调用：`if (_wants('…'))` 或 `if (await take('…'))`。
Expression _dispatchCall(Expression condition) =>
    condition is AwaitExpression ? condition.expression : condition;

void main() {
  final Map<String, dynamic> registry =
      _json('tool/site_previews/scenes.json')['scenes'] as Map<String, dynamic>;
  final DartSource itest = DartSource.file(
    'integration_test/site_preview_capture_itest.dart',
  );

  test('测试里派发的场景与登记一一对应', () {
    final Set<String> dispatched = <String>{
      for (final IfStatement s in nodesOf<IfStatement>(itest.unit))
        if (_dispatchCall(s.expression) case final MethodInvocation call
            when isBareCall(call) &&
                const <String>{'_wants', 'take'}.contains(call.methodName.name))
          stringValue(call.argumentList.arguments.single as Expression),
    };
    expect(dispatched, isNotEmpty);
    expect(dispatched, registry.keys.toSet());
  });

  test('只有全貌抓图不录屏，其余场景都按录屏跑', () {
    expect(
      <String>[
        for (final MapEntry<String, dynamic> e in registry.entries)
          if ((e.value as Map<String, dynamic>)['record'] != true) e.key,
      ],
      <String>['overview'],
    );
  });

  test('录制脚本从登记文件取名单，录屏窗口走隐形模式', () {
    final String script = File(
      'tool/site_previews/record_site_previews.ps1',
    ).readAsStringSync();
    expect(script, contains('scenes.json'));
    expect(script, contains(r'$registry.$_.record'));
    expect(script, contains(r'$env:FUSHI_TEST_CLOAKED = "1"'));
    final String recorder = File(
      'integration_test/support/site_preview_recorder.dart',
    ).readAsStringSync();
    // 按窗口句柄录，不录桌面：窗口错位时不会把用户桌面录进片子。
    expect(recorder, contains('gfxcapture=hwnd='));
    expect(recorder, isNot(contains("'ddagrab")));
  });

  test('每份分镜的场景都已登记，录出来的片段都用得上', () {
    final List<File> specs = Directory('tool/update_video')
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.json'))
        .toList();
    expect(specs, isNotEmpty);
    for (final File spec in specs) {
      final Map<String, dynamic> json = _json(spec.path);
      final Set<String> scenes = (json['scenes'] as String).split(',').toSet();
      expect(
        scenes.difference(registry.keys.toSet()),
        isEmpty,
        reason: '${spec.path} 用了没登记的场景',
      );
      final Set<String> clips = <String>{
        for (final Object? s in json['segments'] as List<dynamic>)
          if ((s! as Map<String, dynamic>)['type'] == 'clip')
            ((s as Map<String, dynamic>)['file'] as String).replaceFirst(
              '.mp4',
              '',
            ),
      };
      expect(
        scenes.where((String s) => s != 'uv-yt').toSet().difference(clips),
        isEmpty,
        reason: '${spec.path} 录了却没用的场景',
      );
    }
  });

  test('3D 短片的示例分镜：字段齐全，正好一个查词段，每个音效都有出处', () {
    final Map<String, dynamic> spec = _json(
      'tool/update_video/film3d/sample.json',
    );
    expect(
      spec.keys,
      containsAll(<String>[
        'bgm',
        'posters',
        'icon',
        'titles',
        'wall',
        'pages',
        'features',
        'recap',
        'outro',
        'sfx',
      ]),
    );
    for (final String key in <String>['pages', 'features']) {
      for (final Object? part in spec[key] as List<dynamic>) {
        expect(
          (part! as Map<String, dynamic>).keys,
          containsAll(<String>['src', 'from', 'beats', 'tag', 'caption']),
          reason: '$key 里有一段缺字段',
        );
      }
    }
    expect(
      (spec['features'] as List<dynamic>).where(
        (Object? p) => (p! as Map<String, dynamic>).containsKey('word'),
      ),
      hasLength(1),
      reason: '点字幕飞出立体字的那段，全片正好一个',
    );
    final String sfx = File(
      'tool/update_video/film3d/sfx.py',
    ).readAsStringSync();
    for (final Object? cue in spec['sfx'] as List<dynamic>) {
      final String sound = (cue! as Map<String, dynamic>)['sound'] as String;
      if (sound.startsWith('file:')) {
        expect(
          sound,
          startsWith('file:foley/kenney-'),
          reason: '实录音效只用确认过 CC0 的素材包',
        );
        continue;
      }
      expect(sfx, contains('def $sound('), reason: '没有「$sound」这个音效');
    }
  });
}
