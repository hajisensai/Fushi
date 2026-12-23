// 成批解析真实路径：结果必须与逐条 resolveRealPathIdentity 相同（尤其末级本身是链接时），
// 问盘次数按目录而不是按文件算。
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/storage/real_path_resolver.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  final List<String> asked = <String>[];
  int inFlight = 0;
  int peak = 0;

  Future<ResolvedPathIdentity> counting(String path) async {
    asked.add(path);
    inFlight++;
    if (inFlight > peak) peak = inFlight;
    await Future<void>.delayed(Duration.zero);
    try {
      return await resolveRealPathIdentity(path);
    } finally {
      inFlight--;
    }
  }

  setUp(() async {
    asked.clear();
    inFlight = 0;
    peak = 0;
    temp = await Directory.systemTemp.createTemp('fushi-real-path-');
  });
  tearDown(() => temp.delete(recursive: true));

  String touch(String path) {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    return path;
  }

  test('同目录的多条只问一次目录；末级是链接的、不在的、目录是链接的都与逐条解析一致', () async {
    final String lib = p.join(temp.path, 'lib');
    final List<String> plain = <String>[
      for (int i = 0; i < 20; i++) touch(p.join(lib, 'ep$i.mkv')),
    ];
    final String elsewhere = touch(p.join(temp.path, 'other', '真身.mkv'));
    final String fileLink = p.join(lib, 'link.mkv');
    Link(fileLink).createSync(elsewhere);
    final String dirLink = p.join(temp.path, 'alias');
    Link(dirLink).createSync(lib);
    final String gone = p.join(lib, 'gone.mkv');
    final List<String> all = <String>[
      ...plain,
      fileLink,
      gone,
      p.join(dirLink, 'ep3.mkv'),
      p.join(dirLink, 'link.mkv'),
    ];

    final RealPathResolver resolver = RealPathResolver(resolveOne: counting);
    await resolver.resolveAll(all);
    // lib：目录 + 链接 + 不在的；alias：目录 + 链接。
    expect(asked, hasLength(5));
    for (final String path in all) {
      expect(
        resolver.identityOf(path),
        await resolveRealPathIdentity(path),
        reason: path,
      );
    }
    expect(
      resolver.identityOf(fileLink)?.key,
      resolver.identityOf(p.join(dirLink, 'link.mkv'))?.key,
    );
    expect(asked, hasLength(5), reason: '读结果不再问盘');
  });

  test('不同目录之间并发，但不超过上限', () async {
    final RealPathResolver resolver = RealPathResolver(
      concurrency: 4,
      resolveOne: counting,
    );
    await resolver.resolveAll(<String>[
      for (int i = 0; i < 30; i++) touch(p.join(temp.path, 'm$i', 'a.mkv')),
    ]);
    expect(asked, hasLength(30));
    expect(peak, inInclusiveRange(2, 4));
  });

  test('目录够不着时里面的只问一次', () async {
    final String target = p.join(temp.path, 'drive');
    Directory(target).createSync();
    final String mount = p.join(temp.path, 'mount');
    Link(mount).createSync(target);
    Directory(target).deleteSync();
    final RealPathResolver resolver = RealPathResolver(resolveOne: counting);
    final List<String> paths = <String>[
      for (int i = 0; i < 50; i++) p.join(mount, 'ep$i.mkv'),
    ];
    await resolver.resolveAll(paths);
    expect(asked, hasLength(2));
    for (final String path in paths) {
      expect(
        resolver.identityOf(path)?.kind,
        PathIdentityKind.unresolvable,
        reason: path,
      );
    }
  });

  test('整个网络共享都不在时不再逐条去等', () async {
    final RealPathResolver resolver = RealPathResolver(
      concurrency: 1,
      resolveOne: (String path) async {
        asked.add(path);
        return (kind: PathIdentityKind.unresolvable, key: null);
      },
    );
    // 没有这个盘符；POSIX 上根恒在，短路不适用。
    await resolver.resolveAll(<String>[
      for (int i = 0; i < 20; i++) '${_freeDriveLetter()}:\\m$i\\a.mkv',
    ]);
    expect(asked, hasLength(1));
  }, testOn: 'windows');

  test('再核一次：与候选同名的、改了名的链接、新路径重新问盘，其余沿用', () async {
    final String candidate = touch(p.join(temp.path, 'a', 'Movie.mkv'));
    final String sameName = touch(p.join(temp.path, 'b', 'movie.MKV'));
    final String other = touch(p.join(temp.path, 'c', 'other.mkv'));
    final String renamed = p.join(temp.path, 'd', 'renamed.mkv');
    Directory(p.dirname(renamed)).createSync();
    Link(renamed).createSync(other);
    final RealPathResolver first = RealPathResolver(resolveOne: counting);
    await first.resolveAll(<String>[candidate, sameName, other, renamed]);
    asked.clear();
    // 两次之间链接改指了候选。
    Link(renamed).updateSync(candidate);
    final String added = touch(p.join(temp.path, 'e', 'new.mkv'));

    final RealPathResolver again = first.recheck(<String>[candidate]);
    await again.resolveAll(<String>[
      candidate,
      sameName,
      other,
      renamed,
      added,
    ]);
    expect(asked.toSet(), <String>{candidate, sameName, renamed, added});
    expect(again.identityOf(renamed)?.key, again.identityOf(candidate)?.key);
    expect(again.identityOf(other), first.identityOf(other));
  });

  test('空串与相对路径不问盘', () async {
    final RealPathResolver resolver = RealPathResolver(resolveOne: counting);
    await resolver.resolveAll(<String>['', 'a/b.mkv']);
    expect(
      (await resolver.resolve('a/b.mkv')).kind,
      PathIdentityKind.unresolvable,
    );
    expect(asked, isEmpty);
  });
}

String _freeDriveLetter() => 'ZYXWVUTSRQPONMLKJIHG'
    .split('')
    .firstWhere((String letter) => !Directory('$letter:\\').existsSync());
