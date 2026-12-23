// 字段媒体引用的扫描（BUG-6382）：没有 `src=` / `data=` 的字段不进正则，认出的引用不变。
import 'package:fushi_engine/srs/apkg/srs_apkg_common.dart';
import 'package:test/test.dart';

void main() {
  test('有没有媒体属性的快速判断不漏引用', () {
    expect(srsMediaRefsIn(''), isEmpty);
    expect(srsMediaRefsIn('=<b>'), isEmpty);
    expect(srsMediaRefsIn('<span class="gloss">x = 1</span>'), isEmpty);
    expect(srsMediaRefsIn('<img class="c" SRC="a b.png">'), <String>{
      'a b.png',
    });
    expect(srsMediaRefsIn("<audio controls src='x.mp3' >"), <String>{'x.mp3'});
    expect(srsMediaRefsIn('<object Data=y.swf >'), <String>{'y.swf'});
    expect(srsMediaRefsIn('<b>=</b><img src=z.jpg>[sound:s.ogg]'), <String>{
      'z.jpg',
      's.ogg',
    });
    expect(srsMediaRefSkeleton('<img src="a.png">').refs, <String>['a.png']);
    expect(
      srsRewriteMediaRefs('<img src="a.png">', <String, String>{
        'a.png': 'b.png',
      }),
      '<img src="b.png">',
    );
  });
}
