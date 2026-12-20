import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/immersion_payload_mining.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

import '../helpers/source_corpus.dart';

class _NoopAnkiRepository implements BaseAnkiRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const ImmersionMiningMediaSettings _testMediaSettings = (
  animatedFormat: MiningAnimatedFormat.avif,
  imageQuality: 2,
  audioQuality: 2,
  audioFormat: SentenceAudioFormat.aac,
  imageMode: VideoMiningImageMode.gif,
  stillFormat: MiningStillFormat.jpg,
  clipFormat: MiningClipFormat.mp4H264,
);

/// `lib/src/mining/` 下允许包含非 UI 用途 CJK 字面量的文件（只减不增）。
const Map<String, String> _kMiningCjkLiteralAllowlist = <String, String>{
  'lib/src/mining/galgame_audio_source.dart':
      '匹配 Windows 原生注入器 stderr 输出的固定中文标记串',
  'lib/src/mining/galgame_japanese_locale_probe.dart':
      '简中常用字频表与汉化/中文识别正则（语言探测，非 UI 提示）',
  'lib/src/mining/galgame_system_ui_filter.dart':
      '过滤日文「第N章」标题的正则（文本过滤，非 UI 提示）',
  'lib/src/mining/metadata/adapters/bangumi_adapter.dart':
      'Bangumi API infobox 键名白名单（别名 / 开发商等）',
  'lib/src/mining/metadata/galgame_metadata_rate_limit.dart':
      '仅 debug 模式生效的 assert 开发者断言文案',
  'lib/src/mining/tyrano_dom/tyrano_dom_observer_script.dart':
      '嵌入的 Tyrano DOM 观察脚本 JS 源码内的中文注释（非 UI 提示）',
};

final RegExp _cjk = RegExp(r'[\u4e00-\u9fff]');

List<String> _cjkStringLiteralsIn(String relativePath, String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _CjkLiteralVisitor visitor = _CjkLiteralVisitor(relativePath, unit);
  unit.accept(visitor);
  return visitor.hits;
}

class _CjkLiteralVisitor extends RecursiveAstVisitor<void> {
  _CjkLiteralVisitor(this.path, this.unit);

  final String path;
  final CompilationUnit unit;
  final List<String> hits = <String>[];

  void _check(String value, int offset) {
    if (!_cjk.hasMatch(value)) return;
    final int line = unit.lineInfo.getLocation(offset).lineNumber;
    hits.add('$path:$line: $value');
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _check(node.value, node.offset);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitInterpolationString(InterpolationString node) {
    _check(node.value, node.offset);
    super.visitInterpolationString(node);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('BUG-6267：沉浸媒体制卡中止结局携带稳定错误码且按 locale 本地化', () {
    test(
      'mineImmersionPayload 无效时间窗（YouTube / bilibili）：英文下零 CJK 且带稳定错误码',
      () async {
        LocaleSettings.setLocale(AppLocale.en);
        final BaseAnkiRepository repo = _NoopAnkiRepository();

        for (final ImmersionMinePayload payload in const <ImmersionMinePayload>[
          ImmersionMinePayload(
            fields: <String, String>{'expression': '食べる'},
            sentence: '食べる',
            youtubeVideoId: 'dQw4w9WgXcQ',
            clipStartMs: 5000,
            clipEndMs: 5000,
          ),
          ImmersionMinePayload(
            fields: <String, String>{'expression': '走る'},
            sentence: '走る',
            clipSourceKind: 'bilibili',
            clipSourceId: 'BV1xx411c7mD',
            clipStartMs: 6000,
            clipEndMs: 4000,
          ),
        ]) {
          final ImmersionMineAttempt attempt = await mineImmersionPayload(
            payload,
            repo: repo,
            settings: _testMediaSettings,
          );
          expect(attempt, isA<ImmersionMineAborted>());
          final ImmersionMineAborted aborted = attempt as ImmersionMineAborted;
          final MineOutcome outcome = aborted.toMineOutcome();
          expect(outcome.result, MineResult.error);
          expect(outcome.errorCode, AnkiErrorCode.immersionInvalidClipWindow);

          final String described = describeMineOutcome(outcome).message;
          expect(described, t.mining_immersion_invalid_clip_window);
          expect(_cjk.hasMatch(described), isFalse, reason: described);
          expect(
            _cjk.hasMatch(aborted.reason),
            isFalse,
            reason: aborted.reason,
          );
        }
      },
    );

    test('所有 ImmersionMineAbortCode 与来源组合在英文 locale 下均零 CJK 且映射到稳定错误码', () {
      LocaleSettings.setLocale(AppLocale.en);
      for (final ImmersionMineAbortCode code in ImmersionMineAbortCode.values) {
        for (final ImmersionMineSourceKind source
            in ImmersionMineSourceKind.values) {
          for (final String? detail in const <String?>[
            null,
            'required audio missing (ffmpeg exit 1)',
            'required audio missing (HandshakeException: Connection terminated during handshake)',
          ]) {
            final ImmersionMineAborted aborted = ImmersionMineAborted(
              'Anki.mineImmersion.test',
              code,
              sourceKind: source,
              detail: detail,
            );
            final MineOutcome outcome = aborted.toMineOutcome();
            expect(outcome.errorCode, code.ankiErrorCode);
            expect(
              localizeAnkiMineError(outcome.errorCode),
              isNotNull,
              reason: '每个 immersion 错误码必须在 localizeAnkiMineError 中有映射: $code',
            );
            final String described = describeMineOutcome(outcome).message;
            expect(
              _cjk.hasMatch(aborted.reason),
              isFalse,
              reason: '$code / $source / $detail -> ${aborted.reason}',
            );
            expect(
              _cjk.hasMatch(described),
              isFalse,
              reason: '$code / $source / $detail -> $described',
            );
          }
        }
      }
    });

    test('源码守卫：lib/src/mining/ 与 remote_mine_result.dart 不得再硬编码中文用户提示', () {
      final List<SourceFile> files = dartSourcesUnder('lib/src/mining');
      expect(files.length, greaterThan(10));

      final List<String> offenders = <String>[];
      final Set<String> allowlistHits = <String>{};
      for (final SourceFile file in files) {
        final List<String> hits = _cjkStringLiteralsIn(file.path, file.text);
        if (hits.isEmpty) continue;
        if (_kMiningCjkLiteralAllowlist.containsKey(file.path)) {
          allowlistHits.add(file.path);
          continue;
        }
        offenders.addAll(hits);
      }

      // 同步守住 remote_mine_result.dart。
      const String remoteMineResultPath =
          'lib/src/sync/remote_mine_result.dart';
      offenders.addAll(
        _cjkStringLiteralsIn(
          remoteMineResultPath,
          File(remoteMineResultPath).readAsStringSync(),
        ),
      );

      expect(
        offenders,
        isEmpty,
        reason:
            '发现硬编码中文字符串字面量，请改用稳定 AnkiErrorCode 与 i18n key：\n'
            '${offenders.join('\n')}',
      );
      for (final String allowed in _kMiningCjkLiteralAllowlist.keys) {
        expect(
          allowlistHits,
          contains(allowed),
          reason: '$allowed 已不含 CJK 字面量，请从白名单移除（只减不增）。',
        );
      }
    });
  });
}
