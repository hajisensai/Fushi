import 'dart:io';

import 'package:test/test.dart';

import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_archive_extractor.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';

void main() {
  group('classifyDiscoveryFile', () {
    test('压缩包一律先解压', () {
      for (final String path in <String>['a.zip', 'b.7z', 'c.RAR']) {
        expect(
          classifyDiscoveryFile(
            DiscoveryMediaKind.novel,
            path,
            subtitleLangCode: 'ja',
          ),
          isA<ExtractArchivePlan>(),
          reason: path,
        );
      }
    });

    test('小说:epub/pdf/文本各走各的导入', () {
      expect(
        classifyDiscoveryFile(
          DiscoveryMediaKind.novel,
          'x.epub',
          subtitleLangCode: 'ja',
        ),
        isA<ImportEpubPlan>(),
      );
      expect(
        classifyDiscoveryFile(
          DiscoveryMediaKind.novel,
          'x.pdf',
          subtitleLangCode: 'ja',
        ),
        isA<ImportPdfPlan>(),
      );
      expect(
        classifyDiscoveryFile(
          DiscoveryMediaKind.novel,
          'x.txt',
          subtitleLangCode: 'ja',
        ),
        isA<ConvertTextPlan>(),
      );
      expect(
        (classifyDiscoveryFile(
                  DiscoveryMediaKind.novel,
                  'x.mp3',
                  subtitleLangCode: 'ja',
                )
                as UnsupportedPlan)
            .blocker,
        DiscoveryImportBlocker.unknownFileType,
      );
    });

    test('游戏:裸 exe 直接登记', () {
      final RegisterGameExesPlan plan =
          classifyDiscoveryFile(
                DiscoveryMediaKind.game,
                r'D:\games\atri.exe',
                subtitleLangCode: 'ja',
              )
              as RegisterGameExesPlan;
      expect(plan.exePaths, <String>[r'D:\games\atri.exe']);
    });

    test('有声书:孤立音频交转录,孤立字幕/正文缺的是音频', () {
      // 孤立音频（TMW 单卷 m4b 的真实形状）缺的是字幕 → 转录计划,不再直接挡下;
      // 不自动转录的宿主在执行时以 audiobookMissingSubtitle 挡下。
      for (final String path in <String>['x.mp3', r'D:\a\vol1.m4b']) {
        final TranscribeAudiobookPlan plan =
            classifyDiscoveryFile(
                  DiscoveryMediaKind.audiobook,
                  path,
                  subtitleLangCode: 'ja',
                )
                as TranscribeAudiobookPlan;
        expect(plan.audioPaths, <String>[path]);
        expect(plan.contentPath, isNull);
      }
      // 孤立字幕/正文则确实缺音频。
      expect(
        (classifyDiscoveryFile(
                  DiscoveryMediaKind.audiobook,
                  'x.srt',
                  subtitleLangCode: 'ja',
                )
                as UnsupportedPlan)
            .blocker,
        DiscoveryImportBlocker.audiobookMissingAudio,
      );
      expect(
        (classifyDiscoveryFile(
                  DiscoveryMediaKind.audiobook,
                  'x.epub',
                  subtitleLangCode: 'ja',
                )
                as UnsupportedPlan)
            .blocker,
        DiscoveryImportBlocker.audiobookMissingAudio,
      );
    });
  });

  group('classifyDiscoveryDirectory', () {
    test('小说目录:全部书文件收成 MultiPlan', () {
      final MultiPlan plan =
          classifyDiscoveryDirectory(DiscoveryMediaKind.novel, <String>[
                '/d/a.epub',
                '/d/b.txt',
                '/d/cover.jpg',
                '/d/c.pdf',
              ], subtitleLangCode: 'ja')
              as MultiPlan;
      expect(plan.children, hasLength(3));
    });

    test('小说目录只有一本时不套 MultiPlan', () {
      expect(
        classifyDiscoveryDirectory(DiscoveryMediaKind.novel, <String>[
          '/d/a.epub',
          '/d/cover.jpg',
        ], subtitleLangCode: 'ja'),
        isA<ImportEpubPlan>(),
      );
    });

    test('有声书:EPUB+字幕+音频齐 → 对齐计划;音频排序稳定', () {
      final AlignAudiobookPlan plan =
          classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
                '/d/02.mp3',
                '/d/book.epub',
                '/d/book.srt',
                '/d/01.mp3',
              ], subtitleLangCode: 'ja')
              as AlignAudiobookPlan;
      expect(plan.contentPath, '/d/book.epub');
      expect(plan.subtitlePath, '/d/book.srt');
      expect(plan.audioPaths, <String>['/d/01.mp3', '/d/02.mp3']);
    });

    test('有声书:无 EPUB 退纯文本当正文', () {
      final AlignAudiobookPlan plan =
          classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
                '/d/a.mp3',
                '/d/book.txt',
                '/d/book.lrc',
              ], subtitleLangCode: 'ja')
              as AlignAudiobookPlan;
      expect(plan.contentPath, '/d/book.txt');
    });

    test('有声书三缺一:缺音频挡下,缺字幕转录,缺正文成字幕书', () {
      expect(
        (classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
                  '/d/book.epub',
                  '/d/book.srt',
                ], subtitleLangCode: 'ja')
                as UnsupportedPlan)
            .blocker,
        DiscoveryImportBlocker.audiobookMissingAudio,
      );
      final TranscribeAudiobookPlan transcribe =
          classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
                '/d/book.epub',
                '/d/a.mp3',
              ], subtitleLangCode: 'ja')
              as TranscribeAudiobookPlan;
      expect(transcribe.contentPath, '/d/book.epub');
      expect(transcribe.audioPaths, <String>['/d/a.mp3']);
      final SubtitleAudiobookPlan subtitleBook =
          classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
                '/d/book.srt',
                '/d/a.mp3',
              ], subtitleLangCode: 'ja')
              as SubtitleAudiobookPlan;
      expect(subtitleBook.subtitlePath, '/d/book.srt');
      expect(subtitleBook.audioPaths, <String>['/d/a.mp3']);
    });

    test('有声书音频按自然序:Part 2 在 Part 10 前(含全角数字)', () {
      final TranscribeAudiobookPlan plan =
          classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
                '/d/Part 10.mp3',
                '/d/Part 2.mp3',
                '/d/Part １.mp3',
              ], subtitleLangCode: 'ja')
              as TranscribeAudiobookPlan;
      expect(plan.audioPaths, <String>[
        '/d/Part １.mp3',
        '/d/Part 2.mp3',
        '/d/Part 10.mp3',
      ]);
    });

    test('分碟种子按目录先后排,各碟不按文件名交错', () {
      final TranscribeAudiobookPlan plan =
          classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
                '/d/CD2/01.mp3',
                '/d/CD1/02.mp3',
                '/d/CD10/01.mp3',
                '/d/CD1/01.mp3',
                '/d/CD2/02.mp3',
              ], subtitleLangCode: 'ja')
              as TranscribeAudiobookPlan;
      expect(plan.audioPaths, <String>[
        '/d/CD1/01.mp3',
        '/d/CD1/02.mp3',
        '/d/CD2/01.mp3',
        '/d/CD2/02.mp3',
        '/d/CD10/01.mp3',
      ]);
    });

    test('游戏:无 exe → gameNoExecutable', () {
      expect(
        (classifyDiscoveryDirectory(DiscoveryMediaKind.game, <String>[
                  '/d/readme.txt',
                ], subtitleLangCode: 'ja')
                as UnsupportedPlan)
            .blocker,
        DiscoveryImportBlocker.gameNoExecutable,
      );
    });
  });

  group('pickGalgameMainExe', () {
    test('剔除安装器/运行库,层级浅者优先,同层取最大', () {
      final String? picked = pickGalgameMainExe(
        <String>[
          '/g/unins000.exe',
          '/g/tools/config.exe',
          '/g/game.exe',
          '/g/launcher.exe',
          '/g/sub/deep.exe',
        ],
        fileSizes: <String, int>{'/g/game.exe': 100, '/g/launcher.exe': 5000},
      );
      expect(picked, '/g/launcher.exe', reason: '同层按体积;deep.exe 层级更深被排除');
    });

    test('全是辅助名时退回全量再挑(配置器命名的本体不漏)', () {
      expect(pickGalgameMainExe(<String>['/g/setup.exe']), '/g/setup.exe');
    });

    test('无 exe 返回 null', () {
      expect(pickGalgameMainExe(<String>['/g/a.txt']), isNull);
    });
  });

  group('漫画图包', () {
    test('cbz/cbr/cb7 在漫画域走整包导入', () {
      for (final String path in <String>['v1.cbz', 'v2.CBR', 'v3.cb7']) {
        expect(
          classifyDiscoveryFile(
            DiscoveryMediaKind.manga,
            path,
            subtitleLangCode: 'ja',
          ),
          isA<ImportMangaArchivePlan>(),
          reason: '$path 应整包交给 MangaArchiveImporter',
        );
      }
    });

    test('.rar/.zip 在漫画域不许被通用解压器截胡（否则包内 .mokuro OCR 层被静默丢弃）', () {
      // 这是本次改动的核心不变式：两个扩展名同时落在
      // kDiscoveryArchiveExtensions 与 kDiscoveryMangaArchiveExtensions 里，
      // 判定顺序反了就会解成散图、丢掉 OCR 层，而且不报任何错。
      for (final String path in <String>['vol.rar', 'vol.zip']) {
        expect(
          classifyDiscoveryFile(
            DiscoveryMediaKind.manga,
            path,
            subtitleLangCode: 'ja',
          ),
          isA<ImportMangaArchivePlan>(),
          reason: '$path 在漫画域必须先于通用解压判定命中',
        );
        // 其它域维持原行为：仍走通用解压。
        expect(
          classifyDiscoveryFile(
            DiscoveryMediaKind.novel,
            path,
            subtitleLangCode: 'ja',
          ),
          isA<ExtractArchivePlan>(),
          reason: '$path 在小说域行为不得改变',
        );
        expect(
          classifyDiscoveryFile(
            DiscoveryMediaKind.game,
            path,
            subtitleLangCode: 'ja',
          ),
          isA<ExtractArchivePlan>(),
        );
      }
    });

    test('漫画域不认 pdf/epub——它们恒归小说域，免得同一文件按页签进不同的库', () {
      for (final String path in <String>['book.pdf', 'book.epub']) {
        expect(
          classifyDiscoveryFile(
            DiscoveryMediaKind.manga,
            path,
            subtitleLangCode: 'ja',
          ),
          isA<UnsupportedPlan>(),
        );
      }
    });

    test('单张图片不成卷', () {
      expect(
        classifyDiscoveryFile(
          DiscoveryMediaKind.manga,
          'page01.jpg',
          subtitleLangCode: 'ja',
        ),
        isA<UnsupportedPlan>(),
      );
    });

    test('目录树里的多个图包各成一卷', () {
      final DiscoveryImportPlan plan = classifyDiscoveryDirectory(
        DiscoveryMediaKind.manga,
        <String>['/m/v1.cbz', '/m/v2.cbz', '/m/cover.jpg'],
        subtitleLangCode: 'ja',
      );
      expect(plan, isA<MultiPlan>());
      expect((plan as MultiPlan).children, hasLength(2));
      expect(
        plan.children.every(
          (DiscoveryImportPlan c) => c is ImportMangaArchivePlan,
        ),
        isTrue,
      );
    });

    test('目录树只有一个图包时不套 MultiPlan', () {
      expect(
        classifyDiscoveryDirectory(DiscoveryMediaKind.manga, <String>[
          '/m/only.cbz',
          '/m/readme.txt',
        ], subtitleLangCode: 'ja'),
        isA<ImportMangaArchivePlan>(),
      );
    });

    test('目录树里没有图包仍是 unsupported', () {
      expect(
        classifyDiscoveryDirectory(DiscoveryMediaKind.manga, <String>[
          '/m/a.txt',
          '/m/b.jpg',
        ], subtitleLangCode: 'ja'),
        isA<UnsupportedPlan>(),
      );
    });
  });

  // 顺序依赖守卫：文件系统枚举顺序不是稳定输入（NTFS 按名字、ext4 按目录哈希），
  // 分类层不得把这份偶然顺序带进用户可见的导入次序 —— CI 上曾据此偶发红。
  group('分类结果不依赖输入清单顺序', () {
    List<String> plannedPaths(List<String> input) {
      final MultiPlan plan =
          classifyDiscoveryDirectory(
                DiscoveryMediaKind.novel,
                input,
                subtitleLangCode: 'ja',
              )
              as MultiPlan;
      return <String>[
        for (final DiscoveryImportPlan child in plan.children)
          switch (child) {
            ImportEpubPlan(:final String filePath) => filePath,
            ConvertTextPlan(:final String filePath) => filePath,
            ImportPdfPlan(:final String filePath) => filePath,
            _ => throw StateError('unexpected child: $child'),
          },
      ];
    }

    test('小说包:任意输入排列都导出同一顺序(路径字典序)', () {
      const List<String> expected = <String>[
        '/d/vol1/a.epub',
        '/d/vol1/b.txt',
        '/d/vol2/c.pdf',
      ];
      const List<String> files = <String>[
        '/d/vol1/a.epub',
        '/d/vol1/b.txt',
        '/d/vol2/c.pdf',
        '/d/cover.jpg',
      ];
      final List<List<String>> permutations = <List<String>>[
        files,
        files.reversed.toList(),
        <String>[
          '/d/vol1/b.txt',
          '/d/cover.jpg',
          '/d/vol2/c.pdf',
          '/d/vol1/a.epub',
        ],
        <String>[
          '/d/vol2/c.pdf',
          '/d/vol1/b.txt',
          '/d/cover.jpg',
          '/d/vol1/a.epub',
        ],
      ];
      for (final List<String> input in permutations) {
        expect(plannedPaths(input), expected, reason: input.join(','));
      }
    });

    test('有声书:多份正文恒取字典序最小;字幕按唯一规则挑,都与输入顺序无关', () {
      // 两份互不相干的字幕（主干不同、都对不上音频）：挑哪份都是瞎猜，当作没有
      // 字幕交转录——此前恒取字典序最小那份去当整本书的时间轴。
      const List<String> unrelated = <String>[
        '/d/z-later.epub',
        '/d/a-first.epub',
        '/d/z-later.srt',
        '/d/a-first.srt',
        '/d/02.mp3',
        '/d/01.mp3',
      ];
      // 同一主干的几种格式：按格式优先级挑 srt。
      const List<String> sameStem = <String>[
        '/d/book.epub',
        '/d/book.vtt',
        '/d/book.srt',
        '/d/01.mp3',
      ];
      for (final bool reversed in <bool>[false, true]) {
        List<String> order(List<String> l) =>
            reversed ? l.reversed.toList() : l;
        final TranscribeAudiobookPlan transcribe =
            classifyDiscoveryDirectory(
                  DiscoveryMediaKind.audiobook,
                  order(unrelated),
                  subtitleLangCode: 'ja',
                )
                as TranscribeAudiobookPlan;
        expect(transcribe.contentPath, '/d/a-first.epub');
        expect(transcribe.audioPaths, <String>['/d/01.mp3', '/d/02.mp3']);
        final AlignAudiobookPlan plan =
            classifyDiscoveryDirectory(
                  DiscoveryMediaKind.audiobook,
                  order(sameStem),
                  subtitleLangCode: 'ja',
                )
                as AlignAudiobookPlan;
        expect(plan.subtitlePath, '/d/book.srt');
      }
    });

    test('有声书:几份字幕时挑学习语言的;别的语言 / 每个音轨各一份不乱挑', () {
      String? subtitleOf(DiscoveryImportPlan plan) => switch (plan) {
        AlignAudiobookPlan(:final String subtitlePath) => subtitlePath,
        SubtitleAudiobookPlan(:final String subtitlePath) => subtitlePath,
        _ => null,
      };
      DiscoveryImportPlan classify(List<String> files) =>
          classifyDiscoveryDirectory(
            DiscoveryMediaKind.audiobook,
            files,
            subtitleLangCode: 'ja',
          );

      // 字典序里 en 排在 ja 前面：旧实现挂上英文。
      expect(
        subtitleOf(
          classify(<String>['/d/book.en.srt', '/d/book.ja.srt', '/d/book.mp3']),
        ),
        '/d/book.ja.srt',
      );
      expect(
        subtitleOf(classify(<String>['/d/book.jpn.vtt', '/d/book.mp3'])),
        '/d/book.jpn.vtt',
      );
      // 跟音频同名的优先于不相干的。
      expect(
        subtitleOf(
          classify(<String>['/d/aaa.srt', '/d/book.srt', '/d/book.mp3']),
        ),
        '/d/book.srt',
      );
      // 只有别的语言的字幕：不拿它当日语书的正文。
      expect(
        classify(<String>['/d/book.en.srt', '/d/book.mp3']),
        isA<TranscribeAudiobookPlan>(),
      );
      // 每个音轨各一份字幕：拿 part1 当整本书的时间轴是错的，交给转录。
      expect(
        classify(<String>[
          '/d/part1.mp3',
          '/d/part2.mp3',
          '/d/part1.srt',
          '/d/part2.srt',
        ]),
        isA<TranscribeAudiobookPlan>(),
      );
      // 多音轨只配了其中一条的分轨字幕（缺另一份）：同样不能当整本书的时间轴。
      expect(
        classify(<String>['/d/part1.mp3', '/d/part2.mp3', '/d/part1.srt']),
        isA<TranscribeAudiobookPlan>(),
      );
      // 多音轨 + 一份整本书字幕（对不上音轨名）：下载包没有用户可问，照用。
      expect(
        subtitleOf(
          classify(<String>['/d/01.mp3', '/d/02.mp3', '/d/Whole Book.srt']),
        ),
        '/d/Whole Book.srt',
      );
    });

    test('游戏:同层同体积平局按路径定二,与输入顺序无关', () {
      const Map<String, int> sizes = <String, int>{
        '/g/alpha.exe': 4096,
        '/g/beta.exe': 4096,
      };
      for (final List<String> input in <List<String>>[
        <String>['/g/beta.exe', '/g/alpha.exe'],
        <String>['/g/alpha.exe', '/g/beta.exe'],
      ]) {
        expect(
          pickGalgameMainExe(input, fileSizes: sizes),
          '/g/alpha.exe',
          reason: input.join(','),
        );
        expect(
          classifyDiscoveryDirectory(
            DiscoveryMediaKind.game,
            input,
            fileSizes: sizes,
            subtitleLangCode: 'ja',
          ),
          isA<RegisterGameExesPlan>().having(
            (RegisterGameExesPlan p) => p.exePaths,
            'exePaths',
            <String>['/g/alpha.exe'],
          ),
        );
      }
    });

    test('漫画:多卷图包按路径字典序成卷,与输入顺序无关', () {
      const List<String> expected = <String>[
        '/m/vol01.cbz',
        '/m/vol02.cbz',
        '/m/vol10.cbz',
      ];
      const List<String> files = <String>[
        '/m/vol01.cbz',
        '/m/vol02.cbz',
        '/m/vol10.cbz',
        '/m/cover.jpg',
      ];
      for (final List<String> input in <List<String>>[
        files,
        files.reversed.toList(),
        <String>[
          '/m/vol10.cbz',
          '/m/cover.jpg',
          '/m/vol01.cbz',
          '/m/vol02.cbz',
        ],
      ]) {
        final MultiPlan plan =
            classifyDiscoveryDirectory(
                  DiscoveryMediaKind.manga,
                  input,
                  subtitleLangCode: 'ja',
                )
                as MultiPlan;
        expect(
          <String>[
            for (final DiscoveryImportPlan child in plan.children)
              (child as ImportMangaArchivePlan).archivePath,
          ],
          expected,
          reason: input.join(','),
        );
      }
    });
  });

  group('sanitizeArchiveEntryPath', () {
    test('拒绝 zip-slip 与绝对路径', () {
      expect(sanitizeArchiveEntryPath('../evil.txt'), isNull);
      expect(sanitizeArchiveEntryPath('a/../../evil.txt'), isNull);
      expect(sanitizeArchiveEntryPath('/abs/path.txt'), isNull);
      expect(sanitizeArchiveEntryPath(r'C:\abs\path.txt'), isNull);
    });

    test('正常条目归一分隔符', () {
      expect(sanitizeArchiveEntryPath('a/b/c.txt'), 'a${_sep}b${_sep}c.txt');
      expect(sanitizeArchiveEntryPath(r'a\b.txt'), 'a${_sep}b.txt');
      expect(sanitizeArchiveEntryPath('./a/./b.txt'), 'a${_sep}b.txt');
    });
  });
}

final String _sep = Platform.pathSeparator;
