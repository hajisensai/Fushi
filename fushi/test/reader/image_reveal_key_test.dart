import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/image_reveal_key.dart';
import 'package:fushi_engine/epub/epub_book.dart'
    show foldEpubImageKey, resolveImageHref;

/// BUG-898：阅读器 reveal key 与解析器扫出的 `EpubImageRef.revealKey` 归一到同一稳定
/// key 的守护测试。
///
/// 稳定 key = extractDir 相对、percent-decode、正斜杠路径。normalize（阅读器回传）与
/// 解析器侧（`resolveImageHref` 解出的路径再 `foldEpubImageKey`，→ 图片库 / 歌词插图）
/// 必须对「同一张图」产出逐字相等的 key，否则书内↔图片库无法同步。
void main() {
  group('ImageRevealKey.normalize', () {
    test('fushi.local https 绝对 URL 剥 /epub/ 得相对路径', () {
      expect(
        ImageRevealKey.normalize(
          'https://fushi.local/epub/OEBPS/images/foo.jpg',
        ),
        'OEBPS/images/foo.jpg',
      );
    });

    test('percent 编码解码（%20 → 空格），与磁盘真实文件名对齐', () {
      expect(
        ImageRevealKey.normalize(
          'https://fushi.local/epub/OEBPS/images/foo%20bar.jpg',
        ),
        'OEBPS/images/foo bar.jpg',
      );
    });

    test('macOS/iOS 自定义 scheme 变体同样剥前缀', () {
      expect(
        ImageRevealKey.normalize('fushi-resource://fushi.local/epub/cover.svg'),
        'cover.svg',
      );
    });

    test('已是相对路径原样归一（改造后的 JS 常态）', () {
      expect(
        ImageRevealKey.normalize('OEBPS/images/foo.jpg'),
        'OEBPS/images/foo.jpg',
      );
    });

    test('../ 折叠到规范相对路径', () {
      expect(
        ImageRevealKey.normalize(
          'https://fushi.local/epub/OEBPS/text/../images/x.jpg',
        ),
        'OEBPS/images/x.jpg',
      );
    });

    test('空串返回 null', () {
      expect(ImageRevealKey.normalize(''), isNull);
    });

    test('反斜杠归一为正斜杠', () {
      expect(
        ImageRevealKey.normalize(r'OEBPS\images\foo.jpg'),
        'OEBPS/images/foo.jpg',
      );
    });
  });

  group('两端一致性（同一张图 normalize == 解析器侧 key）', () {
    /// 解析器侧：章节 [chapterHref] 里写着 [src] 的那张图的 key。
    String? parserKey(String chapterHref, String src) =>
        foldEpubImageKey(resolveImageHref(chapterHref, src));

    test('阅读器 URL key 与解析器书内 href key 对同一图逐字相等', () {
      // 阅读器 JS 看到的资源 URL（percent-encoded）。
      const String url = 'https://fushi.local/epub/OEBPS/images/foo%20bar.jpg';
      final String? fromParser = parserKey(
        'OEBPS/text/ch1.xhtml',
        '../images/foo%20bar.jpg',
      );
      final String? fromReader = ImageRevealKey.normalize(url);
      expect(fromParser, 'OEBPS/images/foo bar.jpg');
      expect(fromReader, fromParser, reason: '两端 key 必须逐字相等才能共享持久化揭开状态');
    });

    test('坏转义 / 非法 UTF-8 两端都退回原文、key 相等且不抛错（BUG-6169）', () {
      // `%FF` 语法合法但解不成 UTF-8：解析器侧退回原文，阅读器侧此前裸调
      // Uri.decodeComponent 直接抛 FormatException，两侧 key 对不上。
      for (final String name in <String>['image%FF.jpg', 'a%zz.png']) {
        final String? fromParser = parserKey('OEBPS/ch.xhtml', name);
        expect(fromParser, 'OEBPS/$name');
        expect(
          ImageRevealKey.normalize('https://fushi.local/epub/OEBPS/$name'),
          fromParser,
          reason: name,
        );
      }
    });

    test('字面非 ASCII 混写转义两端一致', () {
      expect(
        ImageRevealKey.normalize('https://fushi.local/epub/OEBPS/図%201.png'),
        parserKey('OEBPS/ch.xhtml', '図%201.png'),
      );
    });

    test('越界 / 退化输入两端同样拒绝', () {
      for (final String raw in <String>[
        '',
        '.',
        '..',
        '../x.jpg',
        'a/../../x',
      ]) {
        expect(foldEpubImageKey(raw), isNull, reason: raw);
        expect(ImageRevealKey.normalize(raw), isNull, reason: raw);
      }
    });
  });

  group('ImageRevealKey.shouldBlur（阅读器/图片库共用遮罩判据）', () {
    test('总开关关 → 从不遮罩（图片库始终原图）', () {
      expect(
        ImageRevealKey.shouldBlur(
          blurEnabled: false,
          revealKey: 'x',
          revealed: <String>{},
        ),
        isFalse,
      );
    });

    test('已揭开 → 不遮罩（双向同步：DB 已含即不遮）', () {
      expect(
        ImageRevealKey.shouldBlur(
          blurEnabled: true,
          revealKey: 'x',
          revealed: <String>{'x'},
        ),
        isFalse,
      );
    });

    test('开 + 未揭 → 遮罩', () {
      expect(
        ImageRevealKey.shouldBlur(
          blurEnabled: true,
          revealKey: 'x',
          revealed: <String>{},
        ),
        isTrue,
      );
    });

    test('无归一 key → 不遮罩（不参与防剧透）', () {
      expect(
        ImageRevealKey.shouldBlur(
          blurEnabled: true,
          revealKey: null,
          revealed: <String>{},
        ),
        isFalse,
      );
    });
  });
}
