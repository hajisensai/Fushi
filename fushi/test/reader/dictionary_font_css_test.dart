import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/dictionary_font_css.dart';
import 'package:fushi/src/reader/font_file_health.dart';

import '../helpers/test_sfnt.dart';

/// TODO-049: the dictionary popup is an isolated WebView with no font-file
/// serving and (on Windows) an about:blank origin. These tests pin the two
/// zero-cross-platform injection paths: system family names become a plain CSS
/// `font-family`, and imported files are inlined as base64 `data:` URL
/// `@font-face` declarations (gated by the allowed-directory whitelist).
Map<String, dynamic> _e(String name, {String? path, bool enabled = true}) =>
    <String, dynamic>{'name': name, 'path': path, 'enabled': enabled};

/// 结构合法的两份字体：同大小、内容不同（只差 OS/2 字重），缓存测试靠这一点。
final List<int> _fontA = buildTestSfnt();
final List<int> _fontB = buildTestSfnt(weight: 700);

/// 导入文件在 CSS 里的家族名：显示名 + 文件身份（BUG-6231，`fontEntryFamilyName`）。
String _fam(String name, String path) =>
    FontFileHealth.of(path).familyNameFor(name);

void main() {
  test('default inline cap accommodates recommended CJK font files', () {
    expect(
      DictionaryFontCss.defaultMaxFileBytes,
      greaterThanOrEqualTo(10 * 1024 * 1024),
    );
  });

  test('system font (no path) yields a font-family, no @font-face', () {
    final result = DictionaryFontCss.build(<Map<String, dynamic>>[
      _e('Noto Sans JP'),
    ]);
    expect(result.fontFamily, '"Noto Sans JP"');
    expect(result.fontFaces, isEmpty);
  });

  test('disabled entries are skipped', () {
    final result = DictionaryFontCss.build(<Map<String, dynamic>>[
      _e('Disabled Font', enabled: false),
      _e('Active Font'),
    ]);
    expect(result.fontFamily, '"Active Font"');
  });

  test('empty/whitespace names are skipped, empty input → empty CSS', () {
    expect(
      DictionaryFontCss.build(const <Map<String, dynamic>>[]).fontFamily,
      isEmpty,
    );
    final result = DictionaryFontCss.build(<Map<String, dynamic>>[
      _e('   '),
      _e('Good'),
    ]);
    expect(result.fontFamily, '"Good"');
  });

  group('fontUrlBuilder（URL 模式：让静态段不再扛着字体走）', () {
    // 为什么需要它：内联 data: URL 把字体塞进了「每次渲染都要重新注入的那段脚本」。
    // 两个 CJK 字体 base64 后三十多 MB，而 in-app 弹窗每嵌套一层就新建 WebView
    // （新 realm，静态段必须重发）——于是在弹窗里每点一次词就重传三十多 MB。
    // URL 模式把脚本降到 KB 级，字节由宿主拦截器按需供、并跨 WebView 共享 HTTP 缓存。

    test('产出 URL 而非 data:，且完全不含 base64 字节', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_dictfont_url',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File fontFile = File('${dir.path}/MyFont.ttf');
      await fontFile.writeAsBytes(_fontA);

      final result = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('MyFont', path: fontFile.path)],
        allowedDirectories: <String>[dir.path],
        fontUrlBuilder: (String safePath) =>
            'https://fushi.local/dictfonts/${Uri.encodeComponent(safePath)}',
      );

      expect(result.fontFamily, '"${_fam('MyFont', fontFile.path)}"');
      expect(result.fontFaces, contains('@font-face'));
      expect(result.fontFaces, contains('https://fushi.local/dictfonts/'));
      expect(result.fontFaces, contains('format("truetype")'));
      // 关键：一个 base64 字节都不许出现，否则这条路就白走了。
      expect(result.fontFaces, isNot(contains('base64')));
      expect(result.fontFaces, isNot(contains(base64Encode(_fontA))));
      // 结构化同源版本（浏览器扩展逐条 new FontFace 用）：裸家族名 + 同一个 src。
      expect(result.faceSources, hasLength(1));
      expect(result.faceSources.single.family, _fam('MyFont', fontFile.path));
      expect(result.faceSources.single.format, 'truetype');
      expect(
        result.faceSources.single.src,
        startsWith('https://fushi.local/dictfonts/'),
      );
      expect(result.fontFaces, contains(result.faceSources.single.src));
    });

    test('与内联模式产出同一组 families（门槛必须一致）', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_dictfont_parity',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File ok = File('${dir.path}/Good.ttf');
      await ok.writeAsBytes(_fontA);
      final List<Map<String, dynamic>> fonts = <Map<String, dynamic>>[
        _e('SystemOne'),
        _e('Good', path: ok.path),
        _e('Missing', path: '${dir.path}/nope.ttf'),
        _e('BadExt', path: '${dir.path}/x.bin'),
      ];

      final inlined = DictionaryFontCss.build(
        fonts,
        allowedDirectories: <String>[dir.path],
      );
      final urled = DictionaryFontCss.build(
        fonts,
        allowedDirectories: <String>[dir.path],
        fontUrlBuilder: (String safePath) => 'https://x/$safePath',
      );

      expect(
        urled.fontFamily,
        inlined.fontFamily,
        reason:
            '同一份字体列表在两种模式下必须选出同一组字体，'
            '否则换平台就会多一条/少一条，变成极难查的显示差异',
      );
      expect(urled.families, inlined.families);
    });

    test('文件不存在 / 超上限时同样跳过（只 stat，不读内容）', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_dictfont_skip',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File big = File('${dir.path}/Big.ttf');
      await big.writeAsBytes(_fontA);

      final missing = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('Missing', path: '${dir.path}/nope.ttf')],
        allowedDirectories: <String>[dir.path],
        fontUrlBuilder: (String safePath) => 'https://x/$safePath',
      );
      expect(missing.fontFaces, isEmpty);
      expect(missing.fontFamily, isEmpty);

      final tooBig = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('Big', path: big.path)],
        allowedDirectories: <String>[dir.path],
        maxFileBytes: 8,
        fontUrlBuilder: (String safePath) => 'https://x/$safePath',
      );
      expect(
        tooBig.fontFaces,
        isEmpty,
        reason: 'URL 模式也必须尊重 maxFileBytes，门槛与内联模式一致',
      );
    });

    test('白名单之外的路径不得产出 URL（越权读盘的入口不能因换模式而放开）', () async {
      final Directory allowed = await Directory.systemTemp.createTemp(
        'fushi_dictfont_allow',
      );
      final Directory other = await Directory.systemTemp.createTemp(
        'fushi_dictfont_other',
      );
      addTearDown(() async {
        if (allowed.existsSync()) await allowed.delete(recursive: true);
        if (other.existsSync()) await other.delete(recursive: true);
      });
      final File outside = File('${other.path}/Outside.ttf');
      await outside.writeAsBytes(_fontA);

      final result = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('Outside', path: outside.path)],
        allowedDirectories: <String>[allowed.path],
        fontUrlBuilder: (String safePath) => 'https://x/$safePath',
      );
      expect(result.fontFaces, isEmpty);
      expect(result.fontFamily, isEmpty);
    });
  });

  test(
    'imported file inside the allowed dir → base64 data: @font-face',
    () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_dictfont',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File fontFile = File('${dir.path}/MyFont.ttf');
      await fontFile.writeAsBytes(_fontA);

      final result = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('MyFont', path: fontFile.path)],
        allowedDirectories: <String>[dir.path],
      );

      expect(result.fontFamily, '"${_fam('MyFont', fontFile.path)}"');
      expect(result.fontFaces, contains('@font-face'));
      expect(result.fontFaces, contains('data:font/ttf;base64,'));
      expect(result.fontFaces, contains('format("truetype")'));
      expect(result.fontFaces, contains(base64Encode(_fontA)));
    },
  );

  test('file outside the allowed dir is rejected (no inlining)', () async {
    final Directory allowed = await Directory.systemTemp.createTemp(
      'fushi_allowed',
    );
    final Directory other = await Directory.systemTemp.createTemp(
      'fushi_other',
    );
    addTearDown(() async {
      if (allowed.existsSync()) await allowed.delete(recursive: true);
      if (other.existsSync()) await other.delete(recursive: true);
    });
    final File outside = File('${other.path}/Evil.ttf');
    await outside.writeAsBytes(_fontA);

    final result = DictionaryFontCss.build(
      <Map<String, dynamic>>[_e('Evil', path: outside.path)],
      allowedDirectories: <String>[allowed.path],
    );

    expect(result.fontFamily, isEmpty);
    expect(result.fontFaces, isEmpty);
  });

  test('oversized file is skipped (data: payload bound)', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'fushi_bigfont',
    );
    addTearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
    final File big = File('${dir.path}/Big.ttf');
    await big.writeAsBytes(_fontA);

    final result = DictionaryFontCss.build(
      <Map<String, dynamic>>[_e('Big', path: big.path)],
      allowedDirectories: <String>[dir.path],
      maxFileBytes: 16,
    );

    expect(result.fontFamily, isEmpty);
    expect(result.fontFaces, isEmpty);
  });

  test('unknown extension is skipped', () async {
    final Directory dir = await Directory.systemTemp.createTemp('fushi_badext');
    addTearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
    final File f = File('${dir.path}/NotAFont.exe');
    await f.writeAsBytes(<int>[0x00]);

    final result = DictionaryFontCss.build(
      <Map<String, dynamic>>[_e('NotAFont', path: f.path)],
      allowedDirectories: <String>[dir.path],
    );

    expect(result.fontFamily, isEmpty);
  });

  test('woff2 maps to the correct mime + format hint', () async {
    final Directory dir = await Directory.systemTemp.createTemp('fushi_woff2');
    addTearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
    final File f = File('${dir.path}/Web.woff2');
    await f.writeAsBytes(
      File('test/fixtures/fonts/Roboto-Regular.woff2').readAsBytesSync(),
    );

    final result = DictionaryFontCss.build(
      <Map<String, dynamic>>[_e('Web', path: f.path)],
      allowedDirectories: <String>[dir.path],
    );
    expect(result.fontFaces, contains('data:font/woff2;base64,'));
    expect(result.fontFaces, contains('format("woff2")'));
  });

  // ── BUG-712 P3: (path → mtime+size) data-url 缓存 ─────────────────────
  //
  // 查词每次推结果都会重建注入串，导入字体无缓存时每次数十 ms 的同步读盘
  // +base64 是查词热路径的纯浪费。缓存键是 (mtimeUs, size)：命中不重读盘，
  // 文件被原地覆盖（mtime/size 变）自动失效。
  //
  // 缓存命中无法用 identical() 从公开 API 观测（dataUrl 会被插值进新建的
  // @font-face 串），所以用更强的行为证据：覆写同 size 的不同内容并把 mtime
  // 恢复原值——键不变时若返回的仍是旧字节的 base64，就证明没有重读磁盘。

  test(
    'BUG-712 P3: unchanged (mtime,size) hits the cache — no disk re-read',
    () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_fontcache',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File f = File('${dir.path}/Cached.ttf');
      await f.writeAsBytes(_fontA);
      // 把 mtime 钉到一个确定的整秒值，两次 build 前都用同一个值恢复。
      // 不能沿用「读原始 stat.modified 再 setLastModified 恢复」：`FileStat.modified`
      // 由 `DateTime.fromMillisecondsSinceEpoch` 构造，Linux 会带亚秒毫秒分量，而
      // `File.setLastModified` 在 POSIX 上经 utime() 落到整秒——恢复值与原始亚秒不
      // 一致，缓存键 (mtimeUs,size) 变化，测试在 Linux/CI 误判缓存失效（Windows
      // 的 stat.modified 本就是整秒故侥幸通过）。改为两侧 setLastModified 同一整秒：
      // 同一落盘 mtime → 同一 stat 读回 → 缓存键跨平台恒定；缓存若真被删会读到 _fontB。
      final DateTime pinned = DateTime.fromMillisecondsSinceEpoch(
        (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000,
      );
      await f.setLastModified(pinned);

      final r1 = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('Cached', path: f.path)],
        allowedDirectories: <String>[dir.path],
      );
      expect(r1.fontFaces, contains(base64Encode(_fontA)));

      // 同 size 覆写不同内容，再把 mtime 恢复到同一整秒：缓存键 (mtimeUs,size) 不变。
      // 若缓存被删（每次重读盘），这里必然读到新字节（_fontB）。
      await f.writeAsBytes(_fontB);
      await f.setLastModified(pinned);

      final r2 = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('Cached', path: f.path)],
        allowedDirectories: <String>[dir.path],
      );
      expect(
        r2.fontFaces,
        contains(base64Encode(_fontA)),
        reason: '同 (path,mtime,size) 必须命中缓存，查词热路径不得重读盘',
      );
      expect(r2.fontFaces, r1.fontFaces);
    },
  );

  test(
    'BUG-712 P3: overwrite with a changed mtime invalidates the cache',
    () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_fontstale',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File f = File('${dir.path}/Stale.ttf');
      await f.writeAsBytes(_fontA);

      final r1 = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('Stale', path: f.path)],
        allowedDirectories: <String>[dir.path],
      );
      expect(r1.fontFaces, contains(base64Encode(_fontA))); // 先进缓存

      // 原地覆盖为不同内容（同 size），显式把 mtime 拨后 2s——比 sleep 20ms 更稳
      // （不受文件系统 mtime 粒度影响），确保缓存键变化。
      await f.writeAsBytes(_fontB);
      await f.setLastModified(DateTime.now().add(const Duration(seconds: 2)));

      final r2 = DictionaryFontCss.build(
        <Map<String, dynamic>>[_e('Stale', path: f.path)],
        allowedDirectories: <String>[dir.path],
      );
      expect(
        r2.fontFaces,
        contains(base64Encode(_fontB)),
        reason: 'mtime 变化必须失效缓存并返回新内容',
      );
      expect(
        r2.fontFaces,
        isNot(contains(base64Encode(_fontA))),
        reason: '旧内容的 stale dataUrl 不得存活',
      );
    },
  );

  test('BUG-712 P3: cached oversized font is still rejected by a smaller '
      'maxFileBytes', () async {
    // 守回归：maxBytes 检查必须留在缓存命中之前——大文件已被（默认上限的调用方）
    // 缓存后，更小 maxFileBytes 的调用方仍须拒绝它，不得因命中缓存而绕过上限。
    final Directory dir = await Directory.systemTemp.createTemp(
      'fushi_fontcap',
    );
    addTearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
    final File big = File('${dir.path}/BigCached.ttf');
    await big.writeAsBytes(_fontA);

    final ok = DictionaryFontCss.build(
      <Map<String, dynamic>>[_e('BigCached', path: big.path)],
      allowedDirectories: <String>[dir.path],
    );
    expect(ok.fontFaces, contains('@font-face')); // 默认上限下成功 → 进缓存

    final rejected = DictionaryFontCss.build(
      <Map<String, dynamic>>[_e('BigCached', path: big.path)],
      allowedDirectories: <String>[dir.path],
      maxFileBytes: 16,
    );
    expect(
      rejected.fontFamily,
      isEmpty,
      reason: '缓存命中不得绕过调用方更小的 maxFileBytes 上限',
    );
    expect(rejected.fontFaces, isEmpty);
  });

  // ── BUG-717 ③: fontListFingerprint（build 最终产物 memo 的键） ────────
  //
  // popup_settings_injection 对 dictionaryFontStyleJs 的 MB 级最终串做 memo，
  // 键就是本指纹：语义必须与 _dataUrlCache 的 (path, mtime, size) 内容键一致
  // ——失效不足会让弹窗吃到陈旧字体注入，这里钉死各失效路径。

  group('BUG-717 ③ fontListFingerprint', () {
    test('same font state yields the same key; system fonts keyed by name', () {
      final List<Map<String, dynamic>> fonts = <Map<String, dynamic>>[
        _e('Noto Sans JP'),
      ];
      expect(
        DictionaryFontCss.fontListFingerprint(fonts),
        DictionaryFontCss.fontListFingerprint(fonts),
      );
      expect(
        DictionaryFontCss.fontListFingerprint(<Map<String, dynamic>>[
          _e('Other Font'),
        ]),
        isNot(DictionaryFontCss.fontListFingerprint(fonts)),
        reason: '换系统字体名必须换键',
      );
    });

    test('mtime bump changes the key (file overwrite invalidates)', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_fp_mtime',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File f = File('${dir.path}/Fp.ttf');
      await f.writeAsBytes(_fontA);
      final List<Map<String, dynamic>> fonts = <Map<String, dynamic>>[
        _e('Fp', path: f.path),
      ];
      final String before = DictionaryFontCss.fontListFingerprint(fonts);
      expect(
        DictionaryFontCss.fontListFingerprint(fonts),
        before,
        reason: '文件未动，键必须稳定（否则 memo 永不命中）',
      );

      await f.setLastModified(DateTime.now().add(const Duration(seconds: 2)));
      expect(
        DictionaryFontCss.fontListFingerprint(fonts),
        isNot(before),
        reason: '原地覆盖（mtime 变）必须换键——与 data:URL 缓存同失效',
      );
    });

    test('missing file keys differently from an existing one', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_fp_missing',
      );
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final File f = File('${dir.path}/Gone.ttf');
      final List<Map<String, dynamic>> fonts = <Map<String, dynamic>>[
        _e('Gone', path: f.path),
      ];
      final String missing = DictionaryFontCss.fontListFingerprint(fonts);
      await f.writeAsBytes(_fontA);
      expect(
        DictionaryFontCss.fontListFingerprint(fonts),
        isNot(missing),
        reason: '文件从缺失恢复可读必须换键（缺字体的降级串不得钉死）',
      );
    });

    test('enabled toggle and empty names follow build()\'s filter', () {
      final String enabledKey = DictionaryFontCss.fontListFingerprint(
        <Map<String, dynamic>>[_e('Toggle')],
      );
      final String disabledKey = DictionaryFontCss.fontListFingerprint(
        <Map<String, dynamic>>[_e('Toggle', enabled: false)],
      );
      expect(disabledKey, isNot(enabledKey), reason: '启用开关翻转必须换键');
      expect(
        DictionaryFontCss.fontListFingerprint(<Map<String, dynamic>>[
          _e('   '),
          _e('Toggle', enabled: false),
        ]),
        disabledKey,
        reason: '空名/禁用条目不参与键（与 build 的过滤一致）',
      );
    });

    test('entry boundaries are unambiguous (no concat collision)', () {
      expect(
        DictionaryFontCss.fontListFingerprint(<Map<String, dynamic>>[
          _e('ab'),
          _e('c'),
        ]),
        isNot(
          DictionaryFontCss.fontListFingerprint(<Map<String, dynamic>>[
            _e('a'),
            _e('bc'),
          ]),
        ),
        reason: '条目边界必须有分隔符，拼接歧义会让不同字体集撞键',
      );
    });

    test('allowedDirectories participate in the key', () {
      final List<Map<String, dynamic>> fonts = <Map<String, dynamic>>[
        _e('Noto Sans JP'),
      ];
      expect(
        DictionaryFontCss.fontListFingerprint(
          fonts,
          allowedDirectories: <String>['/a'],
        ),
        isNot(
          DictionaryFontCss.fontListFingerprint(
            fonts,
            allowedDirectories: <String>['/b'],
          ),
        ),
        reason: '白名单目录改变可内联集合，必须换键',
      );
    });
  });
}
