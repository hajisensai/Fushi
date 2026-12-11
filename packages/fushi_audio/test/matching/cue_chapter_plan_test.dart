import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:test/test.dart';

/// [planCueChapters]: chapters of a body generated from cues come from the
/// audio's own structure (embedded markers, then file boundaries) and fall back
/// to the historical 500-cue / 10-minute buckets only when the audio has none.
void main() {
  AudioCue cue(int index, int startMs, int endMs, {int file = 0}) => AudioCue()
    ..bookKey = 'book'
    ..chapterHref = 'srt://default'
    ..sentenceIndex = index
    ..textFragmentId = 'srt://$index'
    ..text = 'line $index'
    ..startMs = startMs
    ..endMs = endMs
    ..audioFileIndex = file;

  /// [count] two-second cues, one every [stepMs], in [file], indices from
  /// [firstIndex].
  List<AudioCue> run(
    int count, {
    int file = 0,
    int firstIndex = 0,
    int startMs = 0,
    int stepMs = 3000,
  }) => <AudioCue>[
    for (int i = 0; i < count; i++)
      cue(
        firstIndex + i,
        startMs + i * stepMs,
        startMs + i * stepMs + 2000,
        file: file,
      ),
  ];

  List<int> sizes(CueChapterPlan plan) => <int>[
    for (final CueChapter c in plan.chapters) c.cues.length,
  ];
  List<String?> titles(CueChapterPlan plan) => <String?>[
    for (final CueChapter c in plan.chapters) c.title,
  ];

  test('one file without markers keeps the historical buckets exactly', () {
    final List<AudioCue> cues = run(1200, stepMs: 400);
    final CueChapterPlan plan = planCueChapters(
      cues,
      const <AudioFileChapterSource>[
        AudioFileChapterSource(fileName: 'book.mp3', durationMs: 600000),
      ],
    );
    expect(plan.source, CueChapterPlanSource.fallback);
    expect(sizes(plan), <int>[
      for (final List<AudioCue> b in CuesToEpub.splitChapters(cues)) b.length,
    ]);
    expect(sizes(plan), <int>[500, 500, 200]);
    expect(titles(plan), everyElement(isNull));
  });

  test('no audio / not probed: fallback, same as before', () {
    final List<AudioCue> cues = run(30, stepMs: 60000);
    final CueChapterPlan plan = planCueChapters(
      cues,
      const <AudioFileChapterSource>[],
    );
    expect(plan.source, CueChapterPlanSource.fallback);
    expect(sizes(plan), <int>[10, 10, 10]);
  });

  test(
    'embedded markers give titled chapters; a cue goes where its midpoint is',
    () {
      final List<AudioCue> cues = <AudioCue>[
        cue(0, 1000, 3000), // before the first marker → first chapter
        cue(1, 10000, 12000),
        cue(2, 59000, 62000), // midpoint 60.5 s → second chapter
        cue(3, 70000, 72000),
        cue(4, 125000, 127000),
      ];
      final CueChapterPlan plan = planCueChapters(
        cues,
        const <AudioFileChapterSource>[
          AudioFileChapterSource(
            fileName: 'tale.m4b',
            durationMs: 200000,
            markers: <AudioChapterMarker>[
              AudioChapterMarker(startMs: 120000, title: 'Part Three'),
              AudioChapterMarker(startMs: 5000, title: 'Part One'),
              AudioChapterMarker(startMs: 60000, title: 'Part Two'),
            ],
          ),
        ],
      );
      expect(plan.source, CueChapterPlanSource.audioStructure);
      expect(titles(plan), <String>['Part One', 'Part Two', 'Part Three']);
      expect(
        <List<int>>[
          for (final CueChapter c in plan.chapters)
            <int>[for (final AudioCue q in c.cues) q.sentenceIndex],
        ],
        <List<int>>[
          <int>[0, 1],
          <int>[2, 3],
          <int>[4],
        ],
      );
    },
  );

  test(
    'a marker without speech gives no chapter; untitled markers stay numbered',
    () {
      final List<AudioCue> cues = <AudioCue>[
        cue(0, 40000, 42000),
        cue(1, 90000, 92000),
      ];
      final CueChapterPlan plan = planCueChapters(
        cues,
        const <AudioFileChapterSource>[
          AudioFileChapterSource(
            fileName: 'tale.m4b',
            markers: <AudioChapterMarker>[
              AudioChapterMarker(startMs: 0, title: 'Opening music'),
              AudioChapterMarker(startMs: 30000),
              AudioChapterMarker(startMs: 80000, title: '  '),
            ],
          ),
        ],
      );
      expect(sizes(plan), <int>[1, 1]);
      expect(titles(plan), <String?>[null, null]);
    },
  );

  test('several files: one chapter per file, titled by file name', () {
    final List<AudioCue> cues = <AudioCue>[
      ...run(3, file: 0),
      ...run(4, file: 1, firstIndex: 3),
      ...run(2, file: 2, firstIndex: 7),
    ];
    final CueChapterPlan plan = planCueChapters(
      cues,
      const <AudioFileChapterSource>[
        AudioFileChapterSource(fileName: '01 Departure.mp3', titleTag: 'Saga'),
        AudioFileChapterSource(fileName: '02 The Road.mp3', titleTag: 'Saga'),
        AudioFileChapterSource(fileName: '03 Return.mp3', titleTag: 'Saga'),
      ],
    );
    expect(plan.source, CueChapterPlanSource.audioStructure);
    expect(sizes(plan), <int>[3, 4, 2]);
    // The same title tag on every file says nothing → file names.
    expect(titles(plan), <String>['01 Departure', '02 The Road', '03 Return']);
  });

  test('several files with distinct title tags: tags win', () {
    final List<AudioCue> cues = <AudioCue>[
      ...run(2, file: 0),
      ...run(2, file: 1, firstIndex: 2),
    ];
    final CueChapterPlan plan =
        planCueChapters(cues, const <AudioFileChapterSource>[
          AudioFileChapterSource(fileName: 'track01.mp3', titleTag: 'Morning'),
          AudioFileChapterSource(fileName: 'track02.mp3', titleTag: 'Evening'),
        ]);
    expect(titles(plan), <String>['Morning', 'Evening']);
  });

  test(
    'several files are split at file boundaries even with no probe at all',
    () {
      final List<AudioCue> cues = <AudioCue>[
        ...run(2, file: 0),
        ...run(2, file: 1, firstIndex: 2),
      ];
      // Streamed tracks: nothing known about the files but the cue split.
      final CueChapterPlan plan = planCueChapters(
        cues,
        const <AudioFileChapterSource>[],
      );
      expect(plan.source, CueChapterPlanSource.audioStructure);
      expect(sizes(plan), <int>[2, 2]);
      expect(titles(plan), <String?>[null, null]);
    },
  );

  test('markers inside one of several files refine that file only', () {
    final List<AudioCue> cues = <AudioCue>[
      cue(0, 1000, 2000),
      cue(1, 1000, 2000, file: 1),
      cue(2, 50000, 52000, file: 1),
    ];
    final CueChapterPlan plan = planCueChapters(
      cues,
      const <AudioFileChapterSource>[
        AudioFileChapterSource(fileName: 'intro.mp3'),
        AudioFileChapterSource(
          fileName: 'main.m4b',
          markers: <AudioChapterMarker>[
            AudioChapterMarker(startMs: 0, title: 'One'),
            AudioChapterMarker(startMs: 40000, title: 'Two'),
          ],
        ),
      ],
    );
    expect(titles(plan), <String>['intro', 'One', 'Two']);
  });

  test('a timeline that was never split across the files falls back', () {
    // All cues stayed in file 0 although they run far past its length: the
    // per-file split failed, cue times are book time, not file time.
    final List<AudioCue> cues = run(20, stepMs: 30000);
    final CueChapterPlan plan = planCueChapters(
      cues,
      const <AudioFileChapterSource>[
        AudioFileChapterSource(
          fileName: 'a.m4b',
          durationMs: 60000,
          markers: <AudioChapterMarker>[
            AudioChapterMarker(startMs: 0, title: 'A'),
            AudioChapterMarker(startMs: 30000, title: 'B'),
          ],
        ),
        AudioFileChapterSource(fileName: 'b.m4b', durationMs: 600000),
      ],
    );
    expect(plan.source, CueChapterPlanSource.fallback);
    expect(titles(plan), everyElement(isNull));
  });

  test('an over-long authored chapter is cut into equal titled parts', () {
    // 4002 cues under "Prologue" (more than twice the cap → three parts),
    // the last cue under "Coda".
    final List<AudioCue> cues = run(
      kMaxAuthoredChapterCues * 2 + 3,
      stepMs: 1000,
    );
    final CueChapterPlan plan = planCueChapters(cues, <AudioFileChapterSource>[
      AudioFileChapterSource(
        fileName: 'long.m4b',
        markers: <AudioChapterMarker>[
          const AudioChapterMarker(startMs: 0, title: 'Prologue'),
          AudioChapterMarker(startMs: cues.last.startMs + 500, title: 'Coda'),
        ],
      ),
    ]);
    expect(titles(plan), <String>[
      'Prologue (1)',
      'Prologue (2)',
      'Prologue (3)',
      'Coda',
    ]);
    expect(sizes(plan).take(3).toSet().length, 1, reason: 'equal parts');
  });

  test('no cues: one empty chapter, as before', () {
    final CueChapterPlan plan = planCueChapters(
      const <AudioCue>[],
      const <AudioFileChapterSource>[AudioFileChapterSource(fileName: 'x.mp3')],
    );
    expect(sizes(plan), <int>[0]);
  });

  group('GeneratedBodyCueChapters', () {
    test('reads the cue → chapter mapping back from chapter documents', () {
      final GeneratedBodyCueChapters
      body = GeneratedBodyCueChapters.fromChapterXhtmls(<String?>[
        '<p><span data-cue-id="0">a</span><span data-cue-id="1">b</span></p>',
        null,
        '<p><span data-cue-id="2">c</span><span data-cue-id="4">d</span></p>',
      ]);
      expect(body.chapterOfCue, <int, int>{0: 0, 1: 0, 2: 2, 4: 2});
      expect(body.ranges, <(int, int)?>[(0, 1), null, (2, 4)]);
    });

    test('a body without cue spans maps nothing', () {
      final GeneratedBodyCueChapters body =
          GeneratedBodyCueChapters.fromChapterXhtmls(<String?>[
            '<p>a user book</p>',
          ]);
      expect(body.chapterOfCue, isEmpty);
      expect(body.ranges, isEmpty);
    });
  });
}
