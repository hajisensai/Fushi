import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi_engine/media/media_pref_keys.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_specimen.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_file_metadata.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_library_widgets.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_target_preview.dart';
import 'package:fushi/src/pages/implementations/font_preview/system_font_browser_page.dart';
import 'package:fushi/src/pages/implementations/font_preview/system_font_catalog.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/font_catalog_write_queue.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/font_download_service.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/app_font_sync_local.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_grid.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/net/github_mirrors.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_primary_action.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_column.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/language_names.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, PrefCodec, PrefsCore;
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:path/path.dart' as p;

/// A font added from a target-specific entry point must immediately belong to
/// that target. Previously every add path silently assigned [FontTarget.body],
/// so fonts downloaded from the dictionary/game lookup settings appeared in
/// the catalog but had no effect on the surface that opened it.
Map<FontTarget, bool> customFontInitialTargets(FontTarget target) =>
    <FontTarget, bool>{target: true};

// HBK-AUDIT-116: typed model for a managed font entry. Replaces the untyped
// `Map<String, dynamic>` that was poked with scattered `as` casts. Parsing a
// persisted map is now confined to [CustomFontEntry.fromMap], so a malformed
// stored value (e.g. `enabled` written as int) degrades gracefully here instead
// of throwing a CastError at a random access site.
class CustomFontEntry {
  const CustomFontEntry({
    required this.name,
    required this.path,
    required this.enabled,
  });

  /// Display name of the font. Doubles as the CSS family for system fonts.
  final String name;

  /// Absolute path to the imported font file; `null` for system fonts.
  final String? path;

  /// Whether this font is active in the reader.
  final bool enabled;

  /// True when this entry references an imported file (vs a system font).
  bool get isFile => path != null;

  factory CustomFontEntry.fromMap(Map<String, dynamic> map) {
    final Object? rawName = map['name'];
    final Object? rawPath = map['path'];
    final Object? rawEnabled = map['enabled'];
    return CustomFontEntry(
      name: rawName is String ? rawName : rawName?.toString() ?? '',
      path: rawPath is String ? rawPath : null,
      enabled: rawEnabled is bool ? rawEnabled : true,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'name': name,
    'path': path,
    'enabled': enabled,
  };

  CustomFontEntry copyWith({bool? enabled}) =>
      CustomFontEntry(name: name, path: path, enabled: enabled ?? this.enabled);
}

/// 字体目录的一行（页面内存态；浏览器扩展字体端点追加行时也用它）。
class CustomFontCatalogRow {
  CustomFontCatalogRow({
    required this.id,
    required this.name,
    required this.path,
    required Map<FontTarget, bool> targetEnabled,
    Map<String, double> axes = const <String, double>{},
    this.languages = FontLanguageScope.all,
  }) : targetEnabled = Map<FontTarget, bool>.of(targetEnabled),
       axes = Map<String, double>.of(axes);

  final String? id;
  final String name;
  final String? path;
  final Map<FontTarget, bool> targetEnabled;

  /// 这款字体手动设定的可变轴值（[FontCatalogEntry.axes]）。行 ↔ 目录状态互转时
  /// 原样带着走，否则改一次用途开关就会把轴设置冲掉。
  final Map<String, double> axes;

  /// 这款字体的内容语言范围（[FontCatalogEntry.languages]）；与 [axes] 一样行 ↔ 目录
  /// 状态互转时原样带着走。
  FontLanguageScope languages;

  bool get isFile => path != null;

  Set<FontTarget> get targets => targetEnabled.keys.toSet();

  String get identity => '$name\u0000${path ?? ''}';

  CustomFontEntry toCustomFontEntry(FontTarget target) => CustomFontEntry(
    name: name,
    path: path,
    enabled: targetEnabled[target] ?? true,
  );
}

List<CustomFontCatalogRow> customFontCatalogRowsFromState(
  FontCatalogState state,
) {
  final Map<String, CustomFontCatalogRow> rowsById =
      <String, CustomFontCatalogRow>{
        for (final FontCatalogEntry font in state.fonts)
          font.id: CustomFontCatalogRow(
            id: font.id,
            name: font.name,
            path: font.path,
            targetEnabled: <FontTarget, bool>{},
            axes: font.axes,
            languages: font.languages,
          ),
      };

  for (final FontTarget target in FontTarget.values) {
    final String targetKey = ReaderSettings.fontKeyForTarget(target);
    for (final FontTargetFont row
        in state.targets[targetKey] ?? const <FontTargetFont>[]) {
      rowsById[row.fontId]?.targetEnabled[target] = row.enabled;
    }
  }

  return <CustomFontCatalogRow>[
    for (final FontCatalogEntry font in state.fonts)
      if (rowsById[font.id] != null) rowsById[font.id]!,
  ];
}

FontCatalogState customFontCatalogStateFromRows(
  List<CustomFontCatalogRow> rows,
) {
  final Set<String> usedIds = <String>{};
  int nextGeneratedId = _nextCatalogFontId(rows);

  String idForRow(CustomFontCatalogRow row) {
    final String? existing = row.id;
    if (existing != null &&
        existing.isNotEmpty &&
        !usedIds.contains(existing)) {
      usedIds.add(existing);
      return existing;
    }
    while (usedIds.contains('font_$nextGeneratedId')) {
      nextGeneratedId += 1;
    }
    final String generated = 'font_$nextGeneratedId';
    usedIds.add(generated);
    nextGeneratedId += 1;
    return generated;
  }

  final List<FontCatalogEntry> fonts = <FontCatalogEntry>[];
  final Map<FontTarget, List<FontTargetFont>> targetRows =
      <FontTarget, List<FontTargetFont>>{
        for (final FontTarget target in FontTarget.values)
          target: <FontTargetFont>[],
      };

  for (final CustomFontCatalogRow row in rows) {
    if (row.name.isEmpty) continue;
    final String id = idForRow(row);
    fonts.add(
      FontCatalogEntry(
        id: id,
        name: row.name,
        path: row.path,
        axes: Map<String, double>.unmodifiable(row.axes),
        languages: row.languages,
      ),
    );
    for (final FontTarget target in FontTarget.values) {
      final bool? enabled = row.targetEnabled[target];
      if (enabled == null) continue;
      targetRows[target]!.add(FontTargetFont(fontId: id, enabled: enabled));
    }
  }

  return FontCatalogState(
    fonts: fonts,
    targets: <String, List<FontTargetFont>>{
      for (final FontTarget target in FontTarget.values)
        ReaderSettings.fontKeyForTarget(target): targetRows[target]!,
    },
  );
}

Map<String, List<Map<String, dynamic>>> customFontLegacyListsFromRows(
  List<CustomFontCatalogRow> rows,
) {
  return <String, List<Map<String, dynamic>>>{
    for (final FontTarget target in FontTarget.values)
      ReaderSettings.fontKeyForTarget(target): <Map<String, dynamic>>[
        for (final CustomFontCatalogRow row in rows)
          if (row.targets.contains(target))
            row.toCustomFontEntry(target).toMap(),
      ],
  };
}

@visibleForTesting
bool customFontFileStillReferenced(
  List<CustomFontCatalogRow> rows,
  String filePath,
) {
  return rows.any((CustomFontCatalogRow row) {
    final String? path = row.path;
    return path != null && p.equals(path, filePath);
  });
}

/// 字体文件在**本份目录之外**还有没有引用：`<appDirectory>/custom_fonts` 是所有配置共用的
/// 一个目录，一份配置删掉一行，别的配置（`profile_settings` 快照，含作品级组合）或全局 /
/// 作品会话那一份可能还挂着同一个文件。
///
/// 口径：连接偏好缓存里字体路径键的生效值与全局值（经 [PrefsCore] 读出，已是本机路径），
/// 加上**非激活**配置快照里的同名行（库内形态，经 [FushiDatabase.localPrefValue] 换成本机
/// 路径；激活配置的快照是切走时才刷新的旧副本，它的当前值就是 live 偏好）。路径按本机
/// 平台的规则比较（[p.equals]）。
Future<bool> customFontFileReferencedElsewhere({
  required FushiDatabase database,
  required String filePath,
}) async {
  final PrefsCore core = appPrefsCore(database);
  for (final String shortKey in ReaderSettings.fontPathPersistenceKeys) {
    final String dbKey = dbSourcePrefKey(kReaderSourcePersistedKey, shortKey);
    for (final String? value in <String?>[
      core.rawOf(dbKey),
      core.baseRawOf(dbKey),
    ]) {
      if (value != null && _fontPrefValueReferences(value, filePath)) {
        return true;
      }
    }
  }
  final int activeProfileId = await database.resolveActiveProfileId();
  for (final String shortKey in ReaderSettings.fontPathPersistenceKeys) {
    final String dbKey = dbSourcePrefKey(kReaderSourcePersistedKey, shortKey);
    for (final Map<int, String> rows in <Map<int, String>>[
      await database.profileSettingValuesOf(ProfileKeys.categoryPref, dbKey),
      // 存量整份快照的旧 category（`reader` + 短键，见 normalizeLegacySettingKey）。
      await database.profileSettingValuesOf(
        ProfileKeys.categoryReader,
        shortKey,
      ),
    ]) {
      for (final MapEntry<int, String> row in rows.entries) {
        if (row.key == activeProfileId) continue;
        if (_fontPrefValueReferences(
          database.localPrefValue(dbKey, row.value),
          filePath,
        )) {
          return true;
        }
      }
    }
  }
  return false;
}

/// 一条字体路径偏好值（目录 `{fonts: [{path}]}` 或列表 `[{path}]`，本机形态）里有没有
/// 指向 [filePath] 的条目。解不开的值当没有引用（坏数据不该挡住别的配置删文件）。
bool _fontPrefValueReferences(String raw, String filePath) {
  final Object? decoded = PrefCodec.decodeUntyped(raw);
  if (decoded is! String) return false;
  final Object? json = _tryJsonDecode(decoded);
  final Object? rows = json is Map<String, dynamic> ? json['fonts'] : json;
  if (rows is! List<dynamic>) return false;
  return rows.any(
    (dynamic row) =>
        row is Map<String, dynamic> &&
        row['path'] is String &&
        p.equals(row['path'] as String, filePath),
  );
}

Object? _tryJsonDecode(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// 删除字体行后清理文件：[rows] 是删除后的目录，仍有别的行引用 [filePath]、或别的配置 /
/// 全局那一份还引用它（[customFontFileReferencedElsewhere]）时不删。返回是否真删了文件；
/// IO 失败抛 [FileSystemException]（调用方决定怎么报）。字体库页与控制通道
/// （`CustomFontLibrary`）共用。
Future<bool> deleteCustomFontFileIfUnreferenced({
  required FushiDatabase database,
  required List<CustomFontCatalogRow> rows,
  required String filePath,
}) async {
  if (customFontFileStillReferenced(rows, filePath)) return false;
  if (await customFontFileReferencedElsewhere(
    database: database,
    filePath: filePath,
  )) {
    return false;
  }
  final File file = File(filePath);
  if (!await file.exists()) return false;
  await database.flushCommitsToDisk();
  await file.delete();
  return true;
}

/// 这个字体行**格式上**用不了的用途 → 给用户看的原因。
///
/// 只有一条来源：native 分层窗（[FontTarget.gameLookup] /
/// [FontTarget.floatingLyric]，同一个 `FloatingLyricWindow`）的 DirectWrite 只吃裸
/// sfnt，WOFF/WOFF2 会被 `resolveForNativeOverlay` 静默跳过。判据与 loader 共用
/// 同一个 [AppFontLoader.nativeOverlayCanUse]。字体库页（禁用对应芯片）与控制
/// 通道（拒绝写入）共用。
Map<FontTarget, String> customFontUnsupportedTargets(CustomFontCatalogRow row) {
  final String? path = row.path;
  if (AppFontLoader.nativeOverlayCanUse(path)) {
    return const <FontTarget, String>{};
  }
  final String reason = t.import_unsupported_file_format(
    ext: p.extension(path!).toLowerCase(),
  );
  return <FontTarget, String>{
    FontTarget.gameLookup: reason,
    FontTarget.floatingLyric: reason,
  };
}

int _nextCatalogFontId(List<CustomFontCatalogRow> rows) {
  final RegExp generatedId = RegExp(r'^font_(\d+)$');
  int next = 1;
  for (final CustomFontCatalogRow row in rows) {
    final String? id = row.id;
    if (id == null) continue;
    final RegExpMatch? match = generatedId.firstMatch(id);
    final int? value = match == null
        ? null
        : int.tryParse(match.group(1) ?? '');
    if (value != null && value >= next) {
      next = value + 1;
    }
  }
  return next;
}

/// 推荐字体表的一项。浏览器扩展的字体端点也按这张表下载，所以不再是仅测试可见。
class RecommendedFont {
  RecommendedFont({
    required this.name,
    required this.nameJa,
    required this.urls,
    required this.license,
    required this.description,
  });
  final String name;
  final String nameJa;
  final List<String> urls;
  final String license;
  final String description;
}

// 下载源（反馈 f4ybrMM0mP：iOS 中国大陆网络「无法获取推荐字体」）：一律由
// [gitHubRepoFileUrls] 从 google/fonts 仓库路径生成——jsDelivr 四个独立 CDN 节点
// → GitHub 加速镜像前缀（[kGitHubMirrorPrefixes]，与更新检查 / 词典 / 着色器同一份
// 名单）→ raw 直连兜底。以前每款只手写 jsDelivr 主域 + raw + Google 打包接口三条：
// raw 在大陆直连被重置、Google 接口早已只回网页 HTML（必败），等于只有 jsDelivr
// 一个节点能用，它一抖整批就失败。
//
// jsDelivr 对整个包 >50MB 的目录会整目录 403（例如 notoserifsc），这类
// `viaJsDelivr: false` 只走镜像与 raw。
List<String> _googleFontUrls(String repoPath, {bool viaJsDelivr = true}) =>
    gitHubRepoFileUrls(
      repoPath,
      repo: 'google/fonts',
      ref: 'main',
      viaJsDelivr: viaJsDelivr,
    );

List<RecommendedFont> get recommendedFontsCatalog => [
  // ── 推荐首选 ──
  RecommendedFont(
    name: 'Klee One',
    nameJa: 'クレー One',
    urls: _googleFontUrls('ofl/kleeone/KleeOne-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_klee_one,
  ),
  // ── CJK 覆盖（日中韩通用，不会缺字） ──
  RecommendedFont(
    name: 'Noto Sans JP',
    nameJa: 'Noto Sans 日本語',
    urls: _googleFontUrls('ofl/notosansjp/NotoSansJP%5Bwght%5D.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_noto_sans_jp,
  ),
  RecommendedFont(
    name: 'Noto Serif JP',
    nameJa: 'Noto Serif 日本語',
    urls: _googleFontUrls('ofl/notoserifjp/NotoSerifJP%5Bwght%5D.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_noto_serif_jp,
  ),
  RecommendedFont(
    name: 'Noto Sans SC',
    nameJa: 'Noto Sans 简体中文',
    urls: _googleFontUrls('ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_noto_sans_sc,
  ),
  RecommendedFont(
    name: 'Noto Serif SC',
    nameJa: 'Noto Serif 简体中文',
    urls: _googleFontUrls(
      'ofl/notoserifsc/NotoSerifSC%5Bwght%5D.ttf',
      viaJsDelivr: false,
    ),
    license: 'OFL 1.1',
    description: t.font_desc_noto_serif_sc,
  ),
  RecommendedFont(
    name: 'Noto Sans TC',
    nameJa: 'Noto Sans 繁體中文',
    urls: _googleFontUrls('ofl/notosanstc/NotoSansTC%5Bwght%5D.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_noto_sans_tc,
  ),
  RecommendedFont(
    name: 'Noto Serif TC',
    nameJa: 'Noto Serif 繁體中文',
    urls: _googleFontUrls('ofl/notoseriftc/NotoSerifTC%5Bwght%5D.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_noto_serif_tc,
  ),
  // ── 日语特色字体（风格独特，建议搭配 Noto Sans JP 做回退） ──
  RecommendedFont(
    name: 'Shippori Mincho',
    nameJa: 'しっぽり明朝',
    urls: _googleFontUrls('ofl/shipporimincho/ShipporiMincho-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_shippori_mincho,
  ),
  RecommendedFont(
    name: 'Zen Old Mincho',
    nameJa: '禅オールド明朝',
    urls: _googleFontUrls('ofl/zenoldmincho/ZenOldMincho-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_zen_old_mincho,
  ),
  RecommendedFont(
    name: 'Zen Maru Gothic',
    nameJa: '禅丸ゴシック',
    urls: _googleFontUrls('ofl/zenmarugothic/ZenMaruGothic-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_zen_maru_gothic,
  ),
  RecommendedFont(
    name: 'M PLUS Rounded 1c',
    nameJa: 'M PLUS Rounded 1c',
    urls: _googleFontUrls('ofl/mplusrounded1c/MPLUSRounded1c-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_mplus_rounded_1c,
  ),
  RecommendedFont(
    name: 'Hina Mincho',
    nameJa: 'ひな明朝',
    urls: _googleFontUrls('ofl/hinamincho/HinaMincho-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_hina_mincho,
  ),
  RecommendedFont(
    name: 'Zen Kaku Gothic New',
    nameJa: '禅角ゴシック New',
    urls: _googleFontUrls('ofl/zenkakugothicnew/ZenKakuGothicNew-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_zen_kaku_gothic_new,
  ),
  // ── 其它语言（新手引导「按语言下载字体」的来源，见 font_starter_pack.dart） ──
  RecommendedFont(
    name: 'LXGW WenKai',
    nameJa: '霞鹜文楷',
    urls: gitHubRepoFileUrls(
      'fonts/TTF/LXGWWenKai-Regular.ttf',
      repo: 'lxgw/LxgwWenKai',
      ref: 'v1.530',
      // 单文件 25 MB，超过 jsDelivr 的 20 MB 上限（实测 403）。
      viaJsDelivr: false,
    ),
    license: 'OFL 1.1',
    description: t.font_desc_lxgw_wenkai,
  ),
  RecommendedFont(
    name: 'LXGW WenKai TC',
    nameJa: '霞鶩文楷 TC',
    urls: _googleFontUrls('ofl/lxgwwenkaitc/LXGWWenKaiTC-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_lxgw_wenkai,
  ),
  RecommendedFont(
    name: 'Gowun Batang',
    nameJa: '고운바탕',
    urls: _googleFontUrls('ofl/gowunbatang/GowunBatang-Regular.ttf'),
    license: 'OFL 1.1',
    description: t.font_desc_gowun_batang,
  ),
  RecommendedFont(
    name: 'Noto Sans KR',
    nameJa: 'Noto Sans 한국어',
    urls: _googleFontUrls('ofl/notosanskr/NotoSansKR%5Bwght%5D.ttf'),
    license: 'OFL 1.1',
    description: _notoDescription('ko', serif: false),
  ),
  RecommendedFont(
    name: 'Noto Serif',
    nameJa: 'Noto Serif',
    urls: _googleFontUrls('ofl/notoserif/NotoSerif%5Bwdth,wght%5D.ttf'),
    license: 'OFL 1.1',
    description: _notoDescription('en', serif: true),
  ),
  RecommendedFont(
    name: 'Noto Sans',
    nameJa: 'Noto Sans',
    urls: _googleFontUrls('ofl/notosans/NotoSans%5Bwdth,wght%5D.ttf'),
    license: 'OFL 1.1',
    description: _notoDescription('en', serif: false),
  ),
  RecommendedFont(
    name: 'Noto Naskh Arabic',
    nameJa: 'Noto Naskh العربية',
    urls: _googleFontUrls('ofl/notonaskharabic/NotoNaskhArabic%5Bwght%5D.ttf'),
    license: 'OFL 1.1',
    description: _notoDescription('ar', serif: true),
  ),
  RecommendedFont(
    name: 'Noto Sans Arabic',
    nameJa: 'Noto Sans العربية',
    urls: _googleFontUrls(
      'ofl/notosansarabic/NotoSansArabic%5Bwdth,wght%5D.ttf',
    ),
    license: 'OFL 1.1',
    description: _notoDescription('ar', serif: false),
  ),
  RecommendedFont(
    name: 'Noto Serif Thai',
    nameJa: 'Noto Serif ไทย',
    urls: _googleFontUrls('ofl/notoserifthai/NotoSerifThai%5Bwdth,wght%5D.ttf'),
    license: 'OFL 1.1',
    description: _notoDescription('th', serif: true),
  ),
  RecommendedFont(
    name: 'Noto Sans Thai',
    nameJa: 'Noto Sans ไทย',
    urls: _googleFontUrls('ofl/notosansthai/NotoSansThai%5Bwdth,wght%5D.ttf'),
    license: 'OFL 1.1',
    description: _notoDescription('th', serif: false),
  ),
  RecommendedFont(
    name: 'Noto Serif Devanagari',
    nameJa: 'Noto Serif देवनागरी',
    urls: _googleFontUrls(
      'ofl/notoserifdevanagari/NotoSerifDevanagari%5Bwdth,wght%5D.ttf',
    ),
    license: 'OFL 1.1',
    description: _notoDescription('hi', serif: true),
  ),
  RecommendedFont(
    name: 'Noto Sans Devanagari',
    nameJa: 'Noto Sans देवनागरी',
    urls: _googleFontUrls(
      'ofl/notosansdevanagari/NotoSansDevanagari%5Bwdth,wght%5D.ttf',
    ),
    license: 'OFL 1.1',
    description: _notoDescription('hi', serif: false),
  ),
];

String _notoDescription(String language, {required bool serif}) {
  final String name = languageDisplayName(
    language,
    uiTag: LocaleSettings.currentLocale.languageTag,
  );
  return serif
      ? t.font_desc_noto_serif_language(language: name)
      : t.font_desc_noto_sans_language(language: name);
}

// ── 主页面 ────────────────────────────────────────────────────────────────────

class CustomFontsPage extends BasePage {
  /// 本次进入字体库的**作用域用途**：决定新导入/新添加的字体默认挂到哪个
  /// [FontTarget]。默认 [FontTarget.body]，所以从外观设置进来的历史路径行为不变。
  ///
  /// 这个参数曾经是死参数（声明了但 State 从不读），导致从「设置·游戏·Hook 文本
  /// 字体」进来导入的字体被挂到小说正文，游戏浮窗永远不变——用户看到的就是
  /// 「字体库里没有游戏」。
  const CustomFontsPage({super.key, this.target = FontTarget.body});

  final FontTarget target;

  @override
  BasePageState createState() => _CustomFontsPageState();
}

/// 把字体目录状态写进偏好（v2 两键 + 各用途旧列表，经 [ReaderSettings.saveFontLibraryState]
/// 走连接的偏好缓存：路径换算、作品级配置会话改道都在那里），再刷新所有消费端：
/// [ReaderSettings] 缓存、app 全局字体、Windows 的 galgame 分层窗、活着的阅读器。
/// 页面、控制通道、浏览器扩展字体端点与字体同步共用——扩展下载的字体也要立刻在 app 里生效。
/// 读目录状态的对应口是 [ReaderSettings.fontLibraryState]，[scope] 两边要一致。
Future<void> persistCustomFontState({
  required AppModel appModel,
  required ReaderSettings settings,
  required FontCatalogState state,
  required Map<String, List<Map<String, dynamic>>> legacy,
  FontLibraryScope scope = FontLibraryScope.effective,
}) async {
  await settings.saveFontLibraryState(state, legacy, scope: scope);
  await settings.initialise();
  await appModel.refreshAppFont();
  // 平台门在**取单例之前**：GalHookTextOverlayController.instance 会把整套 galgame
  // 单例图（含 GalIngameLookupController 与它挂上去、永不释放的监听器）建起来。
  // 非 Windows 用户只是存了一次字体，不该因此拉起一整个 Windows 专属子系统。
  if (GalHookTextOverlayController.isSupported) {
    await GalHookTextOverlayController.instance.applyFontFromSettings();
  }
  ReaderFushiSource.onSettingsChangedLive?.call();
}

/// 把字体目录状态写穿并刷新消费端（生产 = [appFontStatePersister]）。
typedef CustomFontStatePersister =
    Future<void> Function(
      ReaderSettings settings,
      FontCatalogState state,
      Map<String, List<Map<String, dynamic>>> legacy,
    );

/// 生产的 [CustomFontStatePersister]；[scope] 与 [updateCustomFontRows] /
/// [updateFontCatalogState] 的读口径一致。
CustomFontStatePersister appFontStatePersister(
  AppModel appModel, {
  FontLibraryScope scope = FontLibraryScope.effective,
}) =>
    (
      ReaderSettings settings,
      FontCatalogState state,
      Map<String, List<Map<String, dynamic>>> legacy,
    ) => persistCustomFontState(
      appModel: appModel,
      settings: settings,
      state: state,
      legacy: legacy,
      scope: scope,
    );

/// 改字体目录的唯一入口（目录状态粒度）：在 [FontCatalogWriteQueue] 里读最新目录、交给
/// [update] 算出新目录、写穿。[update] 是同步的：耗时的事（下载、解包）在进来之前做完。
Future<FontCatalogState> updateFontCatalogState({
  required Future<ReaderSettings> Function() settings,
  required CustomFontStatePersister persist,
  required FontCatalogState Function(FontCatalogState current) update,
  Map<String, List<Map<String, dynamic>>> Function(FontCatalogState state)
      legacy =
      _legacyListsOfState,
  FontLibraryScope scope = FontLibraryScope.effective,
}) => FontCatalogWriteQueue.run(() async {
  final ReaderSettings current = await settings();
  final FontCatalogState next = update(current.fontLibraryState(scope: scope));
  await persist(current, next, legacy(next));
  return next;
});

Map<String, List<Map<String, dynamic>>> _legacyListsOfState(
  FontCatalogState state,
) => <String, List<Map<String, dynamic>>>{
  for (final FontTarget target in FontTarget.values)
    if (state.hasTarget(ReaderSettings.fontKeyForTarget(target)))
      ReaderSettings.fontKeyForTarget(target): state.fontListForTarget(
        ReaderSettings.fontKeyForTarget(target),
      ),
};

/// [updateFontCatalogState] 的行粒度形态：[change] 原地改行，返回写穿后的行（新行已分配
/// id）。字体库页、`CustomFontLibrary`、浏览器扩展字体端点都经它改目录。
Future<List<CustomFontCatalogRow>> updateCustomFontRows({
  required Future<ReaderSettings> Function() settings,
  required CustomFontStatePersister persist,
  required void Function(List<CustomFontCatalogRow> rows) change,
  FontLibraryScope scope = FontLibraryScope.effective,
}) async => customFontCatalogRowsFromState(
  await updateFontCatalogState(
    settings: settings,
    persist: persist,
    scope: scope,
    update: (FontCatalogState current) {
      final List<CustomFontCatalogRow> rows = customFontCatalogRowsFromState(
        current,
      );
      change(rows);
      return customFontCatalogStateFromRows(rows);
    },
    legacy: (FontCatalogState state) =>
        customFontLegacyListsFromRows(customFontCatalogRowsFromState(state)),
  ),
);

/// 字体目录（任何写入方、切配置、作品配置进出）变了就通知。
Listenable fontCatalogListenable(FushiDatabase database) =>
    PrefKeysListenable(appPrefsCore(database), <String>{
      for (final String key in const <String>[
        ReaderSettings.fontCatalogKey,
        ReaderSettings.fontTargetsKey,
      ])
        dbSourcePrefKey(kReaderSourcePersistedKey, key),
    });

/// 字体库里的同名判据：推荐字体按名字认「已在库里」。
bool sameCustomFontName(String a, String b) =>
    a.trim().toLowerCase() == b.trim().toLowerCase();

/// [row] 是否已经满足「用于 [languages] 的 [targets]」。已用于所有语言的算满足：并用途会
/// 连带改掉别的语言，那是用户自己的设置。格式上用不了的用途不算缺。
bool customFontRowCovers(
  CustomFontCatalogRow row, {
  required Set<FontTarget> targets,
  required FontLanguageScope languages,
}) {
  if (!row.targetEnabled.values.contains(true)) return false;
  if (row.languages.isAll) return true;
  if (languages.isAll || !languages.tags.every(row.languages.admits)) {
    return false;
  }
  final Map<FontTarget, String> unsupported = customFontUnsupportedTargets(row);
  return targets.every(
    (FontTarget target) =>
        row.targetEnabled[target] == true || unsupported.containsKey(target),
  );
}

/// 让库里已有的 [row] 也用于 [languages] 的 [targets]（已满足则不动，见
/// [customFontRowCovers]）。调用方没指定语言（[FontLanguageScope.all]）时只加用途，不把
/// 用户给它限定的语言范围放开。
void applyCustomFontUse(
  CustomFontCatalogRow row, {
  required Set<FontTarget> targets,
  required FontLanguageScope languages,
}) {
  final bool used = row.targetEnabled.values.contains(true);
  if (!used) {
    row.languages = languages;
  } else if (!languages.isAll) {
    if (row.languages.isAll) return;
    row.languages = row.languages.union(languages);
  }
  final Map<FontTarget, String> unsupported = customFontUnsupportedTargets(row);
  for (final FontTarget target in targets) {
    if (!unsupported.containsKey(target)) row.targetEnabled[target] = true;
  }
}

/// 把刚落地的 [files] 登记进 [rows]，挂到 [targets]；格式上用不了的用途（WOFF 进 native
/// 浮窗）不挂。
///
/// 下载期间别处可能已经装好同一款：[existing] 在这次变更里认出那一行时只并入用途，不再加
/// 一行。没登记的文件由调用方用 [discardUnregisteredFontFiles] 删掉。
void registerCustomFontFiles(
  List<CustomFontCatalogRow> rows,
  List<ImportedFontFile> files, {
  required Set<FontTarget> targets,
  FontLanguageScope languages = FontLanguageScope.all,
  bool Function(CustomFontCatalogRow row)? existing,
}) {
  if (existing != null) {
    final int at = rows.indexWhere(existing);
    if (at >= 0) {
      applyCustomFontUse(rows[at], targets: targets, languages: languages);
      return;
    }
  }
  for (final ImportedFontFile file in files) {
    final CustomFontCatalogRow row = CustomFontCatalogRow(
      id: null,
      name: file.name,
      path: file.path,
      targetEnabled: <FontTarget, bool>{},
    );
    applyCustomFontUse(row, targets: targets, languages: languages);
    rows.add(row);
  }
}

/// 删掉 [files] 里没进目录 [rows] 的文件（同一款已被别处先装好）。删不掉只记日志：目录已经
/// 是对的。
Future<void> discardUnregisteredFontFiles({
  required FushiDatabase database,
  required List<CustomFontCatalogRow> rows,
  required List<ImportedFontFile> files,
}) async {
  for (final ImportedFontFile file in files) {
    try {
      await deleteCustomFontFileIfUnreferenced(
        database: database,
        rows: rows,
        filePath: file.path,
      );
    } on FileSystemException catch (e, stack) {
      ErrorLogService.instance.log('CustomFonts.discardDuplicate', e, stack);
    }
  }
}

/// 扩展和手动同步共用同一个全局字体库，尚未打开阅读器时也能按当前库解析路径。
Future<ReaderSettings> fontLibrarySettings(AppModel appModel) async {
  final ReaderSettings? current = ReaderFushiSource.readerSettings;
  if (current != null) return current;
  final ReaderSettings settings = ReaderSettings(appModel.database);
  await settings.initialise();
  return ReaderFushiSource.readerSettings ??= settings;
}

/// 应用侧注入写穿偏好并通知渲染器的入口，保持同步域与页面的依赖单向。
AppFontSyncLocal appFontSyncLocal(AppModel appModel) => AppFontSyncLocal(
  root: () => customFontsDirectory(appModel.appDirectory).path,
  settings: () => fontLibrarySettings(appModel),
  update: (FontCatalogState Function(FontCatalogState current) update) =>
      updateFontCatalogState(
        settings: () => fontLibrarySettings(appModel),
        persist: appFontStatePersister(
          appModel,
          scope: FontLibraryScope.global,
        ),
        scope: FontLibraryScope.global,
        update: update,
      ),
);

/// 字体落地目录：`<appDirectory>/custom_fonts`。不存在时创建。
Directory customFontsDirectory(Directory appDirectory) {
  final Directory dir = Directory(
    AppStorageArea.customFonts.pathUnder(appDirectory.path),
  );
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir;
}

final AppModelScope _customFontsScope = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => prefs.videoSubtitleStyle,
);

class _CustomFontsPageState extends BasePageState<CustomFontsPage> {
  @override
  AppModelScope get appModelScope => _customFontsScope;

  ReaderSettings? _settings;

  List<CustomFontCatalogRow> _fonts = [];
  late final Future<void> _fontsReady;
  bool _fontsLoading = true;

  /// 还没写穿的变更，按发起顺序。画面 = 最新目录 + 它们（见 [_reloadRows]）。
  final List<void Function(List<CustomFontCatalogRow> rows)> _pendingEdits =
      <void Function(List<CustomFontCatalogRow> rows)>[];

  late final Listenable _catalogChanges = fontCatalogListenable(
    appModelNoUpdate.database,
  );

  @override
  void initState() {
    super.initState();
    _scopeTargets = _newFontTargets().keys.toSet();
    _fontsReady = _initializeFonts();
    _loadSystemFamilyKeys();
  }

  Future<void> _initializeFonts() async {
    try {
      ReaderSettings? settings = ReaderFushiSource.readerSettings;
      if (settings == null) {
        // initState must not call BasePageState.appModel: that getter uses
        // ref.watch and therefore depends on ProviderScope before initState has
        // completed. The base state populated this read-only cache in
        // super.initState(), specifically for lifecycle-safe initialization.
        settings = ReaderSettings(appModelNoUpdate.database);
        await settings.initialise();
        ReaderFushiSource.readerSettings = settings;
      }
      _settings = settings;
      if (!mounted) return;
      _fontsLoading = false;
      _reloadRows();
      // 后台下载、控制通道、扩展、同步、切配置都可能在本页开着时改目录。
      _catalogChanges.addListener(_reloadRows);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('CustomFontsPage.initializeFonts', e, stack);
      if (!mounted) return;
      setState(() => _fontsLoading = false);
    }
  }

  /// 新导入/新添加字体的默认用途集合：跟随本次进入字体库的作用域
  /// [CustomFontsPage.target]，而不是恒定 [FontTarget.body]。
  ///
  /// 四个新增入口（文件导入 / 压缩包解包 / 推荐字体下载 / 系统字体）共用它，
  /// 保证「从哪个设置入口进来，导入的字体就为哪个用途生效」。派生规则本身放在
  /// 顶层 [customFontInitialTargets]（可单测、可被别处复用），这里只是调用点的
  /// 单一名字——四个入口共用同一个名字才守得住「有新入口没接作用域」。
  Map<FontTarget, bool> _newFontTargets() =>
      customFontInitialTargets(widget.target);

  /// [_newFontTargets] 在进页时定下来：导入、写入排队期间页面可能已经关掉，那时再读
  /// `widget` 就晚了。
  late final Set<FontTarget> _scopeTargets;

  /// 画面行 = 最新目录叠上还没写穿的变更。目录被别处改了也走这里，不留打开时的快照。
  void _reloadRows() {
    final ReaderSettings? settings = _settings;
    if (!mounted || settings == null) return;
    final List<CustomFontCatalogRow> rows = customFontCatalogRowsFromState(
      settings.fontLibraryState(),
    );
    for (final void Function(List<CustomFontCatalogRow> rows) change
        in _pendingEdits) {
      change(rows);
    }
    setState(() => _fonts = rows);
  }

  /// 这个字体行**格式上**用不了的用途 → 给用户看的原因。
  ///
  /// 只有一条来源：native 分层窗（[FontTarget.gameLookup] /
  /// [FontTarget.floatingLyric]，同一个 `FloatingLyricWindow`）的 DirectWrite 只吃裸
  /// sfnt，WOFF/WOFF2 会被 `resolveForNativeOverlay` 静默跳过。判据与 loader 共用
  /// 同一个 [AppFontLoader.nativeOverlayCanUse]，两处不会漂开。
  Map<FontTarget, String> _unsupportedTargetsFor(CustomFontCatalogRow row) =>
      customFontUnsupportedTargets(row);

  /// 改目录：画面立刻反映，再排进全进程那条写入队列，在**写入时的最新目录**上重做一遍。
  ///
  /// [change] 因此会跑不止一次，要按行 identity 找行、写成幂等的（开关写目标值，不写
  /// 「取反」），找不到行（别处删了）就什么都不做。返回写穿后的行。
  Future<List<CustomFontCatalogRow>> _edit(
    void Function(List<CustomFontCatalogRow> rows) change,
  ) async {
    final ReaderSettings settings = _settings!;
    _pendingEdits.add(change);
    _reloadRows();
    try {
      return await updateCustomFontRows(
        settings: () async => settings,
        persist: appFontStatePersister(appModelNoUpdate),
        change: change,
      );
    } catch (error, stack) {
      ErrorLogService.instance.log('CustomFontsPage.save', error, stack);
      rethrow;
    } finally {
      _pendingEdits.remove(change);
      _reloadRows();
    }
  }

  /// [_edit] 的单行形态。
  Future<List<CustomFontCatalogRow>> _editRow(
    String identity,
    void Function(CustomFontCatalogRow row) change,
  ) => _edit((List<CustomFontCatalogRow> rows) {
    for (final CustomFontCatalogRow row in rows) {
      if (row.identity == identity) change(row);
    }
  });

  /// 文件层执行体（复制 / 解包 / 多源下载），与浏览器扩展字体端点共用同一份。
  late final FontDownloadService _fontService = FontDownloadService(
    fontsDir: customFontsDirectory(appModelNoUpdate.appDirectory),
  );

  /// 把服务落好的文件登记成目录行，挂到本次进入页面的作用域用途。
  /// 文件导入 / 压缩包解包 / 推荐字体下载 / URL 下载四个入口都汇到这里。
  ///
  /// [recommended]：这批文件是推荐字体表里的款，下载期间别处装好了同名的就不再加一行。
  Future<void> _commitImported(
    List<ImportedFontFile> files, {
    bool recommended = false,
  }) async {
    if (files.isEmpty) return;
    final Set<String> paths = <String>{
      for (final ImportedFontFile file in files) file.path,
    };
    final List<CustomFontCatalogRow> after = await _edit((
      List<CustomFontCatalogRow> rows,
    ) {
      for (final ImportedFontFile file in files) {
        // 这次变更会重做：已经登记过的文件不再加。
        if (rows.any((CustomFontCatalogRow r) => r.path == file.path)) continue;
        registerCustomFontFiles(
          rows,
          <ImportedFontFile>[file],
          targets: _scopeTargets,
          existing: recommended
              ? (CustomFontCatalogRow r) =>
                    sameCustomFontName(r.name, file.name) &&
                    !paths.contains(r.path)
              : null,
        );
      }
    });
    await discardUnregisteredFontFiles(
      database: appModelNoUpdate.database,
      rows: after,
      files: files,
    );
  }

  /// 文件选择器与桌面拖放共用的导入扩展名（字体 + 导入链路解包点认得的压缩包；
  /// 加密包弹口令框）。tar / gz 解包点不认，不列。
  static const List<String> _importExtensions = <String>[
    'ttf',
    'otf',
    'ttc',
    'woff',
    'woff2',
    'zip',
    '7z',
    'rar',
  ];

  Future<void> _importFontFile() async {
    final result = await pickFilesByExtensions(
      context: context,
      allowedExtensions: _importExtensions,
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;
    await _importFiles(<(File, String)>[
      for (final picked in result.files)
        if (picked.path != null) (File(picked.path!), picked.name),
    ]);
  }

  /// 桌面拖放：把拖进窗口的文件按扩展名过滤后走同一条导入路径。
  Future<void> _importDroppedPaths(List<String> paths) async {
    await _importFiles(<(File, String)>[
      for (final String path in paths)
        if (_importExtensions.contains(
          p.extension(path).replaceFirst('.', '').toLowerCase(),
        ))
          (File(path), p.basename(path)),
    ]);
  }

  /// 批量导入：M3E snackbar 显示逐个进度，结束后换成结果 snackbar（成功数 +
  /// 失败数）。逐个串行——都要落到同一个字体目录、跑同一套解包与落库。
  Future<void> _importFiles(List<(File, String)> files) async {
    if (files.isEmpty) return;
    await _fontsReady;
    if (!mounted) return;
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    final ValueNotifier<int> done = ValueNotifier<int>(0);
    final int total = files.length;
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      FushiSnackBar(
        duration: const Duration(minutes: 10),
        content: ValueListenableBuilder<int>(
          valueListenable: done,
          builder: (BuildContext context, int n, Widget? _) => Row(
            children: <Widget>[
              SizedBox.square(
                dimension: 20,
                child: FushiCircularProgressIndicator(
                  strokeWidth: 2.5,
                  value: n / total,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  t.font_library_importing(
                    current: (n + 1).clamp(1, total),
                    total: total,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final List<ImportedFontFile> landed = <ImportedFontFile>[];
    int failed = 0;
    for (final (File file, String name) in files) {
      final List<ImportedFontFile> added = await _importPickedFile(
        file,
        name,
        quiet: true,
      );
      if (added.isEmpty) failed++;
      landed.addAll(added);
      done.value = done.value + 1;
    }
    final int imported = landed.length;
    await _commitImported(landed);
    messenger?.hideCurrentSnackBar();
    final String message = imported > 0
        ? <String>[
            t.custom_fonts_imported_count(count: imported),
            if (failed > 0) t.font_library_import_failed_count(n: failed),
          ].join(' · ')
        : t.font_library_import_failed_count(n: failed);
    messenger?.showSnackBar(FushiSnackBar(content: Text(message)));
  }

  /// 用户选的单个文件（字体或压缩包）→ 服务落地（登记由调用方攒成一次）。
  /// 解不开 / 不是字体时返回空，不中断同批其它文件；[quiet] 为 false 时
  /// 额外 toast 一句（批量导入由调用方汇总成一条结果 snackbar）。
  Future<List<ImportedFontFile>> _importPickedFile(
    File src,
    String fileName, {
    bool quiet = false,
  }) async {
    try {
      return await _fontService.importFile(src, fileName: fileName);
    } catch (e, stack) {
      ErrorLogService.instance.log('CustomFontsPage.importFile', e, stack);
      debugPrint('[fushi-fonts] import failed: $e');
      if (!quiet) {
        FushiToast.show(
          // 坏字体在落地时就被拒（BUG-6284）：说清是哪个文件、为什么不能用。
          msg: e is FontFileRejectedException
              ? '${e.fileName}: ${fontFileProblemLabel(e.problem)}'
              : t.custom_fonts_archive_error,
          severity: ToastSeverity.error,
        );
      }
      return const <ImportedFontFile>[];
    }
  }

  /// 下载执行体：**不碰 Navigator、不弹 toast**，只跑「多源回退下载 → 校验 →
  /// 解包/落地」。登记目录行（[_commitImported]）与 UI 由调用方负责。
  ///
  /// 批量下载真正要避开的是旧实现里「每条各弹一个 barrierDismissible:false +
  /// PopScope(canPop:false) 的独占模态框」——那种框在下载期间把整个 UI 锁死，
  /// 连着下 5 个字体就是连着锁 5 次，中途还没法看进度到哪了。
  ///
  /// 执行体的取消由调用方持有 [cancelToken]：批量时一次取消应当停掉整批。
  Future<FontDownloadResult> _runFontDownload(
    List<String> urls, {
    required ValueNotifier<double?> progressNotifier,
    required CancelToken cancelToken,
    String? overrideName,
  }) => _fontService.download(
    urls,
    overrideName: overrideName,
    cancelToken: cancelToken,
    onProgress: (double? progress) => progressNotifier.value = progress,
  );

  /// 单条下载：独占进度框 + 逐条 toast，行为与重构前一致。
  Future<void> _downloadUrl(
    String url, {
    String? displayName,
    List<String> mirrorUrls = const [],
    String? overrideName,
  }) async {
    final progressNotifier = ValueNotifier<double?>(null);
    final cancelToken = CancelToken();
    if (mounted) {
      showAppDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(
          canPop: false,
          child: CustomFontDownloadProgressDialog(
            title: displayName ?? t.custom_fonts_downloading,
            progressNotifier: progressNotifier,
            onCancel: () {
              cancelToken.cancel();
              Navigator.pop(ctx);
            },
          ),
        ),
      );
    }
    try {
      final FontDownloadResult result = await _runFontDownload(
        <String>[url, ...mirrorUrls],
        progressNotifier: progressNotifier,
        cancelToken: cancelToken,
        overrideName: overrideName,
      );
      // 取消时进度框已被 onCancel 关掉，别再 pop 一次——那会连着把字体页也弹掉。
      if (mounted && !result.cancelled) Navigator.pop(context);
      if (result.cancelled) return;
      if (result.error != null) {
        final FontFileRejectedException? rejected = result.rejected;
        FushiToast.show(
          msg: result.unreachable
              ? '${t.custom_fonts_download_failed}\n'
                    '${t.custom_fonts_download_unreachable_hint}'
              : rejected != null
              ? '${t.custom_fonts_download_failed}: '
                    '${fontFileProblemLabel(rejected.problem)}'
              : '${t.custom_fonts_download_failed}: ${result.error}',
          toastLength: Toast.LENGTH_LONG,
          severity: ToastSeverity.error,
        );
        return;
      }
      if (result.importedCount > 0) {
        await _commitImported(result.files);
        FushiToast.show(
          msg: t.custom_fonts_imported_count(count: result.importedCount),
          severity: ToastSeverity.success,
        );
      } else {
        FushiToast.show(
          msg: t.custom_fonts_no_fonts_in_archive,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      progressNotifier.dispose();
    }
  }

  Future<void> _importFromUrl() async {
    final url = await showAppDialog<String>(
      context: context,
      builder: (ctx) => const CustomFontUrlImportDialog(),
    );
    if (url == null || url.isEmpty) return;
    await _downloadUrl(url);
  }

  /// 批量下载推荐字体：**一个**进度框跑完整批，逐条串行。
  ///
  /// 串行而非并发：每条都要落到同一个字体目录、跑同一套解包与落库，
  /// 并发只会让临时文件与 catalog 写入互相踩。
  ///
  /// 一条失败不中断整批（网络抽风是常态，一条挂掉不该把其余六条也废掉），
  /// 结果聚合成一句 toast；中途取消则停掉整批——用户点的是「取消」不是「跳过」。
  Future<void> _downloadRecommendedFonts(List<RecommendedFont> fonts) async {
    final progressNotifier = ValueNotifier<double?>(null);
    final cancelToken = CancelToken();
    final ValueNotifier<String> titleNotifier = ValueNotifier<String>(
      fonts.first.name,
    );
    if (mounted) {
      showAppDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(
          canPop: false,
          child: ValueListenableBuilder<String>(
            valueListenable: titleNotifier,
            builder: (BuildContext context, String title, _) =>
                CustomFontDownloadProgressDialog(
                  title: title,
                  progressNotifier: progressNotifier,
                  onCancel: () {
                    cancelToken.cancel();
                    Navigator.pop(ctx);
                  },
                ),
          ),
        ),
      );
    }
    final List<ImportedFontFile> landed = <ImportedFontFile>[];
    final List<String> failedNames = <String>[];
    bool anyUnreachable = false;
    bool cancelled = false;
    try {
      for (int i = 0; i < fonts.length; i++) {
        final RecommendedFont font = fonts[i];
        titleNotifier.value = fonts.length > 1
            ? '${font.name}  (${i + 1}/${fonts.length})'
            : font.name;
        progressNotifier.value = null;
        final FontDownloadResult result = await _runFontDownload(
          font.urls,
          progressNotifier: progressNotifier,
          cancelToken: cancelToken,
          overrideName: font.name,
        );
        if (result.cancelled) {
          cancelled = true;
          break;
        }
        if (result.error != null || result.importedCount == 0) {
          failedNames.add(font.name);
          if (result.unreachable) anyUnreachable = true;
          continue;
        }
        landed.addAll(result.files);
      }
      // 取消时进度框已被 onCancel 关掉，别再 pop 一次。
      if (mounted && !cancelled) Navigator.pop(context);
      final int imported = landed.length;
      await _commitImported(landed, recommended: true);
      if (!mounted) return;
      if (imported > 0) {
        FushiToast.show(
          msg: t.custom_fonts_imported_count(count: imported),
          severity: ToastSeverity.success,
        );
      }
      if (failedNames.isNotEmpty) {
        // 说清是哪几款失败；全是「连不上下载源」时给出能做的事（配代理 / 手动
        // 导入），而不是只丢一个失败计数（反馈 f4ybrMM0mP）。
        final String names = failedNames.join(', ');
        FushiToast.show(
          msg: anyUnreachable
              ? '${t.custom_fonts_download_failed}: $names\n'
                    '${t.custom_fonts_download_unreachable_hint}'
              : '${t.custom_fonts_download_failed}: $names',
          toastLength: Toast.LENGTH_LONG,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      progressNotifier.dispose();
      titleNotifier.dispose();
    }
  }

  // HBK-AUDIT-109: one canonical dedupe key (the display name) shared by both
  // pickers. Previously the recommended picker keyed on ALL names while the
  // system picker keyed only on system fonts (`path == null`), so a file font
  // and a system font sharing a name disagreed about what was "already added".
  Set<String> get _addedFontNames =>
      _fonts.map((CustomFontCatalogRow e) => e.name).toSet();

  Future<void> _openRecommended() async {
    await _fontsReady;
    if (!mounted) return;
    final fonts = await Navigator.push<List<RecommendedFont>>(
      context,
      adaptivePageRoute(
        context: context,
        builder: (_) => RecommendedFontsPage(alreadyAdded: _addedFontNames),
      ),
    );
    if (fonts == null || fonts.isEmpty || !mounted) return;
    await _downloadRecommendedFonts(fonts);
  }

  /// 系统字体浏览页：每款字体用自己渲染日文样张，可多选一次加入。浏览页底部样张
  /// 按当前预览中的用途渲染；加入后挂到进页作用域（[_newFontTargets]），与其余
  /// 三个新增入口同一口径。
  Future<void> _addSystemFont() async {
    await _fontsReady;
    if (!mounted) return;
    final List<String>? selected = await Navigator.push<List<String>>(
      context,
      adaptivePageRoute(
        context: context,
        builder: (_) => SystemFontBrowserPage(
          alreadyAdded: _addedFontNames,
          target: _previewTarget,
        ),
      ),
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    await _edit((List<CustomFontCatalogRow> rows) {
      for (final String family in selected) {
        if (rows.any(
          (CustomFontCatalogRow r) => sameCustomFontName(r.name, family),
        )) {
          continue;
        }
        rows.add(
          CustomFontCatalogRow(
            id: null,
            name: family,
            path: null,
            targetEnabled: <FontTarget, bool>{
              for (final FontTarget target in _scopeTargets) target: true,
            },
          ),
        );
      }
    });
  }

  // ── 状态变更广播 ───────────────────────────────────────────────────────────

  /// 每次页面状态变化 +1：窄屏详情是独立路由（bottom sheet），靠它跟着刷新。
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _revision.value = _revision.value + 1;
  }

  @override
  void dispose() {
    _catalogChanges.removeListener(_reloadRows);
    _searchController.dispose();
    _sampleController.dispose();
    _revision.dispose();
    super.dispose();
  }

  // ── 预览 ────────────────────────────────────────────────────────────────────

  /// 预览区当前展示的用途；进页时 = 作用域 [CustomFontsPage.target]，用户可在
  /// 预览区切换。只影响预览，不改变新增字体挂到哪个用途。
  late FontTarget _previewTarget = widget.target;

  /// 行 identity → 解析出的引擎族名（null = 解析失败）。只增不删：同名同路径的
  /// 条目族名不会变，删掉再加回来也直接复用。
  final Map<String, String?> _resolvedFamilies = <String, String?>{};
  final Set<String> _resolving = <String>{};

  /// 行 identity → 文件元数据（格式 / 大小 / 字重 / 语言 / 风格）。只给文件行读。
  final Map<String, FontFileMetadata?> _metadata =
      <String, FontFileMetadata?>{};
  final Set<String> _metadataLoading = <String>{};

  /// 本机系统字体族名（小写），用于标出「系统里没有」的系统字体条目；
  /// null = 还没枚举完或平台给不出可信名单，此时不下结论。
  Set<String>? _systemFamilyKeys;

  /// 本机系统字体族名（小写）→ 是否带日文字形（null = 平台判不出）。
  Map<String, bool?> _systemJapanese = <String, bool?>{};

  Future<void> _loadSystemFamilyKeys() async {
    final SystemFontList list = await SystemFontCatalog.load();
    if (!mounted || list.families.isEmpty) return;
    setState(() {
      _systemJapanese = <String, bool?>{
        for (final SystemFontFamily f in list.families)
          f.family.toLowerCase(): f.supportsJapanese,
      };
      if (list.namesReliable) {
        _systemFamilyKeys = <String>{
          for (final SystemFontFamily f in list.families)
            f.family.toLowerCase(),
        };
      }
    });
  }

  /// 为还没解析过的行排队解析族名（文件字体要经 FontLoader 注册）与读文件元数据，
  /// 完成后刷新。
  void _ensureResolved() {
    for (final CustomFontCatalogRow row in _fonts) {
      final String key = row.identity;
      if (!_resolvedFamilies.containsKey(key) && _resolving.add(key)) {
        resolveCatalogFontFamily(name: row.name, path: row.path).then((
          String? family,
        ) {
          if (!mounted) return;
          setState(() {
            _resolving.remove(key);
            _resolvedFamilies[key] = family;
          });
        });
      }
      final String? path = row.path;
      if (path != null &&
          !_metadata.containsKey(key) &&
          _metadataLoading.add(key)) {
        readFontFileMetadata(path).then((FontFileMetadata? meta) {
          if (!mounted) return;
          setState(() {
            _metadataLoading.remove(key);
            _metadata[key] = meta;
          });
        });
      }
    }
  }

  FontSpecimenState _specimenStateFor(CustomFontCatalogRow row) {
    if (!_resolvedFamilies.containsKey(row.identity)) {
      return FontSpecimenState.loading;
    }
    return _resolvedFamilies[row.identity] == null
        ? FontSpecimenState.unavailable
        : FontSpecimenState.ready;
  }

  /// 预览用途下已启用的条目，按用户顺序。
  List<CustomFontCatalogRow> get _previewEnabledRows => <CustomFontCatalogRow>[
    for (final CustomFontCatalogRow row in _fonts)
      if (row.targetEnabled[_previewTarget] == true) row,
  ];

  bool _missingOnSystem(CustomFontCatalogRow row) {
    final Set<String>? keys = _systemFamilyKeys;
    return keys != null &&
        !row.isFile &&
        !keys.contains(row.name.toLowerCase());
  }

  FontLibraryEntryView _viewOf(CustomFontCatalogRow row) =>
      FontLibraryEntryView(
        identity: row.identity,
        name: row.name,
        isFile: row.isFile,
        path: row.path,
        family: _resolvedFamilies[row.identity],
        state: _specimenStateFor(row),
        // 与用途开关同一判据：键在即挂上（值是历史的 enabled 标记）。
        targets: row.targets,
        languages: row.languages,
        metadata: _metadata[row.identity],
        missingOnSystem: _missingOnSystem(row),
        // native 分层窗只吃裸 sfnt；WOFF/WOFF2 勾了游戏用途下游会静默跳过，
        // 详情页直接把那枚用途按钮置灰，别让用户白设。
        unsupportedTargets: _unsupportedTargetsFor(row),
        unavailableReason: _unavailableReasonFor(row),
      );

  /// 文件字体用不了的具体原因：与 app 界面 / 阅读器 / 词典 / 卡面同一个判据
  /// （`FontFileHealth`，解析时已算好并缓存），这里只取不算。
  String? _unavailableReasonFor(CustomFontCatalogRow row) {
    final String? path = row.path;
    if (path == null) return null;
    final FontFileHealth? health = FontFileHealth.peek(path);
    final FontFileProblem? problem = health?.problem;
    return problem == null ? null : fontFileProblemLabel(problem);
  }

  FontLibraryTraits _traitsOf(CustomFontCatalogRow row) => fontLibraryTraitsFor(
    name: row.name,
    metadata: _metadata[row.identity],
    systemSupportsJapanese: row.isFile
        ? null
        : _systemJapanese[row.name.toLowerCase()],
  );

  Widget _buildPreviewSection() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<String> families =
        effectiveFontTargetFamilies(_previewTarget, <FontPreviewCandidate>[
          for (final CustomFontCatalogRow row in _previewEnabledRows)
            FontPreviewCandidate(
              family: _resolvedFamilies[row.identity],
              path: row.path,
            ),
        ]);
    return FushiCard(
      pressScale: false,
      padding: EdgeInsets.all(tokens.spacing.card),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: tokens.spacing.gap,
            runSpacing: tokens.spacing.gap,
            children: [
              for (final FontTarget target in FontTarget.values)
                if (isFontTargetAvailableOnPlatform(target))
                  FushiSelectableChip(
                    key: ValueKey<String>('font-preview-target-${target.name}'),
                    label: fontTargetLabel(target),
                    selected: _previewTarget == target,
                    onSelected: (_) => setState(() => _previewTarget = target),
                  ),
            ],
          ),
          SizedBox(height: tokens.spacing.gap),
          FontTargetPreview(
            target: _previewTarget,
            families: families,
            script: _script,
            subtitleStyle: VideoSubtitleStyle.decode(
              appModel.prefsRepo.videoSubtitleStyle,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _removeFont(int index) async {
    final CustomFontCatalogRow entry = _fonts[index];
    final String? filePath = entry.path;
    final String identity = entry.identity;
    if (_detailIdentity == identity) _detailIdentity = null;
    final List<CustomFontCatalogRow> after = await _edit(
      (List<CustomFontCatalogRow> rows) => rows.removeWhere(
        (CustomFontCatalogRow row) => row.identity == identity,
      ),
    );
    if (filePath != null) {
      try {
        await deleteCustomFontFileIfUnreferenced(
          database: appModelNoUpdate.database,
          rows: after,
          filePath: filePath,
        );
      } on FileSystemException catch (e, stack) {
        ErrorLogService.instance.log('CustomFontsPage.deleteFont', e, stack);
        debugPrint('[Fushi] failed to delete font file $filePath: $e');
      }
    }
    FushiToast.show(
      msg: t.custom_fonts_removed,
      severity: ToastSeverity.success,
    );
  }

  /// 删除前的破坏性确认（共享 M3E 确认框）：文件字体连文件一起删，系统字体
  /// 只是移出字体库，文案分开说清楚。
  Future<void> _confirmRemoveFont(int index) async {
    final CustomFontCatalogRow row = _fonts[index];
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.font_library_delete_title(name: row.name),
      message: row.isFile
          ? t.font_library_delete_message_file
          : t.font_library_delete_message_system,
      icon: FushiIcons.delete,
      confirmLabel: t.font_library_delete_action,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed || !mounted) return;
    final int current = _indexOfIdentity(row.identity);
    if (current >= 0) await _removeFont(current);
  }

  /// [newIndex] 是**最终下标**（FushiReorderableColumn 语义），不是 SDK
  /// `ReorderableListView` 的「移除前下标」——故这里没有 `newIndex--` 修正。
  /// 上/下移按钮同样按最终下标传（下移传 index+1）。
  void _onReorder(int oldIndex, int newIndex) {
    if (oldIndex == newIndex) return;
    if (newIndex < 0 || newIndex >= _fonts.length) return;
    final String identity = _fonts[oldIndex].identity;
    _edit((List<CustomFontCatalogRow> rows) {
      final int at = rows.indexWhere(
        (CustomFontCatalogRow row) => row.identity == identity,
      );
      if (at < 0) return;
      final CustomFontCatalogRow item = rows.removeAt(at);
      rows.insert(newIndex.clamp(0, rows.length), item);
    });
  }

  /// 详情面板调完可变轴：整份换掉这一行的手动轴值并落盘（活着的阅读器随
  /// `persistCustomFontState` 的刷新立刻重排）。
  void _setAxes(int index, Map<String, double> axes) {
    _editRow(_fonts[index].identity, (CustomFontCatalogRow row) {
      row.axes
        ..clear()
        ..addAll(axes);
    });
  }

  /// 详情面板改了内容语言范围：整份换掉并落盘（活着的阅读器 / 查词弹窗随
  /// `persistCustomFontState` 的刷新按新范围重建字体链）。
  void _setLanguages(int index, FontLanguageScope languages) {
    _editRow(
      _fonts[index].identity,
      (CustomFontCatalogRow row) => row.languages = languages,
    );
  }

  void _toggleTarget(int index, FontTarget target) {
    final bool on = !_fonts[index].targetEnabled.containsKey(target);
    _editRow(_fonts[index].identity, (CustomFontCatalogRow row) {
      if (on) {
        row.targetEnabled[target] = true;
      } else {
        row.targetEnabled.remove(target);
      }
    });
  }

  // ── 浏览：搜索 / 筛选 / 样例 / 布局 ──────────────────────────────────────────

  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _sampleController = TextEditingController();
  String _query = '';
  FontLibraryFilter _filter = FontLibraryFilter.all;
  FontSampleScript _script = FontSampleScript.japanese;

  /// 中文档上次选的简 / 繁（默认简体）。
  FontSampleScript _chineseVariant = FontSampleScript.simplifiedChinese;

  /// 用户手动选的布局；null = 跟随宽度（宽屏网格、窄屏列表）。
  FontLibraryLayout? _layoutOverride;

  /// 宽屏侧板里正在看的字体（行 identity）。
  String? _detailIdentity;

  /// 最近一次布局是否宽到放得下侧板（决定点卡片开侧板还是 bottom sheet）。
  bool _wide = false;

  /// 网格单元的固定高度（重排网格要求等高）。
  static const double _gridCellExtent = 232;

  /// 宽屏侧板宽度。
  static const double _detailPanelWidth = 400;

  int _indexOfIdentity(String identity) =>
      _fonts.indexWhere((CustomFontCatalogRow row) => row.identity == identity);

  bool get _isFiltered =>
      _query.trim().isNotEmpty || _filter != FontLibraryFilter.all;

  /// 当前搜索 + 筛选下可见的行（保留目录顺序）。
  List<CustomFontCatalogRow> get _visibleRows {
    final List<CustomFontCatalogRow> filtered = <CustomFontCatalogRow>[
      for (final CustomFontCatalogRow row in _fonts)
        if (fontLibraryFilterMatches(
          _filter,
          isFile: row.isFile,
          traits: _traitsOf(row),
        ))
          row,
    ];
    return filterByMediaSearch(
      filtered,
      _query,
      (CustomFontCatalogRow row) => <String>[row.name],
    );
  }

  /// 有命中的筛选项才显示（全部 / 已导入 / 系统恒显示）。
  List<FontLibraryFilter> get _availableFilters {
    final List<FontLibraryTraits> traits = <FontLibraryTraits>[
      for (final CustomFontCatalogRow row in _fonts) _traitsOf(row),
    ];
    bool any(bool Function(FontLibraryTraits traits) test) => traits.any(test);
    return <FontLibraryFilter>{
      FontLibraryFilter.all,
      FontLibraryFilter.imported,
      FontLibraryFilter.system,
      if (any((FontLibraryTraits x) => x.japanese)) FontLibraryFilter.japanese,
      if (any((FontLibraryTraits x) => x.chinese)) FontLibraryFilter.chinese,
      if (any((FontLibraryTraits x) => x.styleClass == FontStyleClass.serif))
        FontLibraryFilter.serif,
      if (any(
        (FontLibraryTraits x) => x.styleClass == FontStyleClass.sansSerif,
      ))
        FontLibraryFilter.sansSerif,
      if (any(
        (FontLibraryTraits x) => x.styleClass == FontStyleClass.monospace,
      ))
        FontLibraryFilter.monospace,
      // 当前选中的筛选即使已无命中也留着，免得 chip 凭空消失。
      if (!<FontLibraryFilter>{
        FontLibraryFilter.all,
        FontLibraryFilter.imported,
        FontLibraryFilter.system,
      }.contains(_filter))
        _filter,
    }.toList();
  }

  String _filterLabel(FontLibraryFilter filter) => switch (filter) {
    FontLibraryFilter.all => t.font_library_filter_all,
    FontLibraryFilter.imported => t.font_library_filter_imported,
    FontLibraryFilter.system => t.font_library_filter_system,
    FontLibraryFilter.japanese => t.font_library_filter_japanese,
    FontLibraryFilter.chinese => t.font_library_filter_chinese,
    FontLibraryFilter.serif => t.font_library_filter_serif,
    FontLibraryFilter.sansSerif => t.font_library_filter_sans,
    FontLibraryFilter.monospace => t.font_library_filter_mono,
  };

  /// 样张文种（工具栏三档 + 简繁开关共用）。选中文时记下简 / 繁，切走再切回来
  /// 恢复它。setState 同时刷新窄屏详情 sheet（见 [setState] 覆写）。
  void _setScript(FontSampleScript script) => setState(() {
    _script = script;
    if (script.isChinese) _chineseVariant = script;
  });

  String get _sampleText =>
      fontLibrarySampleText(_script, _sampleController.text);

  // ── 详情 / 上下文菜单 ─────────────────────────────────────────────────────

  Widget _detailPanelFor(
    int index, {
    VoidCallback? onClose,
    VoidCallback? beforeDelete,
    ScrollController? scrollController,
  }) {
    final CustomFontCatalogRow row = _fonts[index];
    return FontLibraryDetailPanel(
      key: ValueKey<String>('font-detail-${row.identity}'),
      entry: _viewOf(row),
      script: _script,
      customSample: _sampleController.text,
      chainPosition: index + 1,
      axisValues: Map<String, double>.of(row.axes),
      onAxisValuesChanged: (Map<String, double> axes) {
        final int at = _indexOfIdentity(row.identity);
        if (at >= 0) _setAxes(at, axes);
      },
      onLanguagesChanged: (FontLanguageScope languages) {
        final int at = _indexOfIdentity(row.identity);
        if (at >= 0) _setLanguages(at, languages);
      },
      onToggleTarget: (FontTarget target) {
        final int at = _indexOfIdentity(row.identity);
        if (at >= 0) _toggleTarget(at, target);
      },
      onMoveUp: index > 0
          ? () {
              final int at = _indexOfIdentity(row.identity);
              if (at > 0) _onReorder(at, at - 1);
            }
          : null,
      onMoveDown: index < _fonts.length - 1
          ? () {
              final int at = _indexOfIdentity(row.identity);
              if (at >= 0) _onReorder(at, at + 1);
            }
          : null,
      onDelete: () {
        // 窄屏 sheet 先收起再确认：删完这款已不存在，sheet 留着只是空壳。
        beforeDelete?.call();
        final int at = _indexOfIdentity(row.identity);
        if (at >= 0) _confirmRemoveFont(at);
      },
      onClose: onClose,
      scrollController: scrollController,
    );
  }

  /// 点卡片：宽屏开侧板，窄屏开 bottom sheet（sheet 内容随 [_revision] 刷新）。
  Future<void> _openDetail(CustomFontCatalogRow row) async {
    if (_wide) {
      setState(() => _detailIdentity = row.identity);
      return;
    }
    final String identity = row.identity;
    await adaptiveModalSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        final _FontDetailSheetStyle style = _FontDetailSheetStyle.of(
          sheetContext,
        );
        return Material(
          color: style.background,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(style.topRadius),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * 0.86,
            child: ValueListenableBuilder<int>(
              valueListenable: _revision,
              builder: (BuildContext context, int _, Widget? __) {
                final int index = _indexOfIdentity(identity);
                if (index < 0) return const SizedBox.shrink();
                return _detailPanelFor(
                  index,
                  beforeDelete: () => Navigator.of(sheetContext).pop(),
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// 右键 / 长按 / 「更多」钮的上下文菜单。锚点换算由 [showFushiContextMenu]
  /// 在菜单路由的 Overlay 里做（BUG-781 同族收口）。
  Future<void> _showFontMenu(int index, Offset globalPosition) async {
    final CustomFontCatalogRow row = _fonts[index];
    FushiPopupMenuItem<String> item(
      String value,
      IconData icon,
      String label,
    ) => FushiPopupMenuItem<String>(value: value, icon: icon, label: label);
    final Map<FontTarget, String> unsupported = _unsupportedTargetsFor(row);
    final String? action = await showFushiContextMenu<String>(
      context: context,
      globalPosition: globalPosition,
      items: <PopupMenuEntry<String>>[
        item('details', FushiIcons.info, t.font_library_details),
        const PopupMenuDivider(),
        for (final FontTarget target in visibleFontTargets)
          if (!unsupported.containsKey(target))
            item(
              'target:${target.name}',
              row.targetEnabled.containsKey(target)
                  ? FushiIcons.check
                  : fontTargetIcon(target),
              fontTargetLabel(target),
            ),
        const PopupMenuDivider(),
        if (index > 0) item('up', FushiIcons.expandLess, t.move_up),
        if (index < _fonts.length - 1)
          item('down', FushiIcons.expandMore, t.move_down),
        item('delete', FushiIcons.delete, t.font_library_delete_action),
      ],
    );
    if (action == null || !mounted) return;
    final int at = _indexOfIdentity(row.identity);
    if (at < 0) return;
    if (action == 'details') {
      await _openDetail(_fonts[at]);
    } else if (action == 'up') {
      _onReorder(at, at - 1);
    } else if (action == 'down') {
      _onReorder(at, at + 1);
    } else if (action == 'delete') {
      await _confirmRemoveFont(at);
    } else if (action.startsWith('target:')) {
      final String name = action.substring('target:'.length);
      for (final FontTarget target in FontTarget.values) {
        if (target.name == name) _toggleTarget(at, target);
      }
    }
  }

  Future<void> _showAddMenu(BuildContext anchorContext) async {
    FushiPopupMenuItem<VoidCallback> item(
      IconData icon,
      String label,
      VoidCallback run,
    ) => FushiPopupMenuItem<VoidCallback>(value: run, icon: icon, label: label);
    final VoidCallback? run = await showFushiMenu<VoidCallback>(
      context: context,
      // 锚在按钮右下角这一点（与改造前同位），换算交给菜单路由。
      positionBuilder: fushiMenuAnchorPosition(
        anchorContext,
        rect: (Size size) => Rect.fromLTWH(size.width, size.height, 0, 0),
      ),
      items: <PopupMenuEntry<VoidCallback>>[
        item(
          FushiIcons.importFile,
          t.custom_fonts_import_file,
          _importFontFile,
        ),
        item(FushiIcons.star, t.custom_fonts_recommended, _openRecommended),
        item(FushiIcons.textFields, t.custom_fonts_add_system, _addSystemFont),
        item(FushiIcons.link, t.custom_fonts_import_url, _importFromUrl),
      ],
    );
    if (run != null && mounted) run();
  }

  // ── 构建 ──────────────────────────────────────────────────────────────────

  Widget _sectionHeader(String text, {Widget? trailing}) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(
        top: tokens.spacing.section,
        bottom: tokens.spacing.gap,
      ),
      child: FushiSectionTitle(
        text,
        trailing: trailing,
        padding: EdgeInsets.zero,
      ),
    );
  }

  Widget _cardFor(
    CustomFontCatalogRow row,
    FontLibraryLayout layout, {
    required bool reorderable,
  }) {
    final int index = _indexOfIdentity(row.identity);
    return FontSpecimenCard(
      key: ValueKey<String>('font-card-${row.identity}'),
      entry: _viewOf(row),
      sampleText: _sampleText,
      layout: layout,
      selected: _wide && _detailIdentity == row.identity,
      // 重排模式下触摸长按留给拖拽；菜单走右键或卡片的「更多」钮。
      allowLongPressMenu: !reorderable,
      showDragHandle: reorderable && layout == FontLibraryLayout.list,
      onOpen: () => _openDetail(row),
      onContextMenu: (Offset position) => _showFontMenu(index, position),
    );
  }

  List<Widget> _buildFontSlivers(
    BuildContext context,
    double width,
    FontLibraryLayout layout,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double pad = tokens.spacing.page;
    const double gap = 12;
    final double inner = width - pad * 2 < 0 ? 0.0 : width - pad * 2;
    final int columns = layout == FontLibraryLayout.list
        ? 1
        : ((inner + gap) / (inner < 600 ? 170 + gap : 280 + gap)).floor().clamp(
            2,
            6,
          );

    if (_fontsLoading) {
      return <Widget>[
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: pad),
          sliver: layout == FontLibraryLayout.list
              ? SliverList.separated(
                  itemCount: 3,
                  separatorBuilder: (_, __) => const SizedBox(height: gap),
                  itemBuilder: (BuildContext context, int index) =>
                      const FontSpecimenCardSkeleton(
                        layout: FontLibraryLayout.list,
                      ),
                )
              : SliverGrid.builder(
                  itemCount: columns * 2,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: _gridCellExtent,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: gap,
                  ),
                  itemBuilder: (BuildContext context, int index) =>
                      const FontSpecimenCardSkeleton(
                        layout: FontLibraryLayout.grid,
                      ),
                ),
        ),
      ];
    }

    if (_fonts.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: SettingsEmptyState(
            icon: FushiIcons.font,
            title: t.font_library_empty_title,
            message: t.font_library_empty_message,
            action: FushiFilledButton.tonalIcon(
              onPressed: _importFontFile,
              icon: const FushiIcon(FushiIcons.importFile),
              label: Text(t.font_library_import_fab),
            ),
          ),
        ),
      ];
    }

    final List<CustomFontCatalogRow> visible = _visibleRows;
    if (visible.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: SettingsEmptyState(
            icon: FushiIcons.searchOff,
            title: t.font_library_no_match,
          ),
        ),
      ];
    }

    // 无搜索、无筛选时卡片可拖拽排序（顺序 = 各用途的回退优先级）。
    if (!_isFiltered) {
      final Widget reorder = layout == FontLibraryLayout.list
          // 自实现的 FushiReorderableColumn 而非 SDK ReorderableListView：
          // 整棵树活在 FushiAppUiScale 的 Transform.scale 之下，而 SDK 的
          // _DragItemProxy 用「全局坐标 − overlay 原点」纯平移、不认祖先
          // 缩放，「界面大小」非 100% 时拖拽浮层按 (1−s)×距离 漂移、缩小时
          // 一拖即飞出屏幕（BUG-778 同根因）。
          ? FushiReorderableColumn(
              itemCount: _fonts.length,
              spacing: gap,
              feedbackBorderRadius: FushiM3eShape.cardRadius,
              keyForIndex: (int index) =>
                  ValueKey<String>('${_fonts[index].identity}-$index'),
              onReorder: _onReorder,
              itemBuilder: (BuildContext context, int index) =>
                  FushiStaggeredEntrance(
                    index: index,
                    child: _cardFor(_fonts[index], layout, reorderable: true),
                  ),
            )
          : FushiReorderableGrid(
              itemCount: _fonts.length,
              crossAxisCount: columns,
              childAspectRatio:
                  ((inner - gap * (columns - 1)) / columns) / _gridCellExtent,
              crossAxisSpacing: gap,
              mainAxisSpacing: gap,
              feedbackBorderRadius: FushiM3eShape.cardRadius,
              keyForIndex: (int index) =>
                  ValueKey<String>('${_fonts[index].identity}-$index'),
              onReorder: _onReorder,
              itemBuilder: (BuildContext context, int index) =>
                  FushiStaggeredEntrance(
                    index: index,
                    child: _cardFor(_fonts[index], layout, reorderable: true),
                  ),
            );
      return <Widget>[
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: pad),
          sliver: SliverToBoxAdapter(child: reorder),
        ),
      ];
    }

    return <Widget>[
      SliverPadding(
        padding: EdgeInsets.fromLTRB(pad, 0, pad, tokens.spacing.gap),
        sliver: SliverToBoxAdapter(
          child: Text(
            t.font_library_reorder_filtered_hint,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        sliver: layout == FontLibraryLayout.list
            ? SliverList.separated(
                itemCount: visible.length,
                separatorBuilder: (_, __) => const SizedBox(height: gap),
                itemBuilder: (BuildContext context, int index) =>
                    FushiStaggeredEntrance(
                      index: index,
                      child: _cardFor(
                        visible[index],
                        layout,
                        reorderable: false,
                      ),
                    ),
              )
            : SliverGrid.builder(
                itemCount: visible.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisExtent: _gridCellExtent,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: gap,
                ),
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int index) =>
                      _cardFor(visible[index], layout, reorderable: false),
                ),
              ),
      ),
    ];
  }

  Widget _buildBrowser(
    BuildContext context,
    SettingsSectionSpy spy,
    double width,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double pad = tokens.spacing.page;
    final FontLibraryLayout layout =
        _layoutOverride ??
        (width >= 600 ? FontLibraryLayout.grid : FontLibraryLayout.list);
    final List<FontLibraryFilter> filters = _availableFilters;

    final Widget toolbar = SettingsSectionAnchor(
      title: t.font_library_section_fonts,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _sectionHeader(
              t.font_library_section_fonts,
              trailing: _fonts.isEmpty
                  ? null
                  : SettingsCountBadge(count: _fonts.length),
            ),
            FushiSearchBar(
              fieldKey: const ValueKey<String>('font-library-search'),
              controller: _searchController,
              hintText: t.custom_fonts_search_hint,
              onQueryChanged: (String q) => setState(() => _query = q),
            ),
            SizedBox(height: tokens.spacing.gap),
            SizedBox(
              height: 48,
              child: HorizontalDragScrollable(
                child: ListView.separated(
                  primary: false,
                  scrollDirection: Axis.horizontal,
                  itemCount: filters.length,
                  separatorBuilder: (_, __) =>
                      SizedBox(width: tokens.spacing.gap),
                  itemBuilder: (BuildContext context, int index) {
                    final FontLibraryFilter filter = filters[index];
                    return Center(
                      child: FushiSelectableChip(
                        key: ValueKey<String>(
                          'font-library-filter-${filter.name}',
                        ),
                        label: _filterLabel(filter),
                        selected: _filter == filter,
                        onSelected: (_) => setState(() => _filter = filter),
                      ),
                    );
                  },
                ),
              ),
            ),
            SizedBox(height: tokens.spacing.gap),
            FontSampleToolbar(
              script: _script,
              onScriptChanged: _setScript,
              chineseVariant: _chineseVariant,
              controller: _sampleController,
              onCustomChanged: () => setState(() {}),
            ),
            SizedBox(height: tokens.spacing.card),
          ],
        ),
      ),
    );

    final Widget preview = SettingsSectionAnchor(
      title: t.font_preview_title,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _sectionHeader(t.font_preview_title),
            if (_fontsLoading)
              const SettingsLoadingState()
            else
              _buildPreviewSection(),
          ],
        ),
      ),
    );

    final Widget sources = SettingsSectionAnchor(
      title: t.font_library_section_sources,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _sectionHeader(t.font_library_section_sources),
            FushiCard(
              pressScale: false,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: <Widget>[
                  FontLibrarySourceRow(
                    key: const ValueKey<String>('font-source-file'),
                    icon: FushiIcons.importFile,
                    title: t.custom_fonts_import_file,
                    tone: FushiCardTone.primary,
                    onTap: _fontsLoading ? null : _importFontFile,
                  ),
                  FontLibrarySourceRow(
                    key: const ValueKey<String>('font-source-recommended'),
                    icon: FushiIcons.star,
                    title: t.custom_fonts_recommended,
                    tone: FushiCardTone.tertiary,
                    onTap: _fontsLoading ? null : _openRecommended,
                  ),
                  FontLibrarySourceRow(
                    key: const ValueKey<String>('font-source-system'),
                    icon: FushiIcons.textFields,
                    title: t.custom_fonts_add_system,
                    onTap: _fontsLoading ? null : _addSystemFont,
                  ),
                  FontLibrarySourceRow(
                    key: const ValueKey<String>('font-source-url'),
                    icon: FushiIcons.link,
                    title: t.custom_fonts_import_url,
                    onTap: _fontsLoading ? null : _importFromUrl,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return FushiEntranceScope(
      replayKey: '${_filter.name}|${layout.name}|${_query.trim()}',
      child: CustomScrollView(
        primary: true,
        slivers: <Widget>[
          // 壳的页头让位（状态栏 + 叠放页头 + 跳转条）：内容往下滚时滚到页头底下。
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).top),
          ),
          SliverToBoxAdapter(child: toolbar),
          ..._buildFontSlivers(context, width, layout),
          SliverToBoxAdapter(child: preview),
          SliverToBoxAdapter(child: sources),
          // FAB 下方留白，最后一行不被扩展 FAB 挡住。
          const SliverToBoxAdapter(child: SizedBox(height: 112)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _ensureResolved();
    // 「导入字体文件」是主操作：MD3 挂扩展 FAB；Apple 没有 FAB，它已是页头「+」
    // 菜单的首项（iOS / macOS 的添加动作在导航栏），不另挂导航栏钮。
    final FushiPrimaryAction importFile = FushiPrimaryAction(
      icon: FushiIcons.importFile,
      label: t.font_library_import_fab,
      tooltip: t.custom_fonts_import_file,
      fabKey: const ValueKey<String>('font-library-import-fab'),
      onPressed: _fontsLoading ? null : _importFontFile,
      inNavBar: false,
    );
    return SettingsKitScaffold(
      // 带作用域进来时把用途写进标题：用户从「设置·游戏·Hook 文本字体」点进来，
      // 看到的是同一个全量字体库，不说明的话没法知道自己新导入的字体会挂到哪。
      title: widget.target == FontTarget.body
          ? t.custom_fonts_catalog_title
          : '${t.custom_fonts_catalog_title} · '
                '${fontTargetLabel(widget.target)}',
      leadingIcon: FushiIcons.font,
      leadingTone: SettingsIconTone.purple,
      actions: <Widget>[
        Builder(
          builder: (BuildContext context) {
            final bool grid =
                (_layoutOverride ??
                    (_wide || MediaQuery.sizeOf(context).width >= 600
                        ? FontLibraryLayout.grid
                        : FontLibraryLayout.list)) ==
                FontLibraryLayout.grid;
            return FushiIconButton(
              key: const ValueKey<String>('font-library-layout'),
              icon: grid ? FushiIcons.listView : FushiIcons.gridView,
              tooltip: grid
                  ? t.font_library_view_list
                  : t.font_library_view_grid,
              onTap: () => setState(
                () => _layoutOverride = grid
                    ? FontLibraryLayout.list
                    : FontLibraryLayout.grid,
              ),
            );
          },
        ),
        Builder(
          builder: (BuildContext anchorContext) => FushiIconButton(
            key: const ValueKey<String>('font-library-add-menu'),
            icon: FushiIcons.add,
            tooltip: t.font_library_more_sources,
            opensMenu: true,
            onTap: _fontsLoading ? null : () => _showAddMenu(anchorContext),
          ),
        ),
      ],
      floatingActionButton: importFile.fab(context),
      // 字体库正文（CustomScrollView）首个 sliver 吃页头让位，滚到页头底下。
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) {
            return FushiFileDropTarget(
              debugLabel: 'font-library',
              enabled: !_fontsLoading,
              onDrop: (List<String> paths, Offset _) =>
                  _importDroppedPaths(paths),
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  final bool wide = constraints.maxWidth >= 1000;
                  _wide = wide;
                  final int detailIndex = wide && _detailIdentity != null
                      ? _indexOfIdentity(_detailIdentity!)
                      : -1;
                  final bool showPanel = detailIndex >= 0;
                  final double browserWidth = showPanel
                      ? constraints.maxWidth - _detailPanelWidth - 16
                      : constraints.maxWidth;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        child: _buildBrowser(context, spy, browserWidth),
                      ),
                      AnimatedSwitcher(
                        duration: fushiMotionDuration(
                          context,
                          FushiMotion.medium,
                        ),
                        switchInCurve: FushiMotion.enter,
                        switchOutCurve: FushiMotion.exit,
                        transitionBuilder:
                            (Widget child, Animation<double> animation) =>
                                FadeTransition(
                                  opacity: animation,
                                  child: SizeTransition(
                                    sizeFactor: animation,
                                    axis: Axis.horizontal,
                                    axisAlignment: -1,
                                    child: child,
                                  ),
                                ),
                        child: !showPanel
                            ? const SizedBox.shrink(
                                key: ValueKey<String>('none'),
                              )
                            : Padding(
                                key: const ValueKey<String>('font-detail-side'),
                                // 宽屏侧栏不随正文滚动：顶部让开叠放的页头。
                                padding: EdgeInsetsDirectional.fromSTEB(
                                  0,
                                  4 + MediaQuery.paddingOf(context).top,
                                  16,
                                  16,
                                ),
                                child: SizedBox(
                                  width: _detailPanelWidth,
                                  child: Material(
                                    color: _FontDetailSheetStyle.of(
                                      context,
                                    ).background,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: _FontDetailSheetStyle.of(
                                        context,
                                      ).sideRadius,
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: _detailPanelFor(
                                      detailIndex,
                                      onClose: () => setState(
                                        () => _detailIdentity = null,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
    );
  }
}

@visibleForTesting
class CustomFontDownloadProgressDialog extends StatelessWidget {
  const CustomFontDownloadProgressDialog({
    required this.title,
    required this.progressNotifier,
    required this.onCancel,
    super.key,
  });

  final String title;
  final ValueNotifier<double?> progressNotifier;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 420,
      maxHeightFactor: 0.72,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: title,
        leadingIcon: Icons.download_outlined,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: ValueListenableBuilder<double?>(
          valueListenable: progressNotifier,
          builder: (_, progress, __) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FushiLinearProgressIndicator(value: progress),
              SizedBox(height: tokens.spacing.gap),
              Text(
                progress != null
                    ? '${(progress * 100).toStringAsFixed(0)}%'
                    : t.custom_fonts_downloading,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.type.listSubtitle,
              ),
            ],
          ),
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: [
            adaptiveDialogAction(
              context: context,
              onPressed: onCancel,
              child: Text(t.dialog_cancel),
            ),
          ],
        ),
      ),
    );
  }
}

@visibleForTesting
class CustomFontUrlImportDialog extends StatefulWidget {
  const CustomFontUrlImportDialog({super.key});

  @override
  State<CustomFontUrlImportDialog> createState() =>
      _CustomFontUrlImportDialogState();
}

class _CustomFontUrlImportDialogState extends State<CustomFontUrlImportDialog> {
  final TextEditingController _urlController = TextEditingController();

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 480,
      maxHeightFactor: 0.72,
      child: FushiModalSheetFrame(
        title: t.custom_fonts_import_url,
        leadingIcon: Icons.link_outlined,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: FushiTextField(
          controller: _urlController,
          hintText: 'https://example.com/fonts.zip',
          keyboardType: TextInputType.url,
          autofocus: true,
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: [
            adaptiveDialogAction(
              context: context,
              onPressed: () => Navigator.pop(context),
              child: Text(t.dialog_cancel),
            ),
            adaptiveDialogAction(
              context: context,
              isDefaultAction: true,
              onPressed: () =>
                  Navigator.pop(context, _urlController.text.trim()),
              child: Text(t.dialog_import),
            ),
          ],
        ),
      ),
    );
  }
}

/// 推荐字体页：**默认就是多选**，不设「进入选择态」开关。
///
/// 这个页面唯一的用途就是挑字体下载，再要求先点一下「选择」纯属多余一步；词典
/// 下载弹窗也是同样形态（进去就是勾选列表），两处保持一致。
///
/// 返回 `List<RecommendedFont>`（取消为 null）。旧实现是 `Navigator.pop(context, font)`
/// 单值返回，选一个字体就把整页弹掉，想再下一个得重新进来——这正是要改掉的。
@visibleForTesting
class RecommendedFontsPage extends StatefulWidget {
  const RecommendedFontsPage({required this.alreadyAdded, super.key});
  final Set<String> alreadyAdded;

  @override
  State<RecommendedFontsPage> createState() => _RecommendedFontsPageState();
}

class _RecommendedFontsPageState extends State<RecommendedFontsPage> {
  final Set<String> _selected = <String>{};

  bool _isAdded(RecommendedFont font) => widget.alreadyAdded.any(
    (String name) => name.toLowerCase() == font.name.toLowerCase(),
  );

  /// 可勾选域：已装的不参与全选，与词典下载弹窗同判据——已经有的再下一遍只是
  /// 白跑一趟下载 + 导入。
  List<RecommendedFont> get _selectable =>
      recommendedFontsCatalog.where((f) => !_isAdded(f)).toList();

  void _toggle(RecommendedFont font) {
    setState(() {
      if (!_selected.remove(font.name)) _selected.add(font.name);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<RecommendedFont> selectable = _selectable;
    return SettingsKitScaffold.list(
      title: t.custom_fonts_recommended,
      bottom: _selected.isEmpty
          ? null
          : BatchActionBar(
              selectedCount: _selected.length,
              onSelectAll: () => setState(
                () => _selected.addAll(selectable.map((f) => f.name)),
              ),
              onInvertSelection: () => setState(() {
                final Set<String> next = <String>{
                  for (final RecommendedFont font in selectable)
                    if (!_selected.contains(font.name)) font.name,
                };
                _selected
                  ..clear()
                  ..addAll(next);
              }),
              onExit: () => setState(_selected.clear),
              actions: <BatchAction>[
                BatchAction(
                  key: 'recommended-fonts-download',
                  label: t.dialog_import,
                  icon: Icons.download_outlined,
                  onPressed: () => Navigator.pop(context, <RecommendedFont>[
                    for (final RecommendedFont font in recommendedFontsCatalog)
                      if (_selected.contains(font.name)) font,
                  ]),
                ),
              ],
            ),
      children: [
        AdaptiveSettingsSection(
          children: recommendedFontsCatalog.map((font) {
            final bool added = _isAdded(font);
            final bool selected = _selected.contains(font.name);
            return AdaptiveSettingsRow(
              key: ValueKey<String>('recommended-font-${font.name}'),
              title: font.name,
              subtitle: '${font.nameJa}\n${font.description}',
              icon: Icons.font_download_outlined,
              onTap: added ? null : () => _toggle(font),
              trailing: added
                  ? FushiIcon(FushiIcons.check, color: scheme.outline)
                  : FushiCheckbox(
                      value: selected,
                      onChanged: (_) => _toggle(font),
                    ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

/// 窄屏字体详情 sheet 的样式契约：MD3 surfaceContainerLow + 28 顶圆角；Apple
/// secondaryGroupedBackground + 12 顶圆角。
@immutable
class _FontDetailSheetStyle implements FushiSkinStyle {
  const _FontDetailSheetStyle({
    required this.background,
    required this.topRadius,
    required this.sideRadius,
  });

  factory _FontDetailSheetStyle.of(BuildContext context) =>
      fushiStyleBySkin<_FontDetailSheetStyle>(
        context,
        material: () => _FontDetailSheetStyle(
          background: Theme.of(context).colorScheme.surfaceContainerLow,
          topRadius: 28,
          sideRadius: FushiM3eShape.containerLargeRadius,
        ),
        apple: () => _FontDetailSheetStyle(
          background: appleColorsOf(context).secondaryGroupedBackground,
          topRadius: 12,
          sideRadius: const BorderRadius.all(Radius.circular(12)),
        ),
      );

  /// sheet 底色。
  final Color background;

  /// sheet 顶部圆角。
  final double topRadius;

  /// 宽屏侧栏面板圆角。
  final BorderRadius sideRadius;
}
