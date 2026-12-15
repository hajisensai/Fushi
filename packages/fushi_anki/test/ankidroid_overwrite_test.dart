import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';

// TODO-270 B/C2：AnkiDroid 后端「制卡返回真 noteId + 按 id 覆盖已有卡片」契约。
//
// host 无真 AnkiDroid，故 mock 平台通道 `app.fushi.reader/anki`，断言：
//  (B)  mineEntry 把 native addNote 返回的 {noteId, package} 带回 MineOutcome.note
//       （旧版返回字符串/true 时优雅降级为 null）。
//  (C2) updateMinedNote 经 `updateNoteFields` 按句柄覆盖渲染后的字段、返回句柄；
//       渲染为空时拒绝（不清空卡片）；低层 updateNoteFields / notesInfo 透传正确。
//
// 与 AnkiConnect 侧 ankiconnect_create_test / mining_tag_and_parallel_test 的
// MockClient 范式对称（这里用 setMockMethodCallHandler 替代）。

const MethodChannel _channel = FushiChannels.anki;

class _ConfiguredAnkiRepository extends AnkiRepository {
  _ConfiguredAnkiRepository(this.settings);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

AnkiSettings _settings({bool allowDupes = true}) => AnkiSettings(
  selectedDeckId: 1,
  selectedNoteTypeId: 2,
  availableDecks: const <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
  availableNoteTypes: const <AnkiNoteType>[
    AnkiNoteType(
      id: 2,
      name: 'Fushi',
      fields: <String>['Expression', 'Reading'],
    ),
  ],
  fieldMappings: const <String, String>{
    'Expression': '{expression}',
    'Reading': '{reading}',
  },
  allowDupes: allowDupes,
);

const String _payload = '{"expression":"勉強","reading":"べんきょう"}';

/// 这次调用解析到的 AnkiDroid 包（拍板台 pr5240a：句柄 = 包名 + note id）。
const String _pkg = 'com.ichi2.anki';

AnkiNoteHandle _note(int id) => AnkiNoteHandle(collection: _pkg, noteId: id);

/// Installs a mock handler that delegates each method to [responder], records
/// every (method, arguments) call into [calls], and tears itself down.
void _mockChannel(
  List<MethodCall> calls,
  Future<Object?> Function(MethodCall call) responder,
) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (MethodCall call) async {
        // BUG-2098：申请权限成了每个碰 provider 的入口的前置条件。本文件断言的是业务调用
        // 序列（addNote / checkForDuplicates / updateNote…），权限只是前置，故统一答
        // 「已授权」且不记账，既有断言继续描述它们真正关心的调用。
        if (call.method == 'requestAnkidroidPermissions') return true;
        calls.add(call);
        return responder(call);
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TODO-270 B: mineEntry returns the real AnkiDroid note handle', () {
    test(
      'addNote returning {noteId, package} surfaces it on MineOutcome.note',
      () async {
        final calls = <MethodCall>[];
        _mockChannel(calls, (call) async {
          switch (call.method) {
            case 'checkForDuplicates':
              return false;
            case 'addNote':
              // AnkiDroid epoch-ms note id (Long) + the package it was added to.
              return <String, Object?>{
                'noteId': 1654000000123,
                'package': _pkg,
              };
            default:
              fail('unexpected channel call: ${call.method}');
          }
        });

        final repo = _ConfiguredAnkiRepository(_settings());
        final outcome = await repo.mineEntry(
          rawPayloadJson: _payload,
          context: const AnkiMiningContext(sentence: 's'),
        );

        expect(outcome.result, MineResult.success);
        expect(outcome.note, _note(1654000000123));
      },
    );

    // 拍板台 pr5240a：native 与 Dart 同包构建，addNote 必回 `{noteId, package}`。回包
    // 少了收藏（旧形状：裸 id / 字符串 / true）是契约破了——不能当成「没有句柄的成功」
    // 悄悄吞掉，也不能把裸 id 当句柄（不知道是哪份收藏的 id 指不到确定的卡）。
    for (final Object reply in <Object>[1654000000123, 'Added note', true]) {
      test(
        'addNote reply without a package ($reply) is reported, not trusted',
        () async {
          _mockChannel(<MethodCall>[], (call) async {
            if (call.method == 'checkForDuplicates') return false;
            if (call.method == 'addNote') return reply;
            fail('unexpected channel call: ${call.method}');
          });

          final repo = _ConfiguredAnkiRepository(_settings());
          final outcome = await repo.mineEntry(
            rawPayloadJson: _payload,
            context: const AnkiMiningContext(sentence: 's'),
          );

          expect(outcome.result, MineResult.error);
          expect(outcome.note, isNull);
        },
      );
    }
  });

  group('TODO-270 C2: updateMinedNote overwrites by id', () {
    test(
      'renders fields and calls updateNoteFields with the note id',
      () async {
        final calls = <MethodCall>[];
        _mockChannel(calls, (call) async {
          if (call.method == 'updateNoteFields') return null;
          fail('unexpected channel call: ${call.method}');
        });

        final repo = _ConfiguredAnkiRepository(_settings());
        final outcome = await repo.updateMinedNote(
          note: _note(42),
          rawPayloadJson: _payload,
          context: const AnkiMiningContext(sentence: 's'),
        );

        expect(outcome.result, MineResult.success);
        expect(outcome.note, _note(42));
        // Exactly one channel call: the overwrite. No addNote, no dupe check.
        expect(calls.map((c) => c.method), <String>['updateNoteFields']);
        final args = Map<String, dynamic>.from(calls.single.arguments as Map);
        expect(args['noteId'], 42);
        // 句柄整体下发：native 按包名核对，不是这份 AnkiDroid 就回 ANKI_TARGET_CHANGED。
        expect(args['package'], _pkg);
        final fieldValues = Map<String, String>.from(
          args['fieldValues'] as Map,
        );
        // Both mapped fields rendered from the payload.
        expect(fieldValues['Expression'], '勉強');
        expect(fieldValues['Reading'], 'べんきょう');
      },
    );

    // BUG-858: AnkiDroid native updateNoteFields only overwrites the fields it
    // is GIVEN (unlisted fields keep their old value). So to make "覆盖" a true
    // integral replace, an empty {sentence} render must still be SENT (empty),
    // not dropped — otherwise a stale sentence survives while image/audio update.
    test(
      'overwrite sends an empty Sentence field to clear a stale sentence',
      () async {
        final calls = <MethodCall>[];
        _mockChannel(calls, (call) async {
          if (call.method == 'updateNoteFields') return null;
          fail('unexpected channel call: ${call.method}');
        });

        final repo = _ConfiguredAnkiRepository(
          _settings().copyWith(
            fieldMappings: const <String, String>{
              'Expression': '{expression}',
              'Sentence': '{sentence}',
            },
          ),
        );
        final outcome = await repo.updateMinedNote(
          note: _note(42),
          rawPayloadJson: _payload,
          context: const AnkiMiningContext(sentence: ''),
        );

        expect(outcome.result, MineResult.success);
        final args = Map<String, dynamic>.from(calls.single.arguments as Map);
        final fieldValues = Map<String, String>.from(
          args['fieldValues'] as Map,
        );
        expect(fieldValues['Expression'], '勉強');
        expect(
          fieldValues.containsKey('Sentence'),
          isTrue,
          reason: 'must send the empty Sentence so native clears it',
        );
        expect(fieldValues['Sentence'], '');
      },
    );

    test(
      'empty render is refused (does not clear the existing card)',
      () async {
        final calls = <MethodCall>[];
        _mockChannel(calls, (call) async {
          fail('no channel call expected when render is empty: ${call.method}');
        });

        // No field mappings -> buildMinedFields yields an empty map.
        final repo = _ConfiguredAnkiRepository(
          _settings().copyWith(fieldMappings: const <String, String>{}),
        );
        final outcome = await repo.updateMinedNote(
          note: _note(42),
          rawPayloadJson: _payload,
          context: const AnkiMiningContext(sentence: 's'),
        );

        expect(outcome.result, MineResult.error);
        expect(outcome.errorDetail, contains('refusing to clear'));
        expect(calls, isEmpty);
      },
    );

    test(
      'a PlatformException from the channel becomes MineResult.error',
      () async {
        _mockChannel(<MethodCall>[], (call) async {
          throw PlatformException(code: 'UPDATE_NOTE_FAILED', message: 'gone');
        });

        final repo = _ConfiguredAnkiRepository(_settings());
        final outcome = await repo.updateMinedNote(
          note: _note(42),
          rawPayloadJson: _payload,
          context: const AnkiMiningContext(sentence: 's'),
        );

        expect(outcome.result, MineResult.error);
        expect(outcome.errorDetail, contains('gone'));
      },
    );
  });

  group('TODO-270 C2: low-level updateNoteFields / notesInfo passthrough', () {
    test(
      'updateNoteFields forwards noteId + fieldValues to the channel',
      () async {
        final calls = <MethodCall>[];
        _mockChannel(calls, (call) async {
          if (call.method == 'updateNoteFields') return null;
          fail('unexpected channel call: ${call.method}');
        });

        final repo = _ConfiguredAnkiRepository(_settings());
        await repo.updateNoteFields(_note(7), <String, String>{
          'Expression': 'x',
        });

        final args = Map<String, dynamic>.from(calls.single.arguments as Map);
        expect(args['noteId'], 7);
        expect(args['package'], _pkg);
        expect(
          Map<String, String>.from(args['fieldValues'] as Map),
          <String, String>{'Expression': 'x'},
        );
      },
    );

    test('notesInfo maps the channel name->value map', () async {
      _mockChannel(<MethodCall>[], (call) async {
        if (call.method == 'notesInfo') {
          return <String, String>{'Expression': '勉強', 'Reading': 'べんきょう'};
        }
        fail('unexpected channel call: ${call.method}');
      });

      final repo = _ConfiguredAnkiRepository(_settings());
      final info = await repo.notesInfo(_note(7));

      expect(info, <String, String>{'Expression': '勉強', 'Reading': 'べんきょう'});
    });

    test('notesInfo returns null when the note does not exist', () async {
      _mockChannel(<MethodCall>[], (call) async {
        if (call.method == 'notesInfo') return null;
        fail('unexpected channel call: ${call.method}');
      });

      final repo = _ConfiguredAnkiRepository(_settings());
      expect(await repo.notesInfo(_note(404)), isNull);
    });
  });

  // 拍板台 pr5240a：用户换了 AnkiDroid（包名不同）之后拿旧句柄覆写——native 回
  // ANKI_TARGET_CHANGED，不碰任何卡；收藏不明的旧句柄在 Dart 侧就拒绝、不发给 native。
  group('stale handles are refused', () {
    test('native ANKI_TARGET_CHANGED becomes noteCollectionChanged', () async {
      _mockChannel(<MethodCall>[], (call) async {
        throw PlatformException(
          code: 'ANKI_TARGET_CHANGED',
          message: 'note belongs to another AnkiDroid',
          details: 'com.ichi2.anki.a',
        );
      });

      final repo = _ConfiguredAnkiRepository(_settings());
      final outcome = await repo.updateMinedNote(
        note: _note(42),
        rawPayloadJson: _payload,
        context: const AnkiMiningContext(sentence: 's'),
      );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.noteCollectionChanged);
    });

    test('a handle with no collection never reaches native', () async {
      final calls = <MethodCall>[];
      _mockChannel(calls, (call) async {
        fail(
          'no channel call expected for an unknown collection: ${call.method}',
        );
      });

      final repo = _ConfiguredAnkiRepository(_settings());
      final outcome = await repo.updateMinedNote(
        note: const AnkiNoteHandle(collection: null, noteId: 42),
        rawPayloadJson: _payload,
        context: const AnkiMiningContext(sentence: 's'),
      );

      expect(outcome.errorCode, AnkiErrorCode.noteCollectionChanged);
      expect(calls, isEmpty);
      await expectLater(
        repo.notesInfo(const AnkiNoteHandle(collection: null, noteId: 42)),
        throwsA(isA<AnkiNoteCollectionMismatch>()),
      );
    });
  });
}
