// BUG-6336：app 外浮窗覆写卡片时要带与新建同一份游戏出处；漏带会让例句声音这一层把
// 游戏句子当成没有原声的文字，覆写时写进朗读音。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';

import '../helpers/recording_anki_repository.dart';

const AnkiNoteHandle _note = AnkiNoteHandle(collection: 'c', noteId: 7);

void main() {
  late RecordingAnkiRepository backend;
  late List<String> spoken;
  late MiningSentenceTtsRepository repo;

  setUp(() {
    backend = RecordingAnkiRepository();
    spoken = <String>[];
    repo = MiningSentenceTtsRepository(
      inner: backend,
      deps: MiningSentenceTtsDeps(
        synthesizer: () => (String text) async {
          spoken.add(text);
          return File('/tts/sentence.mp3');
        },
        reportFailure: (_, _, {required bool notify}) {},
      ),
    );
  });

  Future<void> write({
    AnkiNoteHandle? note,
    ({String gameId, String? title})? game,
  }) => writeOverlayNote(
    repo,
    const <String, String>{'expression': '橋'},
    sentence: '橋を渡る。',
    note: note,
    audioFormat: SentenceAudioFormat.aac,
    gameOrigin: () => game,
  );

  test('游戏句子：新建与覆写都带游戏出处，都不配朗读音', () async {
    for (final AnkiNoteHandle? note in <AnkiNoteHandle?>[null, _note]) {
      await write(note: note, game: (gameId: 'g1', title: 'Game'));
      expect(backend.updated, note);
      final AnkiMiningContext context = backend.last!;
      expect(context.sourceLink?.kind, CardSourceKind.game);
      expect(context.sourceLink?.uid, 'g1');
      expect(context.documentTitle, 'Game');
      expect(context.sentenceAudioPath, isNull);
    }
    expect(spoken, isEmpty);
  });

  test('没有游戏会话：新建与覆写照旧能配朗读音', () async {
    for (final AnkiNoteHandle? note in <AnkiNoteHandle?>[null, _note]) {
      await write(note: note);
      expect(backend.last!.sourceLink, isNull);
      expect(backend.last!.sentenceAudioPath, '/tts/sentence.mp3');
    }
  });
}
