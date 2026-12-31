// tests-for-changes: fushi/lib/src/ops/**
// tests-for-changes: packages/fushi_cli/lib/src/ops/**

// 控制通道 / AI 按键点名一部作品的每一个操作：上锁（未解锁）的作品与根本不存在的作品，
// 回答必须一字不差（[CtlLibraryLookup]）；解锁之后必须不再是那个回答。
//
// 操作清单不手写：从生产操作目录里按参数名认出「收作品键」的操作，每一个都要么在 [_cases]
// 里有调用样例，要么在 [_exempt] 里写明为什么不查锁——新加的操作两边都没有就红。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show GlobalKey, Locale, NavigatorState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/profile/combo/fushi_settings_tree.dart';
import 'package:fushi_engine/profile/combo/settings_tree.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/library_curate/library_curate_run.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/video/disc/disc_session_remote.dart';
import 'package:fushi/src/media/video/video_disc_menu.dart' show VideoDiscType;
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/ops/ctl_audiobook_routes.dart';
import 'package:fushi/src/ops/ctl_library_tasks.dart';
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/ctl_online_support.dart';
import 'package:fushi/src/ops/ctl_remote_book_routes.dart';
import 'package:fushi/src/settings/settings_cli_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_runtime.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';

import '../helpers/test_platform_services.dart';
import 'book_metadata_test_fixture.dart';

/// 参数名是这些的操作收作品键。
const Set<String> _workParams = <String>{
  'key',
  'keys',
  'uid',
  'uids',
  'bookKey',
  'bookUid',
  'bookUids',
  'volume',
  'startVolume',
  'job',
  'audiobookJobId',
  'transcriptId',
  'book',
  'books',
  'videos',
  'items',
  'into',
  'work',
  'target',
  'to',
  'endpoint',
  'other',
  'entryKeys',
  'collection',
  'collections',
  'collectionId',
};

/// 路径里这几段后面的 `:id` 是作品 / 合集。
final RegExp _workIdPattern = RegExp(
  r'/(?:library/collections|book/collections|video/works|game/games)/:id\b',
);

/// 收了上面那些名字、但不按键取书 / 字幕书 / 视频的操作前缀。
const Map<String, String> _exemptPrefixes = <String, String>{
  'settings.': 'key 是设置项键，不是作品',
  'music.': '曲目 / 专辑 / 歌单的键，同一份 MediaVisibility，各有测试',
  'srs.': 'collection / key 是复习集与卡片字段',
  'web.': 'key 是网页书签 / 历史',
  'downloads.': 'target 是下载目标',
  'video.discovery.': '发现页条目，不在库里',
  'storage.': '存储位置',
  'debug.': '诊断',
  'playback.': 'target 是播放面（视频 / 有声书 / 音乐），不点名作品',
  'dict.': '词典',
};

const Map<String, String> _exempt = <String, String>{
  'peer.book.download': 'id 是对端书库的条目，锁由对端判、列表已另过滤',
  'backup.received.export': 'to 是导出路径',
  'online.source.set-pref': 'key 是来源设置项',
  'ai.pending.done': 'keys 是待办清单里的条目号，不是作品；上锁作品的那一份只剩份号',
  'video.player.volume': 'volume 是播放音量',
  'people.same': 'other 是人物节点',
  'game.thread.select': 'key 是文本线程键',
  'disc.session.key': 'key 是遥控器按键',
  'online.manga-download.list': 'book 只过滤下载任务清单；点名上锁作品 = 没有它的任务（下面「后台任务」）',
  'audiobook.export.transcript':
      'job 是转录任务、audio 是文件：上锁作品的由 ctl_audiobook_export_routes_test.dart 钉住',
  'video.library.files': 'work 只过滤清单，清单本身已去掉上锁作品（清单用例里有）',
};

/// 一类作品：上锁那部与不存在那部的键。
enum _Work { book, manga, srt, video, collection, game }

/// 上锁 / 不存在的作品在回答里各自的样子，比对前都换成同一个词。
const int _lockedCollection = 7001;
const int _missingCollection = 7002;

final class _Case {
  const _Case(this.works, this.args, {this.unlocked = true});

  final Set<_Work> works;

  /// 参数；`k('book')` 之类给出此刻要点名的那一部的裸键。
  final Map<String, Object?> Function(_Names n, _Work w) args;

  /// 解锁后的回答是不是必须变（false：两边都静默略过，回答本来就分不出，锁由别的测试钉住）。
  final bool unlocked;
}

/// 一组裸键。
final class _Names {
  const _Names(this.prefix, this.collection);

  final String prefix;
  final int collection;

  String id(_Work w) =>
      w == _Work.collection ? '$collection' : '$prefix-${w.name}';

  /// 条目键（`book:<bookKey>` …）。
  String wire(_Work w) => switch (w) {
    _Work.book || _Work.manga => 'book:${id(w)}',
    _Work.collection => throw StateError('合集没有条目键'),
    _ => '${w.name}:${id(w)}',
  };
}

const _Names _locked = _Names('locked', _lockedCollection);
const _Names _missing = _Names('missing', _missingCollection);

const Set<_Work> _reading = <_Work>{_Work.book, _Work.srt};
const Set<_Work> _items = <_Work>{
  _Work.book,
  _Work.srt,
  _Work.video,
  _Work.game,
};
const Set<_Work> _rows = <_Work>{_Work.book, _Work.srt, _Work.video};

/// 视频不收：一律回「走视频刮削」。
const Set<_Work> _scraped = <_Work>{_Work.book, _Work.srt, _Work.game};
const Set<_Work> _collections = <_Work>{_Work.collection};
const Set<_Work> _videos = <_Work>{_Work.video};
const Set<_Work> _games = <_Work>{_Work.game};
const Set<_Work> _books = <_Work>{_Work.book};
const Set<_Work> _mangas = <_Work>{_Work.manga};

_Case _key(
  Set<_Work> works, [
  Map<String, Object?> rest = const <String, Object?>{},
]) => _Case(
  works,
  (_Names n, _Work w) => <String, Object?>{'key': n.wire(w), ...rest},
);

_Case _id(
  Set<_Work> works, [
  Map<String, Object?> rest = const <String, Object?>{},
]) => _Case(
  works,
  (_Names n, _Work w) => <String, Object?>{'id': n.id(w), ...rest},
);

/// 视频作品单元：`book:<uid>` / `collection:<id>`。
String _workId(_Names n, _Work w) =>
    w == _Work.collection ? 'collection:${n.id(w)}' : 'book:${n.id(w)}';

/// 图谱端点。
String _endpoint(_Names n, _Work w) => switch (w) {
  _Work.book => 'book:${n.id(w)}',
  _Work.video => 'video_episode:${n.id(w)}',
  _Work.collection => 'video_collection:collection:${n.id(w)}',
  _Work.game => 'game:${n.id(w)}',
  _ => throw StateError('$w'),
};
const Set<_Work> _endpoints = <_Work>{_Work.book, _Work.video, _Work.game};

Map<String, _Case> _cases(Directory temp) {
  final String out = p.join(temp.path, 'out');
  final String image = p.join(temp.path, 'image.png');
  const Set<_Work> videoWorks = <_Work>{_Work.video, _Work.collection};
  _Case work([Map<String, Object?> rest = const <String, Object?>{}]) => _Case(
    videoWorks,
    (_Names n, _Work w) => <String, Object?>{'id': _workId(n, w), ...rest},
  );
  _Case link([Map<String, Object?> rest = const <String, Object?>{}]) => _Case(
    _endpoints,
    (_Names n, _Work w) => <String, Object?>{
      'endpoint': _endpoint(n, w),
      'other': 'book:plain',
      ...rest,
    },
  );
  _Case subtitle([Map<String, Object?> rest = const <String, Object?>{}]) =>
      _Case(
        videoWorks,
        (_Names n, _Work w) => <String, Object?>{
          if (w == _Work.video) 'bookUid': n.id(w),
          if (w == _Work.collection) 'collectionId': n.collection,
          ...rest,
        },
      );
  return <String, _Case>{
    'library.item.get': _key(_items),
    'library.item.remove': _key(_items, <String, Object?>{'confirm': true}),
    'library.item.open': _key(_items),
    'library.item.tags': _key(_items),
    'library.item.tag': _key(_items, <String, Object?>{
      'tags': <String>['t'],
      'create': true,
    }),
    'library.item.untag': _key(_items, <String, Object?>{
      'tags': <String>['known'],
    }),
    'library.item.rename': _key(_rows, <String, Object?>{'title': 'new'}),
    'library.item.cover': _key(_rows, <String, Object?>{'path': image}),
    'library.item.complete': _key(_rows, <String, Object?>{'completed': true}),
    'library.item.reset': _key(_rows, <String, Object?>{'confirm': true}),
    'library.item.scrape-meta.get': _key(_scraped),
    'library.item.scrape-meta.set': _key(_scraped, <String, Object?>{
      'summary': 's',
    }),
    'library.item.scrape-meta.clear': _key(_scraped),
    'library.bookmark.list': _key(_reading),
    'library.bookmark.add': _key(_reading, <String, Object?>{'chapter': 1}),
    'library.favorite.list': _key(_rows),
    'library.favorite.export': _key(_rows, <String, Object?>{'path': out}),
    'library.collection.list': _key(_items),
    'library.collection.get': _id(_collections),
    'library.collection.rename': _id(_collections, <String, Object?>{
      'name': 'new',
    }),
    'library.collection.remove': _id(_collections, <String, Object?>{
      'confirm': true,
    }),
    'library.collection.add': _Case(
      <_Work>{..._items, _Work.collection},
      (_Names n, _Work w) => w == _Work.collection
          ? <String, Object?>{
              'id': n.id(w),
              'keys': <String>['book:plain'],
            }
          : <String, Object?>{
              'id': '7000',
              'keys': <String>[n.wire(w)],
            },
    ),
    'library.collection.remove-members': _Case(
      <_Work>{..._items, _Work.collection},
      (_Names n, _Work w) => w == _Work.collection
          ? <String, Object?>{
              'id': n.id(w),
              'keys': <String>['book:plain'],
            }
          : <String, Object?>{
              'id': '7000',
              'keys': <String>[n.wire(w)],
            },
    ),
    'library.collection.cover': _id(_collections, <String, Object?>{
      'path': image,
    }),
    'library.collection.tag': _id(_collections, <String, Object?>{
      'tags': <String>['known'],
    }),
    'library.collection.untag': _id(_collections, <String, Object?>{
      'tags': <String>['known'],
    }),
    'library.collection.order': _Case(
      <_Work>{..._items, _Work.collection},
      (_Names n, _Work w) => w == _Work.collection
          ? <String, Object?>{
              'id': n.id(w),
              'keys': <String>['book:plain'],
            }
          : <String, Object?>{
              'id': '7000',
              'keys': <String>[n.wire(w)],
            },
    ),
    'library.collection.sort': _id(_collections, <String, Object?>{
      'by': 'title',
    }),
    'library.audiobook.attach': _key(_reading, <String, Object?>{
      'subtitle': <String>[p.join(temp.path, 'sub.srt')],
    }),
    'library.audiobook.rematch': _key(_reading),
    'library.ocr.status': _key(_mangas),
    'library.ocr.start': _key(_mangas),
    'library.ocr.cancel': _key(_mangas),
    'library.ocr.blocks.get': _key(_mangas),
    'library.ocr.blocks.set': _key(_mangas, <String, Object?>{
      'pages': <Object?>[
        <String, Object?>{'page': 1, 'revision': 'r', 'blocks': <Object?>[]},
      ],
    }),
    'library.video.archive': _Case(
      videoWorks,
      (_Names n, _Work w) => w == _Work.collection
          ? <String, Object?>{
              'collections': <String>[n.id(w)],
            }
          : <String, Object?>{
              'keys': <String>[n.wire(w)],
            },
    ),
    'library.video.unarchive': _Case(
      videoWorks,
      (_Names n, _Work w) => w == _Work.collection
          ? <String, Object?>{
              'collections': <String>[n.id(w)],
            }
          : <String, Object?>{
              'keys': <String>[n.wire(w)],
            },
    ),
    'library.organize.run': _Case(
      _books,
      (_Names n, _Work w) => <String, Object?>{
        'domain': 'books',
        'rulesOnly': true,
        'entryKeys': <String>['epub\u0000${n.id(w)}'],
      },
      unlocked: false,
    ),
    'library.curate.links.infer': _Case(
      _endpoints,
      (_Names n, _Work w) => <String, Object?>{
        'items': <String>[_endpoint(n, w)],
      },
      unlocked: false,
    ),
    'profile.work-combo.show': _Case(
      _rows,
      (_Names n, _Work w) => <String, Object?>{'book': n.id(w)},
    ),
    'profile.work-combo.split': _Case(
      _rows,
      (_Names n, _Work w) => <String, Object?>{'book': n.id(w), 'node': _node},
    ),
    'profile.work-combo.restore': _Case(
      _rows,
      (_Names n, _Work w) => <String, Object?>{'book': n.id(w), 'node': _node},
    ),
    'library.audiobook.transcribe': _Case(
      _reading,
      (_Names n, _Work w) => <String, Object?>{
        'audio': <String>[
          (File(p.join(temp.path, 'a.mp3'))..createSync(recursive: true)).path,
        ],
        'into': n.wire(w),
      },
    ),
    'tts.studio.book': _key(_books),
    'tts.studio.status': _key(_books),
    'tts.studio.unvoiced': _key(_books),
    'tts.studio.render': _key(_books, <String, Object?>{'confirm': true}),
    'tts.studio.cancel': _key(_books),
    'tts.studio.retry': _key(_books),
    'tts.studio.cast': _key(_books),
    'tts.studio.cast.lines': _key(_books),
    'tts.studio.cast.annotate': _key(_books, <String, Object?>{
      'consentUpload': true,
    }),
    'tts.studio.cast.annotate-cancel': _key(_books),
    'tts.studio.cast.voice.set': _key(_books, <String, Object?>{
      'name': 'a',
      'voice': '',
    }),
    'tts.studio.cast.line.set': _key(_books, <String, Object?>{
      'line': '0:0',
      'speaker': 'a',
    }),
    'tts.studio.cast.lines.set': _key(_books, <String, Object?>{
      'finishedSections': <String>['0'],
      'annotation': true,
    }),
    'tts.studio.cast.illustrations': _key(_books),
    'tts.studio.cast.avatar.set': _key(_books, <String, Object?>{
      'name': 'a',
      'image': image,
    }),
    'tts.studio.cast.avatar.remove': _key(_books, <String, Object?>{
      'name': 'a',
    }),
    'tts.studio.cast.avatar.mood.set': _key(_books, <String, Object?>{
      'name': 'a',
      'mood': 'smile',
      'image': image,
    }),
    'tts.studio.cast.avatar.mood.remove': _key(_books, <String, Object?>{
      'name': 'a',
      'mood': 'smile',
    }),
    'audiobook.export.m4b': _key(_reading, <String, Object?>{'out': out}),
    'audiobook.export.srt': _key(_reading, <String, Object?>{'out': out}),
    'audiobook.export.clip': _key(_reading, <String, Object?>{'out': out}),
    'audiobook.cues': _key(_reading),
    'audiobook.package.export': _key(_books, <String, Object?>{'out': out}),
    'tts.manga.export.clip': _key(_mangas, <String, Object?>{'out': out}),
    'tts.manga.export': _Case(
      _mangas,
      (_Names n, _Work w) => <String, Object?>{
        'keys': <String>[n.wire(w)],
        'out': out,
      },
    ),
    'tts.manga.script': _key(_mangas),
    'tts.manga.page': _key(_mangas, <String, Object?>{'page': '1'}),
    'tts.manga.annotation.input': _key(_mangas),
    'tts.manga.annotation.submit': _key(_mangas, <String, Object?>{
      'roster': <String, Object?>{'characters': <Object?>[]},
    }),
    'tts.manga.status': _key(_mangas),
    'tts.manga.annotate': _key(_mangas),
    'tts.manga.annotate-cancel': _key(_mangas),
    'tts.manga.line.edit': _key(_mangas, <String, Object?>{
      'line': 'p0b0',
      'say': 'x',
    }),
    'tts.manga.character.edit': _key(_mangas, <String, Object?>{
      'name': 'a',
      'rename': 'b',
    }),
    'tts.manga.line.regenerate': _key(_mangas, <String, Object?>{
      'line': 'p0b0',
    }),
    'tts.manga.lines.replace': _key(_mangas, <String, Object?>{
      'files': <String, Object?>{'p0b0': p.join(temp.path, 'a.wav')},
    }),
    'tts.manga.character.regenerate': _key(_mangas, <String, Object?>{
      'name': 'a',
    }),
    'tts.manga.render': _key(_mangas),
    'tts.manga.render-cancel': _key(_mangas),
    'tts.manga.import': _key(_mangas, <String, Object?>{
      'manifest': p.join(temp.path, 'manifest.json'),
    }),
    'book.scrape.apply': _key(_reading, <String, Object?>{'id': '11'}),
    'book.art.scrape': _id(_collections, <String, Object?>{'dryRun': true}),
    // 没有已获取的封面时合集在不在都回空清单。
    'book.art.clear': _Case(
      _collections,
      (_Names n, _Work w) => <String, Object?>{'id': n.id(w)},
      unlocked: false,
    ),
    'book.art.remove': _key(_books),
    'links.list': _Case(
      _endpoints,
      (_Names n, _Work w) => <String, Object?>{'endpoint': _endpoint(n, w)},
    ),
    'links.accept': link(),
    'links.reject': link(),
    'links.remove': link(),
    'links.add': link(<String, Object?>{'relation': 'same_work'}),
    'links.infer': _Case(
      _endpoints,
      (_Names n, _Work w) => <String, Object?>{'endpoint': _endpoint(n, w)},
    ),
    'disc.open': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'uid': n.id(w)},
    ),
    'backup.create': _Case(
      <_Work>{_Work.book, _Work.video},
      (_Names n, _Work w) => <String, Object?>{
        'output': p.join(temp.path, 'b.zip'),
        if (w == _Work.book) 'books': <String>[n.id(w)],
        if (w == _Work.video) 'videos': <String>[n.id(w)],
      },
    ),
    'video.cover.frame': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'uid': n.id(w), 'atMs': 1},
    ),
    'video.scrape.start': _Case(
      videoWorks,
      (_Names n, _Work w) => <String, Object?>{'target': _workId(n, w)},
    ),
    'video.work.candidates': work(),
    'video.work.identify': work(<String, Object?>{
      'provider': 'anidb',
      'externalId': '1',
    }),
    'video.work.get': work(),
    'video.section.list': work(),
    'video.section.set': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{
        'items': <String>[n.id(w)],
        'section': 'extras',
      },
    ),
    'video.episode.pin': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{
        'uid': n.id(w),
        'season': 1,
        'episode': 1,
      },
    ),
    'video.file.move': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'uid': n.id(w), 'name': 'x'},
    ),
    'video.files.organize.plan': _Case(
      videoWorks,
      (_Names n, _Work w) => w == _Work.collection
          ? <String, Object?>{'work': _workId(n, w)}
          : <String, Object?>{
              'items': <String>[n.id(w)],
            },
      unlocked: false,
    ),
    'video.files.organize': _Case(
      videoWorks,
      (_Names n, _Work w) => w == _Work.collection
          ? <String, Object?>{'work': _workId(n, w)}
          : <String, Object?>{
              'items': <String>[n.id(w)],
            },
      unlocked: false,
    ),
    'video.work.regroup': _Case(
      videoWorks,
      (_Names n, _Work w) => <String, Object?>{
        'items': <String>[w == _Work.video ? n.id(w) : 'plain-video'],
        'to': w == _Work.collection ? _workId(n, w) : 'new',
        if (w == _Work.video) 'name': 'x',
      },
    ),
    'video.mine-queue.list': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'bookUid': n.id(w)},
    ),
    'video.mine-queue.commit': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'bookUid': n.id(w)},
    ),
    'video.mine-queue.discard': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{
        'id': '1',
        'bookUid': n.id(w),
        'confirm': true,
      },
    ),
    'video.subtitle.generate': subtitle(),
    'video.subtitle.glossary.get': subtitle(),
    'video.subtitle.glossary.set': subtitle(<String, Object?>{
      'glossary': <String, Object?>{'terms': <Object?>[]},
    }),
    'video.subtitle.transcript.get': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'bookUid': n.id(w)},
    ),
    'video.subtitle.transcript.set': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{
        'bookUid': n.id(w),
        'revision': 'r',
        'lines': <Object?>[
          <String, Object?>{'id': 0, 'text': 'x', 'rev': 'r'},
        ],
      },
    ),
    'video.subtitle.fetch': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'bookUid': n.id(w)},
    ),
    'video.subtitle.search': _Case(
      _videos,
      (_Names n, _Work w) => <String, Object?>{'bookUid': n.id(w)},
    ),
    'video.subtitle.fill': _Case(
      videoWorks,
      (_Names n, _Work w) => <String, Object?>{
        'language': 'ja',
        'dryRun': true,
        'wait': true,
        if (w == _Work.collection) 'collectionId': n.collection,
        if (w == _Work.video) 'bookUids': <String>[n.id(w)],
      },
    ),
    for (final (String op, Map<String, Object?> rest)
        in <(String, Map<String, Object?>)>[
          ('game.config.set', <String, Object?>{'locale': 'off'}),
          ('game.rename', <String, Object?>{'name': 'n'}),
          ('game.play-status.set', <String, Object?>{'status': 'playing'}),
          ('game.cover.set', <String, Object?>{'file': image}),
          ('game.edit', <String, Object?>{'summary': 's'}),
          ('game.remove', <String, Object?>{'confirm': true}),
          ('game.session.list', <String, Object?>{}),
          (
            'game.session.delete',
            <String, Object?>{'sessionId': '1', 'confirm': true},
          ),
          ('game.scrape.search', <String, Object?>{}),
          ('game.scrape.apply', <String, Object?>{'candidate': 'x:1'}),
          ('game.source.list', <String, Object?>{}),
          ('game.source.remove', <String, Object?>{'source': 'vndb'}),
        ])
      op: _id(_games, rest),
  };
}

/// 主界面与刮削运行时都「就绪」的 app：这两道前置门先于取作品回答，不放行就测不到锁。
class _Model extends BookMetaTestModel {
  _Model(super.db, super.prefs, super.thumbs);

  @override
  final GlobalKey<NavigatorState> navigatorKey = const _NavigatorKey();

  @override
  Locale get appLocale => const Locale('ja');

  @override
  final PackageInfo packageInfo = PackageInfo(
    appName: 'fushi',
    packageName: 'fushi',
    version: '1.0.0',
    buildNumber: '1',
  );

  @override
  VideoScrapeRuntime? get videoScrapeRuntime => _runtime;
  late final VideoScrapeRuntime _runtime = VideoScrapeRuntime.forApp(this);
}

class _NavigatorKey extends GlobalKey<NavigatorState> {
  const _NavigatorKey() : super.constructor();

  @override
  NavigatorState? get currentState => _Navigator();
}

class _Navigator extends Fake implements NavigatorState {
  @override
  String toString({DiagnosticLevel minLevel = DiagnosticLevel.info}) =>
      '_Navigator';
}

class _ContainerRef implements WidgetRef {
  _ContainerRef(this._container);

  final ProviderContainer _container;

  @override
  T read<T>(ProviderListenable<T> provider) => _container.read(provider);

  @override
  void invalidate(ProviderOrFamily provider) => _container.invalidate(provider);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}

/// 设置树上随便一个拆得开的节点。
final String _node = fushiSettingsTree.leaves
    .firstWhere((SettingsNode n) => n.diffable)
    .id;

bool _takesWork(FushiOp op) =>
    op.params.any((OpParam q) => _workParams.contains(q.name)) ||
    _workIdPattern.hasMatch(op.route.pattern);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late Directory temp;
  late OpCatalog catalog;
  late ProviderContainer container;
  late PreferencesRepository prefs;

  Future<void> seed() async {
    await seedBook(db, 'plain');
    await seedBook(db, 'locked-book');
    await seedBook(db, 'locked-manga');
    await seedBook(db, 'locked-srt-body');
    await db.customStatement(
      "UPDATE epub_books SET format = 'manga' WHERE book_key = 'locked-manga'",
    );
    for (final (String uid, String body) in <(String, String)>[
      ('locked-srt', 'locked-srt-body'),
      ('locked-book-pair', 'locked-book'),
    ]) {
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: uid,
          title: uid,
          srtPath: rootRegistry.toStored(p.join(temp.path, '$uid.srt')),
          importedAt: 1,
          bookKey: Value<String>(body),
        ),
      );
    }
    for (final String uid in <String>['locked-video', 'plain-video']) {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: uid,
          videoPath: rootRegistry.toStored(p.join(temp.path, '$uid.mkv')),
        ),
      );
    }
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'locked-game',
        name: 'locked-game',
        exePath: rootRegistry.toStored(p.join(temp.path, 'g.exe')),
        workdir: rootRegistry.toStored(temp.path),
        addedAt: 1,
      ),
    );
    for (final (int id, String name) in <(int, String)>[
      (7000, 'open'),
      (_lockedCollection, 'secret'),
    ]) {
      await db
          .into(db.mediaCollections)
          .insert(
            MediaCollectionsCompanion.insert(
              id: Value<int>(id),
              name: name,
              createdAt: 1,
            ),
          );
      await db.addToCollection(id, MediaKind.video, 'plain-video');
      await db.addToCollection(
        id,
        MediaKind.epub,
        (await db.resolveEpubBookUid('plain'))!,
      );
    }
    // 点名成员的操作：上锁的作品确实在这个打开着的合集里。
    for (final (MediaKind kind, String key) in <(MediaKind, String)>[
      (MediaKind.epub, (await db.resolveEpubBookUid('locked-book'))!),
      (MediaKind.srt, 'locked-srt'),
      (MediaKind.video, 'locked-video'),
      (MediaKind.game, 'locked-game'),
    ]) {
      await db.addToCollection(7000, kind, key);
    }
    await db.createTag('known', 0xFF000000);
  }

  setUp(() async {
    // 平台门先于取游戏回答；这里要测的是锁，非 Windows 上也放行。
    final bool Function() platform = gameOpsPlatformSupported;
    gameOpsPlatformSupported = () => true;
    addTearDown(() => gameOpsPlatformSupported = platform);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    MediaSource.setDatabase(db);
    temp = await Directory.systemTemp.createTemp('fushi_lock_ops_');
    File(p.join(temp.path, 'image.png')).writeAsBytesSync(fakeJpeg(1));
    File(p.join(temp.path, 'sub.srt')).writeAsStringSync('');
    await seed();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall _) async => temp.path,
        );
    final _Model model = _Model(db, prefs, temp)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: temp);
    container = ProviderContainer(
      overrides: <Override>[
        appProvider.overrideWith((Ref _) => model),
        platformServicesProvider.overrideWithValue(testPlatformServices()),
      ],
    );
    addTearDown(container.dispose);
    final OpContext context = OpContext(ref: _ContainerRef(container));
    catalog = buildAppOpCatalog(context, buildDomainOpRoutes(context));
  });

  tearDown(() async {
    MediaLockSession.instance.resetForTest();
    MediaSource.clearDatabase(db);
    await db.close();
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  });

  /// 一次调用的回答：状态码 + 话，或整份结果。
  Future<String> answer(String op, Map<String, Object?> args) async {
    try {
      final OpInvocation done = await OpInvoker(
        catalog,
      ).invoke(op, args).timeout(const Duration(seconds: 5));
      return jsonEncode(done.result);
    } on CtlFailure catch (e) {
      return '${e.status} ${e.code} ${e.message}';
    } on Object catch (e) {
      return 'THREW ${e.runtimeType} $e';
    }
  }

  String normalize(String s, _Names n, _Work w) => s
      .replaceAll(n.id(w), 'WORK')
      .replaceAll('${n.collection}', 'WORK')
      // 任务号 / 运行号每次都不同。
      .replaceAll(RegExp(r'fill-\d+'), 'fill-N')
      .replaceAll(RegExp(r'"runId":\d+'), '"runId":N');

  test('目录里每个收作品键的操作都有样例或豁免理由', () {
    final Map<String, _Case> cases = _cases(temp);
    final List<String> unlisted = <String>[
      for (final FushiOp op in catalog.ops)
        if (_takesWork(op) &&
            !cases.containsKey(op.id) &&
            !_exempt.containsKey(op.id) &&
            !_exemptPrefixes.keys.any(op.id.startsWith))
          op.id,
    ];
    expect(
      unlisted,
      isEmpty,
      reason:
          '新操作按键取作品：用 CtlLibraryLookup 取行（上锁 = 不存在），再到 _cases 里加样例；'
          '确实不该查锁的在 _exempt 里写明理由',
    );
    final Set<String> ids = <String>{
      for (final FushiOp op in catalog.ops) op.id,
    };
    expect(cases.keys.where((String id) => !ids.contains(id)), isEmpty);
    expect(_exempt.keys.where((String id) => !ids.contains(id)), isEmpty);
  });

  /// 让 [w] 那部作品算上锁的几种锁法。
  Map<String, Future<void> Function()> locksOf(
    _Work w,
  ) => <String, Future<void> Function()>{
    '自己': () => switch (w) {
      _Work.book ||
      _Work.manga => db.setMediaLocked(TagHostKind.epub, _locked.id(w), true),
      _Work.srt => db.setMediaLocked(TagHostKind.srt, _locked.id(w), true),
      _Work.video => db.setMediaLocked(TagHostKind.video, _locked.id(w), true),
      _Work.game => db.setMediaLocked(TagHostKind.game, _locked.id(w), true),
      _Work.collection => db.setMediaLocked(
        TagHostKind.collection,
        collectionTagEntryKey(_lockedCollection),
        true,
      ),
    },
    if (w == _Work.book)
      '配对的字幕书': () =>
          db.setMediaLocked(TagHostKind.srt, 'locked-book-pair', true),
    if (w == _Work.srt)
      '配对的正文书': () =>
          db.setMediaLocked(TagHostKind.epub, 'locked-srt-body', true),
  };

  final Map<String, _Case> all = _cases(Directory.systemTemp);
  for (final String op in all.keys) {
    for (final _Work w in all[op]!.works) {
      test('$op × ${w.name}：上锁与不存在回答一致，解锁后不同', () async {
        final _Case c = _cases(temp)[op]!;
        final String missing = normalize(
          await answer(op, c.args(_missing, w)),
          _missing,
          w,
        );
        expect(
          missing,
          isNot(startsWith('THREW')),
          reason: '样例没走到取作品那一步就炸了，证明不了什么',
        );
        for (final MapEntry<String, Future<void> Function()> lock in locksOf(
          w,
        ).entries) {
          await db.customStatement('DELETE FROM media_locked_flags');
          await lock.value();
          expect(
            normalize(await answer(op, c.args(_locked, w)), _locked, w),
            missing,
            reason: '锁的是${lock.key}',
          );
        }
        if (!c.unlocked) return;
        MediaLockSession.instance.unlock();
        expect(
          normalize(await answer(op, c.args(_locked, w)), _locked, w),
          isNot(missing),
          reason: '解锁后应当取得到',
        );
      });
    }
  }

  Future<Object?> run(String op, Map<String, Object?> args) async =>
      (await OpInvoker(catalog).invoke(op, args)).result;

  Map<String, Object?> asMap(Object? v) => (v! as Map).cast<String, Object?>();

  List<String> keysOf(Object? rows, String field) => <String>[
    for (final Object? r in rows! as List<Object?>) '${asMap(r)[field]}',
  ];

  test('不按键点名的清单里也没有上锁作品：列库、收藏句、合集成员、图谱连接与候选', () async {
    for (final String key in <String>['locked-book', 'plain']) {
      await FavoriteSentenceRepository(db).add(
        FavoriteSentence(
          text: '$key の文',
          bookTitle: key,
          bookKey: key,
          createdAt: DateTime(2026),
        ),
      );
    }
    await db.proposeMediaLink(
      relation: MediaLinkRelation.adaptation,
      from: (kind: MediaLinkKind.book, key: 'plain'),
      to: (kind: MediaLinkKind.videoEpisode, key: 'locked-video'),
      source: 'mal',
      confidence: 0.8,
      reason: 'r',
    );
    Future<List<Object?>> seen() async => <Object?>[
      asMap(await run('library.favorite.list', <String, Object?>{}))['total'],
      keysOf(
        asMap(
          await run('library.collection.get', <String, Object?>{'id': '7000'}),
        )['items'],
        'key',
      ),
      (asMap(
                await run('links.list', <String, Object?>{
                  'endpoint': 'book:plain',
                }),
              )['links']!
              as List<Object?>)
          .length,
      jsonEncode(
        await run('links.candidates', <String, Object?>{
          'kind': 'video_episode',
        }),
      ).contains('locked-video'),
      jsonEncode(
        await run('video.library.files', <String, Object?>{}),
      ).contains('locked-video'),
      jsonEncode(
        await run('library.item.list', <String, Object?>{}),
      ).contains(RegExp('locked-(book|srt|video|game)')),
    ];

    final List<Object?> open = await seen();
    expect(open[0], 2);
    expect(open[1], contains('srt:locked-srt'));
    expect(open.sublist(2), <Object?>[1, true, true, true]);

    // 正文书这边锁配对的字幕书、字幕书那边锁配对的正文书：两个方向都不列。
    await db.setMediaLocked(TagHostKind.srt, 'locked-book-pair', true);
    await db.setMediaLocked(TagHostKind.epub, 'locked-srt-body', true);
    await db.setMediaLocked(TagHostKind.epub, 'locked-book', true);
    await db.setMediaLocked(TagHostKind.video, 'locked-video', true);
    await db.setMediaLocked(TagHostKind.game, 'locked-game', true);
    expect(await seen(), <Object?>[
      1,
      <String>['video:plain-video', 'book:plain'],
      0,
      false,
      false,
      false,
    ]);
  });

  test('否决关联：另一端上锁时与不在库里同一句，不管两者有没有连着', () async {
    await db.proposeMediaLink(
      relation: MediaLinkRelation.adaptation,
      from: (kind: MediaLinkKind.book, key: 'plain'),
      to: (kind: MediaLinkKind.videoEpisode, key: 'locked-video'),
      source: 'mal',
      confidence: 0.8,
      reason: 'r',
    );
    await db.setMediaLocked(TagHostKind.video, 'locked-video', true);
    Future<String> reject(_Names n) async => normalize(
      await answer('links.reject', <String, Object?>{
        'endpoint': 'book:plain',
        'other': _endpoint(n, _Work.video),
      }),
      n,
      _Work.video,
    );
    expect(await reject(_locked), await reject(_missing));
    MediaLockSession.instance.unlock();
    expect(await reject(_locked), isNot(startsWith('404')));
  });

  test('书签 / 收藏句按自己的 id 删：属于上锁作品的当作没有', () async {
    final int mark = await BookmarkRepository(db).addBookmark(
      (await db.resolveEpubBookUid('locked-book'))!,
      Bookmark(
        sectionIndex: 0,
        normCharOffset: 0,
        label: 'l',
        createdAt: DateTime(2026),
      ),
    );
    await FavoriteSentenceRepository(db).add(
      FavoriteSentence(
        text: '文',
        bookTitle: 'locked-book',
        bookKey: 'locked-book',
        createdAt: DateTime(2026),
      ),
    );
    final String favorite = keysOf(
      asMap(
        await run('library.favorite.list', <String, Object?>{}),
      )['favorites'],
      'id',
    ).single;
    await db.setMediaLocked(TagHostKind.epub, 'locked-book', true);
    for (final (String op, String id) in <(String, String)>[
      ('library.bookmark.remove', '$mark'),
      ('library.favorite.remove', favorite),
    ]) {
      expect(
        await answer(op, <String, Object?>{'id': id}),
        startsWith('404'),
        reason: op,
      );
    }
    MediaLockSession.instance.unlock();
    for (final (String op, String id) in <(String, String)>[
      ('library.bookmark.remove', '$mark'),
      ('library.favorite.remove', favorite),
    ]) {
      expect(
        asMap(await run(op, <String, Object?>{'id': id}))['deleted'],
        true,
      );
    }
  });

  test('清空收藏句：上锁作品的留着、不计数，解锁后才清得掉', () async {
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(db);
    for (final String key in <String>['locked-book', 'plain']) {
      await repo.add(
        FavoriteSentence(
          text: '$key の文',
          bookTitle: key,
          bookKey: key,
          createdAt: DateTime(2026),
        ),
      );
    }
    await db.setMediaLocked(TagHostKind.epub, 'locked-book', true);
    Future<Object?> clear() async => asMap(
      await run('library.favorite.clear', <String, Object?>{'confirm': true}),
    )['cleared'];

    expect(await clear(), 1);
    expect((await repo.getAll()).single.bookKey, 'locked-book');
    // 再清一次：回答与「本来就没有收藏句」一样。
    expect(await clear(), 0);
    MediaLockSession.instance.unlock();
    expect(await clear(), 1);
    expect(await repo.getAll(), isEmpty);
  });

  test('上锁的合集占着名字：新建 / 改名撞上时不报出它的 id，也不复用它', () async {
    await db.setMediaLocked(
      TagHostKind.collection,
      collectionTagEntryKey(_lockedCollection),
      true,
    );
    for (final String said in <String>[
      await answer('library.collection.create', <String, Object?>{
        'name': 'secret',
      }),
      await answer('library.collection.rename', <String, Object?>{
        'id': '7000',
        'name': 'secret',
      }),
    ]) {
      expect(said, startsWith('409'));
      expect(said, isNot(contains('$_lockedCollection')));
    }
  });

  test('撤销不看锁：改完名再上锁、排序时合集里有看不见的成员，都能撤回', () async {
    Future<OpUndoStatus> undo(OpInvocation done) async =>
        (await done.op.undo!.revert(
          jsonDecode(jsonEncode(done.undo!.storagePayload))
              as Map<String, Object?>,
        )).status;
    final OpInvocation renamed = await OpInvoker(catalog).invoke(
      'library.item.rename',
      <String, Object?>{'key': 'video:locked-video', 'title': 'new'},
      captureUndo: true,
    );
    await db.setMediaLocked(TagHostKind.video, 'locked-video', true);
    expect(await undo(renamed), OpUndoStatus.done);
    expect(
      (await db.getVideoBookByBookUid('locked-video'))!.title,
      'locked-video',
    );

    Future<List<String>> order() async => <String>[
      for (final MediaCollectionItemRow r in await db.getCollectionItems(7000))
        r.entryKey,
    ];
    final List<String> before = await order();
    final OpInvocation sorted = await OpInvoker(catalog).invoke(
      'library.collection.order',
      <String, Object?>{
        'id': '7000',
        'keys': <String>['book:plain', 'video:plain-video'],
      },
      captureUndo: true,
    );
    expect(await order(), isNot(before));
    expect(await undo(sorted), OpUndoStatus.done);
    expect(await order(), before);
  });

  // ── 不点名作品的清单与任务 ─────────────────────────────────────────────

  /// 上锁那几部在回答里会露出的样子（键、标题、文件名、合集名、正文）。
  final RegExp leak = RegExp('locked-(?:book|manga|srt|video|game)|secret|秘密');

  Future<void> lockAll() async {
    for (final (TagHostKind kind, String key) in <(TagHostKind, String)>[
      (TagHostKind.epub, 'locked-book'),
      (TagHostKind.epub, 'locked-manga'),
      (TagHostKind.epub, 'locked-srt-body'),
      (TagHostKind.srt, 'locked-srt'),
      (TagHostKind.srt, 'locked-book-pair'),
      (TagHostKind.video, 'locked-video'),
      (TagHostKind.game, 'locked-game'),
      (TagHostKind.collection, collectionTagEntryKey(_lockedCollection)),
    ]) {
      await db.setMediaLocked(kind, key, true);
    }
  }

  /// 操作 → 它起的、已经失败的任务号。
  Map<String, String> failedTasks = const <String, String>{};

  /// 每一种后台任务 / 运行记录 / 正在播放都有一条属于上锁作品的。
  Future<void> seedActivity() async {
    final Completer<Map<String, Object?>> attached =
        Completer<Map<String, Object?>>();
    LibraryCtlTaskRegistry.instance.start(
      kind: 'attach',
      key: 'book:locked-book',
      run: (_) => attached.future,
      describe: (Object e) => '$e',
    );
    addTearDown(() => attached.complete(const <String, Object?>{}));
    final CtlOnlineTask novel = CtlOnlineTaskRegistry.instance.start(
      kind: 'novel',
      title: 'locked-book',
      total: 3,
    );
    addTearDown(
      () => CtlOnlineTaskRegistry.instance.finish(novel, status: 'done'),
    );
    final VideoRemoteJob job =
        videoRemoteJobs.start(
            kind: VideoRemoteJobKind.transcribe,
            bookUid: 'locked-video',
          )
          ..onCancel = (() {})
          ..update(phase: 'reading', detail: 'locked-video.mkv');
    addTearDown(() => job.fail('failed', 'x'));

    final _LockedPlayer player = _LockedPlayer();
    videoPlaybackRemotes.register(player);
    addTearDown(() => videoPlaybackRemotes.unregister(player));
    final _LockedReader reader = _LockedReader();
    readerSessionRemotes.register(reader);
    addTearDown(() => readerSessionRemotes.unregister(reader));

    // 失败的任务：报错文字与结果里带着书名、路径。
    final SettingsCliTask peer = SettingsCliTaskRegistry.instance.start(
      kind: kRemoteBookDownloadTaskKind,
      run: (SettingsCliTask t) async {
        t.detail.addAll(<String, Object?>{
          'title': 'locked-book',
          'key': 'book:locked-book',
        });
        throw StateError('locked-book.epub: bad');
      },
    );
    final MangaAudioPackageTask package = MangaAudioPackageTasks.instance.start(
      kind: MangaAudioPackageTaskKind.export,
      path: p.join(temp.path, 'locked-book.fushi'),
      claims: <String>{mangaPackageBookClaim('locked-book')},
      run: (_) async => throw StateError('locked-book.m4b: bad'),
    );
    await Future.wait(<Future<void>>[peer.whenDone, package.whenDone]);
    failedTasks = <String, String>{
      RemoteBookOps.download.id: peer.id.value,
      AudiobookPackageOps.export.id: package.id.value,
    };

    final StreamController<MangaOcrBackgroundEvent> events =
        StreamController<MangaOcrBackgroundEvent>();
    container
        .read(mangaOcrJobRegistryProvider)
        .start(
          job: MangaOcrBackgroundJob(
            bookKey: 'locked-manga',
            managedDirectory: p.join(temp.path, 'secret-volume'),
            engine: MangaOcrEngineId.localOnnx,
            events: events.stream,
            title: 'locked-manga',
          ),
          mangaJsonPath: p.join(temp.path, 'manga.json'),
        );

    await db
        .into(db.mangaDownloadJobs)
        .insert(
          MangaDownloadJobsCompanion.insert(
            jobId: 'dl-1',
            kind: 'chapter',
            bookKey: 'locked-manga',
            chapterKey: 'c1',
            runtime: 'mihon',
            title: 'locked-manga',
            chapterTitle: '秘密の章',
            status: const Value<String>('paused'),
            createdAt: 1,
            updatedAt: 1,
          ),
        );

    final int runId = await db
        .into(db.libraryOrganizeRuns)
        .insert(
          LibraryOrganizeRunsCompanion.insert(
            domain: 'books',
            trigger: 'manual',
            startedAt: 1,
            status: 'done',
          ),
        );
    for (final (String kind, String name, Map<String, Object?> payload)
        in <(String, String, Map<String, Object?>)>[
          (
            'add_members',
            'open',
            <String, Object?>{
              'members': <Object?>[
                <String, Object?>{
                  't': 'epub',
                  'k': await db.resolveEpubBookUid('locked-book'),
                },
              ],
            },
          ),
          ('create', 'secret', const <String, Object?>{}),
          (
            'proposal',
            'open',
            <String, Object?>{
              'proposal': 'removeMembers',
              'state': 'pending',
              'members': <Object?>[
                <String, Object?>{
                  't': 'video',
                  'k': 'locked-video',
                  'title': 'locked-video',
                },
              ],
            },
          ),
        ]) {
      await db
          .into(db.libraryOrganizeChanges)
          .insert(
            LibraryOrganizeChangesCompanion.insert(
              runId: runId,
              kind: kind,
              collectionName: name,
              collectionType: 'series',
              source: 'ai',
              confidence: 'high',
              payloadJson: jsonEncode(payload),
            ),
          );
    }
    await prefs.setLibraryCurateState(
      LibraryCurateState(
        runs: <LibraryCurateRun>[
          LibraryCurateRun(
            id: 1,
            trigger: LibraryCurateTrigger.manual,
            startedAt: 1,
            status: LibraryCurateRunStatus.done,
            target: 'locked-video',
            stages: const <LibraryCurateStageResult>[],
            pendingItems: <LibraryCuratePendingItem>[
              const LibraryCuratePendingItem(
                stage: LibraryCurateStage.scrapeBooks,
                kind: 'book_scrape_pending',
                title: 'locked-book',
                ref: 'book:locked-book',
              ),
            ],
          ),
        ],
      ).encode(),
    );
    final bool Function() asr = audiobookCtlAsrSupported;
    audiobookCtlAsrSupported = () => true;
    addTearDown(() => audiobookCtlAsrSupported = asr);
    File(AppStorageArea.audiobookTranscribeJobs.pathUnder(temp.path))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<Object?>[
          <String, Object?>{
            'id': 'tj-1',
            'title': 'locked-book',
            'audioPaths': <String>[p.join(temp.path, 'a.mp3')],
            'targetBookKey': 'locked-book',
            'createdAt': 1,
            'updatedAt': 1,
            'status': 'failed',
            'error': 'locked-book.mp3: bad',
          },
        ]),
      );
  }

  /// 不给参数就能读的操作：清单、任务、状态、正在播放。
  List<FushiOp> overviews() => <FushiOp>[
    for (final FushiOp op in catalog.ops)
      if ((op.risk == OpRisk.read || op.route.method == 'GET') &&
          !op.route.pattern.contains(':') &&
          !op.params.any((OpParam q) => q.required))
        op,
  ];

  Future<Map<String, String>> readAll() async => <String, String>{
    for (final FushiOp op in overviews())
      op.id: await answer(op.id, const <String, Object?>{}),
  };

  test('目录里每个不点名就能读的操作：上锁后不带出上锁作品，新加的没登记就红', () async {
    await seedActivity();
    final Map<String, String> open = await readAll();
    final Set<String> showing = <String>{
      for (final MapEntry<String, String> e in open.entries)
        if (leak.hasMatch(e.value)) e.key,
    };
    expect(
      <String>[
        for (final String id in open.keys)
          if (!showing.contains(id) &&
              !_noWorks.containsKey(id) &&
              !_noWorksPrefixes.keys.any(id.startsWith))
            '$id  ${open[id]!.substring(0, open[id]!.length.clamp(0, 160))}',
      ],
      isEmpty,
      reason:
          '新的清单 / 状态类操作：回答里会带作品的，用 CtlLockedWorks.row 遮上锁的，并在 '
          'seedActivity 里播一条属于上锁作品的；不带作品的在 _noWorks 里写明理由',
    );
    expect(
      _noWorks.keys.where(
        (String id) => !open.containsKey(id) || showing.contains(id),
      ),
      isEmpty,
      reason: '登记过期：操作没了，或它其实带作品',
    );

    await lockAll();
    final Map<String, String> locked = await readAll();
    expect(<String>[
      for (final MapEntry<String, String> e in locked.entries)
        if (leak.hasMatch(e.value)) '${e.key}  ${e.value}',
    ], isEmpty);

    MediaLockSession.instance.unlock();
    final Map<String, String> again = await readAll();
    expect(
      <String>[
        for (final String id in showing)
          if (!leak.hasMatch(again[id]!)) id,
      ],
      isEmpty,
      reason: '解锁后与没上锁时一样看得见',
    );
  });

  test('上锁作品的后台任务照列、只剩状态，拿清单给的句柄照样取消得了', () async {
    await seedActivity();
    await lockAll();
    const Map<String, String> lists = <String, String>{
      'library.audiobook.tasks': 'tasks',
      'library.audiobook.jobs': 'jobs',
      'library.ocr.status': 'jobs',
      'online.task.list': 'tasks',
      'online.manga-download.list': 'jobs',
      'video.job.list': 'jobs',
      'task.list': 'tasks',
    };
    final Map<String, Map<String, Object?>> rows =
        <String, Map<String, Object?>>{};
    for (final MapEntry<String, String> e in lists.entries) {
      final List<Object?> all =
          asMap(await run(e.key, const <String, Object?>{}))[e.value]!
              as List<Object?>;
      final Map<String, Object?> row = rows[e.key] = asMap(
        all.lastWhere((Object? r) => asMap(r)['locked'] == true),
      );
      expect(row['title'], kCtlLockedWorkTitle, reason: e.key);
      expect(row['status'] ?? row['state'], isNotNull, reason: e.key);
    }
    Future<Map<String, Object?>> act(
      String op,
      Map<String, Object?> args,
    ) async => asMap(await run(op, args));
    String idOf(String list) => '${rows[list]!['id']}';

    expect(
      (await act('library.audiobook.task-cancel', <String, Object?>{
        'id': idOf('library.audiobook.tasks'),
      }))['cancelRequested'],
      isTrue,
    );
    expect(
      (await act('online.task.cancel', <String, Object?>{
        'id': idOf('online.task.list'),
      }))['cancelRequested'],
      isTrue,
    );
    expect(
      (await act('video.job.cancel', <String, Object?>{
        'id': idOf('video.job.list'),
      }))['locked'],
      isTrue,
    );

    // OCR 没有任务号，用代号；代号取消得了任务，但问不出作品内容。
    final String handle = '${rows['library.ocr.status']!['key']}';
    expect(handle, isNot(matches(leak)));
    expect(
      await answer('library.item.get', <String, Object?>{'key': handle}),
      isNot(contains('locked-manga')),
    );
    expect(
      (await act('library.ocr.cancel', <String, Object?>{
        'key': handle,
      }))['cancelled'],
      isTrue,
    );

    // 按键问上锁作品的下载 = 没有；按清单给的代号问才列。
    Future<int> downloads(Object? book) async =>
        ((await act('online.manga-download.list', <String, Object?>{
                  'book': book,
                }))['jobs']!
                as List<Object?>)
            .length;
    expect(await downloads('locked-manga'), 0);
    expect(await downloads(rows['online.manga-download.list']!['bookKey']), 1);
  });

  test('长任务读数的一句话说明也不带出上锁作品（报错里有书名和路径）', () async {
    await seedActivity();
    Future<OpTaskStatus> Function(String) reader(String id) =>
        catalog.ops.firstWhere((FushiOp op) => op.id == id).taskStatus!;
    for (final MapEntry<String, String> e in failedTasks.entries) {
      expect(
        (await reader(e.key)(e.value)).summary,
        contains('locked-book'),
        reason: '${e.key}：没上锁时报错照给，否则下面的断言没有意义',
      );
    }
    await lockAll();
    for (final MapEntry<String, String> e in failedTasks.entries) {
      final OpTaskStatus status = await reader(e.key)(e.value);
      expect(status.terminal, isTrue, reason: e.key);
      expect(status.summary, isNot(matches(leak)), reason: e.key);
      expect(jsonEncode(status.data), isNot(matches(leak)), reason: e.key);
    }
  });

  test('正在播放 / 阅读的是上锁作品：只报状态、照样能控制，读内容的不给；中途上锁也撤得回', () async {
    await seedActivity();
    final OpInvocation rate = await OpInvoker(catalog).invoke(
      'playback.rate',
      <String, Object?>{'rate': 1.5},
      captureUndo: true,
    );
    await lockAll();
    final Map<String, Object?> now = asMap(
      await run('playback.status', const <String, Object?>{}),
    );
    expect(now['title'], kCtlLockedWorkTitle);
    expect(now['speed'], 1.5);
    expect(now.containsKey('cue'), isFalse);
    expect(
      asMap(await run('video.player.volume', <String, Object?>{'volume': 30})),
      <String, Object?>{'volume': 30.0},
    );
    for (final String op in <String>[
      'video.player.subtitle.list',
      'video.player.audio.list',
    ]) {
      expect(
        await answer(op, const <String, Object?>{}),
        startsWith('409'),
        reason: op,
      );
    }
    final OpUndoOutcome undone = await rate.op.undo!.revert(
      jsonDecode(jsonEncode(rate.undo!.storagePayload)) as Map<String, Object?>,
    );
    expect(undone.status, OpUndoStatus.done);
    expect(
      asMap(await run('playback.status', const <String, Object?>{}))['speed'],
      1.0,
    );
    final Map<String, Object?> reading = asMap(
      await run('library.reader.status', const <String, Object?>{}),
    );
    expect(reading['title'], kCtlLockedWorkTitle);
    expect(reading['page'], 3);
  });
}

/// 不点名就能读、回答里不会有作品的操作。
const Map<String, String> _noWorks = <String, String>{};
const Map<String, String> _noWorksPrefixes = <String, String>{};

/// 正在放上锁视频的播放页。
class _LockedPlayer
    implements
        VideoPlaybackRemote,
        VideoPlayerRemoteControl,
        VideoDiscRemoteControl {
  double _rate = 1;

  @override
  String get activeBookUid => 'locked-video';

  @override
  VideoPlaybackSnapshot snapshot() => VideoPlaybackSnapshot(
    title: 'locked-video',
    bookUid: activeBookUid,
    positionMs: 1000,
    durationMs: 9000,
    playing: true,
    speed: _rate,
    cue: '秘密の台詞',
    volume: 50,
    subtitleSource: '/v/locked-video.srt',
  );

  @override
  VideoDiscSessionSnapshot discSession() => const VideoDiscSessionSnapshot(
    bookUid: 'locked-video',
    title: 'locked-video',
    discType: VideoDiscType.bluray,
    remote: false,
    navigationSupported: true,
    menuStarting: false,
    menuActive: true,
    titleReady: true,
  );

  @override
  Future<void> setRate(double rate) async => _rate = rate;

  @override
  Future<double> setVolume(double volume) async => volume;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}

/// 正在读上锁漫画的阅读页。
class _LockedReader implements ReaderSessionRemote {
  @override
  ReaderSessionSnapshot snapshot() => const ReaderSessionSnapshot(
    kind: ReaderSessionKind.manga,
    bookKey: 'locked-manga',
    title: 'locked-manga',
    contentReady: true,
    pageIndex: 2,
    pageCount: 10,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}
