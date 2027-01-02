import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_ctl_routes.dart' show srsCtlMapClosedStore;
import 'package:fushi_engine/srs/srs_db_store.dart';

import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/srs/srs_mined_history_import.dart';

/// 复习：牌组列表 ⋯「从制卡历史导入」背后的 [importMinedSentencesIntoSrs]（拍板台
/// PGpPujl99g：CLI 要能做 app 里能点的操作）。支持按语言、起止时间、来源筛选；未传
/// `confirm: true`（或传 `dryRun: true`）时只返回预览统计，不写复习库；传 `confirm: true`
/// 时才真正写入。制卡历史在主库（`mined_sentences`），只有 app 有，所以不进与无头服务端
/// 共用的 engine 路由表。
///
/// CLI 侧是 `fushi_cli srs import-mined [--language …] [--since …] [--until …] [--source …] [--dry-run | --yes]`。
List<CtlRoute> buildSrsMinedImportCtlRoutes(OpContext context) =>
    buildSrsMinedImportCtlRoutesFor(
      srs: srsCtlDeps(context),
      database: () => context.appModel.database,
    );

/// 路由路径。
const String kSrsMinedImportCtlPath = '$kSrsCtlRoot/import-mined';

/// 解析后的制卡历史导入请求。
class ParsedSrsMinedImportCall {
  const ParsedSrsMinedImportCall({required this.filter, required this.preview});

  final SrsMinedHistoryFilter filter;

  /// true = 预览（只统计将导入/跳过条数，不写入）；false = 已确认执行导入。
  final bool preview;
}

/// 校验并解析 `POST /api/admin/srs/import-mined` 的筛选与确认参数。
///
/// 任意非法时间、起止倒置、冲突参数、非法语言或非法来源均抛 400 [CtlFailure.badRequest]，
/// 绝不静默退回全量导入。
ParsedSrsMinedImportCall parseSrsMinedImportCall(CtlCall call) {
  final bool? confirm = call.optBool('confirm');
  final bool? dryRun = call.optBool('dryRun');
  if (dryRun == false && confirm != true) {
    throw const CtlFailure.badRequest(
      '把制卡历史导入当前 profile 的默认牌组需要 confirm: true（CLI 用 --yes）',
    );
  }

  final List<String> rawLanguages = <String>[
    ..._readSingleString(call, 'language'),
    ..._readStringList(call, 'languages'),
  ];
  final List<String> rawSources = <String>[
    ..._readSingleString(call, 'source'),
    ..._readStringList(call, 'sources'),
  ];

  final (Object? sinceRaw, String sinceName) = _readTimeParam(
    call,
    primary: 'since',
    alias: 'from',
  );
  final (Object? untilRaw, String untilName) = _readTimeParam(
    call,
    primary: 'until',
    alias: 'to',
  );

  final List<String> languages;
  final List<String> sources;
  final ({int? sinceMs, int? untilMs}) timeRange;
  try {
    languages = normalizeSrsMinedImportLanguages(
      rawLanguages,
      name: 'language',
    );
    sources = normalizeSrsMinedImportSources(rawSources, name: 'source');
    timeRange = parseSrsMinedImportTimeRange(
      since: sinceRaw,
      until: untilRaw,
      sinceName: sinceName,
      untilName: untilName,
    );
  } on FormatException catch (e) {
    throw CtlFailure.badRequest(e.message);
  }

  return ParsedSrsMinedImportCall(
    filter: SrsMinedHistoryFilter(
      languages: languages,
      sinceMs: timeRange.sinceMs,
      untilMs: timeRange.untilMs,
      sources: sources,
    ),
    preview: dryRun == true || confirm != true,
  );
}

/// 路由表本体：复习库门控沿用 [requireSrsCtlStore]（模块关 / 库没就绪 / 代际状态）；与 engine 的复习路由同一层
/// 关库映射（[srsCtlMapClosedStore]：执行途中关库回 409）。
List<CtlRoute> buildSrsMinedImportCtlRoutesFor({
  required SrsCtlDeps srs,
  required FushiDatabase Function() database,
  String Function(String profileUid, String fieldKey) lapisFieldId =
      srsLapisFieldId,
}) => srsCtlMapClosedStore(<CtlRoute>[
  CtlRoute.post(kSrsMinedImportCtlPath, availability: srs.moduleGate, (
    CtlCall call,
  ) async {
    final ParsedSrsMinedImportCall parsed = parseSrsMinedImportCall(call);
    final SrsDbStore store = await requireSrsCtlStore(srs);
    final SrsMinedHistoryFilter filter = parsed.filter;
    if (parsed.preview) {
      final SrsMinedHistoryImportPreview preview =
          await previewMinedSentencesImport(
            db: database(),
            store: store,
            filter: filter,
          );
      return <String, Object?>{
        'dryRun': true,
        'wouldImport': preview.wouldImport,
        'imported': 0,
        'skipped': preview.skipped,
        'matched': preview.matched,
        'total': preview.total,
        'excluded': preview.excluded,
        if (!filter.isEmpty) 'filter': filter.toJson(),
      };
    }
    final SrsMinedHistoryImportResult result =
        await importMinedSentencesIntoSrs(
          db: database(),
          store: store,
          filter: filter,
          lapisFieldId: lapisFieldId,
        );
    return <String, Object?>{
      'dryRun': false,
      'imported': result.imported,
      'skipped': result.skipped,
      'matched': result.matched ?? (result.imported + result.skipped),
      'total': result.total ?? (result.imported + result.skipped),
      'excluded': result.excluded ?? 0,
      if (!filter.isEmpty) 'filter': filter.toJson(),
    };
  }),
]);

Object? _rawParam(CtlCall call, String name) =>
    call.body.containsKey(name) ? call.body[name] : call.query[name];

List<String> _readSingleString(CtlCall call, String name) {
  final Object? raw = _rawParam(call, name);
  if (raw == null) return const <String>[];
  if (raw is! String) {
    throw CtlFailure.badRequest('$name 必须是字符串');
  }
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw CtlFailure.badRequest('$name 不能为空');
  }
  return <String>[trimmed];
}

List<String> _readStringList(CtlCall call, String name) {
  final Object? raw = _rawParam(call, name);
  if (raw == null) return const <String>[];
  if (raw is String) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw CtlFailure.badRequest('$name 不能为空');
    }
    return <String>[trimmed];
  }
  if (raw is! List) {
    throw CtlFailure.badRequest('$name 必须是字符串数组');
  }
  if (raw.isEmpty) {
    throw CtlFailure.badRequest('$name 不能为空数组');
  }
  final List<String> out = <String>[];
  for (final Object? item in raw) {
    if (item is! String || item.trim().isEmpty) {
      throw CtlFailure.badRequest('$name 的每一项都必须是非空字符串');
    }
    out.add(item.trim());
  }
  return out;
}

(Object?, String) _readTimeParam(
  CtlCall call, {
  required String primary,
  required String alias,
}) {
  final Object? primaryVal = _rawParam(call, primary);
  final Object? aliasVal = _rawParam(call, alias);
  if (primaryVal != null && aliasVal != null) {
    throw CtlFailure.badRequest('$primary 与 $alias 不能同时指定');
  }
  if (primaryVal != null) return (primaryVal, primary);
  if (aliasVal != null) return (aliasVal, alias);
  return (null, primary);
}
