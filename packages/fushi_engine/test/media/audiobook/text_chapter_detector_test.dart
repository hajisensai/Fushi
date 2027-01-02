import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:test/test.dart';

/// 一章的正文：[paragraphs] 行、每行约 30 字。
List<String> _body([int paragraphs = 12]) => <String>[
  for (int i = 0; i < paragraphs; i++) '　　林秋石抬头看了眼阴沉沉的天空，心里想着接下来该往哪里走才好。',
];

/// 每个标题后面跟一章正文。
List<String> _book(List<String> headings, {List<String>? preamble}) => <String>[
  ...?preamble,
  for (final String h in headings) ...<String>['', h, ..._body()],
];

List<String> _titles(List<String> lines) => <String>[
  for (final TextHeading h in detectTextHeadings(lines))
    '${h.level == TextHeadingLevel.volume ? 'V:' : ''}${h.title}',
];

void main() {
  group('带计数词的标题', () {
    const Map<String, List<String>> forms = <String, List<String>>{
      '阿拉伯数字': <String>['第1章 初入门内', '第2章 铁门和钥匙', '第147章 番外（八）谭枣枣'],
      '中文数字': <String>['第一章 初遇', '第一百二十章 重逢', '第一千零一章'],
      '全角数字 / 字间空格': <String>['第１章　雨', '第 2 章 雪'],
      '章名紧跟计数词': <String>['第一章风起', '第二章云涌'],
      '回目': <String>['第一回 甄士隐梦幻识通灵，贾雨村风尘怀闺秀', '第二回 贾夫人仙逝扬州城'],
      '节': <String>['第一节 起', '第二节 承'],
      '话 / 話': <String>['第1话 出发', '第2話 到達'],
      '装饰': <String>['☆、第一章', '【第二章】', '正文 第三章 归来'],
      '书名号式': <String>['第一章 我们回家吧！', '第二章 你是谁？'],
      '英文': <String>['Chapter 1', 'CHAPTER 2: The Door', 'Chapter Three'],
    };
    forms.forEach((String name, List<String> headings) {
      test(name, () => expect(_titles(_book(headings)), headings));
    });

    test('楔子、番外、后记与编号章一起识别', () {
      const List<String> headings = <String>[
        '楔子',
        '第一章 起',
        '第二章 落',
        '番外一 雪夜',
        '番外（二）狗男男',
        '后记',
        '完本感言',
      ];
      expect(_titles(_book(headings)), headings);
    });

    test('日文小说', () {
      const List<String> headings = <String>[
        'プロローグ',
        '第一話　出会い',
        '第二話　別れ',
        'エピローグ',
        'あとがき',
      ];
      expect(_titles(_book(headings)), headings);
    });

    test('卷与章分两级', () {
      expect(
        _titles(_book(<String>['第一卷 风云', '第一章 起', '第二章 承', '卷二 雷雨', '第一章 转'])),
        <String>['V:第一卷 风云', '第一章 起', '第二章 承', 'V:卷二 雷雨', '第一章 转'],
      );
    });

    test('卷名和章名写在同一行时整行是一章', () {
      const List<String> headings = <String>['第一卷 风云 第一章 起', '第一卷 风云 第二章 承'];
      expect(_titles(_book(headings)), headings);
    });

    test('章下面的小节不另起章', () {
      expect(
        _titles(_book(<String>['第一章 起', '第1节', '第2节', '第3节', '第二章 承', '第1节'])),
        <String>['第一章 起', '第二章 承'],
      );
    });
  });

  group('不把正文当标题', () {
    test('长得像标题的正文行', () {
      const List<String> prose = <String>[
        '第一部分的内容已经结束了',
        '第三节课快要下课了',
        '第一回合他就输了',
        '第二话说得没错',
        '第一章他写得很好。',
        '第一章写完之后，',
        '“第三章？”',
        '前言不搭后语',
        '番茄炒蛋',
        '尾声渐渐远去',
      ];
      expect(_titles(_book(<String>['第1章 起', ...prose, '第2章 承'])), <String>[
        '第1章 起',
        '第2章 承',
      ]);
    });

    group('「第N部 / 集 / 篇」后面直接接字的正文行不是卷', () {
      const List<String> chapters = <String>['第1章 起', '第2章 承', '第3章 转'];

      List<String> withProse(List<String> prose) => <String>[
        ..._book(<String>[chapters[0]]),
        ...prose,
        ..._body(),
        ..._book(chapters.sublist(1)),
      ];

      for (final String line in <String>[
        '第一部手机是他送的',
        '第二部手机响了',
        '第三集他就死了',
        '第三集，他就死了',
        '下集，他就死了',
        '第一集里他还是个孩子',
        '第一篇写得很好',
        '第二篇他没有看完',
        '第一卷胶片用完了',
        '第五编的学生都到了',
      ]) {
        test(line, () => expect(_titles(withProse(<String>[line])), chapters));
      }

      test('几处一起出现，或在同一章里接着数', () {
        expect(
          _titles(withProse(<String>['第二部手机响了', '第三集他就死了', '第一篇写得很好'])),
          chapters,
        );
        expect(
          _titles(withProse(<String>['第一部手机响了', '他没有接', '第二部手机也响了'])),
          chapters,
        );
      });

      test('不拿来凑够「两处标题」', () {
        expect(_titles(_book(<String>['第一章 起', '第一部手机响了'])), isEmpty);
        expect(_titles(_book(<String>['第二部手机响了', '第三集他就死了'])), isEmpty);
      });

      test('分卷书里照样不认，真卷名不受影响', () {
        const List<String> headings = <String>[
          '第一卷 风云',
          '第一章 起',
          '第二章 承',
          '第二卷 雷雨',
          '第三章 转',
        ];
        final List<String> lines = <String>[
          ..._book(headings.sublist(0, 2)),
          '第二卷书他没有看完',
          '第五卷胶片用完了',
          '第一部手机响了',
          '第一卷胶片也没了',
          ..._body(),
          ..._book(headings.sublist(2)),
          '第一卷胶片也没了',
        ];
        expect(_titles(lines), <String>[
          'V:第一卷 风云',
          '第一章 起',
          '第二章 承',
          'V:第二卷 雷雨',
          '第三章 转',
        ]);
      });

      test('连号跨章出现也不当成卷', () {
        expect(
          _titles(<String>[
            ..._book(<String>[chapters[0]]),
            '第一部手机是他送的',
            '第一卷胶片用完了',
            '第一集，他刚出场',
            '第一篇写得很好',
            '　　第一部电影票房大卖',
            '第一部、第二部他都买了',
            ..._body(),
            ..._book(<String>[chapters[1]]),
            '第二部手机响了',
            '第二卷胶片也快没了',
            '第二集，他就死了',
            '第二篇他没有看完',
            '　　第二部电影口碑崩盘',
            '第二部什么时候出？',
            ..._body(),
            ..._book(<String>[chapters[2]]),
            '第三部手机也丢了',
            ..._body(),
          ]),
          chapters,
        );

        // 双倍行距无缩进、书前文案与第一章里各有一句连号正文也不认。
        expect(
          _titles(<String>[
            '这是一段回忆。',
            '',
            '第一部手机是他送的',
            '',
            '第一章 起',
            '',
            '窗外下着雨。',
            '',
            '第二部手机响了',
            '',
            '第二章 承',
            '',
            '雨停了。',
          ]),
          <String>['第一章 起', '第二章 承'],
        );

        // 无章短篇里出现连号正文不凭空分卷。
        expect(
          _titles(<String>[
            ..._body(),
            '第一部手机是他送的',
            ..._body(),
            '第二部手机响了',
            ..._body(),
          ]),
          isEmpty,
        );
      });

      test('分卷书里跨卷重号或末卷后续号的粘连正文不当成卷', () {
        final List<String> lines = <String>[
          ..._book(<String>['第一卷 风云', '第一章 起']),
          '第一部手机是他送的',
          ..._body(),
          ..._book(<String>['第二卷 雷雨', '第二章 承']),
          '第一部手机又响了',
          '第三卷书他没有看完',
          ..._body(),
          ..._book(<String>['第三章 转']),
          '第三卷胶片用完了',
          ..._body(),
        ];
        expect(_titles(lines), <String>[
          'V:第一卷 风云',
          '第一章 起',
          'V:第二卷 雷雨',
          '第二章 承',
          '第三章 转',
        ]);
      });

      test('日文正文与对白里连号的「第一部…」「第一巻…」不当成卷', () {
        final List<String> lines = <String>[
          ..._book(<String>['第一話　春']),
          '第一巻を読み終えた',
          '「第一部の感想を聞かせて」',
          ..._body(),
          ..._book(<String>['第二話　夏']),
          '第二巻を手に取った',
          '「第二部の続きが気になる」',
          ..._body(),
          ..._book(<String>['第三話　秋']),
        ];
        expect(_titles(lines), <String>['第一話　春', '第二話　夏', '第三話　秋']);
      });

      test('英文正文里句首或折行的 Part / Book / Volume / Chapter 不当成标题', () {
        final List<String> lines = <String>[
          ..._book(<String>['CHAPTER I.']),
          'Part 1 was the hardest of all.',
          'Book 1 of the series lay untouched.',
          'part one of the letter lay torn on the floor',
          'chapter 1 of the treaty had expired',
          'Prologue was recited at dusk.',
          ..._body(),
          ..._book(<String>['CHAPTER II.']),
          'Part 2 had been lost in the snow.',
          'Book 2 of the series was missing.',
          'volume 2 was never printed in Moscow',
          'Part 1 I enjoyed more than expected.',
          'Part 2 I skipped altogether.',
          ..._body(),
        ];
        expect(_titles(lines), <String>['CHAPTER I.', 'CHAPTER II.']);

        expect(
          _titles(
            _book(<String>[
              'Part 1 The Beginning',
              'Chapter 1',
              'Part 2 The Return',
              'Chapter 2',
            ]),
          ),
          <String>[
            'V:Part 1 The Beginning',
            'Chapter 1',
            'V:Part 2 The Return',
            'Chapter 2',
          ],
        );
      });

      test('正文里紧跟上一章编号的粘连句子不当成章', () {
        final List<String> lines = <String>[
          ..._book(<String>['第一章 起']),
          '第二章写得真不错',
          ..._body(),
          ..._book(<String>['第二章 承', '第三章 转']),
        ];
        expect(_titles(lines), <String>['第一章 起', '第二章 承', '第三章 转']);
      });
    });

    group('真标题与正文连号对照', () {
      // 真标题里一样有虚词、标点和短句，单看句法与正文分不开。
      const List<String> names = <String>[
        '我欲封天',
        '我为王',
        '竟陵风云',
        '被遗忘的城',
        '也曾年少',
        '是非之地',
        '不是冤家不聚头',
        '原来是你',
        '天亮了',
        '终于回家了',
        '风起，云涌',
        '决战！',
        '他来了',
        '你怎么来了？',
        '没有人知道的事',
        '那些年我们一起追过的女孩子们后来都怎么样了',
      ];
      const List<String> prose = <String>[
        '手机响了',
        '书他没有看完',
        '胶片放在桌上',
        '车停在门口',
        '，他就死了',
        '写得真不错',
        '的内容她记得很清楚',
        '他翻了很久',
      ];

      /// 三种常见排版：标题前空一行、全文不空行不缩进、全文隔行空行。
      final Map<String, List<String> Function(List<String>)> layouts =
          <String, List<String> Function(List<String>)>{
            '标题前空行': (List<String> lines) => lines,
            '不空行不缩进': (List<String> lines) => <String>[
              for (final String l in lines)
                if (l.trim().isNotEmpty) l.trim(),
            ],
            '每行隔一个空行': (List<String> lines) => <String>[
              for (final String l in lines)
                if (l.trim().isNotEmpty) ...<String>[l.trim(), ''],
            ],
          };

      layouts.forEach((String layout, List<String> Function(List<String>) as) {
        for (final String name in names) {
          test('$layout：「第二卷$name」是卷，后面的卷也不丢', () {
            expect(
              _titles(
                as(
                  _book(<String>[
                    '第一卷少年行',
                    '第一章 起',
                    '第二卷$name',
                    '第二章 承',
                    '第三卷天下',
                    '第三章 转',
                  ]),
                ),
              ),
              <String>[
                'V:第一卷少年行',
                '第一章 起',
                'V:第二卷$name',
                '第二章 承',
                'V:第三卷天下',
                '第三章 转',
              ],
            );
          });

          test('$layout：漏了空格的「第三章$name」是章，后面漏空格的也不丢', () {
            final List<String> headings = <String>[
              '第一章 起',
              '第二章 承',
              '第三章$name',
              '第四章$name',
              '第五章 转',
              '第六章 合',
              '第七章$name',
            ];
            expect(_titles(as(_book(headings))), headings);
          });
        }

        for (final String rest in prose) {
          test('$layout：章中间连号的「第N部$rest」不是卷', () {
            final List<String> lines = <String>[];
            for (int i = 0; i < 3; i++) {
              final String n = '一二三'[i];
              lines
                ..addAll(_book(<String>['第$n章 甲']))
                ..add('第$n部$rest')
                ..addAll(_body());
            }
            expect(_titles(as(lines)), <String>['第一章 甲', '第二章 甲', '第三章 甲']);
          });

          test('$layout：后文另有章名的「第三章$rest」不是章', () {
            const List<String> headings = <String>['第一章 起', '第二章 承', '第三章 转'];
            expect(
              _titles(
                as(<String>[
                  ..._book(headings.sublist(0, 2)),
                  '第三章$rest',
                  ..._body(),
                  '第一章$rest',
                  ..._body(),
                  ..._book(headings.sublist(2)),
                ]),
              ),
              headings,
            );
          });
        }
      });

      test('中间一卷先有卷首语、又像一句话，由前后的卷佐证', () {
        const List<String> headings = <String>[
          '第一卷少年行',
          '第一章 起',
          '第二卷我为王',
          '第二章 承',
          '第三卷天下',
          '第三章 转',
        ];
        final List<String> lines = <String>[
          '第一卷少年行',
          for (final String h in headings.skip(1)) ...<String>[
            '',
            h,
            ..._body(h.contains('章') ? 12 : 2),
          ],
        ];
        expect(_titles(lines), <String>[
          for (final String h in headings) h.contains('章') ? h : 'V:$h',
        ]);
      });

      test('卷名个个像一句话，排版单独成行时照认', () {
        const List<String> headings = <String>[
          '第一卷他来了',
          '第一章 起',
          '第二卷天亮了',
          '第二章 承',
        ];
        expect(_titles(_book(headings)), <String>[
          for (final String h in headings) h.contains('章') ? h : 'V:$h',
        ]);
      });

      test('标题隔一行才是正文时，正文第一段不算单独成行', () {
        final List<String> lines = <String>[
          for (final String h in <String>[
            '第一卷 风云',
            '第一章 起',
            '第二章 承',
          ]) ...<String>[
            '',
            h,
            '',
            if (h.startsWith('第二章')) '第二卷胶片用完了',
            ..._body(),
          ],
        ];
        expect(_titles(lines), <String>['V:第一卷 风云', '第一章 起', '第二章 承']);
      });

      test('编号正好补上前后两个隔开了的卷', () {
        const List<String> headings = <String>[
          '第一卷 少年行',
          '第一章 起',
          '第二卷我为王',
          '第二章 承',
          '第三卷 天下',
          '第三章 转',
        ];
        expect(_titles(_book(headings)), <String>[
          for (final String h in headings) h.contains('章') ? h : 'V:$h',
        ]);
      });

      test('排版单独成行的一处优先于正文里同编号的一句', () {
        final List<String> lines = <String>[
          ..._book(<String>['第一章 起', '第二章 承']),
          '第三章写得真不错',
          ..._body(),
          ..._book(<String>['第三章他来了', '第四章 转']),
        ];
        final List<TextHeading> found = detectTextHeadings(lines);
        expect(found.map((TextHeading h) => h.title), <String>[
          '第一章 起',
          '第二章 承',
          '第三章他来了',
          '第四章 转',
        ]);
      });

      test('换了卷也接着编号时，正文里提前提到的下一章不是章', () {
        final List<String> lines = <String>[
          ..._book(<String>['第一卷 风云', '第一章 起']),
          '第二章写得真不错',
          ..._body(),
          ..._book(<String>['第二卷 雷雨', '第二章 承', '第三章 转']),
        ];
        expect(_titles(lines), <String>[
          'V:第一卷 风云',
          '第一章 起',
          'V:第二卷 雷雨',
          '第二章 承',
          '第三章 转',
        ]);
      });

      test('章名都不分隔的书，编号对不上的句子不是章', () {
        final List<String> lines = <String>[
          ..._book(<String>['第一章他来了', '第二章你是谁', '第三章决战！']),
          '第一章写得真不错',
          ..._body(),
          ..._book(<String>['第四章天亮了']),
        ];
        expect(_titles(lines), <String>[
          '第一章他来了',
          '第二章你是谁',
          '第三章决战！',
          '第四章天亮了',
        ]);
      });
    });

    group('英文标题与正文对照', () {
      const Map<String, List<String>> forms = <String, List<String>>{
        '小写关键词': <String>[
          'chapter 1 The Beginning',
          'chapter 2 The Road',
          'chapter 3 The End',
        ],
        '小写数词': <String>[
          'chapter one the beginning',
          'chapter two the long road',
          'chapter three what is love?',
        ],
        '混着写': <String>[
          'Chapter 1 The Door',
          'Chapter 2 What is love?',
          'Chapter 3 the long road',
          'Chapter 4 The man who was Thursday',
          'Chapter 5 The End',
          'Chapter 6 The Return',
          'Chapter 7 The Sea',
        ],
      };
      forms.forEach((String name, List<String> headings) {
        test(name, () => expect(_titles(_book(headings)), headings));
      });

      test('小写的卷名紧跟着章名时照认', () {
        const List<String> headings = <String>[
          'part one the beginning',
          'Chapter 1',
          'part two what was lost',
          'Chapter 2',
        ];
        expect(_titles(_book(headings)), <String>[
          for (final String h in headings) h.startsWith('C') ? h : 'V:$h',
        ]);
      });

      test('序章在第一章之前、尾声在最后一章之后才算', () {
        const List<String> headings = <String>[
          'Prologue the storm',
          'Chapter 1 The Door',
          'Chapter 2 The Road',
          'Epilogue what was left',
        ];
        final List<String> lines = <String>[
          ..._book(headings.sublist(0, 2)),
          'Prologue was recited at dusk',
          'Epilogue is what she called it',
          ..._body(),
          ..._book(headings.sublist(2)),
        ];
        expect(_titles(lines), headings);
      });

      test('正文里提到的章号不是章', () {
        final List<String> lines = <String>[
          ..._book(<String>['chapter 1 the beginning', 'chapter 2 the road']),
          'chapter 1 of the treaty had expired',
          ..._body(),
          ..._book(<String>['chapter 3 the end']),
        ];
        expect(_titles(lines), <String>[
          'chapter 1 the beginning',
          'chapter 2 the road',
          'chapter 3 the end',
        ]);
      });
    });

    test('含常见字、统一缩进、日文粘连或紧跟章标题的真卷名照认', () {
      expect(
        _titles(
          _book(<String>[
            '第一卷初入江湖',
            '第一章 起',
            '第二卷异世界的召唤',
            '第二章 承',
            '第三卷不死鸟之歌',
            '第三章 转',
            '第四卷帝都风云',
            '第四章 合',
            '第五卷他乡遇故知',
            '第五章 终',
          ]),
        ),
        <String>[
          'V:第一卷初入江湖',
          '第一章 起',
          'V:第二卷异世界的召唤',
          '第二章 承',
          'V:第三卷不死鸟之歌',
          '第三章 转',
          'V:第四卷帝都风云',
          '第四章 合',
          'V:第五卷他乡遇故知',
          '第五章 终',
        ],
      );

      expect(
        _titles(_book(<String>['第一部旅立ち', '第一話　朝', '第二部再会', '第二話　夜'])),
        <String>['V:第一部旅立ち', '第一話　朝', 'V:第二部再会', '第二話　夜'],
      );

      expect(
        _titles(_book(<String>['第一卷、一念永恒', '第一章 起', '第二卷、三生三世', '第二章 承'])),
        <String>['V:第一卷、一念永恒', '第一章 起', 'V:第二卷、三生三世', '第二章 承'],
      );

      expect(
        _titles(_book(<String>['　　第一卷风云', '　　第一章 起', '　　第二卷雷雨', '　　第二章 承'])),
        <String>['V:第一卷风云', '第一章 起', 'V:第二卷雷雨', '第二章 承'],
      );

      expect(
        _titles(<String>[
          '',
          '第一卷风云',
          '第一章 起',
          ..._body(),
          '第二卷雷雨',
          '第二章 承',
          ..._body(),
        ]),
        <String>['V:第一卷风云', '第一章 起', 'V:第二卷雷雨', '第二章 承'],
      );
    });

    test('卷名紧跟计数词、编号接得上时照认', () {
      expect(
        _titles(_book(<String>['第一卷风云', '第一章 起', '第二卷雷雨', '第二章 承'])),
        <String>['V:第一卷风云', '第一章 起', 'V:第二卷雷雨', '第二章 承'],
      );
      expect(
        _titles(_book(<String>['第一卷 风云', '第一章 起', '第二卷雷雨', '第二章 承'])),
        <String>['V:第一卷 风云', '第一章 起', 'V:第二卷雷雨', '第二章 承'],
      );
      expect(_titles(_book(<String>['第一部风云', '第二部雷雨'])), <String>[
        'V:第一部风云',
        'V:第二部雷雨',
      ]);
    });

    test('部下面的卷重新从一编号', () {
      const List<String> headings = <String>[
        '第一部 天',
        '第一卷风',
        '第一章 甲',
        '第二卷云',
        '第二章 乙',
        '第二部 地',
        '第一卷雷',
        '第三章 丙',
      ];
      final List<String> lines = <String>[
        // 部与卷的标题紧挨着、编号相同，也是两个标题。
        '第一部 天',
        ..._book(headings.sublist(1)),
      ];
      expect(_titles(lines), <String>[
        for (final String h in headings) h.contains('章') ? h : 'V:$h',
      ]);
    });

    test('括号里的卷名算隔开了', () {
      expect(_titles(_book(<String>['【第一卷】风云', '第一章 起', '第二章 承'])), <String>[
        'V:【第一卷】风云',
        '第一章 起',
        '第二章 承',
      ]);
    });

    test('自带目录页的书，紧跟计数词的卷名照认', () {
      const List<String> headings = <String>[
        '第一卷风云',
        '第一章 起',
        '第二卷雷雨',
        '第二章 承',
      ];
      final List<String> lines = _book(
        headings,
        preamble: <String>['目录', ...headings],
      );
      final List<TextHeading> found = detectTextHeadings(lines);
      expect(found.map((TextHeading h) => h.title), headings);
      expect(found.first.line, greaterThan(headings.length));
    });

    test('一行很长的正文', () {
      expect(
        _titles(_book(<String>['第一章${'很长' * 30}', '第二章${'很长' * 30}'])),
        isEmpty,
      );
    });

    test('书前自带的目录页留作正文', () {
      const List<String> headings = <String>[
        '第一章 起',
        '第二章 承',
        '第三章 转',
        '第四章 合',
      ];
      final List<String> lines = _book(
        headings,
        preamble: <String>['目录', ...headings],
      );
      final List<TextHeading> found = detectTextHeadings(lines);
      expect(found.map((TextHeading h) => h.title), headings);
      expect(found.first.line, greaterThan(headings.length));
    });

    test('目录页的章名写法与正文不同、又很长时也留作正文', () {
      const List<String> names = <String>[
        'Down the Rabbit-Hole',
        'A Caucus-Race and a Long Tale of Mice',
        'The Rabbit Sends in a Little Bill',
      ];
      const List<String> roman = <String>['I', 'II', 'III'];
      final List<String> lines = <String>[
        for (int i = 0; i < 3; i++) ' CHAPTER ${roman[i]}.   ${names[i]}',
        '',
        for (int i = 0; i < 3; i++) ...<String>[
          'CHAPTER ${roman[i]}.',
          names[i],
          '',
          ..._body(),
        ],
      ];
      expect(_titles(lines), <String>[
        for (int i = 0; i < 3; i++) 'CHAPTER ${roman[i]}. ${names[i]}',
      ]);
    });

    test('折行的正文以「第四回中」开头不是章，漏了空格的章照认', () {
      final List<String> lines = <String>[
        ..._book(<String>['第三回 甲', '第四回 乙', '第五回 丙']),
        '第四回中既將薛家母子等事略已表明，此回暫不能寫矣．如',
        ..._book(<String>['第六回丁', '第七回 戊']),
      ];
      expect(_titles(lines), <String>[
        '第三回 甲',
        '第四回 乙',
        '第五回 丙',
        '第六回丁',
        '第七回 戊',
      ]);
    });

    test('正文行以「閒話」开头不是章，单独的「閑話」是', () {
      final List<String> lines = <String>[
        ..._book(<String>['第一話 春']),
        '閒話，吃茶吃水的',
        '閒話．',
        ..._book(<String>['閑話 夏祭り', '第二話 秋']),
      ];
      expect(_titles(lines), <String>['第一話 春', '閑話 夏祭り', '第二話 秋']);
    });

    test('标题连写两遍、中间隔着分隔线只算一章', () {
      final List<String> lines = <String>[
        '第一回 甲',
        '--------',
        '',
        '第一回 甲',
        '--------',
        ..._body(),
        ..._book(<String>['第二回 乙']),
      ];
      expect(_titles(lines), <String>['第一回 甲', '第二回 乙']);
    });

    test('标题连写两遍只算一章', () {
      final List<String> lines = <String>[
        '第一章',
        '第一章 初遇',
        ..._body(),
        '第二章 重逢',
        '第二章 重逢',
        ..._body(),
      ];
      expect(_titles(lines), <String>['第一章 初遇', '第二章 重逢']);
    });

    test('全书只提到一次「第一章」', () {
      expect(_titles(_book(<String>['第一章 起'])), isEmpty);
    });

    test('没有标题的文字', () => expect(_titles(_body(200)), isEmpty));
  });

  group('章名写在编号的下一行', () {
    test('紧挨着、或隔着分隔线时拼进目录', () {
      final List<String> lines = <String>[
        '第一章',
        '初遇',
        '',
        ..._body(),
        '第二章',
        '',
        '--------',
        '',
        '　　重逢',
        '',
        ..._body(),
      ];
      expect(_titles(lines), <String>['第一章 初遇', '第二章 重逢']);
    });

    test('只有个别章这样时，下一行是短的第一段', () {
      final List<String> lines = <String>[
        for (int i = 1; i <= 9; i++) ...<String>['第$i章', ..._body()],
        '第10章',
        '天亮了',
        '',
        ..._body(),
      ];
      expect(_titles(lines).last, '第10章');
    });

    test('编号后隔着空行的短行是正文', () {
      final List<String> lines = <String>[
        for (int i = 1; i <= 3; i++) ...<String>[
          '第$i章',
          '',
          '天亮了',
          '',
          ..._body(),
        ],
      ];
      expect(_titles(lines), <String>['第1章', '第2章', '第3章']);
    });
  });

  group('只有编号 / 符号的标题', () {
    const Map<String, List<String>> forms = <String, List<String>>{
      '数字、标题': <String>['1、初遇', '2、重逢', '3、别离'],
      '数字. 标题': <String>['1. 初遇', '2. 重逢', '3. 别离'],
      '中文数字、标题': <String>['一、初遇', '二、重逢', '三、别离'],
      '纯数字': <String>['1', '2', '3', '4'],
      '纯中文数字': <String>['九', '十', '十一', '十二'],
      '符号': <String>['☆、初遇', '☆、重逢', '☆、别离'],
    };
    forms.forEach((String name, List<String> headings) {
      test(name, () => expect(_titles(_book(headings)), headings));
    });

    test('正文里的短列表不是章', () {
      expect(
        _titles(<String>[
          ..._body(40),
          '1、带好手电',
          '2、不要回头',
          '3、天亮前离开',
          ..._body(40),
        ]),
        isEmpty,
      );
    });

    test('编号不连续的不是章', () {
      expect(_titles(_book(<String>['1998', '7', '35', '12'])), isEmpty);
    });

    test('有带计数词的标题时不看编号', () {
      expect(
        _titles(_book(<String>['第一章 起', '1、甲', '2、乙', '3、丙', '第二章 承'])),
        <String>['第一章 起', '第二章 承'],
      );
    });
  });

  group('用户选的写法', () {
    List<String> titles(List<String> lines, TextChapterRule rule) => <String>[
      for (final TextHeading h in detectTextHeadings(lines, rule: rule))
        h.title,
    ];

    test('明确选了就不再把关', () {
      // 编号不连续、正文很短：自动不认，用户选了照办。
      const List<String> lines = <String>['3、甲', '正文', '9、乙', '正文'];
      expect(titles(lines, TextChapterRule.automatic), isEmpty);
      expect(
        titles(lines, const TextChapterRule(TextChapterFormat.numberedTitle)),
        <String>['3、甲', '9、乙'],
      );
    });

    test('每种写法只认自己的', () {
      const List<String> lines = <String>['第一章', '1、甲', '12', '☆、乙', '正文'];
      const Map<TextChapterFormat, List<String>> expected =
          <TextChapterFormat, List<String>>{
            TextChapterFormat.counted: <String>['第一章'],
            TextChapterFormat.numberedTitle: <String>['1、甲'],
            TextChapterFormat.numberOnly: <String>['12'],
            TextChapterFormat.symbol: <String>['☆、乙'],
            TextChapterFormat.none: <String>[],
          };
      expected.forEach((TextChapterFormat format, List<String> value) {
        expect(
          titles(lines, TextChapterRule(format)),
          value,
          reason: '$format',
        );
      });
    });

    test('自定义正则按去掉缩进的一行匹配，写错抛 FormatException', () {
      const List<String> lines = <String>['　　== 起 ==', '正文', '== 落 =='];
      expect(titles(lines, const TextChapterRule.custom(r'^==.+==$')), <String>[
        '== 起 ==',
        '== 落 ==',
      ]);
      expect(
        () => titles(lines, const TextChapterRule.custom('(')),
        throwsFormatException,
      );
    });
  });

  test('parseChapterNumber', () {
    const Map<String, int?> cases = <String, int?>{
      '12': 12,
      '１２': 12,
      '十': 10,
      '十二': 12,
      '二十': 20,
      '一百零五': 105,
      '一百二十三': 123,
      '一千零一': 1001,
      '两万三千': 23000,
      '一二三': 123,
      '一〇五': 105,
      '廿三': 23,
      '甲': null,
    };
    cases.forEach((String text, int? value) {
      expect(parseChapterNumber(text), value, reason: text);
    });
  });
}
