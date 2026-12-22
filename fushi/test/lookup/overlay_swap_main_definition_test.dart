import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 拍板 b3m0LAqu-p：app 外查词卡的页内面板经桥 `swapMainDefinition` 换主释义 / 撤销。
/// 失败也要带文案回给面板（那里没有别的地方能说）。
void main() {
  const Map<String, Object?> handle = <String, Object?>{
    'noteId': 7,
    'noteCollection': 'c',
  };

  test('换：fields 与所选词典原样交给后端；换完可撤，撤完不再可撤', () async {
    final _Repo repo = _Repo();
    final Map<String, Object?> swapped = await swapMainDefinitionBridgeReply(
      repo,
      <Object?, Object?>{
        ...handle,
        'dictionary': '乙辞典',
        'fields': <Object?, Object?>{'expression': '仕業'},
      },
    );
    expect(swapped['ok'], isTrue);
    expect(swapped['canUndo'], isTrue);
    expect(
      swapped['message'],
      t.anki_main_definition_changed(dictionary: '乙辞典'),
    );
    expect(repo.payloads.single, contains('仕業'));
    expect(repo.dictionaries, <String>['乙辞典']);

    final Map<String, Object?> undone = await swapMainDefinitionBridgeReply(
      repo,
      <Object?, Object?>{...handle, 'undo': true},
    );
    expect(undone, <String, Object?>{
      'ok': true,
      'message': t.anki_main_definition_restored,
      'canUndo': false,
    });
    expect(repo.undone, 1);
  });

  test('失败原因回到面板；句柄不全时不碰后端', () async {
    final _Repo repo = _Repo()
      ..failure = MainDefinitionSwapFailure.noMainDefinitionField;
    expect(
      await swapMainDefinitionBridgeReply(repo, <Object?, Object?>{
        ...handle,
        'dictionary': '乙辞典',
        'fields': <Object?, Object?>{},
      }),
      <String, Object?>{
        'ok': false,
        'message': t.anki_main_definition_no_field,
        'canUndo': false,
      },
    );
    final Map<String, Object?> bad = await swapMainDefinitionBridgeReply(
      repo,
      <Object?, Object?>{'dictionary': '乙辞典'},
    );
    expect(bad['ok'], isFalse);
    expect(bad['message'], isNotEmpty);
    expect(repo.dictionaries, isEmpty);
  });
}

class _Repo extends BaseAnkiRepository {
  MainDefinitionSwapFailure? failure;
  final List<String> payloads = <String>[];
  final List<String> dictionaries = <String>[];
  int undone = 0;

  @override
  bool get canSwapMainDefinition => true;

  @override
  Future<MainDefinitionSwap> swapMainDefinition({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required String dictionary,
    required void Function(MainDefinitionSwap pending) onWriting,
  }) async {
    final MainDefinitionSwapFailure? f = failure;
    if (f != null) throw MainDefinitionSwapException(f);
    payloads.add(rawPayloadJson);
    dictionaries.add(dictionary);
    return MainDefinitionSwap(
      note: note,
      before: const <String, String>{'MainDefinition': 'old'},
      written: const <String, Set<String>>{
        'MainDefinition': <String>{'new'},
      },
    );
  }

  @override
  Future<void> undoMainDefinitionSwap(MainDefinitionSwap swap) async =>
      undone++;

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('unused');
  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => const MineOutcome.success();
  @override
  Future<bool> isDuplicate(String expression, String reading) async => true;
  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;
  @override
  Future<bool> createDeck(String name) async => false;
}
