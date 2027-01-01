import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fushi_engine/media/metadata/credential_redaction.dart';
import 'package:fushi_engine/media/video/metadata/tmdb_video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';

/// BUG-1219 审查发现的凭据泄露守卫。
///
/// PR#548 把刮削失败的完整异常文本摆进弹窗（可选中 + 一键复制）。而 TMDB 是
/// key-in-query，`package:http` 的 `ClientException.toString()` 会把整个请求 URL
/// （含 `api_key`）拼进异常。于是用户的 TMDB key 会同时出现在：界面、剪贴板、
/// 错误日志文件、日志上传。这里钉住「抛出去的异常文本里没有 key 值」。
void main() {
  const String key = 'SECRET_TMDB_KEY_1234567890';

  test('metadata_v2 TMDB 传输失败不泄露 query 中的 api_key', () async {
    final VideoMetadataHttpClient transport = VideoMetadataHttpClient(
      client: MockClient((http.Request request) async {
        throw http.ClientException(
          "Failed host lookup: 'api.themoviedb.org'",
          request.url,
        );
      }),
      maxAttempts: 1,
    );
    addTearDown(transport.close);
    final TmdbVideoMetadataProvider provider = TmdbVideoMetadataProvider(
      apiKey: key,
      transport: transport,
    );
    try {
      await provider.search(
        const VideoMetadataSearchRequest(
          title: 'Yani Neko',
          mediaKind: VideoMetadataMediaKind.tv,
        ),
      );
      fail('should throw');
    } on VideoMetadataNetworkException catch (error) {
      final String text = error.toString();
      expect(text.contains(key), isFalse, reason: 'api_key 值泄露进了异常文本：$text');
      expect(text, isNot(contains('api_key=')));
      expect(text, contains('TMDB search'));
      expect(text, contains('ClientException'));
    }
  });

  test('纯函数：各类凭据参数被脱敏，非凭据参数原样保留', () {
    const String raw =
        'uri=https://h/p?query=Yani+Neko&api_key=AAA&token=BBB'
        '&password=CCC&client_secret=DDD&language=zh-CN&page=2';
    final String out = redactCredentialsInText(raw);
    for (final String secret in <String>['AAA', 'BBB', 'CCC', 'DDD']) {
      expect(out.contains(secret), isFalse, reason: '$secret 未被脱敏：$out');
    }
    // 非凭据参数不动（否则排查信息被无谓抹掉）。
    expect(out, contains('query=Yani+Neko'));
    expect(out, contains('language=zh-CN'));
    expect(out, contains('page=2'));
    // AList / OpenList 临期签名直链（PR #1557）：`sign` 也是凭据。
    final String alist = redactCredentialsInText(
      'HttpException: https://od.h/p/a.mkv?sign=EEE:0 uri=…',
    );
    expect(alist.contains('EEE'), isFalse, reason: 'sign 未被脱敏：$alist');
  });

  test('纯函数：值终止符覆盖引号/括号/空白包裹的真实拼法', () {
    expect(
      redactCredentialsInText('a?api_key=XYZ was refused'),
      'a?api_key=$kRedactedPlaceholder was refused',
    );
    expect(
      redactCredentialsInText('("https://h/p?token=XYZ")'),
      '("https://h/p?token=$kRedactedPlaceholder")',
    );
    expect(
      redactCredentialsInText('h/p?key=XYZ&next=1'),
      'h/p?key=$kRedactedPlaceholder&next=1',
    );
  });

  test('纯函数：地址里的用户名口令、Xtream 播放地址路径里的账号口令', () {
    const String r = kRedactedPlaceholder;
    for (final (String from, String to) in <(String, String)>[
      ('打不开 http://bob:p@ss@h:80/list.m3u', '打不开 http://$r@h:80/list.m3u'),
      ('http://h:80/live/bob/secret/12.ts', 'http://h:80/live/$r/12.ts'),
      ('http://h/movie/bob/secret/12.mkv)', 'http://h/movie/$r/12.mkv)'),
      ('http://u:p@h/series/bob/secret/12.mkv', 'http://$r@h/series/$r/12.mkv'),
      (
        'http://h/get.php?username=bob&password=x&type=m3u',
        'http://h/get.php?username=$r&password=$r&type=m3u',
      ),
      // 普通地址、邮箱不动。
      ('https://h/live/index.html', 'https://h/live/index.html'),
      ('见 https://h/a 与 me@example.com', '见 https://h/a 与 me@example.com'),
    ]) {
      expect(redactCredentialsInText(from), to);
    }
  });

  test('redactIptvChannelUrl：网络频道只留主机，本机文件原样', () {
    expect(
      redactIptvChannelUrl('http://u:p@h:80/bob/secret/12?t=1'),
      'http://h:80/$kRedactedPlaceholder',
    );
    expect(redactIptvChannelUrl('rtsp://h'), 'rtsp://h');
    expect(redactIptvChannelUrl('/tv/a.ts'), '/tv/a.ts');
    expect(redactIptvChannelUrl('file:///tv/a.ts'), 'file:///tv/a.ts');
  });

  test('纯函数：空值与无 query 文本不被破坏', () {
    expect(redactCredentialsInText(''), '');
    expect(
      redactCredentialsInText('SocketException: no route to host'),
      'SocketException: no route to host',
    );
    // 空值参数保持原样（没有值可泄露，也不该凭空插入占位符）。
    expect(redactCredentialsInText('?api_key=&x=1'), '?api_key=&x=1');
  });
}
