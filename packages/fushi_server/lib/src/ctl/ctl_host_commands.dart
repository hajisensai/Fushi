/// `ctl` 里经 admin 代理（`/api/admin/host/*`）调用互联接口的动作。
///
/// 互联的库 / 刮削 / 进度 / 任务接口原本只对已配对 peer 开放；admin API 以 host
/// 身份进程内代调（见 admin_api.dart `_hostProxy`），这里把常用的几组包成命令，
/// 其余用 `ctl host <METHOD> <path>` 直调。路径一律是互联路径去掉 `/api/` 前缀。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_engine/asr/asr_host_job_runner.dart'
    show asrAudioProfileForJob;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart'
    show VideoSubtitleJobParams, kVideoSubtitleJobKind;
import 'package:path/path.dart' as p;
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_cli/cli_output.dart';

/// admin 代理前缀。
const String kHostProxy = '/api/admin/host';

/// 一个经代理的单请求动作。
class CtlHostRequest {
  const CtlHostRequest(
    this.method,
    this.path, {
    this.body,
    this.query,
    this.listKey,
  });

  final String method;

  /// 已含 [kHostProxy] 前缀的完整 admin 路径。
  final String path;
  final Object? body;
  final Map<String, String>? query;

  /// 响应是列表（或 `{listKey: [...]}`）时用于一行一条渲染；null 表示按通用规则输出。
  final String? listKey;
}

/// 本文件负责的顶层动作名（`ctl_commands.dart` 据此转交）。
const Set<String> kCtlHostActions = <String>{
  'host',
  'books',
  'videos',
  'audiobooks',
  'manga',
  'dict',
  'metadata',
  'scrape',
  'activity',
  'collections',
  'tags',
  'tombstones',
  'assistant',
};

/// 往 `ctl` 参数表里补本文件用到的选项。
void addCtlHostOptions(ArgParser parser) {
  parser
    ..addOption(
      'set',
      help: tr(
        'progress / position / delay / playback：写入的 JSON（不给则读取）',
        'progress / position / delay / playback: JSON to write (read when omitted)',
      ),
    )
    ..addOption(
      'query',
      abbr: 'q',
      help: tr('scrape search：搜索词', 'scrape search: search term'),
    )
    ..addOption(
      'collection',
      help: tr(
        'scrape：按合集定位作品（合集名）',
        'scrape: locate the work by collection (collection name)',
      ),
    )
    ..addOption(
      'collection-type',
      help: tr(
        'scrape：合集类型（配合 --collection）',
        'scrape: collection type (used with --collection)',
      ),
    )
    ..addOption(
      'provider',
      help: tr(
        'scrape identify / downloads add：anidb | mal | tmdb',
        'scrape identify / downloads add: anidb | mal | tmdb',
      ),
    )
    ..addOption(
      'external-id',
      help: tr(
        'scrape identify / downloads add：该来源的作品 id',
        'scrape identify / downloads add: the work id at that provider',
      ),
    )
    ..addOption(
      'which',
      help: tr(
        'videos subtitle clear：primary | secondary | all',
        'videos subtitle clear: primary | secondary | all',
      ),
      defaultsTo: 'primary',
    )
    ..addFlag(
      'all-sidecars',
      negatable: false,
      help: tr(
        'videos subtitle clear：视频旁全部 sidecar 字幕都备份挪走',
        'videos subtitle clear: back up and move away all sidecar subtitles next to the video',
      ),
    )
    ..addOption(
      'lang',
      help: tr(
        'videos subtitle backfill：要的字幕语言（如 ja），缺省按 host 设置',
        'videos subtitle backfill: subtitle language wanted (e.g. ja), defaults to the host setting',
      ),
    )
    ..addOption(
      'episode-group',
      help: tr(
        'scrape identify / episode-group：TMDB 分集排序 id',
        'scrape identify / episode-group: TMDB episode group id',
      ),
    )
    ..addOption(
      'feature',
      help: tr('assistant start：功能名', 'assistant start: feature name'),
    )
    ..addOption(
      'locale',
      help: tr('assistant start：界面语言', 'assistant start: UI language'),
      defaultsTo: 'zh-CN',
    )
    ..addOption(
      'after',
      help: tr(
        'assistant show：只要比这个 revision 新的视图',
        'assistant show: only views newer than this revision',
      ),
    )
    ..addFlag(
      'wait',
      negatable: false,
      help: tr(
        'assistant show：长轮询等新视图；jobs submit：等任务结束',
        'assistant show: long-poll for a new view; jobs submit: wait for the job to finish',
      ),
    )
    ..addOption(
      'language',
      abbr: 'l',
      help: tr('jobs submit asr：语言 tag', 'jobs submit asr: language tag'),
      defaultsTo: 'ja',
    )
    ..addOption(
      'profile',
      help: tr(
        'jobs submit asr：cleanSpeech | mixedAudio（缺省按文件扩展名，视频 → mixedAudio）',
        'jobs submit asr: cleanSpeech | mixedAudio (defaults by file extension, video -> mixedAudio)',
      ),
      allowed: <String>['cleanSpeech', 'mixedAudio'],
    )
    ..addOption(
      'out',
      abbr: 'o',
      help: tr(
        'jobs submit / result：产物写到这里',
        'jobs submit / result: write the output here',
      ),
    )
    ..addOption(
      'video-id',
      help: tr(
        'jobs submit video_subtitle：host 库里的视频 id（不上传文件）',
        'jobs submit video_subtitle: video id in the host library (no file upload)',
      ),
    )
    ..addOption(
      'episode',
      help: tr(
        'jobs submit video_subtitle：配合 --video-id，播放列表第几集（从 0 起）',
        'jobs submit video_subtitle: with --video-id, the playlist episode index (from 0)',
      ),
    )
    ..addOption(
      'disc-title',
      help: tr(
        'jobs submit video_subtitle：配合 --video-id，同一张原盘上的另一条 title（相对盘根：'
            '蓝光 BDMV/PLAYLIST/00005.mpls，多角度 title 的第 N 个角度写角度成员路径 '
            'BDMV/PLAYLIST/00001.a2.mpls，DVD 写 VIDEO_TS/TITLE_03.dvdtitle、它的第 N 个角度写 '
            'VIDEO_TS/TITLE_03.a2.dvdtitle）；不与 --episode 同给',
        'jobs submit video_subtitle: with --video-id, another title on the same disc (relative to '
            'the disc root: Blu-ray BDMV/PLAYLIST/00005.mpls, angle N of a multi-angle title as the '
            'angle member path BDMV/PLAYLIST/00001.a2.mpls, DVD VIDEO_TS/TITLE_03.dvdtitle, its angle N '
            'VIDEO_TS/TITLE_03.a2.dvdtitle); not with --episode',
      ),
    )
    ..addOption(
      'audio-track',
      help: tr(
        'jobs submit video_subtitle：配合 --video-id，识别第几条音轨（从 0 起，ffmpeg 0:a:N）；'
            '缺省按识别语言挑',
        'jobs submit video_subtitle: with --video-id, which audio track to recognize (from 0, '
            'ffmpeg 0:a:N); defaults to picking by recognition language',
      ),
    )
    ..addOption(
      'collection-id',
      help: tr(
        'jobs submit video_subtitle：整季（合集 id）',
        'jobs submit video_subtitle: whole season (collection id)',
      ),
    )
    ..addFlag(
      'ai',
      defaultsTo: true,
      help: tr(
        'jobs submit video_subtitle：AI 校对（--no-ai 关）',
        'jobs submit video_subtitle: AI proofreading (--no-ai turns it off)',
      ),
    )
    ..addOption(
      'segmenter',
      help: tr(
        'jobs submit video_subtitle：auto | moss | window',
        'jobs submit video_subtitle: auto | moss | window',
      ),
      defaultsTo: 'auto',
    )
    ..addOption(
      'moss-backend',
      help: tr(
        'jobs submit video_subtitle：auto | cuda | vulkan | cpu',
        'jobs submit video_subtitle: auto | cuda | vulkan | cpu',
      ),
      defaultsTo: 'auto',
    )
    ..addOption(
      'suffix',
      help: tr(
        'jobs submit video_subtitle：输出 <视频名>.<后缀>.srt',
        'jobs submit video_subtitle: output <video name>.<suffix>.srt',
      ),
      defaultsTo: 'ja',
    )
    ..addFlag(
      'regen-glossary',
      negatable: false,
      help: tr(
        'jobs submit video_subtitle：重新生成专名表',
        'jobs submit video_subtitle: regenerate the proper-noun glossary',
      ),
    );
}

/// 用法说明片段。
String get kCtlHostUsage => tr(
  '''
  ── 经互联接口（admin 代理）──
  books [ls] | progress <bookKey> [--set '<json>']
  videos [ls] [--grep s] | rm <id> | position|playback <id> [--set '<json>']
         | subtitle clear <id> [--which primary|secondary|all] [--all-sidecars]
         | subtitle backfill <id> [--lang ja]
  audiobooks [ls] | position|delay <key> [--set '<json>']
  manga manifest <bookKey>
  dict [ls]
  metadata [ls]
  scrape search <bookUid> -q <词> | identify <bookUid> --provider anidb|mal|tmdb --external-id <id>
         [--media-kind tv|movie] [--episode-group g] | episode-groups <bookUid>
         | episode-group <bookUid> --episode-group <g>      （合集作品用 --collection 名 --collection-type 类型）
         | pending | sweep（补刮从未识别的作品） | ai-identify <pending id>
  activity | collections | tags | tombstones
  jobs submit asr <音频> [-l ja] [--profile cleanSpeech|mixedAudio] [-o x.srt] [--wait] | get <id> | result <id> [产物名] [-o 文件]
       submit video_subtitle [<视频>] [--video-id id [--episode n | --disc-title t] [--audio-track n] | --collection-id n] [--no-ai] [--segmenter auto|moss|window]
              [--moss-backend auto|cuda|vulkan|cpu] [--suffix ja] [--regen-glossary] [--title T] [-o 产物] [--wait]
  assistant start --feature <f> | show <id> [--after n] [--wait] | act <id> '<json>' | stop <id>
  host <GET|POST|PUT|DELETE> <互联路径，如 library/books> ['<json>']   直调任意互联接口''',
  '''
  -- Via the interconnect API (admin proxy) --
  books [ls] | progress <bookKey> [--set '<json>']
  videos [ls] [--grep s] | rm <id> | position|playback <id> [--set '<json>']
         | subtitle clear <id> [--which primary|secondary|all] [--all-sidecars]
         | subtitle backfill <id> [--lang ja]
  audiobooks [ls] | position|delay <key> [--set '<json>']
  manga manifest <bookKey>
  dict [ls]
  metadata [ls]
  scrape search <bookUid> -q <term> | identify <bookUid> --provider anidb|mal|tmdb --external-id <id>
         [--media-kind tv|movie] [--episode-group g] | episode-groups <bookUid>
         | episode-group <bookUid> --episode-group <g>      (for collection works use --collection <name> --collection-type <type>)
         | pending | sweep (scrape works that were never identified) | ai-identify <pending id>
  activity | collections | tags | tombstones
  jobs submit asr <audio> [-l ja] [--profile cleanSpeech|mixedAudio] [-o x.srt] [--wait] | get <id> | result <id> [output name] [-o file]
       submit video_subtitle [<video>] [--video-id id [--episode n | --disc-title t] [--audio-track n] | --collection-id n] [--no-ai] [--segmenter auto|moss|window]
              [--moss-backend auto|cuda|vulkan|cpu] [--suffix ja] [--regen-glossary] [--title T] [-o output] [--wait]
  assistant start --feature <f> | show <id> [--after n] [--wait] | act <id> '<json>' | stop <id>
  host <GET|POST|PUT|DELETE> <interconnect path, e.g. library/books> ['<json>']   Call any interconnect endpoint directly''',
);

/// 把一个代理动作翻成请求；用法不对写 [err] 返回 null。
CtlHostRequest? parseCtlHostAction(
  List<String> rest,
  ArgResults command,
  StringSink err,
) {
  final String action = rest.first;
  final String sub = rest.length > 1 ? rest[1] : '';
  final List<String> args = rest.length > 2
      ? rest.sublist(2)
      : const <String>[];
  String? arg(int i) => i < args.length ? args[i] : null;
  String seg(String v) => Uri.encodeComponent(v);

  CtlHostRequest? usage(String text) {
    err.writeln(
      tr('用法: fushi_server ctl $text', 'Usage: fushi_server ctl $text'),
    );
    return null;
  }

  /// `--set` 给了 → PUT 该 JSON；没给 → GET。
  CtlHostRequest? readOrWrite(String path) {
    final String? set = command['set'] as String?;
    if (set == null) return CtlHostRequest('GET', '$kHostProxy/$path');
    final Object? body = _jsonObject(set, err);
    return body == null
        ? null
        : CtlHostRequest('PUT', '$kHostProxy/$path', body: body);
  }

  switch (action) {
    case 'books':
      switch (sub) {
        case '' || 'ls':
          return const CtlHostRequest(
            'GET',
            '$kHostProxy/library/books',
            listKey: '',
          );
        case 'progress' when arg(0) != null:
          return readOrWrite('library/books/${seg(arg(0)!)}/progress');
      }
      return usage("books [ls] | books progress <bookKey> [--set '<json>']");

    case 'videos':
      switch (sub) {
        case '' || 'ls':
          return const CtlHostRequest(
            'GET',
            '$kHostProxy/library/videos',
            listKey: '',
          );
        case 'rm' when arg(0) != null:
          return CtlHostRequest(
            'DELETE',
            '$kHostProxy/library/videos/${seg(arg(0)!)}',
          );
        case 'position' || 'playback' when arg(0) != null:
          return readOrWrite('library/videos/${seg(arg(0)!)}/$sub');
        case 'subtitle' when arg(0) == 'clear' && arg(1) != null:
          final String which = command['which'] as String;
          if (!const <String>{'primary', 'secondary', 'all'}.contains(which)) {
            return usage(
              'videos subtitle clear <id> [--which primary|secondary|all] [--all-sidecars]',
            );
          }
          return CtlHostRequest(
            'DELETE',
            '$kHostProxy/library/videos/${seg(arg(1)!)}/subtitle',
            query: <String, String>{
              'which': which,
              if (command['all-sidecars'] as bool) 'sidecars': 'all',
            },
          );
        case 'subtitle' when arg(0) == 'backfill' && arg(1) != null:
          final String? lang = command['lang'] as String?;
          return CtlHostRequest(
            'POST',
            '$kHostProxy/library/videos/${seg(arg(1)!)}/subtitle/backfill',
            body: <String, Object?>{
              if (lang != null && lang.trim().isNotEmpty)
                'language': lang.trim(),
            },
          );
      }
      return usage(
        "videos [ls] [--grep s] | videos rm <id> | videos position|playback <id> [--set '<json>'] | "
        'videos subtitle clear <id> [--which primary|secondary|all] [--all-sidecars] | '
        'videos subtitle backfill <id> [--lang ja]',
      );

    case 'audiobooks':
      switch (sub) {
        case '' || 'ls':
          return const CtlHostRequest(
            'GET',
            '$kHostProxy/library/audiobooks',
            listKey: '',
          );
        case 'position' || 'delay' when arg(0) != null:
          return readOrWrite('library/audiobooks/${seg(arg(0)!)}/$sub');
      }
      return usage(
        "audiobooks [ls] | audiobooks position|delay <key> [--set '<json>']",
      );

    case 'manga':
      if (sub == 'manifest' && arg(0) != null) {
        return CtlHostRequest(
          'GET',
          '$kHostProxy/library/manga/${seg(arg(0)!)}/manifest',
        );
      }
      return usage('manga manifest <bookKey>');

    case 'dict':
      if (sub == '' || sub == 'ls') {
        return const CtlHostRequest(
          'GET',
          '$kHostProxy/library/dictionaries',
          listKey: '',
        );
      }
      return usage('dict [ls]');

    case 'metadata':
      if (sub == '' || sub == 'ls') {
        return const CtlHostRequest('GET', '$kHostProxy/library/metadata');
      }
      return usage('metadata [ls]');

    case 'activity' || 'collections' || 'tags' || 'tombstones':
      return CtlHostRequest(
        'GET',
        action == 'tombstones'
            ? '$kHostProxy/tombstones'
            : '$kHostProxy/library/$action',
      );

    case 'scrape':
      if (sub == 'pending') {
        return const CtlHostRequest(
          'GET',
          '/api/admin/scrape/pending',
          listKey: 'works',
        );
      }
      if (sub == 'sweep') {
        return const CtlHostRequest('POST', '/api/admin/scrape/sweep');
      }
      if (sub == 'ai-identify') {
        if (arg(0) == null) {
          return usage(
            tr(
              'scrape ai-identify <待确认作品 id（scrape pending 的第一列）>',
              'scrape ai-identify <pending work id (first column of scrape pending)>',
            ),
          );
        }
        return CtlHostRequest(
          'POST',
          '/api/admin/scrape/ai-identify',
          body: <String, Object?>{'id': arg(0)},
        );
      }
      final Map<String, Object?>? key = _workKey(arg(0), command);
      switch (sub) {
        case 'search' when key != null:
          final String? query = command['query'] as String?;
          if (query == null || query.trim().isEmpty) {
            return usage(
              tr(
                'scrape search <bookUid> -q <搜索词>',
                'scrape search <bookUid> -q <search term>',
              ),
            );
          }
          return CtlHostRequest(
            'POST',
            '$kHostProxy/library/metadata/candidates',
            body: <String, Object?>{'key': key, 'query': query.trim()},
            listKey: 'candidates',
          );
        case 'identify' when key != null:
          final String? provider = command['provider'] as String?;
          final String? externalId = command['external-id'] as String?;
          // `--media-kind` 与 downloads add 共用（那边缺省 movie）；刮削动画缺省按 tv。
          final String mediaKind = command.wasParsed('media-kind')
              ? command['media-kind'] as String
              : 'tv';
          if (provider == null ||
              externalId == null ||
              !const <String>{'tv', 'movie'}.contains(mediaKind)) {
            return usage(
              'scrape identify <bookUid> --provider anidb|mal|tmdb --external-id <id> [--media-kind tv|movie]',
            );
          }
          return CtlHostRequest(
            'POST',
            '$kHostProxy/library/metadata/scrape',
            body: <String, Object?>{
              'key': key,
              'lookup': <String, Object?>{
                'provider': provider,
                'externalId': externalId,
                'mediaKind': mediaKind,
                if (command['episode-group'] != null)
                  'episodeGroupId': command['episode-group'] as String,
              },
            },
          );
        case 'episode-groups' when key != null:
          return CtlHostRequest(
            'POST',
            '$kHostProxy/library/metadata/episode-groups',
            body: <String, Object?>{'key': key},
          );
        case 'episode-group'
            when key != null && command['episode-group'] != null:
          return CtlHostRequest(
            'POST',
            '$kHostProxy/library/metadata/episode-group',
            body: <String, Object?>{
              'key': key,
              'episodeGroupId': command['episode-group'] as String,
            },
          );
      }
      return usage(
        tr(
          'scrape pending | scrape search <bookUid> -q <词> | scrape identify <bookUid> --provider p --external-id id '
              '| scrape episode-groups <bookUid> | scrape episode-group <bookUid> --episode-group g',
          'scrape pending | scrape search <bookUid> -q <term> | scrape identify <bookUid> --provider p --external-id id '
              '| scrape episode-groups <bookUid> | scrape episode-group <bookUid> --episode-group g',
        ),
      );

    case 'assistant':
      switch (sub) {
        case 'start':
          final String? feature = command['feature'] as String?;
          if (feature == null || feature.trim().isEmpty) {
            return usage(
              tr(
                'assistant start --feature <功能名>',
                'assistant start --feature <feature name>',
              ),
            );
          }
          return CtlHostRequest(
            'POST',
            '$kHostProxy/assistant/sessions',
            body: <String, Object?>{
              'feature': feature.trim(),
              'locale': command['locale'] as String,
            },
          );
        case 'show' when arg(0) != null:
          return CtlHostRequest(
            'GET',
            '$kHostProxy/assistant/sessions/${seg(arg(0)!)}',
            query: <String, String>{
              if (command['after'] != null) 'after': command['after'] as String,
              if (command['wait'] as bool) 'wait': '1',
            },
          );
        case 'act' when arg(0) != null && arg(1) != null:
          final Object? body = _jsonObject(arg(1)!, err);
          return body == null
              ? null
              : CtlHostRequest(
                  'POST',
                  '$kHostProxy/assistant/sessions/${seg(arg(0)!)}/actions',
                  body: body,
                );
        case 'stop' when arg(0) != null:
          return CtlHostRequest(
            'DELETE',
            '$kHostProxy/assistant/sessions/${seg(arg(0)!)}',
          );
      }
      return usage(
        "assistant start --feature f | show <id> [--after n] [--wait] | act <id> '<json>' | stop <id>",
      );

    case 'host':
      final String method = sub.toUpperCase();
      final String? raw = arg(0);
      if (!const <String>{'GET', 'POST', 'PUT', 'DELETE'}.contains(method) ||
          raw == null) {
        return usage(
          tr(
            "host <GET|POST|PUT|DELETE> <互联路径> ['<json>']",
            "host <GET|POST|PUT|DELETE> <interconnect path> ['<json>']",
          ),
        );
      }
      final Uri parsed = Uri.parse(raw.replaceFirst(RegExp(r'^/?(api/)?'), ''));
      Object? body;
      if (arg(1) != null) {
        body = _jsonObject(arg(1)!, err);
        if (body == null) return null;
      }
      return CtlHostRequest(
        method,
        '$kHostProxy/${parsed.path}',
        body: body,
        query: parsed.queryParameters.isEmpty ? null : parsed.queryParameters,
      );
  }
  return usage(kCtlHostUsage);
}

/// `jobs submit|get|result`：互联通用任务协议（host_job_routes.dart），多请求。
///
/// 返回 null 表示不是本函数负责的 jobs 子动作（`jobs ls|rm` 走 admin 自己的接口）。
Future<ExitCode>? runCtlJobsAction(
  AdminClient client,
  ArgResults command, {
  required CommandIo io,
  required ExitCode Function(AdminApiException ex) exitCodeFor,
  Duration pollInterval = const Duration(seconds: 2),
}) {
  final List<String> rest = command.rest;
  final String sub = rest.length > 1 ? rest[1] : '';
  final List<String> args = rest.length > 2
      ? rest.sublist(2)
      : const <String>[];
  switch (sub) {
    case 'submit':
      return _submitJob(
        client,
        command,
        args,
        io: io,
        exitCodeFor: exitCodeFor,
        poll: pollInterval,
      );
    case 'get' when args.isNotEmpty:
      return _guard(io, exitCodeFor, () async {
        final Object? r = await client.get(
          '$kHostProxy/jobs/${Uri.encodeComponent(args.first)}',
        );
        io.writeJson(r);
        return kExitOk;
      });
    case 'result' when args.isNotEmpty:
      return _guard(io, exitCodeFor, () async {
        final String name = args.length > 1
            ? '/${Uri.encodeComponent(args[1])}'
            : '';
        final Object? r = await client.get(
          '$kHostProxy/jobs/${Uri.encodeComponent(args.first)}/result$name',
        );
        return _writeResult(r, command['out'] as String?, io);
      });
  }
  return null;
}

Future<ExitCode> _submitJob(
  AdminClient client,
  ArgResults command,
  List<String> args, {
  required CommandIo io,
  required ExitCode Function(AdminApiException ex) exitCodeFor,
  required Duration poll,
}) async {
  if (args.isNotEmpty && args.first == kVideoSubtitleJobKind) {
    return _submitVideoSubtitleJob(
      client,
      command,
      args.sublist(1),
      io: io,
      exitCodeFor: exitCodeFor,
      poll: poll,
    );
  }
  if (args.length < 2 || args.first != 'asr') {
    io.err.writeln(
      tr(
        '用法: fushi_server ctl jobs submit asr <音频> [-l ja] [-o x.srt] [--wait]',
        'Usage: fushi_server ctl jobs submit asr <audio> [-l ja] [-o x.srt] [--wait]',
      ),
    );
    return io.fail(
      kExitUsage,
      tr(
        '      fushi_server ctl jobs submit video_subtitle [<视频>] [--video-id id | --collection-id n] [--no-ai] …',
        '      fushi_server ctl jobs submit video_subtitle [<video>] [--video-id id | --collection-id n] [--no-ai] …',
      ),
    );
  }
  final File audio = File(args[1]);
  if (!audio.existsSync()) {
    return io.fail(
      kExitNoInput,
      tr('找不到文件: ${audio.path}', 'File not found: ${audio.path}'),
    );
  }
  return _guard(io, exitCodeFor, () async {
    final Object? created = await client.post(
      '$kHostProxy/jobs',
      body: <String, Object?>{
        'kind': 'asr',
        'params': <String, Object?>{
          'language': command['language'] as String,
          'input': 'audio',
          // 上传后的输入名固定是 `audio`（无扩展名），服务端按扩展名判不出视频，
          // 所以素材档位在这边按本地文件名定好再带过去。
          'audioProfile': asrAudioProfileForJob(
            explicit: command['profile'] as String?,
            path: audio.path,
          ).name,
        },
      },
    );
    final String? id = created is Map ? created['jobId']?.toString() : null;
    if (id == null) {
      throw AdminApiException(
        1,
        tr(
          '服务端没返回 jobId: $created',
          'The server did not return a jobId: $created',
        ),
      );
    }
    final String base = '$kHostProxy/jobs/${Uri.encodeComponent(id)}';
    io.err.writeln(
      tr('任务 $id：上传 ${audio.path}…', 'Job $id: uploading ${audio.path}…'),
    );
    await client.sendFile('PUT', '$base/input/audio', file: audio);
    await client.post('$base/start');
    final bool wait = command['wait'] as bool || command['out'] != null;
    if (!wait) {
      io.out.writeln(id);
      return kExitOk;
    }
    while (true) {
      final Object? job = await client.get(base);
      final String state = job is Map ? '${job['state']}' : '?';
      final Object? progress = job is Map ? job['progress'] : null;
      io.err.write(
        '\r$id  $state  ${progress is num ? '${(progress * 100).toStringAsFixed(1)}%' : ''}   ',
      );
      if (state == 'done') {
        io.err.writeln();
        final Object? result = await client.get('$base/result');
        return _writeResult(result, command['out'] as String?, io);
      }
      if (state == 'error' || state == 'cancelled') {
        return io.fail(
          kExitFailure,
          tr(
            '\n任务 $state: ${job is Map ? job['error'] ?? job['message'] ?? '' : ''}',
            '\nJob $state: ${job is Map ? job['error'] ?? job['message'] ?? '' : ''}',
          ),
        );
      }
      await Future<void>.delayed(poll);
    }
  });
}

/// `jobs submit video_subtitle`：参数映射到 `VideoSubtitleJobParams`（host 端同一份
/// 解析，这边先在本地校一遍，拼错的选项不用等上传完才 400）。给了视频文件就上传
/// （输入名保留原文件名：管线缓存按文件名 + 字节数认，重提交才能续上）；否则按
/// `--video-id` / `--collection-id` 处理 host 库里的视频。
Future<ExitCode> _submitVideoSubtitleJob(
  AdminClient client,
  ArgResults command,
  List<String> args, {
  required CommandIo io,
  required ExitCode Function(AdminApiException ex) exitCodeFor,
  required Duration poll,
}) async {
  final File? video = args.isEmpty ? null : File(args.first);
  if (video != null && !video.existsSync()) {
    return io.fail(
      kExitNoInput,
      tr('找不到文件: ${video.path}', 'File not found: ${video.path}'),
    );
  }
  final Map<String, Object?> params = <String, Object?>{
    if (command['video-id'] != null) 'videoId': command['video-id'],
    if (command['episode'] != null) 'episode': command['episode'],
    if (command['disc-title'] != null) 'discTitle': command['disc-title'],
    if (command['audio-track'] != null) 'audioTrack': command['audio-track'],
    if (command['collection-id'] != null)
      'collectionId': command['collection-id'],
    if (command['title'] != null) 'title': command['title'],
    'proofread': command['ai'] as bool,
    'segmenter': command['segmenter'],
    'mossBackend': command['moss-backend'],
    'suffix': command['suffix'],
    'regenerateGlossary': command['regen-glossary'] as bool,
    if (video != null) 'input': p.basename(video.path),
  };
  if (video == null &&
      command['video-id'] == null &&
      command['collection-id'] == null) {
    return io.fail(
      kExitUsage,
      tr(
        '用法: fushi_server ctl jobs submit video_subtitle <视频> | --video-id <id> | --collection-id <n> …',
        'Usage: fushi_server ctl jobs submit video_subtitle <video> | --video-id <id> | --collection-id <n> …',
      ),
    );
  }
  try {
    VideoSubtitleJobParams.parse(params);
  } on FormatException catch (e) {
    return io.fail(kExitUsage, e.message);
  }
  return _guard(io, exitCodeFor, () async {
    final Object? created = await client.post(
      '$kHostProxy/jobs',
      body: <String, Object?>{'kind': kVideoSubtitleJobKind, 'params': params},
    );
    final String? id = created is Map ? created['jobId']?.toString() : null;
    if (id == null) {
      throw AdminApiException(
        1,
        tr(
          '服务端没返回 jobId: $created',
          'The server did not return a jobId: $created',
        ),
      );
    }
    final String base = '$kHostProxy/jobs/${Uri.encodeComponent(id)}';
    if (video != null) {
      io.err.writeln(
        tr('任务 $id：上传 ${video.path}…', 'Job $id: uploading ${video.path}…'),
      );
      await client.sendFile(
        'PUT',
        '$base/input/${Uri.encodeComponent(p.basename(video.path))}',
        file: video,
      );
    }
    await client.post('$base/start');
    final bool wait = command['wait'] as bool || command['out'] != null;
    if (!wait) {
      io.out.writeln(id);
      return kExitOk;
    }
    while (true) {
      final Object? job = await client.get(base);
      final String state = job is Map ? '${job['state']}' : '?';
      final Object? progress = job is Map ? job['progress'] : null;
      final Object? message = job is Map ? job['message'] : null;
      io.err.write(
        '\r$id  $state  ${progress is num ? '${(progress * 100).toStringAsFixed(1)}%' : ''}  ${message ?? ''}   ',
      );
      if (state == 'done') {
        io.err.writeln();
        final Object? result = await client.get('$base/result');
        return _writeResult(result, command['out'] as String?, io);
      }
      if (state == 'error' || state == 'cancelled') {
        return io.fail(
          kExitFailure,
          tr(
            '\n任务 $state: ${job is Map ? job['error'] ?? job['message'] ?? '' : ''}',
            '\nJob $state: ${job is Map ? job['error'] ?? job['message'] ?? '' : ''}',
          ),
        );
      }
      await Future<void>.delayed(poll);
    }
  });
}

/// 任务结果：文本原样；结构化结果是机器可读输出，走统一的 JSON 渲染（写文件时同一份文本）。
ExitCode _writeResult(Object? result, String? outPath, CommandIo io) {
  if (outPath == null) {
    if (result is String) {
      io.out.writeln(result);
    } else {
      io.writeJson(result);
    }
  } else {
    File(
      outPath,
    ).writeAsStringSync(result is String ? result : formatJson(result));
    io.out.writeln(tr('已写入 $outPath', 'Written to $outPath'));
  }
  return kExitOk;
}

Future<ExitCode> _guard(
  CommandIo io,
  ExitCode Function(AdminApiException ex) exitCodeFor,
  Future<ExitCode> Function() body,
) async {
  try {
    return await body();
  } on AdminApiException catch (ex) {
    return io.fail(exitCodeFor(ex), tr('\n失败: $ex', '\nFailed: $ex'));
  }
}

/// 作品定位：位置参数是 bookUid；或 `--collection 名 --collection-type 类型` 指合集作品。
Map<String, Object?>? _workKey(String? bookUid, ArgResults command) {
  final String? collection = command['collection'] as String?;
  if (collection != null) {
    // 服务端的作品键要求 name 与 collectionType 同时给出（VideoMetadataWorkKey.fromJson）。
    final String? type = command['collection-type'] as String?;
    if (type == null) return null;
    return <String, Object?>{
      'collection': <String, Object?>{
        'name': collection,
        'collectionType': type,
      },
    };
  }
  if (bookUid == null || bookUid.isEmpty) return null;
  return <String, Object?>{'bookUid': bookUid};
}

Object? _jsonObject(String text, StringSink err) {
  try {
    final Object? decoded = jsonDecode(text);
    if (decoded is Map) return decoded;
    err.writeln(tr('要求 JSON 对象: $text', 'Expected a JSON object: $text'));
  } on FormatException catch (e) {
    err.writeln(
      tr('JSON 解析失败: ${e.message}', 'Failed to parse JSON: ${e.message}'),
    );
  }
  return null;
}
