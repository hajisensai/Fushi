import 'dart:io';

import 'package:fushi_engine/pdf/pdf_raster.dart';
import 'package:test/test.dart';

/// 整本栅格化流水线 [runPdfRasterPipeline] 的不变式：任何退出路径都先排空在途的后台写入，
/// 调用方（`BookFormatRebuild`）失败后立刻清 staging 时不会撞上还在写的 isolate。
void main() {
  /// 写一页要 [delay]，期间计入 [active]；返回时 [active] 应为 0。
  ({
    Future<void> Function(int pixels, int page) write,
    List<int> active,
    List<int> finished,
  })
  slowWriter(Duration delay) {
    final List<int> active = <int>[0];
    final List<int> finished = <int>[];
    Future<void> write(int pixels, int page) async {
      active[0]++;
      await Future<void>.delayed(delay);
      active[0]--;
      finished.add(page);
    }

    return (write: write, active: active, finished: finished);
  }

  test('render 直接抛：先等在途写入落完再抛 PdfRasterException，原异常作 cause', () async {
    final w = slowWriter(const Duration(milliseconds: 80));
    await expectLater(
      runPdfRasterPipeline<int>(
        total: 5,
        maxInFlight: 3,
        render: (int i) async {
          if (i == 2) throw const FormatException('page 3 is broken');
          return i;
        },
        write: w.write,
      ),
      throwsA(
        isA<PdfRasterException>().having(
          (PdfRasterException e) => e.cause,
          'cause',
          isA<FormatException>(),
        ),
      ),
    );
    expect(w.active.single, 0, reason: '返回时不能还有写入在途');
    expect(w.finished, unorderedEquals(<int>[0, 1]));
  });

  test('render 返回 null：同样先排空再抛 PdfRasterException', () async {
    final w = slowWriter(const Duration(milliseconds: 80));
    await expectLater(
      runPdfRasterPipeline<int>(
        total: 5,
        maxInFlight: 3,
        render: (int i) async => i == 1 ? null : i,
        write: w.write,
      ),
      throwsA(
        isA<PdfRasterException>().having(
          (PdfRasterException e) => e.cause,
          'cause',
          isNull,
        ),
      ),
    );
    expect(w.active.single, 0);
    expect(w.finished, <int>[0]);
  });

  test('某页写入失败：不再渲染后续页，排空后抛 PdfRasterException，原异常作 cause', () async {
    final List<int> rendered = <int>[];
    await expectLater(
      runPdfRasterPipeline<int>(
        total: 10,
        maxInFlight: 1,
        render: (int i) async {
          rendered.add(i);
          return i;
        },
        write: (int pixels, int page) async {
          if (page == 1) throw const FileSystemException('disk full');
        },
      ),
      throwsA(
        isA<PdfRasterException>().having(
          (PdfRasterException e) => e.cause,
          'cause',
          isA<FileSystemException>(),
        ),
      ),
    );
    expect(rendered, <int>[0, 1]);
  });

  // 加载失败（`NativeLibraryUnavailableError`）与编程错误是 [Error]：同样先排空，再原样抛出，
  // 不包成「这本 PDF 转不了」的 [PdfRasterException]。
  test('render 抛 Error：先排空在途写入，再原样抛出', () async {
    final w = slowWriter(const Duration(milliseconds: 80));
    await expectLater(
      runPdfRasterPipeline<int>(
        total: 5,
        maxInFlight: 3,
        render: (int i) async {
          if (i == 2) throw StateError('encoder library missing');
          return i;
        },
        write: w.write,
      ),
      throwsA(isA<StateError>()),
    );
    expect(w.active.single, 0, reason: '返回时不能还有写入在途');
    expect(w.finished, unorderedEquals(<int>[0, 1]));
  });

  test('某页写入抛 Error：排空后原样抛出，不包成 PdfRasterException', () async {
    final List<int> rendered = <int>[];
    await expectLater(
      runPdfRasterPipeline<int>(
        total: 10,
        maxInFlight: 1,
        render: (int i) async {
          rendered.add(i);
          return i;
        },
        write: (int pixels, int page) async {
          if (page == 1) throw StateError('encoder library missing');
        },
      ),
      throwsA(isA<StateError>()),
    );
    expect(rendered, <int>[0, 1]);
  });

  // render 端与 write 端同一口径：只有 [Exception] 包成 [PdfRasterException]，抛出的既不是
  // [Exception] 也不是 [Error] 的对象两端都原样抛出。
  test('render / write 抛非 Exception 的对象：两端一样原样抛出', () async {
    await expectLater(
      runPdfRasterPipeline<int>(
        total: 3,
        maxInFlight: 1,
        render: (int i) async {
          // 测的就是「抛出的不是 Exception / Error」这一类。
          // ignore: only_throw_errors
          if (i == 1) throw 'render broke';
          return i;
        },
        write: (int pixels, int page) async {},
      ),
      throwsA('render broke'),
    );
    await expectLater(
      runPdfRasterPipeline<int>(
        total: 3,
        maxInFlight: 1,
        render: (int i) async => i,
        write: (int pixels, int page) async {
          // 测的就是「抛出的不是 Exception / Error」这一类。
          // ignore: only_throw_errors
          if (page == 1) throw 'write broke';
        },
      ),
      throwsA('write broke'),
    );
  });

  test('全部成功：并发不超过上限，进度按页落盘回报', () async {
    int peak = 0;
    int active = 0;
    final List<int> progress = <int>[];
    await runPdfRasterPipeline<int>(
      total: 7,
      maxInFlight: 3,
      render: (int i) async => i,
      write: (int pixels, int page) async {
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        active--;
      },
      onProgress: (int done, int total) {
        expect(total, 7);
        progress.add(done);
      },
    );
    expect(peak, lessThanOrEqualTo(3));
    expect(active, 0);
    expect(progress, <int>[1, 2, 3, 4, 5, 6, 7]);
  });
}
