import 'dart:convert';

import 'package:test/test.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi_engine/media/video/jimaku_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('parseAniListSearchResponse', () {
    test('解析 media 列表', () {
      const String body = '''
{"data":{"Page":{"media":[
  {"id":21,"title":{"romaji":"One Piece","english":"One Piece","native":"ワンピース"}},
  {"id":1,"title":{"romaji":"Cowboy Bebop","english":null,"native":"カウボーイビバップ"}}
]}}}''';
      final List<AniListMedia> media = parseAniListSearchResponse(body);
      expect(media, hasLength(2));
      expect(media[0].id, 21);
      expect(media[0].displayTitle, 'One Piece');
      expect(media[1].displayTitle, 'Cowboy Bebop');
    });

    test('displayTitle 优先级 romaji→english→native→id', () {
      expect(
        const AniListMedia(id: 5, english: 'E', native: 'N').displayTitle,
        'E',
      );
      expect(const AniListMedia(id: 5, native: 'N').displayTitle, 'N');
      expect(const AniListMedia(id: 5).displayTitle, 'AniList #5');
    });

    test('结构不符 / 非法 JSON → 空', () {
      expect(parseAniListSearchResponse('not json'), isEmpty);
      expect(parseAniListSearchResponse('{"data":null}'), isEmpty);
      expect(
        parseAniListSearchResponse('{"data":{"Page":{"media":"x"}}}'),
        isEmpty,
      );
    });
  });

  group('parseJimakuEntries', () {
    test('解析条目（name 回退 english_name / #id）', () {
      const String body = '''
[{"id":10,"name":"鬼滅の刃","anilist_id":101922},
 {"id":11,"name":"  ","english_name":"Demon Slayer"},
 {"id":12}]''';
      final List<JimakuEntry> entries = parseJimakuEntries(body);
      expect(entries, hasLength(3));
      expect(entries[0].name, '鬼滅の刃');
      expect(entries[0].anilistId, 101922);
      expect(entries[1].name, 'Demon Slayer');
      expect(entries[2].name, '#12');
    });

    test('非数组 / 非法 → 空', () {
      expect(parseJimakuEntries('{}'), isEmpty);
      expect(parseJimakuEntries('garbage'), isEmpty);
    });
  });

  group('parseJimakuFiles + JimakuFile', () {
    test('解析文件，缺 name/url 的跳过', () {
      const String body = '''
[{"name":"ep01.ja.srt","url":"https://x/ep01.srt","size":1234,
  "last_modified":"2026-08-01T12:00:00Z"},
 {"name":"ep02.ass","url":"https://x/ep02.ass"},
 {"url":"https://x/no-name"}]''';
      final List<JimakuFile> files = parseJimakuFiles(body);
      expect(files, hasLength(2));
      expect(files[0].name, 'ep01.ja.srt');
      expect(files[0].size, 1234);
      expect(
        files[0].lastModifiedMs,
        DateTime.utc(2026, 8, 1, 12).millisecondsSinceEpoch,
        reason: 'B1 版本卡的「N 天前」来自 last_modified，此前该字段被丢弃',
      );
      expect(files[1].url, 'https://x/ep02.ass');
      expect(files[1].lastModifiedMs, isNull, reason: '缺失/坏时间不挡文件');
    });

    test('extension / isTextSubtitle', () {
      expect(const JimakuFile(name: 'a.SRT', url: 'u').extension, 'srt');
      expect(const JimakuFile(name: 'a.ass', url: 'u').isTextSubtitle, isTrue);
      expect(const JimakuFile(name: 'a.vtt', url: 'u').isTextSubtitle, isTrue);
      expect(const JimakuFile(name: 'a.zip', url: 'u').isTextSubtitle, isFalse);
      expect(const JimakuFile(name: 'noext', url: 'u').extension, '');
    });

    test('BUG-1235 inventory 只统计可解析字幕，并汇总集数、语言与未标集号文件', () {
      final JimakuFileInventory inventory =
          JimakuFileInventory.fromFiles(const <JimakuFile>[
            JimakuFile(name: 'Show S01E01.ja.srt', url: 'u1'),
            JimakuFile(name: 'Show S01E01.zh-cn.ass', url: 'u2'),
            JimakuFile(name: 'Show S01E02.vtt', url: 'u3'),
            JimakuFile(name: 'Show extra.ja.srt', url: 'u4'),
            JimakuFile(name: 'Show S01E03.zip', url: 'u5'),
          ]);

      expect(inventory.files, hasLength(4));
      expect(inventory.episodes, <int>{1, 2});
      expect(inventory.languages, <String>{'ja', 'zh'});
      expect(inventory.unlabeledCount, 1);
      expect(inventory.filesForEpisode(1), hasLength(2));
      expect(inventory.filesForEpisode(3), isEmpty);
    });
  });

  group('detectSubtitleLanguage (TODO-674)', () {
    test('倒数第二段语言后缀', () {
      expect(detectSubtitleLanguage('ep01.ja.srt'), 'ja');
      expect(detectSubtitleLanguage('ep01.jpn.ass'), 'ja');
      expect(detectSubtitleLanguage('ep01.zh-CN.ass'), 'zh');
      expect(detectSubtitleLanguage('ep01.chs.srt'), 'zh');
      expect(detectSubtitleLanguage('ep01.cht.srt'), 'zh');
      expect(detectSubtitleLanguage('ep01.en.vtt'), 'en');
      expect(detectSubtitleLanguage('ep01.eng.srt'), 'en');
      expect(detectSubtitleLanguage('ep01.ko.srt'), 'ko');
    });

    test('Netflix 抽轨的 `ja[cc]` / `en[sdh]` 方括号修饰不挡语言识别', () {
      expect(
        detectSubtitleLanguage('私を喰べたい、ひとでなし.S01E01.WEBRip.Netflix.ja[cc].srt'),
        'ja',
      );
      expect(detectSubtitleLanguage('show.S01E01.en[sdh].srt'), 'en');
      // 修饰剥掉后仍不在白名单 → 照旧不猜。
      expect(detectSubtitleLanguage('show.S01E01.fr[cc].srt'), isNull);
    });

    test('方括号 / 圆括号语言标记', () {
      expect(detectSubtitleLanguage('[CHS]some show.srt'), 'zh');
      expect(detectSubtitleLanguage('[JP] show ep01.srt'), 'ja');
      expect(detectSubtitleLanguage('show (ENG).srt'), 'en');
    });

    test('中日韩文字语言标记', () {
      expect(detectSubtitleLanguage('鬼滅の刃 日本語字幕.srt'), 'ja');
      expect(detectSubtitleLanguage('某番 简体中文.ass'), 'zh');
      expect(detectSubtitleLanguage('某番 繁體.ass'), 'zh');
    });

    test('认不出 / 无后缀 → null（保底，绝不猜错）', () {
      expect(detectSubtitleLanguage('ep01.srt'), isNull);
      expect(detectSubtitleLanguage('no-ext'), isNull);
      expect(detectSubtitleLanguage('ep01.fr.srt'), isNull); // 白名单外
      expect(detectSubtitleLanguage('ep01.1080p.srt'), isNull);
    });

    test('复合标记、台标与白名单外语言不挡住日 / 中 / 英', () {
      const Map<String, String?> cases = <String, String?>{
        'Show 01 [CHS_JPN].ass': 'zh',
        'Show 01 [JP-SC].ass': 'ja',
        'Show 01 [sc-jp].ass': 'zh',
        'Show.01.ENG-JPN.srt': 'en',
        'Show.01.English-SDH.srt': 'en',
        '[BS][JPN] Show 01.ass': 'ja',
        'Watch (It) [JPN].srt': 'ja',
        'Say.It [JPN].srt': 'ja',
        'No.Game.No.[JPN].srt': 'ja',
        'Show 日本語.fr.srt': 'ja',
        'Show.S01E01.ja[cc].srt': 'ja',
        'Show 日文简体.srt': 'zh',
      };
      cases.forEach((String name, String? want) {
        expect(detectSubtitleLanguage(name), want, reason: name);
      });
    });

    test('印地语标记：.hi. / .hin. / [Hindi] / 天城文标记；不误判英文 hi 或听障 [HI]', () {
      expect(detectSubtitleLanguage('ep01.hi.srt'), 'hi');
      expect(detectSubtitleLanguage('ep01.hin.ass'), 'hi');
      expect(detectSubtitleLanguage('ep01.hi-IN.srt'), 'hi');
      expect(detectSubtitleLanguage('Show.S01E01.WEBRip.hi[cc].srt'), 'hi');
      expect(detectSubtitleLanguage('Show.S01E01.TV.hi.srt'), 'hi');
      expect(detectSubtitleLanguage('Show [BD].hi.srt'), 'hi');
      expect(detectSubtitleLanguage('ep01.hindi.srt'), 'hi');
      expect(detectSubtitleLanguage('Show [Hindi].srt'), 'hi');
      expect(detectSubtitleLanguage('Show (Hindi).srt'), 'hi');
      expect(detectSubtitleLanguage('Show [HIN].srt'), 'hi');
      expect(detectSubtitleLanguage('Show (HIN).srt'), 'hi');
      expect(detectSubtitleLanguage('Show [hi-IN].srt'), 'hi');
      expect(detectSubtitleLanguage('Show हिन्दी.srt'), 'hi');
      expect(detectSubtitleLanguage('Show हिंदी.srt'), 'hi');
      expect(detectSubtitleLanguage('Show 印地语.srt'), 'hi');
      // 英文标题里的裸词 hi 与听障标记 [HI] / .en.hi.srt 不误判成印地语。
      expect(detectSubtitleLanguage('Hi Score Girl - 01.srt'), isNull);
      expect(detectSubtitleLanguage('Say Hi.srt'), isNull);
      expect(detectSubtitleLanguage('High School DxD - 01.srt'), isNull);
      expect(detectSubtitleLanguage('Show [HI].srt'), isNull);
      expect(detectSubtitleLanguage('Show (HI).srt'), isNull);
      expect(detectSubtitleLanguage('Show [HI-CC].srt'), isNull);
      expect(detectSubtitleLanguage('Show [HI-EN].srt'), isNull);
      expect(detectSubtitleLanguage('ep01.hi-sdh.srt'), isNull);
      expect(detectSubtitleLanguage('ep01.hi-cc.srt'), isNull);
      expect(detectSubtitleLanguage('ep01.hi-forced.srt'), isNull);
      expect(detectSubtitleLanguage('ep01.hi-en.srt'), isNull);
      expect(detectSubtitleLanguage('Movie.Hi-Fi.srt'), isNull);
      expect(detectSubtitleLanguage('Show [Hi-Fi].srt'), isNull);
      expect(detectSubtitleLanguage('Movie.Hi-Def.srt'), isNull);
      expect(detectSubtitleLanguage('Movie.2024.1080p.WEB-DL.HI.srt'), isNull);
      expect(detectSubtitleLanguage('Show.S01E01.en.hi.srt'), 'en');
      expect(detectSubtitleLanguage('Show.S01E01.eng.HI.srt'), 'en');
      expect(detectSubtitleLanguage('Show.S01E01.English.hi.srt'), 'en');
      expect(detectSubtitleLanguage('Show.S01E01.fr.hi.srt'), isNull);
      expect(detectSubtitleLanguage('Show.S01E01.de.HI.srt'), isNull);
      expect(detectSubtitleLanguage('Show.S01E01.nl.hi.srt'), isNull);
      expect(detectSubtitleLanguage('Show.S01E01.sv.hi.srt'), isNull);
      expect(detectSubtitleLanguage('Show.S01E01.ms.hi.srt'), isNull);
      expect(detectSubtitleLanguage('Show.S01E01.en.forced.hi.srt'), 'en');
      expect(detectSubtitleLanguage('Show.S01E01.en.1080p.HI.srt'), 'en');
      expect(detectSubtitleLanguage('Show.S01E01.en.2.hi.srt'), 'en');
      expect(detectSubtitleLanguage('Show [en].hi.srt'), 'en');
      expect(detectSubtitleLanguage('Show (English).hi.srt'), 'en');
      expect(detectSubtitleLanguage('Show [zh-Hans].hi.srt'), 'zh');
      expect(detectSubtitleLanguage('Show [hi-Deva].srt'), 'hi');
      expect(detectSubtitleLanguage('Show [fr].hi.srt'), isNull);
      // 普通片名词 / 年份不越过误判为挪威语或意大利语。
      expect(detectSubtitleLanguage('No.Game.No.Life.hi.srt'), 'hi');
      expect(detectSubtitleLanguage('It.2017.hi.srt'), 'hi');
    });
  });

  group('buildListFilesUri (TODO-674)', () {
    test('无 episode → 不带 query（向后兼容旧路径）', () {
      final Uri uri = buildListFilesUri('https://jimaku.cc/api', 42);
      expect(uri.toString(), 'https://jimaku.cc/api/entries/42/files');
      expect(uri.queryParameters, isEmpty);
    });

    test('有 episode → 拼 episode=<n>', () {
      final Uri uri = buildListFilesUri(
        'https://jimaku.cc/api',
        42,
        episode: 7,
      );
      expect(uri.queryParameters['episode'], '7');
      expect(uri.path, '/api/entries/42/files');
    });
  });

  group('parseSubtitleEpisode（字幕文件名集号解析）', () {
    test('结尾集号带字幕扩展名 + 语言子标签', () {
      // `.srt` 扩展名 + `.ja` 语言子标签都被剥掉后才能命中破折号集号。
      expect(parseSubtitleEpisode('[Group] Show - 12.ja.srt'), 12);
      expect(parseSubtitleEpisode('[Group] Show - 12.hi.srt'), 12);
      expect(parseSubtitleEpisode('[Group] Show - 12.hin.srt'), 12);
      expect(parseSubtitleEpisode('Show - 05.srt'), 5);
    });

    test('CJK / EP / SxxEyy 前缀集号', () {
      expect(parseSubtitleEpisode('第08話.ass'), 8);
      expect(parseSubtitleEpisode('Show E03.vtt'), 3);
      expect(parseSubtitleEpisode('Show S02E10.zh-cn.ssa'), 10);
    });

    test('认不出集号 → null（不误判系列名里的数字）', () {
      expect(parseSubtitleEpisode('Steins;Gate.srt'), isNull);
      expect(parseSubtitleEpisode('movie.ja.ass'), isNull);
    });

    test('JimakuFile.episode 派生自文件名', () {
      const JimakuFile f = JimakuFile(
        name: 'Bocchi - 07.ja.srt',
        url: 'https://x/7',
      );
      expect(f.episode, 7);
    });
  });

  group('JimakuClient.searchEntries（AniList id → 文本回退，BUG-1002）', () {
    test('anilist_id 命中 → 直接返回，不再走文本搜', () async {
      final List<String> calls = <String>[];
      final MockClient client = MockClient((http.Request req) async {
        final Map<String, String> p = req.url.queryParameters;
        if (p.containsKey('anilist_id')) {
          calls.add('id:${p['anilist_id']}');
          // 用 utf8 字节构造（贴合线上：body 是服务器 utf8 原始字节，
          // 而 http.Response 的 String 构造无 charset 时按 latin1 编码会毁日文）。
          return http.Response.bytes(
            utf8.encode('[{"id":10,"name":"命中"}]'),
            200,
          );
        }
        calls.add('query:${p['query']}');
        return http.Response('[]', 200);
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      final List<JimakuEntry> entries = await jc.searchEntries(
        anilistId: 21,
        queryFallbacks: <String>['とむとじぇりーごっこ'],
      );
      expect(entries, hasLength(1));
      expect(entries.first.name, '命中');
      expect(calls, <String>['id:21']); // 未回退文本搜
    });

    test('anilist_id 空 → 按序回退文本搜、跳过空串、首个命中即停（复现本 bug）', () async {
      final List<String> calls = <String>[];
      final MockClient client = MockClient((http.Request req) async {
        final Map<String, String> p = req.url.queryParameters;
        if (p.containsKey('anilist_id')) {
          calls.add('id');
          return http.Response('[]', 200); // 条目未挂 AniList id
        }
        calls.add('query:${p['query']}');
        if (p['query'] == 'とむとじぇりーごっこ') {
          return http.Response.bytes(
            utf8.encode('[{"id":7,"name":"字幕在此"}]'),
            200,
          );
        }
        return http.Response('[]', 200);
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      // 显式钉动画档：这条用例验的是「id → 文本」的回退顺序，不该被
      // BUG-1694 的 anime=true/false 两档兜底混进额外请求。
      final List<JimakuEntry> entries = await jc.searchEntries(
        anilistId: 999,
        queryFallbacks: <String>['', 'Tom Jerry romaji', 'とむとじぇりーごっこ'],
        animeFilter: JimakuAnimeFilter.anime,
      );
      expect(entries, hasLength(1));
      expect(entries.first.name, '字幕在此');
      // 空串被跳过；命中后不再尝试后续（此处第 3 个即命中，无第 4 个）。
      expect(calls, <String>[
        'id',
        'query:Tom Jerry romaji',
        'query:とむとじぇりーごっこ',
      ]);
    });

    group('BUG-1694 anime 硬过滤', () {
      test('从不拼 anime 参数 = 永远只搜服务端缺省的动画子集（真人剧 0 结果）', () async {
        final List<String?> animeParams = <String?>[];
        final MockClient client = MockClient((http.Request req) async {
          animeParams.add(req.url.queryParameters['anime']);
          return http.Response('[]', 200);
        });
        final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
        await jc.searchByQuery('半沢直樹');
        // 缺省 either：先 true 再 false。少了 'false' 那一发，Jimaku 上数千条
        // 真人条目就是搜不到——那正是本 bug。
        expect(animeParams, <String>['true', 'false']);
      });

      test('liveAction 只发一次 anime=false', () async {
        final List<String?> animeParams = <String?>[];
        final MockClient client = MockClient((http.Request req) async {
          animeParams.add(req.url.queryParameters['anime']);
          return http.Response('[{"id":5,"name":"drama"}]', 200);
        });
        final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
        final List<JimakuEntry> entries = await jc.searchByQuery(
          '半沢直樹',
          animeFilter: JimakuAnimeFilter.liveAction,
        );
        expect(entries.single.name, 'drama');
        expect(animeParams, <String>['false']);
      });

      test('动画命中就不再为真人多打一次（either 的请求数不比改动前多）', () async {
        final List<String?> animeParams = <String?>[];
        final MockClient client = MockClient((http.Request req) async {
          animeParams.add(req.url.queryParameters['anime']);
          return http.Response('[{"id":9,"name":"anime hit"}]', 200);
        });
        final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
        expect((await jc.searchByAnilistId(21)).single.name, 'anime hit');
        expect(animeParams, <String>['true']);
      });
    });

    test('anilist_id 与全部文本都空 → 空', () async {
      final MockClient client = MockClient(
        (http.Request req) async => http.Response('[]', 200),
      );
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      expect(
        await jc.searchEntries(
          anilistId: 1,
          queryFallbacks: <String>['a', 'b'],
        ),
        isEmpty,
      );
    });

    test('无 anilistId → 仅按文本回退', () async {
      final MockClient client = MockClient((http.Request req) async {
        if (req.url.queryParameters.containsKey('query')) {
          return http.Response('[{"id":3,"name":"q"}]', 200);
        }
        return http.Response('[]', 200);
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      final List<JimakuEntry> entries = await jc.searchEntries(
        queryFallbacks: <String>['x'],
      );
      expect(entries.single.name, 'q');
    });
  });

  group('TMDB 精确匹配（BUG-1849）', () {
    test('jimakuTmdbId 按服务端 (tv|movie):(\\d+) 编码', () {
      expect(jimakuTmdbId(movie: false, tmdbId: 12345), 'tv:12345');
      expect(jimakuTmdbId(movie: true, tmdbId: 669204), 'movie:669204');
    });

    test('parseJimakuEntryFlags 解析对象，缺字段/非对象 → false', () {
      final JimakuEntryFlags flags = parseJimakuEntryFlags(<String, Object?>{
        'anime': false,
        'movie': true,
        'adult': false,
      });
      expect(flags.anime, isFalse);
      expect(flags.movie, isTrue);
      expect(flags.unverified, isFalse); // 缺字段
      expect(flags.isLiveAction, isTrue);

      const JimakuEntryFlags empty = JimakuEntryFlags();
      expect(parseJimakuEntryFlags(null).anime, empty.anime);
      expect(parseJimakuEntryFlags(8).movie, isFalse); // 不解析 bitfield 形态
    });

    test('parseJimakuEntries 解析 tmdb_id / japanese_name / flags', () {
      const String body = '''
[{"id":6270,"name":"\\"Kakure Bitch\\" Yattemashita","japanese_name":"かくれビッチやってました",
  "tmdb_id":"movie:669204","flags":{"anime":false,"movie":true,"adult":false,
  "external":false,"unverified":false}}]''';
      final List<JimakuEntry> entries = parseJimakuEntries(body);
      final JimakuEntry entry = entries.single;
      expect(entry.tmdbId, 'movie:669204');
      expect(entry.japaneseName, 'かくれビッチやってました');
      expect(entry.flags.isLiveAction, isTrue);
      expect(entry.flags.movie, isTrue);
    });

    test('name 空时回退 japanese_name（真人条目常无 romaji 名）', () {
      final List<JimakuEntry> entries = parseJimakuEntries(
        '[{"id":9,"name":"","english_name":"","japanese_name":"最愛"}]',
      );
      expect(entries.single.name, '最愛');
    });

    test('searchByTmdbId 走 tmdb_id 检索键，缺省 either 两档都试', () async {
      final List<String> seen = <String>[];
      final MockClient client = MockClient((http.Request req) async {
        final Map<String, String> p = req.url.queryParameters;
        seen.add('${p['anime']}:${p['tmdb_id']}');
        return http.Response('[]', 200);
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      // 分类过滤先于 ID 匹配执行：只查一边会漏（TMDB 既可能挂真人条目，也可能挂动画剧场版）。
      await jc.searchByTmdbId('  tv:12345  ');
      expect(seen, <String>['true:tv:12345', 'false:tv:12345']);
    });

    test('已知真人 → 只发一次 anime=false（复用既有三态，不多打请求）', () async {
      final List<String> seen = <String>[];
      final MockClient client = MockClient((http.Request req) async {
        final Map<String, String> p = req.url.queryParameters;
        seen.add('${p['anime']}:${p['tmdb_id']}');
        return http.Response.bytes(utf8.encode('[{"id":4,"name":"最愛"}]'), 200);
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      final List<JimakuEntry> entries = await jc.searchByTmdbId(
        'tv:126991',
        animeFilter: JimakuAnimeFilter.liveAction,
      );
      expect(entries.single.name, '最愛');
      expect(seen, <String>['false:tv:126991']);
    });

    test('空 tmdb_id 不发请求', () async {
      final MockClient client = MockClient((http.Request req) async {
        fail('空 TMDB id 不该产生网络请求：${req.url}');
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      expect(await jc.searchByTmdbId('   '), isEmpty);
    });

    test('searchEntries 顺序：anilist → tmdb → 文本；权威键命中即停', () async {
      final List<String> calls = <String>[];
      final MockClient client = MockClient((http.Request req) async {
        final Map<String, String> p = req.url.queryParameters;
        if (p.containsKey('anilist_id')) {
          calls.add('anilist');
          return http.Response('[]', 200); // 真人条目从不挂 AniList id
        }
        if (p.containsKey('tmdb_id')) {
          calls.add('tmdb:${p['tmdb_id']}');
          return http.Response.bytes(
            utf8.encode('[{"id":4,"name":"最愛"}]'),
            200,
          );
        }
        calls.add('query:${p['query']}');
        return http.Response('[]', 200);
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      final List<JimakuEntry> entries = await jc.searchEntries(
        anilistId: 21,
        tmdbId: 'tv:126991',
        queryFallbacks: <String>['最愛'],
        animeFilter: JimakuAnimeFilter.liveAction,
      );
      expect(entries.single.name, '最愛');
      // TMDB 命中后不得再拿显示名去模糊碰——那正是本 bug 之前唯一的路。
      expect(calls, <String>['anilist', 'tmdb:tv:126991']);
    });

    test('无 tmdbId 时行为与改动前逐字节一致（不多发请求）', () async {
      final List<String> calls = <String>[];
      final MockClient client = MockClient((http.Request req) async {
        final Map<String, String> p = req.url.queryParameters;
        expect(p.containsKey('tmdb_id'), isFalse);
        calls.add(p.containsKey('anilist_id') ? 'anilist' : 'query');
        return http.Response('[{"id":1,"name":"a"}]', 200);
      });
      final JimakuClient jc = JimakuClient(apiKey: 'k', client: client);
      await jc.searchEntries(
        anilistId: 21,
        queryFallbacks: <String>['x'],
        animeFilter: JimakuAnimeFilter.anime,
      );
      expect(calls, <String>['anilist']);
    });
  });

  group('JimakuClient.listFiles strict availability check', () {
    test('默认保持 fail-open，预检查严格模式保留 HTTP 状态码', () async {
      final JimakuClient jc = JimakuClient(
        apiKey: 'k',
        client: MockClient(
          (http.Request request) async => http.Response('unavailable', 503),
        ),
      );

      expect(await jc.listFiles(42), isEmpty);
      await expectLater(
        jc.listFiles(42, throwOnError: true),
        throwsA(
          isA<JimakuRequestException>().having(
            (JimakuRequestException e) => e.statusCode,
            'status',
            503,
          ),
        ),
      );
    });

    test('BUG-1235 malformed HTTP 200 严格模式报失败，合法 [] 仍是零字幕', () async {
      final JimakuClient malformed = JimakuClient(
        apiKey: 'k',
        client: MockClient(
          (http.Request request) async => http.Response('{not-json', 200),
        ),
      );
      addTearDown(malformed.close);

      // 历史调用保持 fail-open。
      expect(await malformed.listFiles(42), isEmpty);
      // 但库存预检查不能把 malformed 200 冒充成合法空数组。
      await expectLater(
        malformed.listFiles(42, throwOnError: true),
        throwsA(
          isA<JimakuRequestException>().having(
            (JimakuRequestException e) => e.statusCode,
            'status',
            isNull,
          ),
        ),
      );

      final JimakuClient validEmpty = JimakuClient(
        apiKey: 'k',
        client: MockClient(
          (http.Request request) async => http.Response('[]', 200),
        ),
      );
      addTearDown(validEmpty.close);
      expect(await validEmpty.listFiles(42, throwOnError: true), isEmpty);
    });

    test('strict 模式拒绝缺 name/url 的数组元素，默认模式仍跳过', () async {
      final JimakuClient client = JimakuClient(
        apiKey: 'k',
        client: MockClient(
          (http.Request request) async =>
              http.Response('[{"name":"missing-url"}]', 200),
        ),
      );
      addTearDown(client.close);

      expect(await client.listFiles(42), isEmpty);
      await expectLater(
        client.listFiles(42, throwOnError: true),
        throwsA(isA<JimakuRequestException>()),
      );
    });
  });
}
