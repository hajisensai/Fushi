import 'package:fushi_engine/srs/sync2/srs_ingest_pace.dart';
import 'package:test/test.dart';

void main() {
  const Duration target = SrsIngestPace.target;

  test('快的机器逐片放大（一次最多翻倍）到上限，慢的留在下限', () {
    final SrsIngestPace fast = SrsIngestPace();
    final List<int> seen = <int>[fast.items];
    for (int i = 0; i < 7; i++) {
      fast.record(spent: fast.items, took: const Duration(milliseconds: 1));
      seen.add(fast.items);
    }
    expect(seen, <int>[256, 512, 1024, 2048, 4096, 8192, 16384, 16384]);

    final SrsIngestPace slow = SrsIngestPace();
    slow.record(spent: 256, took: target * 5);
    expect(slow.items, kSrsIngestSliceMin);
  });

  test('放大之后超时：按实测速率缩回，一片贴着目标用时', () {
    final SrsIngestPace p = SrsIngestPace();
    p.record(spent: 256, took: target ~/ 8);
    p.record(spent: 512, took: target ~/ 8);
    expect(p.items, 1024);
    p.record(spent: 1024, took: target * 2);
    expect(p.items, 512);
  });

  test('没做满又没超时的一片（批到头了）不改大小；没做满却超时的照样缩', () {
    final SrsIngestPace p = SrsIngestPace();
    p.record(spent: 256, took: target ~/ 8);
    p.record(spent: 512, took: target ~/ 8);
    p.record(spent: 3, took: const Duration(milliseconds: 1));
    p.record(spent: 0, took: target * 9);
    expect(p.items, 1024);
    p.record(spent: 600, took: target * 2);
    expect(p.items, 300);
  });
}
