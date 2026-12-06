/// BUG-5905：浏览器扩展直连无头服务端（互联 host `FushiSyncServer`）时，查词响应没有 `theme` /
/// `appLocale`、`/api/extension/status` 没有 `locale`、`POST /api/extension/popup-size` 405——
/// 扩展拿不到尺寸盒（弹窗缩成内容宽 ~290px、顶栏按钮换行）、拿不到配色（M3E 视觉层都没挂上）。
///
/// 修复后 host 经 `extensionPopupAppearance` 槽位与 app 的扩展端口同一契约下发；本测试走真 HTTP：
/// 1. 查词响应带 `theme`（主题身份 + 尺寸盒 + 圆角 + 列数）与 `appLocale`；
/// 2. status 带 `locale`；
/// 3. popup-size 回写 → 夹取 + 拖即解锁 → 下次查词的 theme 带回新尺寸；
/// 4. 没接槽位的 host：字段省略、popup-size 404（不是 405）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/sync/extension_popup_appearance.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

const String _token = 'ext-popup-appearance-token';

class _MapPrefs implements PrefStore {
  final Map<String, Object?> values = <String, Object?>{};

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      values.containsKey(key) ? values[key] : defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async => values[key] = value;
}

/// 空 term 的查词不碰查词服务（只回信封），任何调用都算测试失败。
class _Lookup implements FushiRemoteLookupService {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Future<(int, String)> _post(String url, Map<String, Object?> body) async {
  final HttpClient http = HttpClient();
  try {
    final HttpClientRequest req = await http.postUrl(Uri.parse(url));
    req.headers.set(
      HttpHeaders.authorizationHeader,
      'Basic ${base64Encode(utf8.encode('fushi:$_token'))}',
    );
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final HttpClientResponse res = await req.close();
    return (res.statusCode, await utf8.decodeStream(res));
  } finally {
    http.close(force: true);
  }
}

void main() {
  group('PrefExtensionPopupAppearance', () {
    test('缺省：app 出厂主题身份 + 480×480 盒 + zoom 1 + 3 列 + 12px 圆角，不擅定明暗', () {
      final Map<String, String> vars = PrefExtensionPopupAppearance(
        _MapPrefs(),
        locale: () => 'en',
      ).themeVars(null);
      expect(vars['--fushi-theme-seed'], 'rgb(31, 73, 89)');
      expect(vars['--fushi-theme-variant'], 'vibrant');
      expect(vars['--fushi-theme-neutral'], '0');
      expect(vars['--fushi-pure-black'], '0');
      expect(vars['--fushi-popup-max-width'], '480px');
      expect(vars['--fushi-popup-max-height'], '480px');
      expect(vars['--fushi-popup-zoom'], '1.0000');
      expect(vars['--dict-columns'], '3');
      expect(vars['--fushi-radius-card'], '12px');
      expect(vars['--fushi-glass'], '1');
      expect(vars.containsKey('--fushi-color-scheme'), isFalse);
      // 不下发成品色：扩展按身份派生（theme.js hostSpecPopupVars 的判据）。
      expect(vars.containsKey('--background-color'), isFalse);
      expect(vars.containsKey('--md-primary'), isFalse);
    });

    test('显式明暗回显；字号 / 列数 / 纯黑读 app 同名偏好键', () {
      final _MapPrefs prefs = _MapPrefs()
        ..values[kPrefDictionaryFontSize] = 20.0
        ..values[kPrefPopupDictionaryColumns] = 9
        ..values[kPrefPureBlackDark] = true;
      final Map<String, String> vars = PrefExtensionPopupAppearance(
        prefs,
        locale: () => 'zh',
      ).themeVars('dark');
      expect(vars['--fushi-color-scheme'], 'dark');
      expect(vars['--fushi-popup-zoom'], '1.2500');
      expect(vars['--dict-columns'], '4', reason: '与 app 同样夹到 1..4');
      expect(vars['--fushi-pure-black'], '1');
    });

    test('尺寸回写：夹到滑杆范围、拖即解锁、只写扩展键；未解锁时跟随共享键', () async {
      final _MapPrefs prefs = _MapPrefs()
        ..values[kPrefPopupMaxWidth] = 600.0
        ..values[kPrefPopupMaxHeight] = 500.0;
      expect(
        readExtensionPopupEffectiveSize(prefs),
        const LookupSize(600, 500),
      );
      await writeExtensionPopupSize(prefs, 99999, 10);
      expect(prefs.values[kPrefExtensionPopupIndependentSize], isTrue);
      expect(
        readExtensionPopupEffectiveSize(prefs),
        const LookupSize(kLookupPopupMaxWidth, kLookupPopupMinHeight),
      );
      expect(prefs.values[kPrefPopupMaxWidth], 600.0, reason: '共享键不动');
    });
  });

  group('FushiSyncServer 对扩展的外观契约（真 HTTP）', () {
    late Directory work;
    late FushiSyncServer server;
    late String base;
    late _MapPrefs prefs;

    Future<void> start({required bool withAppearance}) async {
      work = Directory.systemTemp.createTempSync('ext_popup_appearance');
      prefs = _MapPrefs();
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data'),
        port: 0,
        token: _token,
        remoteLookupService: _Lookup(),
        extensionPopupAppearance: withAppearance
            ? PrefExtensionPopupAppearance(prefs, locale: () => 'zh')
            : null,
      );
      await server.start();
      base = 'http://127.0.0.1:${server.port}';
    }

    tearDown(() async {
      await server.stop();
      if (work.existsSync()) work.deleteSync(recursive: true);
    });

    test(
      '查词响应带 theme / appLocale，status 带 locale，popup-size 回写后下次查词生效',
      () async {
        await start(withAppearance: true);
        final (int s1, String b1) = await _post('$base/api/lookup/dictionary', {
          'term': '',
          'colorScheme': 'light',
        });
        expect(s1, 200);
        final Map<String, dynamic> r1 = jsonDecode(b1) as Map<String, dynamic>;
        final Map<String, dynamic> theme = r1['theme'] as Map<String, dynamic>;
        expect(theme['--fushi-popup-max-width'], '480px');
        expect(theme['--fushi-theme-seed'], 'rgb(31, 73, 89)');
        expect(theme['--fushi-color-scheme'], 'light');
        expect(r1['appLocale'], 'zh');

        final (int s2, String b2) = await _post(
          '$base/api/extension/status',
          <String, Object?>{},
        );
        expect(s2, 200);
        expect((jsonDecode(b2) as Map<String, dynamic>)['locale'], 'zh');

        final (int s3, String b3) = await _post(
          '$base$kExtensionPopupSizePath',
          <String, Object?>{'maxWidth': 640.4, 'maxHeight': 520},
        );
        expect(s3, 200, reason: b3);
        expect(jsonDecode(b3), <String, dynamic>{'ok': true});
        final (int s4, String b4) = await _post('$base/api/lookup/dictionary', {
          'term': '',
        });
        expect(s4, 200);
        final Map<String, dynamic> theme2 =
            (jsonDecode(b4) as Map<String, dynamic>)['theme']
                as Map<String, dynamic>;
        expect(theme2['--fushi-popup-max-width'], '640px');
        expect(theme2['--fushi-popup-max-height'], '520px');

        final (int s5, _) = await _post(
          '$base$kExtensionPopupSizePath',
          <String, Object?>{'maxWidth': 'x'},
        );
        expect(s5, 400);
      },
    );

    test('没接槽位的 host：字段省略，popup-size 404', () async {
      await start(withAppearance: false);
      final (int s1, String b1) = await _post('$base/api/lookup/dictionary', {
        'term': '',
      });
      expect(s1, 200);
      final Map<String, dynamic> r1 = jsonDecode(b1) as Map<String, dynamic>;
      expect(r1.containsKey('theme'), isFalse);
      expect(r1.containsKey('appLocale'), isFalse);
      final (int s2, String b2) = await _post(
        '$base/api/extension/status',
        <String, Object?>{},
      );
      expect(s2, 200);
      expect(
        (jsonDecode(b2) as Map<String, dynamic>).containsKey('locale'),
        isFalse,
      );
      final (int s3, _) = await _post(
        '$base$kExtensionPopupSizePath',
        <String, Object?>{'maxWidth': 500, 'maxHeight': 500},
      );
      expect(s3, 404);
    });
  });
}
