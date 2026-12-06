// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi_engine/media/media_extensions.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:path/path.dart' as p;
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

import '../../helpers/dart_decl_ast.dart' show nodesOf;

void main() {
  group('classifyDroppedFiles', () {
    test('epub goes to books', () {
      final r = classifyDroppedFiles([r'C:\x\a.epub']);
      expect(r.books, [r'C:\x\a.epub']);
      expect(r.videos, isEmpty);
      expect(r.subtitles, isEmpty);
      expect(r.audios, isEmpty);
    });

    test('pdf goes to books（导入框认它，拖放也必须认）', () {
      // 此前只有对话框的文件选择器白名单含 pdf，这份拖放白名单漏了，于是同一份
      // PDF「按钮能导、拖进去说不支持」。
      final r = classifyDroppedFiles([r'C:\x\scan.pdf']);
      expect(r.books, [r'C:\x\scan.pdf']);
      expect(r.unknown, isEmpty);
      expect(r.mangas, isEmpty, reason: 'PDF 不是漫画载体，不得抢在 books 之前');
    });

    test('kDragBookExtensions 含 pdf', () {
      expect(kDragBookExtensions, contains('pdf'));
    });

    test('text formats go to books', () {
      final r = classifyDroppedFiles(['/x/a.txt', '/x/b.md']);
      expect(r.books, ['/x/a.txt', '/x/b.md']);
    });

    test('subtitle extensions go to subtitles', () {
      final r = classifyDroppedFiles([
        '/x/a.srt',
        '/x/b.vtt',
        '/x/c.ass',
        '/x/d.ssa',
        '/x/e.lrc',
      ]);
      expect(r.subtitles, hasLength(5));
    });

    test('mp4 is BOTH video and audio (resolved by drop surface)', () {
      final r = classifyDroppedFiles(['/x/movie.mp4']);
      expect(r.videos, ['/x/movie.mp4']);
      expect(r.audios, ['/x/movie.mp4']);
    });

    test('mkv is video only', () {
      final r = classifyDroppedFiles(['/x/a.mkv']);
      expect(r.videos, ['/x/a.mkv']);
      expect(r.audios, isEmpty);
    });

    // TODO-558 / BUG-326: 蓝光/录播容器格式拖入也要识别成视频（曾漏 mts/vob/rmvb）。
    test('mts / vob / rmvb container formats classify as video', () {
      final r = classifyDroppedFiles(['/x/a.mts', '/x/b.vob', '/x/c.rmvb']);
      expect(r.videos, ['/x/a.mts', '/x/b.vob', '/x/c.rmvb']);
      expect(r.unknown, isEmpty);
    });

    test('mp3 is audio only', () {
      final r = classifyDroppedFiles(['/x/a.mp3']);
      expect(r.audios, ['/x/a.mp3']);
      expect(r.videos, isEmpty);
    });

    test('extension match is case-insensitive', () {
      final r = classifyDroppedFiles(['/x/A.EPUB', '/x/B.SRT']);
      expect(r.books, ['/x/A.EPUB']);
      expect(r.subtitles, ['/x/B.SRT']);
    });

    test('m3u8 / m3u go to playlists (not unknown, not video)', () {
      final r = classifyDroppedFiles(['/x/a.m3u8', '/x/b.m3u']);
      expect(r.playlists, ['/x/a.m3u8', '/x/b.m3u']);
      expect(r.videos, isEmpty);
      expect(r.unknown, isEmpty);
    });

    test('m3u8 match is case-insensitive', () {
      final r = classifyDroppedFiles(['/x/A.M3U8']);
      expect(r.playlists, ['/x/A.M3U8']);
    });

    test('playlist counts toward hasAny', () {
      expect(classifyDroppedFiles(['/x/a.m3u8']).hasAny, isTrue);
    });

    test('unknown extension goes to unknown', () {
      // .zip/.dsl/.mdx now classify as dictionary packages (TODO-059); use a
      // genuinely-unhandled extension to exercise the unknown bucket.
      final r = classifyDroppedFiles(['/x/a.bin']);
      expect(r.unknown, ['/x/a.bin']);
      expect(r.dictionaries, isEmpty);
    });

    test('zip / dsl / mdx classify as dictionary packages (TODO-059)', () {
      final r = classifyDroppedFiles(['/x/a.zip', '/x/b.dsl', '/x/c.mdx']);
      expect(r.dictionaries, ['/x/a.zip', '/x/b.dsl', '/x/c.mdx']);
      expect(r.unknown, isEmpty);
      expect(r.books, isEmpty);
      expect(r.hasAny, isTrue);
    });

    test('dictionary extension match is case-insensitive', () {
      final r = classifyDroppedFiles(['/x/A.ZIP', '/x/B.Dsl']);
      expect(r.dictionaries, ['/x/A.ZIP', '/x/B.Dsl']);
    });

    test('dictionary packages count toward hasAny', () {
      expect(classifyDroppedFiles(['/x/a.zip']).hasAny, isTrue);
    });

    // BT 种子：此前不在任何白名单里，落 unknown 后各页一律静默，而下载页
    // 「添加任务」的文件选择器明明认它——又一处「按钮能导、拖进去没反应」。
    test('.torrent goes to torrents (not unknown)', () {
      final r = classifyDroppedFiles(['/x/a.torrent']);
      expect(r.torrents, ['/x/a.torrent']);
      expect(r.unknown, isEmpty);
      expect(r.hasAny, isTrue);
    });

    test('torrent extension match is case-insensitive', () {
      expect(classifyDroppedFiles(['/x/A.TORRENT']).torrents, ['/x/A.TORRENT']);
    });

    test('torrent is not mistaken for any other category', () {
      final r = classifyDroppedFiles(['/x/a.torrent']);
      expect(r.books, isEmpty);
      expect(r.videos, isEmpty);
      expect(r.dictionaries, isEmpty);
      expect(r.mangas, isEmpty);
    });

    // TODO-1306: 浏览器地址栏/链接拖进来的 http(s) URL 不是文件路径，按 scheme 甄别
    // 落到 urls，绝不当 unknown 丢弃。
    test('http/https url goes to urls (not unknown, not video)', () {
      final r = classifyDroppedFiles([
        'https://youtu.be/abc',
        'http://example.com/live',
      ]);
      expect(r.urls, ['https://youtu.be/abc', 'http://example.com/live']);
      expect(r.unknown, isEmpty);
      expect(r.videos, isEmpty);
      expect(r.hasAny, isTrue);
    });

    // URL 末段带 .mp4 也归 urls（交给流媒体导入），不被扩展名分类拽进 videos。
    test('url with a video-looking path stays in urls (not videos)', () {
      final r = classifyDroppedFiles(['https://cdn.test/movie.mp4']);
      expect(r.urls, ['https://cdn.test/movie.mp4']);
      expect(r.videos, isEmpty);
      expect(r.audios, isEmpty);
    });

    // Windows 盘符路径 `C:\...` 的 Uri scheme 会被解析成 'c'，绝不能误判为 URL。
    test('Windows drive path is NOT misclassified as a url', () {
      final r = classifyDroppedFiles([r'C:\movies\a.mkv']);
      expect(r.urls, isEmpty);
      expect(r.videos, [r'C:\movies\a.mkv']);
    });

    // 非 http(s)（file:// / 裸路径 / ftp）不是可导入 URL。
    test('non-http schemes and bare paths are not urls', () {
      final r = classifyDroppedFiles([
        'file:///x/a.mkv',
        '/x/a.epub',
        'ftp://h/x',
      ]);
      expect(r.urls, isEmpty);
    });

    // 混合拖入：URL + 本地文件各归各类。
    test('mixed url + local file classify independently', () {
      final r = classifyDroppedFiles(['https://x.test/v', r'C:\x\a.epub']);
      expect(r.urls, ['https://x.test/v']);
      expect(r.books, [r'C:\x\a.epub']);
    });

    test('url counts toward hasAny', () {
      expect(classifyDroppedFiles(['https://x.test/v']).hasAny, isTrue);
    });

    test('isEmpty true when nothing classified into media', () {
      expect(classifyDroppedFiles([]).hasAny, isFalse);
      expect(classifyDroppedFiles(['/x/a.epub']).hasAny, isTrue);
    });
  });

  test('拖放的视频 / 清单 / 音频扩展名就是引擎那几份的不带点视图（BUG-5659）', () {
    Set<String> bare(Iterable<String> dotted) => <String>{
      for (final String e in dotted) e.replaceFirst('.', ''),
    };
    expect(kDragVideoExtensions, bare(kVideoExtensions));
    expect(kDragPlaylistExtensions, bare(kPlaylistManifestExtensions));
    expect(kDragAudioExtensions, bare(AudiobookStorage.audioExtensions));
  });

  test('fushi/lib 不再手抄引擎的扩展名表（同内容的字面量集合就是第二份，BUG-5659）', () {
    Set<String> bare(Iterable<String> dotted) => <String>{
      for (final String e in dotted) e.replaceFirst('.', '').toLowerCase(),
    };
    final Map<String, Set<String>> engineTables = <String, Set<String>>{
      'kVideoExtensions': bare(kVideoExtensions),
      'kPlaylistManifestExtensions': bare(kPlaylistManifestExtensions),
      'AudiobookStorage.audioExtensions': bare(
        AudiobookStorage.audioExtensions,
      ),
    };
    final List<String> hits = <String>[];
    for (final FileSystemEntity f in Directory(
      'lib',
    ).listSync(recursive: true, followLinks: false)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      // 集合字面量按语法树取：注释不是 AST 节点，注释里的旧表不算；字符串里的花括号、
      // 不写类型实参的 `{'a', 'b'}`、双引号元素也都按真实结构认。
      final CompilationUnit unit = parseString(
        content: f.readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit;
      for (final SetOrMapLiteral literal in nodesOf<SetOrMapLiteral>(unit)) {
        final List<TypeAnnotation>? types = literal.typeArguments?.arguments;
        if (types != null &&
            (types.length != 1 || types.single.toSource() != 'String')) {
          continue;
        }
        // 只看纯字面量集合（没有展开 / 变量 / 插值）。
        final List<String> items = <String>[
          for (final CollectionElement e in literal.elements)
            if (e is SimpleStringLiteral) e.value,
        ];
        if (items.length < 2 || items.length != literal.elements.length) {
          continue;
        }
        final Set<String> values = bare(items);
        engineTables.forEach((String name, Set<String> table) {
          if (values.length == table.length && values.containsAll(table)) {
            hits.add('${f.path}: 与 $name 同内容');
          }
        });
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  group('Blu-ray discs (drag a disc in, not a fragment)', () {
    // 按宿主平台拼路径：盘根判据走 package:path，Linux CI 与 Windows 本机都要成立。
    final String root = p.join('video', 'Kaguya');
    final String bdmv = p.join(root, 'BDMV');
    final String season = p.join('video', 'Season 1');

    // 真实盘目录不在测试机上；目录判据由 widget 层注入，这里注入等价的假判据。
    String? fakeDiscRoot(String dir) =>
        dir == root || dir == bdmv ? root : null;

    DroppedFiles classify(List<String> paths) => classifyDroppedFiles(
      paths,
      isDirectory: (String path) => p.extension(path).isEmpty,
      blurayDiscRootForDirectory: fakeDiscRoot,
    );

    test('index.bdmv / MovieObject.bdmv resolve to the disc (was unknown)', () {
      final DroppedFiles r = classify(<String>[
        p.join(bdmv, 'index.bdmv'),
        p.join(bdmv, 'MovieObject.bdmv'),
      ]);
      expect(r.blurayDiscs, <String>[root]);
      expect(r.unknown, isEmpty);
      expect(r.hasAny, isTrue);
      expect(r.videoSourceFolders, <String>[root]);
    });

    test('mpls / m2ts / clpi inside the disc resolve to the disc', () {
      final String m2ts = p.join(bdmv, 'STREAM', '00001.m2ts');
      final DroppedFiles r = classify(<String>[
        p.join(bdmv, 'PLAYLIST', '00001.mpls'),
        m2ts,
        p.join(bdmv, 'CLIPINF', '00001.clpi'),
      ]);
      expect(r.blurayDiscs, <String>[root]);
      // 交叠而非互斥：m2ts 仍记在 videos 里，按盘处理是落点表面的决定。
      expect(r.videos, <String>[m2ts]);
      expect(r.unknown, isEmpty);
    });

    test('the BDMV folder maps to its disc root (never registered itself)', () {
      final DroppedFiles r = classify(<String>[bdmv]);
      expect(r.blurayDiscs, <String>[root]);
      expect(r.directories, <String>[bdmv]);
      expect(r.videoSourceFolders, <String>[root]);
    });

    test('disc root + ordinary folder: each registered once', () {
      final DroppedFiles r = classify(<String>[
        root,
        p.join(bdmv, 'index.bdmv'),
        season,
      ]);
      expect(r.videoSourceFolders, <String>[root, season]);
    });

    test('a loose m2ts outside any BDMV tree stays a plain video', () {
      final String loose = p.join('rec', '00001.m2ts');
      final DroppedFiles r = classify(<String>[loose]);
      expect(r.blurayDiscs, isEmpty);
      expect(r.videos, <String>[loose]);
    });

    test('without the directory predicate folders are not probed', () {
      final DroppedFiles r = classifyDroppedFiles(<String>[
        root,
      ], isDirectory: (String path) => true);
      expect(r.blurayDiscs, isEmpty);
      expect(r.videoSourceFolders, <String>[root]);
    });
  });

  group('pure audio criterion (media_extensions.dart)', () {
    test('kAudioExtensions contains AudiobookStorage.audioExtensions minus '
        '.mp4', () {
      // 有声书素材都是纯音频；反过来不成立（ape / dsf 等有声书播放器解不了，音乐库收）。
      // 与音乐扫描器的相等关系由 fushi/test/build/ 的 Rust 表同步守卫钉。
      // `.mp4` 首先是视频容器，归 kVideoExtensions。
      expect(
        AudiobookStorage.audioExtensions
            .difference(<String>{'.mp4'})
            .difference(kAudioExtensions),
        isEmpty,
      );
    });

    test(
      'pure audio outside the audiobook table is classified, not unknown',
      () {
        final DroppedFiles r = classifyDroppedFiles(<String>[
          '/x/a.ape',
          '/x/b.dsf',
          '/x/c.tta',
          '/x/d.mka',
          '/x/e.flac',
          '/x/f.mp4',
        ]);
        expect(r.pureAudios, <String>[
          '/x/a.ape',
          '/x/b.dsf',
          '/x/c.tta',
          '/x/d.mka',
          '/x/e.flac',
        ]);
        // 书卡挂音频的口径不变：只认有声书播放器放得了的。
        expect(r.audios, <String>['/x/e.flac', '/x/f.mp4']);
        expect(r.unknown, isEmpty);
        expect(r.hasAny, isTrue);
      },
    );

    test('audio and video sets are disjoint (pure audio is never video '
        'library media, QAondMh4M5)', () {
      expect(kAudioExtensions.intersection(kVideoExtensions), isEmpty);
      expect(
        kAudioExtensions.intersection(kPlaylistManifestExtensions),
        isEmpty,
      );
    });

    test('isAudioOnlyMediaPath', () {
      expect(
        isAudioOnlyMediaPath(r'D:\音乐\K-ON\01 - One more tea？.flac'),
        isTrue,
      );
      expect(isAudioOnlyMediaPath('/music/a.MP3'), isTrue);
      expect(isAudioOnlyMediaPath('https://h/x/a.m4a?sig=1'), isTrue);
      expect(isAudioOnlyMediaPath('/v/ep01.mp4'), isFalse);
      expect(isAudioOnlyMediaPath('/v/ep01.mkv'), isFalse);
      expect(isAudioOnlyMediaPath(r'D:\a.flac\ep01.mkv'), isFalse);
      expect(isAudioOnlyMediaPath('/v/.flac'), isFalse);
      expect(isAudioOnlyMediaPath(''), isFalse);
    });
  });
}
