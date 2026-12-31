import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/immersion_payload_mining.dart';
import 'package:fushi/src/sync/remote_mine_result.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

class _NoRepo implements BaseAnkiRepository {
  @override
  Future<MiningFieldMappings?> effectiveFieldMappings({
    MiningRequestOverrides? overrides,
    ExistingNoteTarget? into,
  }) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const ImmersionMiningMediaSettings _settings = (
  animatedFormat: MiningAnimatedFormat.avif,
  imageQuality: 2,
  audioQuality: 2,
  audioFormat: SentenceAudioFormat.aac,
  imageMode: VideoMiningImageMode.gif,
  stillFormat: MiningStillFormat.jpg,
  clipFormat: MiningClipFormat.mp4H264,
);

final RegExp _cjk = RegExp(r'[\u4e00-\u9fff]');

/// 沉浸制卡失败的原因直接给用户看、也回给浏览器扩展，这几个文件里不许再写死文案。
const List<String> _files = <String>[
  'lib/src/mining/immersion_payload_mining.dart',
  'lib/src/sync/remote_mine_result.dart',
  'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
];

class _CjkLiterals extends RecursiveAstVisitor<void> {
  final List<String> hits = <String>[];

  void _check(String value) {
    if (_cjk.hasMatch(value)) hits.add(value);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) => _check(node.value);

  @override
  void visitInterpolationString(InterpolationString node) => _check(node.value);
}

/// BUG-6308：网页视频制卡失败的原因写死成中文，非中文界面看到中文。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('时间窗无效：英文界面的原因与提示不含中文，并带来源', () async {
    for (final (String source, ImmersionMinePayload payload)
        in const <(String, ImmersionMinePayload)>[
          (
            'YouTube',
            ImmersionMinePayload(
              fields: <String, String>{},
              sentence: 's',
              youtubeVideoId: 'dQw4w9WgXcQ',
              clipStartMs: 5000,
              clipEndMs: 5000,
            ),
          ),
          (
            'bilibili',
            ImmersionMinePayload(
              fields: <String, String>{},
              sentence: 's',
              clipSourceKind: 'bilibili',
              clipSourceId: 'BV1xx411c7mD',
              clipStartMs: 6000,
              clipEndMs: 4000,
            ),
          ),
        ]) {
      final ImmersionMineAttempt attempt = await mineImmersionPayload(
        payload,
        repo: _NoRepo(),
        settings: _settings,
      );
      final ImmersionMineAborted aborted = attempt as ImmersionMineAborted;
      final String notice = describeMineOutcome(
        aborted.toMineOutcome(),
      ).message;
      for (final String text in <String>[aborted.reason, notice]) {
        expect(text, contains(source));
        expect(_cjk.hasMatch(text), isFalse, reason: text);
      }
    }
  });

  test('取媒体没成：来源与引擎给的原因都留着，跟随界面语言', () {
    expect(
      immersionMineAbortMessage('Netflix', 'required audio missing'),
      allOf(contains('Netflix'), contains('required audio missing')),
    );
    expect(_cjk.hasMatch(immersionMineAbortMessage('Netflix', null)), isFalse);
    LocaleSettings.setLocale(AppLocale.zhCn);
    expect(immersionMineAbortMessage('Netflix', null), 'Netflix 制卡失败：媒体抽取失败');
  });

  test('源码守卫：失败原因不写死中文', () {
    for (final String path in _files) {
      final _CjkLiterals visitor = _CjkLiterals();
      parseString(
        content: File(path).readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit.accept(visitor);
      expect(visitor.hits, isEmpty, reason: path);
    }
  });
}
