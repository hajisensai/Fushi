// ffc_kindle_* 绑定：样本在 native/fushi_compute/testdata/kindle（自造内容，见那里的 README.md）。
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

String _sample(String name) => p.normalize(
  p.absolute('..', '..', 'native', 'fushi_compute', 'testdata', 'kindle', name),
);

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('ffc_kindle_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('分两段展开：先文档、后图片', () {
    final String dest = p.join(tmp.path, '出力');
    final FfcKindleUnpackStats docs = ffcKindleUnpackSync(
      _sample('comic_joint.mobi'),
      dest,
      parts: FfcKindleParts.documents,
    );
    expect(docs.files, greaterThan(5));
    expect(
      File(p.join(dest, 'META-INF', 'container.xml')).existsSync(),
      isTrue,
    );
    expect(Directory(p.join(dest, 'OEBPS', 'images')).existsSync(), isFalse);

    final FfcKindleUnpackStats media = ffcKindleUnpackSync(
      _sample('comic_joint.mobi'),
      dest,
      parts: FfcKindleParts.media,
    );
    expect(media.files, greaterThanOrEqualTo(5));
    expect(media.bytes, greaterThan(0));
    expect(
      Directory(p.join(dest, 'OEBPS', 'images')).listSync(),
      hasLength(greaterThanOrEqualTo(5)),
    );
  });

  test('只看头部：元数据与图片个数', () {
    final FfcKindleInfo info = ffcKindleInspectSync(_sample('novel_kf8.azw3'));
    expect(info.opf, contains('<dc:title>試験の本</dc:title>'));
    expect(info.images, greaterThanOrEqualTo(2));
  });

  test('失败原因分得清', () {
    Matcher fails(FfcKindleFailure failure) => throwsA(
      isA<FfcKindleException>().having(
        (FfcKindleException e) => e.failure,
        'failure',
        failure,
      ),
    );
    String write(List<int> bytes) =>
        (File(p.join(tmp.path, 'x.mobi'))..writeAsBytesSync(bytes)).path;

    final Uint8List encrypted = File(
      _sample('novel_kf7.mobi'),
    ).readAsBytesSync();
    // 第一条记录（PalmDOC 头）偏移 12 的加密方式：2 = Mobipocket DRM。
    final int record0 = ByteData.sublistView(encrypted).getUint32(78);
    encrypted[record0 + 13] = 2;
    expect(
      () => ffcKindleUnpackSync(write(encrypted), p.join(tmp.path, 'o')),
      fails(FfcKindleFailure.encrypted),
    );
    expect(
      () => ffcKindleInspectSync(write(encrypted)),
      fails(FfcKindleFailure.encrypted),
    );
    expect(
      () => ffcKindleInspectSync(write('TPZ0topaz'.codeUnits)),
      fails(FfcKindleFailure.unsupported),
    );
    expect(
      () => ffcKindleInspectSync(write('short'.codeUnits)),
      fails(FfcKindleFailure.corrupt),
    );
    expect(
      () => ffcKindleUnpackSync(
        _sample('comic_kf8.azw3'),
        p.join(tmp.path, 'o'),
        maxTotalBytes: 100,
      ),
      fails(FfcKindleFailure.tooLarge),
    );
    expect(
      () => ffcKindleInspectSync(p.join(tmp.path, 'missing.mobi')),
      throwsA(isA<NativeIoFailure>()),
    );
  });
}
