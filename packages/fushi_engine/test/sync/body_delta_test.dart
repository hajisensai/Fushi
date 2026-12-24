import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_engine/sync/body_delta.dart';
import 'package:fushi_engine/sync/http_etag.dart';
import 'package:test/test.dart';

// JSON 报文体的增量（`body_delta.dart`）：任何一份还记得的旧正文都能逐字节改成当前正文；
// 认不出、对不上的一律退回整份。

Uint8List _json(Object? value) => utf8.encode(jsonEncode(value));

Map<String, Object?> _row(int id, [Object? v = 0]) => <String, Object?>{
  'uid': 'u$id',
  // 引号、反斜杠、括号、非 ASCII 都在字符串里：切块不能被它们骗到。
  'title': '第$id話 "}],[{" \\',
  'v': v,
};

/// host 一侧：当前正文 + 变更记录。
class _Host {
  BodyHistory? history;
  late Uint8List body;
  late String etag;

  void publish(Uint8List next) {
    body = next;
    etag = weakContentEtag(next);
    history = BodyHistory.record(history, next, etag);
  }
}

int _insertedChars(BodyDelta delta) => delta.ops.whereType<BodyInsert>().fold(
  0,
  (int n, BodyInsert op) => n + op.text.length,
);

void main() {
  BodyDelta wire(BodyDelta delta) => BodyDelta.decode(_json(delta.toJson()))!;

  test('改一行、增一行、删一行：增量只带动过的行，应用后逐字节相同', () {
    final _Host host = _Host();
    final List<Map<String, Object?>> rows = <Map<String, Object?>>[
      for (int i = 0; i < 2000; i++) _row(i),
    ];
    host.publish(
      _json(<String, Object?>{'a': rows, 'b': rows.take(3).toList()}),
    );
    final (Uint8List held, String etag) = (host.body, host.etag);
    rows[700] = _row(700, 1);
    rows.removeAt(900);
    rows.add(_row(5000));
    host.publish(
      _json(<String, Object?>{'a': rows, 'b': rows.take(3).toList()}),
    );

    final BodyDelta delta = wire(host.history!.deltaFrom(etag, host.body)!);
    expect(delta.apply(held, etag: host.etag), host.body);
    expect(_insertedChars(delta), lessThan(200));
    expect(delta.ops.length, lessThan(12));
  });

  test('只换次序也改得对', () {
    final _Host host = _Host();
    final List<Object?> rows = <Object?>[for (int i = 0; i < 50; i++) _row(i)];
    host.publish(_json(rows));
    final (Uint8List held, String etag) = (host.body, host.etag);
    rows.insert(3, rows.removeAt(40));
    host.publish(_json(rows));
    expect(
      wire(
        host.history!.deltaFrom(etag, host.body)!,
      ).apply(held, etag: host.etag),
      host.body,
    );
  });

  test('推上去的行指代请求体，不重发；请求体里没有的照样插入', () {
    final _Host host = _Host();
    host.publish(
      _json(<String, Object?>{
        'a': <Object?>[_row(1), _row(9)],
        'b': <Object?>[],
      }),
    );
    final (Uint8List held, String etag) = (host.body, host.etag);
    // 请求体里它们是各自数组的第一行（没有行首逗号），正文里一个在中间、一个在开头。
    final Uint8List pushed = _json(<String, Object?>{
      'b': <Object?>[_row(4), _row(5)],
      'a': <Object?>[_row(2), _row(3)],
    });
    host.publish(
      _json(<String, Object?>{
        'a': <Object?>[_row(1), _row(2), _row(3), _row(8, 'host'), _row(9)],
        'b': <Object?>[_row(4), _row(5)],
      }),
    );
    final BodyDelta delta = wire(
      host.history!.deltaFrom(etag, host.body, pushed: pushed)!,
    );
    expect(delta.apply(held, etag: host.etag, pushed: pushed), host.body);
    final String inserted = delta.ops
        .whereType<BodyInsert>()
        .map((BodyInsert op) => op.text)
        .join();
    expect(inserted, contains('host'));
    for (final int id in <int>[2, 3, 4, 5]) {
      expect(inserted, isNot(contains('u$id')));
    }
    expect(delta.ops.whereType<BodyPushed>(), hasLength(2));
    // 没有请求体就还原不出来，不会猜。
    expect(delta.apply(held, etag: host.etag), isNull);
  });

  test('不认识的基底、插入太多：回整份', () {
    final _Host host = _Host();
    host.publish(_json(<Object?>[for (int i = 0; i < 50; i++) _row(i)]));
    final String etag = host.etag;
    host.publish(_json(<Object?>[for (int i = 90; i < 150; i++) _row(i)]));
    expect(host.history!.deltaFrom('W/"nope"', host.body), isNull);
    expect(host.history!.deltaFrom(etag, host.body), isNull);
  });

  test('坏步骤、错基底一律 null，不抛', () {
    final Uint8List base = _json(<Object?>[_row(1), _row(2)]);
    final String etag = weakContentEtag(base);
    BodyDelta? parse(Object? ops) =>
        BodyDelta.fromJson(<String, Object?>{'ops': ops});
    expect(parse(<Object?>[base.length])!.apply(base, etag: etag), base);
    for (final Object? ops in <Object?>[
      <Object?>[base.length + 1],
      <Object?>[base.length - 1],
      <Object?>[-base.length - 1],
      <Object?>[],
      <Object?>[base.length, 'x'],
      <Object?>[
        base.length,
        <int>[-1, 5],
      ],
      <Object?>[
        base.length,
        <int>[0, 1 << 62],
      ],
    ]) {
      expect(
        parse(ops)!.apply(base, etag: etag, pushed: Uint8List(8)),
        isNull,
        reason: '$ops',
      );
    }
    for (final Object? ops in <Object?>[
      null,
      5,
      <Object?>[0],
      <Object?>[null],
      <Object?>[
        <int>[1],
      ],
      <Object?>[<String, Object?>{}],
    ]) {
      expect(parse(ops), isNull, reason: '$ops');
    }
    expect(BodyDelta.decode(utf8.encode('nope')), isNull);
    expect(BodyDelta.decode(Uint8List.fromList(<int>[0xff])), isNull);
  });

  test('记录有上限：版本数、删掉的块都不无限长；丢掉的老版本不再认识', () {
    final _Host host = _Host();
    host.publish(_json(<Object?>[_row(0)]));
    final String first = host.etag;
    for (int i = 1; i < 3000; i++) {
      host.publish(_json(<Object?>[_row(i), _row(i + 1)]));
    }
    expect(host.history!.versions, BodyHistory.maxVersions);
    expect(host.history!.chunks, lessThan(BodyHistory.minDeadChunks + 10));
    expect(host.history!.knows(first), isFalse);

    // 一次换掉一大批：只丢掉超额的那些版本，当前版本永远在。
    host.publish(_json(<Object?>[for (int i = 0; i < 5000; i++) _row(i, 'x')]));
    host.publish(_json(<Object?>[_row(1)]));
    expect(host.history!.chunks, lessThan(BodyHistory.minDeadChunks + 10));
    expect(host.history!.knows(host.etag), isTrue);
  });

  for (int seed = 0; seed < 8; seed++) {
    test('随机：多个 client 停在不同的旧版本，随时改得到最新（种子 $seed）', () {
      final Random random = Random(seed);
      final List<List<Map<String, Object?>>> families =
          <List<Map<String, Object?>>>[
            for (int f = 0; f < 3; f++)
              <Map<String, Object?>>[for (int i = 0; i < 40; i++) _row(i)],
          ];
      Uint8List render() => _json(<String, Object?>{
        'version': 1,
        for (int f = 0; f < 3; f++) 'f$f': families[f],
      });
      _Host host = _Host()..publish(render());
      final List<(Uint8List, String)> clients = <(Uint8List, String)>[
        for (int c = 0; c < 4; c++) (host.body, host.etag),
      ];
      int partial = 0;
      int whole = 0;
      Uint8List? pushed;
      for (int step = 0; step < 300; step++) {
        final List<Map<String, Object?>> rows = families[random.nextInt(3)];
        pushed = null;
        switch (random.nextInt(12)) {
          case 0 when rows.isNotEmpty:
            rows.removeAt(random.nextInt(rows.length));
          case 1 when rows.length > 1:
            rows.insert(
              random.nextInt(rows.length - 1),
              rows.removeAt(random.nextInt(rows.length)),
            );
          case 2: // 重复行。
            if (rows.isNotEmpty) rows.add(rows[random.nextInt(rows.length)]);
          case 3: // 整体重算。
            if (random.nextInt(6) == 0) {
              for (int i = 0; i < rows.length; i++) {
                rows[i] = _row(random.nextInt(60), 'r$step');
              }
            }
          case 4: // 对端推了一批。
            final List<Map<String, Object?>> batch = <Map<String, Object?>>[
              for (int i = 0; i < 1 + random.nextInt(5); i++)
                _row(1000 + step * 10 + i, 'p'),
            ];
            pushed = _json(<String, Object?>{'f': batch});
            rows.insertAll(random.nextInt(rows.length + 1), batch);
          case 5: // host 重启：记录没了。
            if (random.nextInt(8) == 0) host = _Host();
          case _:
            final Map<String, Object?> row = _row(random.nextInt(60), step);
            if (rows.isEmpty || random.nextBool()) {
              rows.insert(random.nextInt(rows.length + 1), row);
            } else {
              rows[random.nextInt(rows.length)] = row;
            }
        }
        host.publish(render());
        for (int c = 0; c < clients.length; c++) {
          // 越往后的 client 越懒，停在越老的版本上。
          if (random.nextInt(1 << (2 * c)) != 0) continue;
          final (Uint8List held, String etag) = clients[c];
          final BodyDelta? delta = host.history!.deltaFrom(
            etag,
            host.body,
            pushed: pushed,
          );
          if (delta == null) {
            whole++;
          } else {
            partial++;
            expect(
              wire(delta).apply(held, etag: host.etag, pushed: pushed),
              host.body,
              reason: '种子 $seed 第 $step 步 client $c',
            );
          }
          clients[c] = (host.body, host.etag);
        }
      }
      expect(partial, greaterThan(whole * 3));
    });
  }
}
