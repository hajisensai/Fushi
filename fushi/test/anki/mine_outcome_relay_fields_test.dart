// 制卡结果（MineOutcome）跨边界的每一条转运都不许悄悄丢字段：
//
// * 复习写入转发（`srs_write_relay.dart` 的 encodeMineOutcome / decodeMineOutcome，辅助进程 ↔ 主 app）；
// * 互联回包（`RemoteMineResult.successOf` → `toJson` → 客户端 `successOutcomeFromJson`）；
// * 转发结果补牌组名（`MineOutcome.withDeckName`）。
//
// 机制：从 `anki_models.dart` 的语法树读出 MineOutcome 的全部字段，与下面的 [_fieldsOf] 对表——
// 给 MineOutcome 加字段而不在这里登记就红；登记了，三条转运各自要么带上它、要么在
// [_notOnInterconnectWire] / [_notAcrossProcesses] 里写明为什么不带（withDeckName 在进程内，一律带上）。另钉：随附提示（mineOutcomeNotices）把新字段报给用户。
import 'dart:convert';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/favorites/favorite_batch_mining_runner.dart'
    show favoriteBatchAddedMessage;
import 'package:fushi/src/srs/srs_write_relay.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';

import '../helpers/dart_decl_ast.dart';

/// MineOutcome 每个字段的可比较值（异常 / 栈按文本比：转运只能带文本）。
Map<String, Object?> _fieldsOf(MineOutcome o) => <String, Object?>{
  'result': o.result,
  'note': o.note,
  'deckName': o.deckName,
  'audioWarning': o.audioWarning,
  'notice': o.notice,
  'noteTypeFallback': o.noteTypeFallback,
  'errorDetail': o.errorDetail,
  'errorCode': o.errorCode,
  'error': o.error?.toString(),
  'stackTrace': o.stackTrace?.toString(),
  // Future 只能按身份比：同一个结局对象才算带上了。
  'landed': o.landed,
};

/// 每个字段都有值的成功 / 失败结果（两者合起来覆盖全部字段）。
const MineOutcome _fullSuccess = MineOutcome.success(
  note: AnkiNoteHandle(collection: 'test', noteId: 42),
  deckName: 'Deck',
  audioWarning: 'HTTP 404',
  notice: 'Target reset',
  noteTypeFallback: 'Fushi audio',
);
final MineOutcome _fullFailure = MineOutcome.failure(
  'detail',
  errorCode: AnkiErrorCode.srsMigrating,
  error: StateError('boom'),
  stackTrace: StackTrace.fromString('#0 main'),
);

/// 待发结果（queued）：notice 与进程内的落地结局都有值。
final MineOutcome _fullQueued = MineOutcome.queued(
  deckName: 'Deck',
  notice: 'Choose where this device sends cards',
  landed: Future<MineOutcome>.value(const MineOutcome.success()),
);

/// 三种结果合起来覆盖全部字段。
final List<MineOutcome> _fixtures = <MineOutcome>[
  _fullSuccess,
  _fullFailure,
  _fullQueued,
];

/// 过不了进程边界（复习写入转发是 JSON）的字段，及原因。
const Map<String, String> _notAcrossProcesses = <String, String>{
  'landed': '本进程后台写入队列的 Future，只给进程内的后续消费（查词事件关联卡片），不序列化',
};

/// 成功字段里刻意不上互联 wire 的，及原因。
const Map<String, String> _notOnInterconnectWire = <String, String>{
  'note': '主机库里的笔记句柄，对客户端没有意义（客户端不能按它覆写）',
  'notice': '客户端按回包的 targetUnavailable 自己本地化',
  'errorDetail': '失败分支各主机各自映射（message / detail）',
  'errorCode': '失败分支各主机各自映射',
  'error': '诊断只进主机日志',
  'stackTrace': '诊断只进主机日志',
};

/// `anki_models.dart` 里 `class MineOutcome` 声明的全部实例字段名（按语法树取，不切源码文本）。
Set<String> _declaredFields() {
  final DartSource source = DartSource.file(
    '../packages/fushi_anki/lib/src/anki_models.dart',
  );
  return <String>{
    for (final FieldDeclaration field in nodesOf<FieldDeclaration>(
      source.typeDeclaration('MineOutcome'),
    ))
      if (!field.isStatic)
        for (final VariableDeclaration v in field.fields.variables)
          v.name.lexeme,
  };
}

void main() {
  test('every MineOutcome field is registered here', () {
    final Set<String> declared = _declaredFields();
    expect(declared, contains('noteTypeFallback'));
    expect(_fieldsOf(_fullSuccess).keys.toSet(), declared);
    final Set<String> populated = <String>{
      for (final MineOutcome o in _fixtures)
        for (final MapEntry<String, Object?> e in _fieldsOf(o).entries)
          if (e.value != null) e.key,
    };
    expect(populated, declared, reason: 'fixtures must set every field');
  });

  test('SRS write relay round-trips every field', () {
    expect(_declaredFields().containsAll(_notAcrossProcesses.keys), isTrue);
    Map<String, Object?> relayed(MineOutcome o) => _fieldsOf(o)
      ..remove('error')
      ..removeWhere((String k, _) => _notAcrossProcesses.containsKey(k));
    for (final MineOutcome o in _fixtures) {
      final MineOutcome back = decodeMineOutcome(
        jsonDecode(jsonEncode(encodeMineOutcome(o))),
      );
      // 异常只能以文本过去，收方再包一层 StateError：比文本包含。
      expect(relayed(back), relayed(o));
      for (final String field in _notAcrossProcesses.keys) {
        expect(_fieldsOf(back)[field], isNull, reason: field);
      }
      if (o.error != null) {
        expect('${back.error}', contains('${o.error}'));
      }
    }
  });

  test('withDeckName keeps every other field', () {
    for (final MineOutcome o in _fixtures) {
      expect(_fieldsOf(o.withDeckName('Local')), <String, Object?>{
        ..._fieldsOf(o),
        'deckName': 'Local',
      });
    }
  });

  test('interconnect wire carries every success field not excluded', () {
    final Map<String, dynamic> wire =
        jsonDecode(
              jsonEncode(RemoteMineResult.successOf(_fullSuccess).toJson()),
            )
            as Map<String, dynamic>;
    final MineOutcome back = RemoteMineResult.successOutcomeFromJson(
      wire,
      notice: _fullSuccess.notice,
    );
    final Map<String, Object?> want = _fieldsOf(_fullSuccess);
    final Map<String, Object?> got = _fieldsOf(back);
    for (final String field in want.keys) {
      if (_notOnInterconnectWire.containsKey(field)) continue;
      expect(got[field], want[field], reason: field);
    }
    expect(back.note?.noteId, isNull);
    expect(_declaredFields().containsAll(_notOnInterconnectWire.keys), isTrue);
  });

  group('note type fallback is shown to the user', () {
    const MineOutcome fellBack = MineOutcome.success(
      deckName: 'Deck',
      noteTypeFallback: 'Fushi audio',
    );
    final String sentence = t.card_exported_note_type_fallback(
      name: 'Fushi audio',
    );

    test('mineOutcomeNotices: notice first, then the fallback', () {
      expect(mineOutcomeNotices(fellBack), <String>[sentence]);
      expect(mineOutcomeNotices(_fullSuccess), <String>[
        'Target reset',
        t.card_exported_note_type_fallback(name: 'Fushi audio'),
      ]);
      expect(mineOutcomeNotices(const MineOutcome.success()), isEmpty);
      expect(mineOutcomeNoticeText(const MineOutcome.success()), isNull);
    });

    test('describeMineOutcome: added with warning, sentence in message', () {
      final r = describeMineOutcome(fellBack);
      expect(r.success, isTrue);
      expect(r.record, isTrue);
      expect(r.status, MineToastStatus.addedWithWarning);
      expect(r.message, contains(sentence));
      expect(r.detail, sentence);
      // 覆写同样带上。
      expect(
        describeMineOutcome(fellBack, overwrite: true).message,
        contains(sentence),
      );
    });

    test('batch favourites line includes it', () {
      expect(favoriteBatchAddedMessage(fellBack), sentence);
    });
  });
}
