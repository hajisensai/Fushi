// app 内浏览器里扩展查词弹窗制卡的载荷（用户报「fushi 内浏览器的浏览器插件制卡没有媒体」）：
// 页面回的「立即出卡」素材（扩展 bridge-shim.js `fushiImmediateMineRequest` 的同一份请求体）
// → 沉浸制卡请求，站点分流与扩展 background.js 的 `mine` 分支一致。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/web_browser/features/extension_host/web_browser_lookup_mining.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

const Map<String, String> _fields = <String, String>{
  'expression': '正道',
  'reading': 'せいどう',
  'sentence': '',
};

Map<String, Object?> _reply({
  Map<String, Object?> body = const <String, Object?>{},
  Map<String, Object?>? clip,
  String? playurlBody,
}) => <String, Object?>{
  'ok': true,
  'body': <String, Object?>{'sentence': '正道ではなく邪道', ...body},
  'clip': clip,
  if (playurlBody != null) 'playurlBody': playurlBody,
};

ImmersionMinePayload? _payload(
  Object? reply, {
  Map<String, String> fields = _fields,
  String? title = 'ページ',
  String? url = 'https://example.jp/v/1',
}) => webBrowserLookupMinePayload(
  reply: reply,
  fields: fields,
  documentTitle: title,
  sourceUrl: url,
);

void main() {
  test('B 站稿件：解码帧当封面 + 时间窗 + 可裁身份 + 页面取回的 playurl，带来源', () {
    final ImmersionMinePayload p = _payload(
      _reply(
        body: <String, Object?>{
          'screenshotBase64': 'SU1H',
          'primarySubtitle': '正道ではなく邪道',
          'secondarySubtitle': '并非正道，而是邪道',
          'cueStartMs': 61000,
          'clipStartMs': 60800,
          'clipEndMs': 64700,
          'mineAtMs': 62200,
          'clipSourceKind': 'bilibili',
          'clipSourceId': 'BV1xx',
          'clipSourcePart': 2,
        },
        clip: <String, Object?>{
          'kind': 'bilibili',
          'id': 'BV1xx',
          'mode': 'immediate',
        },
        playurlBody: '{"playurl":1}',
      ),
    )!;
    expect(p.isImmersion, isTrue);
    expect(p.screenshotBytes, <int>[0x49, 0x4D, 0x47]);
    expect(p.sentence, '正道ではなく邪道', reason: '弹窗字段没有例句时用页面算的那句');
    expect(p.subtitleTracks?.primary, '正道ではなく邪道');
    expect(p.subtitleTracks?.secondary, '并非正道，而是邪道');
    expect(p.cueStartMs, 61000);
    expect(p.clipStartMs, 60800);
    expect(p.clipEndMs, 64700);
    expect(p.mineAtMs, 62200);
    expect(p.clipSourceKind, 'bilibili');
    expect(p.clipSourceId, 'BV1xx');
    expect(p.clipSourcePart, 2);
    expect(p.clipSourcePlayurlBody, '{"playurl":1}');
    expect(p.documentTitle, 'ページ');
    expect(p.sourceUrl, 'https://example.jp/v/1');
  });

  test('B 站番剧取不到 playurl：连 kind 一起不发，退到「解码帧 + 例句」', () {
    final ImmersionMinePayload p = _payload(
      _reply(
        body: <String, Object?>{
          'screenshotBase64': 'SU1H',
          'clipStartMs': 1000,
          'clipEndMs': 2000,
          'clipSourceKind': 'bilibili-pgc',
          'clipSourceId': '123',
        },
      ),
    )!;
    expect(p.clipSourceKind, isNull);
    expect(p.clipSourceId, isNull);
    expect(p.screenshotBytes, isNotNull);
  });

  test('YouTube（app 内无批量队列）：按视频 id + 时间窗从流里裁，不用页面解码帧', () {
    final ImmersionMinePayload p = _payload(
      _reply(
        body: <String, Object?>{
          'screenshotBase64': 'SU1H',
          'cueStartMs': 1000,
          'clipStartMs': 800,
          'clipEndMs': 3200,
        },
        clip: <String, Object?>{
          'kind': 'youtube',
          'id': 'yt1',
          'mode': 'queue',
        },
      ),
    )!;
    expect(p.youtubeVideoId, 'yt1');
    expect(p.clipStartMs, 800);
    expect(p.clipEndMs, 3200);
    expect(p.screenshotBytes, isNull);
  });

  test('YouTube：页面已缓冲的音画随载荷带上，缺一份就当没有', () {
    ImmersionMinePayload payload(Map<String, Object?> page) =>
        _payload(<String, Object?>{
          'ok': true,
          'body': <String, Object?>{'clipStartMs': 800, 'clipEndMs': 3200},
          'clip': <String, Object?>{'kind': 'youtube', 'id': 'yt1'},
          'pageClip': page,
        })!;
    final ImmersionMinePayload p = payload(<String, Object?>{
      'audioBase64': 'AQ==',
      'videoBase64': 'Ag==',
      'mediaStartMs': 500,
    });
    expect(p.pageClip?.audio, <int>[1]);
    expect(p.pageClip?.video, <int>[2]);
    expect(p.pageClip?.mediaStartMs, 500);
    expect(payload(<String, Object?>{'audioBase64': 'AQ=='}).pageClip, isNull);
  });

  test('弹窗字段里的例句优先于页面算的那句', () {
    final ImmersionMinePayload p = _payload(
      _reply(body: <String, Object?>{'screenshotBase64': 'SU1H'}),
      fields: <String, String>{..._fields, 'sentence': ' 弹窗の例文 '},
    )!;
    expect(p.sentence, '弹窗の例文');
  });

  test('无痕标签页：不带标题与网址', () {
    final ImmersionMinePayload p = _payload(
      _reply(body: <String, Object?>{'screenshotBase64': 'SU1H'}),
      title: null,
      url: null,
    )!;
    expect(p.documentTitle, isNull);
    expect(p.privateSource, isTrue, reason: '不许按视频 id 查回标题');
    expect(p.sourceUrl, isNull);
  });

  test('普通网页框选区域截图透传 pageOrigin=true，避免按视频来源打标或拦例句 TTS', () {
    final ImmersionMinePayload p = _payload(
      _reply(
        body: <String, Object?>{'screenshotBase64': 'SU1H', 'pageOrigin': true},
      ),
    )!;
    expect(p.isImmersion, isTrue);
    expect(p.screenshotBytes, <int>[0x49, 0x4D, 0x47]);
    expect(p.pageOrigin, isTrue);
  });

  test('字幕行但取不到媒体（DRM 画面，也没有可裁流）：不走带媒体制卡，但说明这句出自视频', () {
    final ImmersionMinePayload p = _payload(
      _reply(
        body: <String, Object?>{'clipStartMs': 1000, 'clipEndMs': 2000},
        clip: <String, Object?>{'kind': 'netflix', 'id': '81', 'mode': 'queue'},
      ),
    )!;
    expect(p.isImmersion, isFalse, reason: 'Netflix：DRM 取不到帧，也没有可裁流');
    expect(p.fromVideoCue, isTrue);
  });

  test('没有任何媒体也没有字幕行（普通网页 / 页面没装整栈 / 超时）→ null，走纯文本制卡', () {
    expect(_payload(_reply()), isNull, reason: '普通网页：只有例句');
    expect(_payload(null), isNull, reason: '页面超时 / 没装整栈');
    expect(_payload(<String, Object?>{'ok': false}), isNull);
    expect(
      _payload(_reply(body: <String, Object?>{'screenshotBase64': '!!!'})),
      isNull,
      reason: '坏 base64 当作没有帧',
    );
  });
}
