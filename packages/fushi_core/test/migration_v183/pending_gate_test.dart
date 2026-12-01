import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fixture_db.dart';

/// 生产口径的升级门（设计 §2.2）在真实发版 fixture 上：登记表里还有 `PendingSegment`
/// 时，按生产规则（不放行未实现段）打开 v182 / 最老的 v104 库必须抛
/// [Batch3IncompleteError]，库文件逐字节不动（182 以前的旧阶梯也一步都不跑）。全部段
/// 实现后同一口径必须能升到底。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v183_gate_'));
  tearDown(() => deleteTempDir(tmp));

  for (final ReleaseFixture fixture in ReleaseFixture.values) {
    test(
      '${fixture.releaseTag}（schema ${fixture.schemaVersion}）按生产规则开库',
      () async {
        final Directory dir = Directory(p.join(tmp.path, fixture.name))
          ..createSync();
        final String dbPath = materializeFixture(fixture, dir);
        final List<int> before = File(dbPath).readAsBytesSync();
        final Future<void> open = openWithCurrentCode(
          dir,
          hostContext: DatabaseHostContext.forTests(
            allowPendingV183Segments: false,
          ),
        );

        if (pendingV183Segments().isEmpty) {
          await open;
          expect(readUserVersion(dbPath), 183);
          return;
        }
        await expectLater(
          open,
          throwsA(
            predicate<Object>(
              (Object e) =>
                  e is Batch3IncompleteError ||
                  '$e'.contains('Batch3IncompleteError'),
            ),
          ),
        );
        expect(File(dbPath).readAsBytesSync(), before, reason: '被拒绝的升级动了库');
        expect(readUserVersion(dbPath), fixture.schemaVersion);
      },
    );
  }
}
