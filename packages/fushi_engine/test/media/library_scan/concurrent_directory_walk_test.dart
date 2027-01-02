import 'dart:async';

import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:test/test.dart';

void main() {
  group('walkSourceDirectoriesConcurrently', () {
    test('enforces maxConcurrency ceiling and runs concurrently', () async {
      final Map<String, List<String>> subdirs = <String, List<String>>{
        '/root': <String>[for (int i = 0; i < 20; i++) '/root/d$i'],
      };
      int inFlight = 0;
      int peakInFlight = 0;

      final List<SourceFileEntry> entries =
          await walkSourceDirectoriesConcurrently(
            rootDir: '/root',
            recursive: true,
            maxConcurrency: 4,
            listDirectory: (String dir) async {
              inFlight++;
              if (inFlight > peakInFlight) peakInFlight = inFlight;
              try {
                await Future<void>.delayed(const Duration(milliseconds: 12));
                final List<String> children = subdirs[dir] ?? const <String>[];
                return (
                  entries: children.isEmpty
                      ? <SourceFileEntry>[
                          SourceFileEntry(
                            name: 'file.mkv',
                            path: '$dir/file.mkv',
                            isDirectory: false,
                          ),
                        ]
                      : const <SourceFileEntry>[],
                  subdirs: children,
                );
              } finally {
                inFlight--;
              }
            },
          );

      expect(entries, hasLength(20));
      expect(peakInFlight, 4);
      expect(inFlight, 0);
    });

    test('maxConcurrency == 1 degrades to strictly serial', () async {
      int inFlight = 0;
      int peakInFlight = 0;

      final List<SourceFileEntry> entries =
          await walkSourceDirectoriesConcurrently(
            rootDir: '/root',
            recursive: true,
            maxConcurrency: 1,
            listDirectory: (String dir) async {
              inFlight++;
              if (inFlight > peakInFlight) peakInFlight = inFlight;
              try {
                await Future<void>.delayed(const Duration(milliseconds: 5));
                if (dir == '/root') {
                  return (
                    entries: const <SourceFileEntry>[],
                    subdirs: const <String>['/root/a', '/root/b', '/root/c'],
                  );
                }
                return (
                  entries: <SourceFileEntry>[
                    SourceFileEntry(
                      name: 'x.epub',
                      path: '$dir/x.epub',
                      isDirectory: false,
                    ),
                  ],
                  subdirs: const <String>[],
                );
              } finally {
                inFlight--;
              }
            },
          );

      expect(peakInFlight, 1);
      expect(entries.map((SourceFileEntry e) => e.path).toList(), <String>[
        '/root/a/x.epub',
        '/root/b/x.epub',
        '/root/c/x.epub',
      ]);
    });

    test('throws ArgumentError when maxConcurrency < 1', () async {
      await expectLater(
        () => walkSourceDirectoriesConcurrently(
          rootDir: '/root',
          recursive: true,
          maxConcurrency: 0,
          listDirectory: (String _) async =>
              (entries: const <SourceFileEntry>[], subdirs: const <String>[]),
        ),
        throwsArgumentError,
      );
    });

    test(
      'output order is deterministic regardless of response timing',
      () async {
        // 故意让后派发的目录更快返回，验证结果仍严格按 path 排序。
        final Map<String, Duration> delays = <String, Duration>{
          '/root': Duration.zero,
          '/root/a': const Duration(milliseconds: 40),
          '/root/b': const Duration(milliseconds: 25),
          '/root/c': const Duration(milliseconds: 10),
          '/root/d': const Duration(milliseconds: 1),
        };

        Future<List<SourceFileEntry>> run(int concurrency) =>
            walkSourceDirectoriesConcurrently(
              rootDir: '/root',
              recursive: true,
              maxConcurrency: concurrency,
              listDirectory: (String dir) async {
                final Duration d = delays[dir] ?? Duration.zero;
                if (d > Duration.zero) await Future<void>.delayed(d);
                if (dir == '/root') {
                  return (
                    entries: const <SourceFileEntry>[
                      SourceFileEntry(
                        name: 'z.srt',
                        path: '/root/z.srt',
                        isDirectory: false,
                      ),
                    ],
                    subdirs: const <String>[
                      '/root/d',
                      '/root/b',
                      '/root/a',
                      '/root/c',
                    ],
                  );
                }
                return (
                  entries: <SourceFileEntry>[
                    SourceFileEntry(
                      name: 'ep.mkv',
                      path: '$dir/ep.mkv',
                      isDirectory: false,
                    ),
                  ],
                  subdirs: const <String>[],
                );
              },
            );

        final List<SourceFileEntry> serial = await run(1);
        final List<SourceFileEntry> concurrent = await run(4);
        expect(
          concurrent.map((SourceFileEntry e) => e.path).toList(),
          serial.map((SourceFileEntry e) => e.path).toList(),
        );
        expect(concurrent.map((SourceFileEntry e) => e.path).toList(), <String>[
          '/root/a/ep.mkv',
          '/root/b/ep.mkv',
          '/root/c/ep.mkv',
          '/root/d/ep.mkv',
          '/root/z.srt',
        ]);
      },
    );

    test('deduplicates cycles using normalizeKey', () async {
      final List<String> visited = <String>[];
      final List<SourceFileEntry> entries =
          await walkSourceDirectoriesConcurrently(
            rootDir: 'https://nas/root/',
            recursive: true,
            maxConcurrency: 3,
            normalizeKey: (String d) =>
                d.endsWith('/') ? d.substring(0, d.length - 1) : d,
            listDirectory: (String dir) async {
              visited.add(dir);
              if (dir.endsWith('root/') || dir.endsWith('root')) {
                return (
                  entries: const <SourceFileEntry>[],
                  subdirs: const <String>[
                    'https://nas/root/sub',
                    'https://nas/root/sub/',
                    'https://nas/root',
                  ],
                );
              }
              return (
                entries: const <SourceFileEntry>[
                  SourceFileEntry(
                    name: 'a.epub',
                    path: 'https://nas/root/sub/a.epub',
                    isDirectory: false,
                  ),
                ],
                subdirs: const <String>['https://nas/root/'],
              );
            },
          );

      expect(visited, hasLength(2));
      expect(entries.map((SourceFileEntry e) => e.path).toList(), <String>[
        'https://nas/root/sub/a.epub',
      ]);
    });

    test(
      'stops dispatching on first error and drains in-flight requests cleanly',
      () async {
        final List<String> started = <String>[];
        final Completer<void> slowGate = Completer<void>();
        bool slowFinished = false;

        final Future<List<SourceFileEntry>> future =
            walkSourceDirectoriesConcurrently(
              rootDir: '/root',
              recursive: true,
              maxConcurrency: 2,
              listDirectory: (String dir) async {
                started.add(dir);
                if (dir == '/root') {
                  return (
                    entries: const <SourceFileEntry>[],
                    subdirs: const <String>[
                      '/root/fail',
                      '/root/slow',
                      '/root/never1',
                      '/root/never2',
                    ],
                  );
                }
                if (dir == '/root/fail') {
                  await Future<void>.delayed(const Duration(milliseconds: 5));
                  throw StateError('boom');
                }
                if (dir == '/root/slow') {
                  await slowGate.future;
                  slowFinished = true;
                  return (
                    entries: const <SourceFileEntry>[],
                    subdirs: const <String>[],
                  );
                }
                return (
                  entries: const <SourceFileEntry>[],
                  subdirs: const <String>[],
                );
              },
            );

        // 放行已在飞的 slow 请求，确认 future 等它收尾后才重抛 StateError。
        await Future<void>.delayed(const Duration(milliseconds: 25));
        slowGate.complete();

        await expectLater(future, throwsStateError);
        expect(slowFinished, isTrue);
        expect(started, isNot(contains('/root/never1')));
        expect(started, isNot(contains('/root/never2')));
      },
    );

    test('non-recursive lists only rootDir and sorts entries', () async {
      final List<String> listed = <String>[];
      final List<SourceFileEntry> entries =
          await walkSourceDirectoriesConcurrently(
            rootDir: '/root',
            recursive: false,
            maxConcurrency: 6,
            onDirectoryListed: (String dir, int _) => listed.add(dir),
            listDirectory: (String dir) async => (
              entries: const <SourceFileEntry>[
                SourceFileEntry(
                  name: 'b.mkv',
                  path: '/root/b.mkv',
                  isDirectory: false,
                ),
                SourceFileEntry(
                  name: 'a.mkv',
                  path: '/root/a.mkv',
                  isDirectory: false,
                ),
              ],
              subdirs: const <String>['/root/ignored'],
            ),
          );

      expect(listed, <String>['/root']);
      expect(entries.map((SourceFileEntry e) => e.path).toList(), <String>[
        '/root/a.mkv',
        '/root/b.mkv',
      ]);
    });
  });
}
