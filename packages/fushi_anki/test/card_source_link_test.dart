import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'support/ankidroid_channel_fakes.dart';

const String _sourceId = '12345678-1234-4234-8234-123456789abc';
const String _fingerprint =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

/// The default MiscInfo value of a mined note: the source href for [_sourceId].
final String _bookHtml = CardSourceLink(
  kind: CardSourceKind.book,
  uid: 'portable-book-uid',
  sourceId: _sourceId,
  chapterIndex: 2,
  charOffset: 1234,
).toHtml(label: 'Book');

/// 测试替身的那份收藏（拍板台 pr5240a：候选都出自查询落在的同一份收藏）。
const String _collection = 'test-collection';

class _SourceRepository extends BaseAnkiRepository {
  /// 本次查询命中的 note id（同属 [_collection]）。
  List<int> matches = <int>[42];
  Map<String, String> saved = <String, String>{
    'Sentence': 'old sentence',
    'Meaning': 'my handwritten meaning',
    'MiscInfo': _bookHtml,
  };

  /// Fields per candidate note; falls back to [saved] for unknown ids.
  Map<int, Map<String, String>> candidateFields = <int, Map<String, String>>{};
  Map<String, String>? written;

  /// 写入落到的句柄（必须是这次按出处找回的、收藏明确的那个）。
  AnkiNoteHandle? writtenTo;
  String? concurrentSentenceAfterWrite;
  int writeCount = 0;

  Future<AnkiMiningContext> existingContext(AnkiMiningContext context) =>
      contextForExistingSourceNote(
        const AnkiNoteHandle(collection: _collection, noteId: 42),
        context,
      );

  @override
  Future<List<AnkiNoteHandle>> findSourceNoteCandidates(String sourceId) async {
    expect(sourceId, _sourceId);
    return <AnkiNoteHandle>[
      for (final int id in matches)
        AnkiNoteHandle(collection: _collection, noteId: id),
    ];
  }

  Object? readFailure;

  @override
  Future<Map<String, String>?> noteFields(AnkiNoteHandle note) async =>
      candidateFields[note.noteId] ?? saved;

  @override
  Future<Map<String, String>?> sourceNoteFields(AnkiNoteHandle note) async {
    if (readFailure != null) throw readFailure!;
    return candidateFields[note.noteId] ?? saved;
  }

  @override
  Future<void> writeSourceNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields, {
    bool nsfwCover = false,
  }) async {
    writtenTo = note;
    written = fields;
    saved.addAll(fields);
    writeCount++;
    if (concurrentSentenceAfterWrite != null) {
      saved['Sentence'] = concurrentSentenceAfterWrite!;
    }
  }

  List<String> tags(String userTags) => buildNoteTags(
    userTags,
    nsfwCover: false,
    includeHibiki: false,
    includeCategory: false,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CardSourceLink book() => CardSourceLink(
    kind: CardSourceKind.book,
    uid: 'portable-book-uid',
    sourceId: _sourceId,
    chapterIndex: 2,
    charOffset: 1234,
    charLength: 28,
    audioFileIndex: 1,
    startMs: 45000,
    endMs: 49000,
  );

  test('all media locators round trip with their original position', () {
    final List<CardSourceLink> links = <CardSourceLink>[
      book(),
      CardSourceLink(
        kind: CardSourceKind.video,
        fingerprint: _fingerprint,
        uid: 'video-uid',
        sourceId: _sourceId,
        episodeIndex: 2,
        startMs: 1000,
        endMs: 2400,
      ),
      CardSourceLink(
        kind: CardSourceKind.manga,
        uid: 'manga-uid',
        sourceId: _sourceId,
        pageIndex: 9,
        chapterId: 'chapter-3',
      ),
    ];
    for (final CardSourceLink link in links) {
      expect(
        CardSourceLink.parse(link.toUri().toString()).toUri(),
        link.toUri(),
      );
    }
    expect(CardSourceLink.parse(book().toUri().toString()).charOffset, 1234);
  });

  test(
    'Windows shell root-path normalization preserves the complete locator',
    () {
      final CardSourceLink source = book();
      final String shellUrl = source.toUri().replace(path: '/').toString();
      expect(CardSourceLink.parse(shellUrl).toUri(), source.toUri());
      final String html =
          '<a href="${const HtmlEscape(HtmlEscapeMode.attribute).convert(shellUrl)}">Fushi</a>';
      expect(CardSourceLink.fromHtml(html).single.toUri(), source.toUri());
      for (final String path in <String>['//', '/path', '/source']) {
        expect(
          () => CardSourceLink.parse(
            source.toUri().replace(path: path).toString(),
          ),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'video requires a valid file fingerprint and preserves it across note updates',
    () {
      final CardSourceLink video = CardSourceLink(
        kind: CardSourceKind.video,
        uid: 'video/作品',
        sourceId: _sourceId,
        episodeIndex: 0,
        startMs: 1000,
        endMs: 2000,
        fingerprint: _fingerprint,
      );
      expect(
        CardSourceLink.parse(video.toUri().toString()).fingerprint,
        _fingerprint,
      );
      expect(
        video.withSourceId(CardSourceLink.newSourceId()).fingerprint,
        _fingerprint,
      );
      for (final String? invalid in <String?>[
        null,
        '',
        'abc',
        '${_fingerprint}f',
      ]) {
        expect(
          () => CardSourceLink(
            kind: CardSourceKind.video,
            uid: 'video/作品',
            sourceId: _sourceId,
            episodeIndex: 0,
            startMs: 1000,
            endMs: 2000,
            fingerprint: invalid,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test('BUG-3490 online content identities may omit the fingerprint, '
      'file-name identities may not', () {
    CardSourceLink video(String uid, {String? fingerprint}) => CardSourceLink(
      kind: CardSourceKind.video,
      uid: uid,
      sourceId: _sourceId,
      episodeIndex: 0,
      startMs: 1000,
      endMs: 2000,
      fingerprint: fingerprint,
    );
    for (final String uid in <String>[
      'video/stream/yt:dQw4w9WgXcQ',
      'video/stream/0123456789ab',
      'anime-source:eu.kanade.tachiyomi.animeextension.en.x:42:/ep/5',
    ]) {
      expect(CardSourceLink.isContentAddressedVideoUid(uid), isTrue);
      final CardSourceLink parsed = CardSourceLink.parse(
        video(uid).toUri().toString(),
      );
      expect(parsed.uid, uid);
      expect(parsed.fingerprint, isNull);
      // Downloaded online episodes still carry their file fingerprint.
      expect(video(uid, fingerprint: _fingerprint).fingerprint, _fingerprint);
    }
    for (final String uid in <String>[
      'video/作品',
      'video/playlist/作品',
      'video/iptv/0123456789ab-0123456789ab',
    ]) {
      expect(CardSourceLink.isContentAddressedVideoUid(uid), isFalse);
      expect(() => video(uid), throwsFormatException, reason: uid);
    }
  });

  test(
    'real video namespace and Unicode title identities survive round trip',
    () {
      for (final String uid in <String>[
        'video/夏目友人帳 第1話 (2)',
        'video/playlist/我的 播放列表 (3)',
        'video/日本語 ${List<String>.filled(150, '文').join()}',
      ]) {
        final CardSourceLink link = CardSourceLink(
          kind: CardSourceKind.video,
          fingerprint: _fingerprint,
          uid: uid,
          sourceId: _sourceId,
          episodeIndex: 0,
          startMs: 15000,
          endMs: 16000,
        );
        expect(CardSourceLink.parse(link.toUri().toString()).uid, uid);
      }
      for (final String uid in <String>[
        '/home/private.mp4',
        r'C:\private.mp4',
        'file:///private.mp4',
        '../private.mp4',
        'video/../private.mp4',
        'video/\u0000title',
      ]) {
        expect(
          () => CardSourceLink(
            kind: CardSourceKind.video,
            fingerprint: _fingerprint,
            uid: uid,
            sourceId: _sourceId,
            episodeIndex: 0,
            startMs: 0,
            endMs: 1,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test('AnkiConnect source lookup searches all fields by field-qualified '
      'source ID substring', () async {
    final AnkiConnectService service = AnkiConnectService(
      client: MockClient((http.Request request) async {
        final Map<String, dynamic> body =
            jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['action'], 'findNotes');
        // BUG-4232: `*:` qualifies every field, so a link field excluded
        // from unqualified searches is still matched.
        expect(body['params']['query'], '*:*sourceId=$_sourceId*');
        return http.Response(
          jsonEncode(<String, Object?>{
            'result': <int>[42, 43],
            'error': null,
          }),
          200,
        );
      }),
    );
    expect(await service.findNotesBySourceId(_sourceId), <int>[42, 43]);
    expect(
      () => service.findNotesBySourceId('fushi_source_$_sourceId'),
      throwsFormatException,
    );
  });

  test('book and manga links carry the cross-device bookKey', () {
    // The uid is minted per device at import; a synced copy of the same book
    // on another device has a different uid and is only found by bookKey.
    for (final CardSourceLink link in <CardSourceLink>[
      CardSourceLink(
        kind: CardSourceKind.book,
        uid: 'book_1790000000000000_1',
        bookKey: '無職転生 ～異世界行ったら本気だす～ 25 (MFブックス)',
        sourceId: _sourceId,
        chapterIndex: 3,
        charOffset: 18712,
      ),
      CardSourceLink(
        kind: CardSourceKind.manga,
        uid: 'book_1790000000000000_2',
        bookKey: 'manga & key=1',
        sourceId: _sourceId,
        pageIndex: 7,
      ),
    ]) {
      final CardSourceLink parsed = CardSourceLink.parse(
        link.toUri().toString(),
      );
      expect(parsed.bookKey, link.bookKey);
      expect(parsed.uid, link.uid);
      final CardSourceLink fromHtml = CardSourceLink.fromHtml(
        link.toHtml(),
      ).single;
      expect(fromHtml.bookKey, link.bookKey);
      expect(link.withSourceId(_sourceId).bookKey, link.bookKey);
    }
    // Links minted before bookKey existed still parse (uid-only lookup).
    expect(CardSourceLink.parse(book().toUri().toString()).bookKey, isNull);
    // Video identity is the file fingerprint; a bookKey there is malformed.
    expect(
      () => CardSourceLink(
        kind: CardSourceKind.video,
        uid: 'video/x',
        bookKey: 'x',
        sourceId: _sourceId,
        episodeIndex: 0,
        startMs: 0,
        endMs: 1,
        fingerprint: 'a' * 64,
      ),
      throwsFormatException,
    );
    // A key that cannot be carried safely is dropped, never rejected: EPUB
    // titles keep embedded newlines, and rejecting made every card of that book
    // fail to mine. The link still resolves by uid and never emits the key.
    for (final String bad in <String>['', '  ', 'a\nb', 'x' * 1025]) {
      final CardSourceLink link = CardSourceLink(
        kind: CardSourceKind.book,
        uid: 'u',
        bookKey: bad,
        sourceId: _sourceId,
        chapterIndex: 0,
        charOffset: 0,
      );
      expect(link.bookKey, isNull);
      expect(link.toUri().queryParameters.containsKey('bookKey'), isFalse);
    }
    // A hand-edited link with an unusable bookKey still opens by uid.
    final Uri tampered = book().toUri().replace(
      queryParameters: <String, String>{
        ...book().toUri().queryParameters,
        'bookKey': 'a\tb',
      },
    );
    expect(CardSourceLink.parse(tampered.toString()).bookKey, isNull);
  });

  test('rejects commands, paths, invalid anchors and ambiguous URL inputs', () {
    final String valid = book().toUri().toString();
    for (final String raw in <String>[
      valid.replaceFirst('v=1', 'v=2'),
      valid.replaceFirst('charOffset=1234', 'charOffset=-1'),
      valid.replaceFirst('charOffset=1234', 'charOffset=1.5'),
      valid.replaceFirst('charOffset=1234', 'charOffset=2147483648'),
      valid.replaceFirst('charOffset=1234', 'charOffset=01'),
      valid.replaceFirst('uid=portable-book-uid', 'uid=C%3A%5Csecret.epub'),
      valid.replaceFirst('kind=book', 'kind=video'),
      valid.replaceFirst('endMs=49000', 'endMs=1'),
      '$valid&v=1',
      '$valid&command=delete',
      '$valid#fragment',
      valid.replaceFirst('fushi://source', 'fushi://source/path'),
      valid.replaceFirst('fushi://source', 'fushi://user@source'),
      'file:///tmp/book.epub',
    ]) {
      expect(CardSourceLink.tryParse(raw), isNull, reason: raw);
    }
  });

  test('HTML escaping and media replacement preserve the source link', () {
    final CardSourceLink link = book();
    final AnkiMiningContext copied =
        AnkiMiningContext(
          sentence: 'sentence',
          sourceLink: link,
          coverPath: '/private/local.png',
        ).withMediaRefs(
          coverRef: '<img src="uploaded.png">',
          sentenceAudioRef: null,
        );
    expect(copied.sourceLink, same(link));
    final String html = AnkiHandlebarRenderer.render(
      '{source-link}',
      const AnkiMiningPayload(expression: 'word'),
      copied,
    );
    expect(html, contains('fushi://source?'));
    expect(html, contains('&amp;'));
    expect(html, isNot(contains('/private')));
    expect(link.toHtml(label: '<script>'), contains('&lt;script&gt;'));
  });

  group('web sourceUrl', () {
    String renderLink(AnkiMiningContext context) =>
        AnkiHandlebarRenderer.render(
          '{source-link}|{document-title}',
          const AnkiMiningPayload(expression: 'word'),
          context,
        );

    test('renders an escaped link when there is no library locator', () {
      expect(
        renderLink(
          const AnkiMiningContext(
            sentence: 's',
            documentTitle: 'A <b> & "c"',
            sourceUrl: 'https://example.com/p?a=1&b="x"',
          ),
        ),
        '<a href="https://example.com/p?a=1&amp;b=%22x%22">'
        'A &lt;b&gt; &amp; "c"</a>|A &lt;b&gt; &amp; "c"',
      );
    });

    test('falls back to the host when the title is blank', () {
      expect(
        renderLink(
          const AnkiMiningContext(
            sentence: 's',
            sourceUrl: 'https://news.example.jp/a',
          ),
        ),
        '<a href="https://news.example.jp/a">news.example.jp</a>|',
      );
    });

    test('library locator wins over the web url', () {
      final String html = renderLink(
        AnkiMiningContext(
          sentence: 's',
          documentTitle: 'Book',
          sourceLink: book(),
          sourceUrl: 'https://example.com/',
        ),
      );
      expect(html, contains('fushi://source?'));
      expect(html, isNot(contains('example.com')));
    });

    test('non-http schemes and legacy contexts render the plain title', () {
      for (final String? url in <String?>[
        null,
        '',
        'javascript:alert(1)',
        'file:///etc/passwd',
        'not a url',
      ]) {
        expect(
          renderLink(
            AnkiMiningContext(
              sentence: 's',
              documentTitle: 'T',
              sourceUrl: url,
            ),
          ),
          'T|T',
          reason: '$url',
        );
      }
    });

    test('copies keep the url', () {
      const AnkiMiningContext base = AnkiMiningContext(
        sentence: 's',
        sourceUrl: 'https://example.com/',
      );
      expect(base.withSourceLink(null).sourceUrl, 'https://example.com/');
      expect(
        base.withMediaRefs(coverRef: null, sentenceAudioRef: null).sourceUrl,
        'https://example.com/',
      );
    });
  });

  test('mined notes carry no source marker tag (BUG-2527)', () {
    // The source ID lives only in the field href; tags stay the user's own.
    expect(_SourceRepository().tags('custom'), <String>['custom']);
    expect(_SourceRepository().tags(''), isEmpty);
    expect(
      CardSourceLink.searchQueryForSourceId(_sourceId),
      // BUG-4232: field-qualified (`*:`) so Anki's "Exclude from unqualified
      // searches" field option cannot hide the link field.
      '*:*sourceId=$_sourceId*',
    );
    expect(book().toHtml(), contains('sourceId=$_sourceId'));
    expect(
      CardSourceLink.validateSourceId(CardSourceLink.newSourceId()),
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    expect(
      () => CardSourceLink.validateSourceId('12345678123442348234123456789abc'),
      throwsFormatException,
    );
  });

  test(
    'source lookup confirms candidates by parsed href, not substring',
    () async {
      final _SourceRepository repo = _SourceRepository();
      final CardSourceLink other = book().withSourceId(
        '12345678-1234-4234-8234-123456789abd',
      );
      repo.matches = <int>[40, 41, 42, 43];
      repo.candidateFields = <int, Map<String, String>>{
        // Substring only: the ID is quoted in prose, not in a source href.
        40: <String, String>{'Sentence': 'see sourceId=$_sourceId'},
        // A real source link carrying a different ID.
        41: <String, String>{'MiscInfo': other.toHtml()},
        // Attribute-escaped href on a legacy note that still has the old tag.
        42: <String, String>{
          'MiscInfo': 'Title ${book().toHtml()}',
          'Tags': 'fushi_source_12345678123442348234123456789abc',
        },
        // Deleted between search and read.
        43: <String, String>{},
      };
      final AnkiSourceNote note = (await repo.readSourceNote(_sourceId))!;
      expect(
        note.note,
        const AnkiNoteHandle(collection: _collection, noteId: 42),
      );
      expect(note.fields['MiscInfo'], startsWith('Title '));

      repo.matches = <int>[40, 41];
      expect(await repo.readSourceNote(_sourceId), isNull);

      repo.candidateFields[41] = <String, String>{'MiscInfo': book().toHtml()};
      repo.matches = <int>[41, 42];
      await expectLater(
        repo.readSourceNote(_sourceId),
        throwsA(isA<AnkiSourceNoteException>()),
      );
    },
  );

  test(
    'source lookup propagates backend failure instead of "not found"',
    () async {
      final _SourceRepository repo = _SourceRepository();
      repo.readFailure = const SocketException('AnkiConnect timed out');
      await expectLater(
        repo.readSourceNote(_sourceId),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test(
    'AnkiDroid resolves the source ID and sends only the selected fields',
    () async {
      const MethodChannel channel = FushiChannels.anki;
      final List<MethodCall> calls = <MethodCall>[];
      final Map<String, String> fields = <String, String>{
        'Sentence': 'original',
        'Meaning': 'manual note',
        'MiscInfo': _bookHtml,
      };
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        calls.add(call);
        switch (call.method) {
          case 'requestAnkidroidPermissions':
            return true;
          case 'findNotesBySourceId':
            expect((call.arguments as Map)['sourceId'], _sourceId);
            return ankiDroidSourceLookupReply(<int>[42]);
          case 'notesInfo':
            return fields;
          case 'updateNoteFields':
            fields.addAll(
              Map<String, String>.from(
                (call.arguments as Map)['fieldValues'] as Map,
              ),
            );
            return true;
          default:
            throw StateError('Unexpected channel call ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final AnkiRepository repo = AnkiRepository();
      final AnkiSourceNote original = (await repo.readSourceNote(_sourceId))!;
      await repo.patchSourceNote(
        original: original,
        fields: <String, String>{'Sentence': 'replacement'},
      );
      final MethodCall write = calls.singleWhere(
        (MethodCall c) => c.method == 'updateNoteFields',
      );
      expect(write.arguments, <String, Object>{
        'noteId': 42,
        'package': kFakeAnkiDroidPackage,
        'fieldValues': <String, String>{'Sentence': 'replacement'},
      });
    },
  );

  test(
    'ordinary overwrite keeps original marker identity and new position',
    () async {
      final _SourceRepository repo = _SourceRepository();
      repo.saved['MiscInfo'] = book().toHtml();
      final CardSourceLink next = CardSourceLink(
        kind: CardSourceKind.book,
        uid: book().uid,
        sourceId: CardSourceLink.newSourceId(),
        chapterIndex: 3,
        charOffset: 999,
      );
      final AnkiMiningContext adjusted = await repo.existingContext(
        AnkiMiningContext(sentence: 'new', sourceLink: next),
      );
      expect(adjusted.sourceLink!.sourceId, _sourceId);
      expect(adjusted.sourceLink!.charOffset, 999);
      expect(adjusted.sourceLink!.chapterIndex, 3);
    },
  );

  test(
    'ordinary overwrite does not add an unbound source URL to legacy notes',
    () async {
      final _SourceRepository repo = _SourceRepository();
      repo.saved.remove('MiscInfo');
      final AnkiMiningContext adjusted = await repo.existingContext(
        AnkiMiningContext(sentence: 'new', sourceLink: book()),
      );
      expect(adjusted.sourceLink, isNull);
    },
  );

  test(
    'ordinary overwrite without a locator preserves the entire old source link',
    () async {
      final _SourceRepository repo = _SourceRepository();
      repo.saved['MiscInfo'] = 'Original title ${book().toHtml()}';
      final AnkiMiningContext adjusted = await repo.existingContext(
        const AnkiMiningContext(sentence: 'dictionary update'),
      );
      expect(adjusted.sourceLink!.toUri(), book().toUri());
      expect(adjusted.sentence, 'dictionary update');
    },
  );

  test('all exact legacy defaults migrate while custom mappings survive', () {
    for (final String value in <String>[
      '{document-title}',
      '{document-title} {clip-timestamp}',
      '{document-title} {clip-timestamp} {source-link}',
    ]) {
      final String upgraded = BaseAnkiRepository.upgradeMiscInfoMapping(
        jsonEncode(<String, Object>{
          'fieldMappings': <String, String>{
            'MiscInfo': value,
            'Meaning': '{glossary}',
          },
        }),
      )!;
      expect(
        (jsonDecode(upgraded) as Map)['fieldMappings']['MiscInfo'],
        LapisNoteType.defaultFieldMappings['MiscInfo'],
      );
      expect(BaseAnkiRepository.upgradeMiscInfoMapping(upgraded), isNull);
    }
    expect(
      BaseAnkiRepository.upgradeMiscInfoMapping(
        jsonEncode(<String, Object>{
          'fieldMappings': <String, String>{
            'MiscInfo': '{document-title} custom',
          },
        }),
      ),
      isNull,
    );
  });

  test(
    'partial patch keeps unselected manual fields even when they changed',
    () async {
      final _SourceRepository repo = _SourceRepository();
      final AnkiSourceNote original = (await repo.readSourceNote(_sourceId))!;
      repo.saved['Meaning'] = 'edited elsewhere';
      await repo.patchSourceNote(
        original: original,
        fields: <String, String>{'Sentence': 'new sentence'},
      );
      expect(repo.written, <String, String>{'Sentence': 'new sentence'});
      expect(repo.saved['Meaning'], 'edited elsewhere');
    },
  );

  test(
    'a handle read on another device is never written through local Anki',
    () async {
      final _SourceRepository repo = _SourceRepository();
      final AnkiSourceNote read = (await repo.readSourceNote(_sourceId))!;
      expect(read.location, isA<LocalAnkiSourceNoteLocation>());
      await expectLater(
        repo.patchSourceNote(
          original: read.locatedAt(const _ElsewhereLocation()),
          fields: <String, String>{'Sentence': 'replacement'},
        ),
        throwsStateError,
      );
      expect(repo.written, isNull);
      // Decoded from the wire / a draft (no location): resolved here, compared as usual.
      await repo.patchSourceNote(
        original: AnkiSourceNote(
          sourceId: read.sourceId,
          note: read.note,
          fields: read.fields,
        ),
        fields: <String, String>{'Sentence': 'replacement'},
      );
      expect(repo.written, <String, String>{'Sentence': 'replacement'});
    },
  );

  group(
    'pr5240a snapshot without a collection (pre-upgrade draft / old peer)',
    () {
      test('is continued by the note re-found by source id, written through '
          'the re-found handle', () async {
        final _SourceRepository repo = _SourceRepository();
        final AnkiSourceNote read = (await repo.readSourceNote(_sourceId))!;
        // 升级前存下的草稿原件：wire 形状里没有 noteCollection。
        final AnkiSourceNote legacy = AnkiSourceNote(
          sourceId: read.sourceId,
          note: AnkiNoteHandle(collection: null, noteId: read.note.noteId),
          fields: read.fields,
        );
        await repo.patchSourceNote(
          original: legacy,
          fields: <String, String>{'Sentence': 'replacement'},
        );
        expect(repo.written, <String, String>{'Sentence': 'replacement'});
        expect(
          repo.writtenTo,
          const AnkiNoteHandle(collection: _collection, noteId: 42),
        );
      });

      test('still needs the same note id and unchanged fields', () async {
        final _SourceRepository repo = _SourceRepository();
        final AnkiSourceNote read = (await repo.readSourceNote(_sourceId))!;
        await expectLater(
          repo.patchSourceNote(
            original: AnkiSourceNote(
              sourceId: read.sourceId,
              note: const AnkiNoteHandle(collection: null, noteId: 43),
              fields: read.fields,
            ),
            fields: <String, String>{'Sentence': 'replacement'},
          ),
          throwsA(isA<AnkiSourceNoteException>()),
        );
        repo.saved['Sentence'] = 'edited elsewhere';
        await expectLater(
          repo.patchSourceNote(
            original: AnkiSourceNote(
              sourceId: read.sourceId,
              note: const AnkiNoteHandle(collection: null, noteId: 42),
              fields: read.fields,
            ),
            fields: <String, String>{'Sentence': 'replacement'},
          ),
          throwsA(isA<AnkiSourceNoteException>()),
        );
        expect(repo.written, isNull);
      });

      test(
        'a known snapshot from another collection is still rejected',
        () async {
          final _SourceRepository repo = _SourceRepository();
          final AnkiSourceNote read = (await repo.readSourceNote(_sourceId))!;
          await expectLater(
            repo.patchSourceNote(
              original: AnkiSourceNote(
                sourceId: read.sourceId,
                note: const AnkiNoteHandle(
                  collection: 'imported-copy',
                  noteId: 42,
                ),
                fields: read.fields,
              ),
              fields: <String, String>{'Sentence': 'replacement'},
            ),
            throwsA(isA<AnkiSourceNoteException>()),
          );
          expect(repo.written, isNull);
        },
      );
    },
  );

  test('isRefoundAs: unknown snapshot needs only the id, known needs both, '
      'an unknown re-found handle never matches', () {
    const AnkiNoteHandle known = AnkiNoteHandle(collection: 'a', noteId: 1);
    const AnkiNoteHandle unknown = AnkiNoteHandle(collection: null, noteId: 1);
    expect(unknown.isRefoundAs(known), isTrue);
    expect(known.isRefoundAs(known), isTrue);
    expect(
      known.isRefoundAs(const AnkiNoteHandle(collection: 'b', noteId: 1)),
      isFalse,
    );
    expect(
      unknown.isRefoundAs(const AnkiNoteHandle(collection: 'a', noteId: 2)),
      isFalse,
    );
    expect(unknown.isRefoundAs(unknown), isFalse);
    expect(known.isRefoundAs(unknown), isFalse);
  });

  test('selected-field conflicts reject before writing', () async {
    final _SourceRepository repo = _SourceRepository();
    final AnkiSourceNote original = (await repo.readSourceNote(_sourceId))!;
    repo.saved['Sentence'] = 'edited elsewhere';
    await expectLater(
      repo.patchSourceNote(
        original: original,
        fields: <String, String>{'Sentence': 'replacement'},
      ),
      throwsA(isA<AnkiSourceNoteException>()),
    );
    expect(repo.written, isNull);
  });

  test(
    'write-after-read conflict preserves concurrent changes without retry or rollback',
    () async {
      final _SourceRepository repo = _SourceRepository();
      final AnkiSourceNote original = (await repo.readSourceNote(_sourceId))!;
      repo.concurrentSentenceAfterWrite = 'newer external edit';
      await expectLater(
        repo.patchSourceNote(
          original: original,
          fields: <String, String>{'Sentence': 'replacement'},
        ),
        throwsA(isA<AnkiSourceNoteException>()),
      );
      expect(repo.writeCount, 1);
      expect(repo.saved['Sentence'], 'newer external edit');
      expect(original.fields['Sentence'], 'old sentence');
    },
  );

  test(
    'source deletion, duplication or identity change rejects before writing',
    () async {
      for (final List<int> matches in <List<int>>[
        <int>[],
        <int>[42, 43],
        <int>[43],
      ]) {
        final _SourceRepository repo = _SourceRepository();
        final AnkiSourceNote original = (await repo.readSourceNote(_sourceId))!;
        repo.matches = matches;
        await expectLater(
          repo.patchSourceNote(
            original: original,
            fields: <String, String>{'Sentence': 'replacement'},
          ),
          throwsA(isA<AnkiSourceNoteException>()),
        );
        expect(repo.written, isNull);
      }
    },
  );
}

/// A source note read anywhere but this device's own Anki backend.
class _ElsewhereLocation extends AnkiSourceNoteLocation {
  const _ElsewhereLocation();

  @override
  String get peerUrl => 'https://desktop:8765';
}
