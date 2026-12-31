// tests-for-changes: fushi/lib/src/ops/ctl_locked_works.dart

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/ctl_online_downloads.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';

void main() {
  late FushiDatabase db;
  late CtlLockedWorks locked;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/a: b',
        title: '秘密の一話',
        videoPath: '/v/a.mkv',
      ),
    );
    await db.setMediaLocked(TagHostKind.video, 'video/a: b', true);
    locked = await CtlLockedWorks.load(db);
  });
  tearDown(() => db.close());

  test('键、带前缀的键、标题都认；没点名的行原样', () {
    for (final Object? said in <Object?>[
      'video/a: b',
      'video:video/a: b',
      'video_episode:video/a: b',
      'video\u0000video/a: b',
      '秘密の一話',
      <String, Object?>{
        'nested': <Object?>['x', 'video/a: b'],
      },
    ]) {
      expect(locked.names(said), isTrue, reason: '$said');
    }
    final Map<String, Object?> open = <String, Object?>{
      'title': 'open',
      'error': 'boom',
    };
    expect(locked.row(open), same(open));
  });

  test('白名单：没登记的字段（路径、报错、以后新加的）默认不给', () {
    final Map<String, Object?> row = locked.row(<String, Object?>{
      'id': 't1',
      'status': 'running',
      'progress': 0.5,
      'bookUid': 'video/a: b',
      'title': '秘密の一話',
      'error': '/v/a.mkv: bad',
      'brandNew': '/v/a.mkv',
    });
    expect(row.keys, <String>[
      'id',
      'status',
      'progress',
      'bookUid',
      'title',
      'locked',
    ]);
    expect(row['title'], kCtlLockedWorkTitle);
    final String handle = '${row['bookUid']}';
    expect(handle, isNot(contains('video/a')));
    // 同一部作品代号不变，撤销认得出是同一部；没解析过的字符串不当代号。
    expect(
      locked.row(<String, Object?>{'key': 'video:video/a: b'})['key'],
      handle,
    );
    expect(CtlLockedWorks.sameWork(handle, 'video:video/a: b'), isTrue);
    expect(CtlLockedWorks.sameWork(handle, 'video:other'), isFalse);
    expect(CtlLockedWorks.keyOfHandle('video/a: b'), isNull);
  });

  test('任务号就是作品键的下载（剧集 / 互联视频）：号换成代号，按号管理时认得回来', () {
    final Map<String, Object?> row = locked.row(
      ctlEpisodeDownloadTaskJson(
        const InterconnectDownloadTask(
          id: 'video/a: b',
          title: 'x',
          kind: InterconnectDownloadKind.video,
          status: InterconnectDownloadStatus.running,
          progress: 0.1,
        ),
        canPause: true,
        canRestart: false,
      ),
    );
    expect(row['locked'], isTrue);
    expect('${row['id']}', isNot(contains('video/a')));
    expect(CtlLockedWorks.idOf('${row['id']}'), 'video/a: b');
    expect(CtlLockedWorks.idOf('plain'), 'plain');
    expect(row['canPause'], isTrue);
  });

  test('交给外部 AI 判断的那一份：问完之后才上锁的只剩份号', () {
    final Map<String, Object?> page = locked.aiPending(<String, Object?>{
      kAiPendingKey: <Object?>[
        <String, Object?>{
          'n': 1,
          'question': '秘密の一話 は何?',
          'input': <String, Object?>{'subject': 'video/a: b'},
        },
        <String, Object?>{
          'n': 2,
          'question': 'open?',
          'input': <String, Object?>{'subject': 'video/open'},
        },
      ],
    });
    final List<Object?> items = page[kAiPendingKey]! as List<Object?>;
    expect(items.first, <String, Object?>{
      'n': 1,
      'title': kCtlLockedWorkTitle,
      'locked': true,
    });
    expect((items.last! as Map)['question'], 'open?');
  });
}
