import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/reader/page/manga_mining_sentence.dart'
    show MangaMiningSentenceScope;
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_panel_model_settings.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout_editor.dart';
import 'package:fushi/src/controls/control_layout_editor.dart'
    show controlLayoutEditorHintStyle;
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi/src/settings/settings_schema_manga_ocr.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/platform/host_platform.dart';

/// 「漫画」一级设置分类。
///
/// 此前漫画在设置页只有一个折叠的「漫画 OCR」组，寄生在**阅读**分类末尾
/// （`settings_schema_reading.dart` 内联 [buildMangaOcrSection]），而真正影响日常
/// 观看的三项（阅读方向 / 缩放 / 翻页）根本不在设置里，只能在漫画阅读器的右键菜单
/// 里改，重装或换设备后无从预设。漫画与 EPUB 阅读共用「阅读」分类本身就是错的：
/// 两者没有一个设置项是共享的（漫画没有字体/行距/排版方向，EPUB 没有跨页/缩放）。
///
/// 故拆成独立一级分类，并把漫画阅读器的观看偏好一并抬进来。OCR 组原样复用
/// （[buildMangaOcrSection]），只是换了归属。
///
/// 2026-10-09 所有者：沿用 AI 页（#2042）的折叠形态——原先一组 15 项平铺，按用途
/// 拆成「浏览与翻页」（最常用，默认展开）/「显示与缩放」/「跨页与分格」（默认收起），
/// 分组头报「N 项已修改」。设置项、偏好键与行为一个不动，只改分组与折叠；设置
/// 搜索命中被折叠的项时由 `SettingsSectionContainer` 临时展开定位。
SettingsDestination buildMangaDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.manga,
    title: t.manga_library,
    summary: t.settings_destination_manga_summary,
    // 图标与底栏 / 侧栏同一真值（homeNavItemFor），不在设置里另写一份。
    icon: homeNavItemFor(HomeTab.manga).icon,
    sections: <SettingsSection>[
      _mangaPagingSection(),
      _mangaDisplaySection(),
      _mangaSpreadPanelsSection(),
      buildMangaOcrSection(),
      buildMangaCatalogSection(),
    ],
  );
}

/// 浏览与翻页：阅读模式 / 方向 / 翻页动画 / 点击翻页 / 重开位置 / 音量键翻页。最常用，默认展开。
SettingsSection _mangaPagingSection() {
  return SettingsSection(
    id: 'manga.section.viewing',
    presentation: SettingsSectionPresentation.expanded,
    title: t.manga_section_viewing,
    summaryBuilder: (SettingsContext c) =>
        settingsSectionModifiedSummary(_mangaPagingSection(), c),
    items: <SettingsItem>[
      SettingsSegmentedItem<String>(
        id: 'manga.reader_mode',
        title: t.manga_mode_toggle,
        icon: Icons.auto_stories_outlined,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: 'auto',
            label: t.manga_reading_mode_auto,
          ),
          SettingsSegmentOption<String>(
            value: MangaReadingMode.spread.storageKey,
            label: t.manga_reading_mode_spread,
          ),
          SettingsSegmentOption<String>(
            value: MangaReadingMode.pagedVertical.storageKey,
            label: t.manga_reading_mode_vertical,
          ),
          SettingsSegmentOption<String>(
            value: MangaReadingMode.webtoon.storageKey,
            label: t.manga_reading_mode_webtoon,
          ),
          SettingsSegmentOption<String>(
            value: MangaReadingMode.webtoonGaps.storageKey,
            label: t.manga_reading_mode_gaps,
          ),
        ],
        selected: (SettingsContext c) {
          final MangaReaderPreferences p =
              c.appModel.prefsRepo.mangaReaderPreferences;
          return p.autoMode ? 'auto' : p.mode.storageKey;
        },
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaReaderPreferences(
              c.appModel.prefsRepo.mangaReaderPreferences
                  .copyWithJson(<String, Object?>{
                    'autoMode': value == 'auto',
                    'mode': value == 'auto'
                        ? c
                              .appModel
                              .prefsRepo
                              .mangaReaderPreferences
                              .mode
                              .storageKey
                        : value,
                  }),
            ),
        defaultValue: 'auto',
      ),
      // 阅读方向：偏好是新书的默认值，已打开的书仍按自身状态走。
      SettingsSegmentedItem<String>(
        id: 'manga.reading_direction',
        title: t.manga_reading_direction,
        icon: Icons.swap_horiz_outlined,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: 'rtl',
            label: t.manga_direction_rtl,
          ),
          SettingsSegmentOption<String>(
            value: 'ltr',
            label: t.manga_direction_ltr,
          ),
        ],
        selected: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaReadingDirection,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaReadingDirection(value),
        defaultValue: 'rtl',
      ),
      SettingsSegmentedItem<String>(
        id: 'manga.page_animation',
        title: t.page_turn_animation,
        icon: Icons.animation_outlined,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: MangaPageAnimation.none.key,
            label: t.page_turn_animation_none,
          ),
          SettingsSegmentOption<String>(
            value: MangaPageAnimation.slide.key,
            label: t.page_turn_animation_slide,
          ),
          SettingsSegmentOption<String>(
            value: MangaPageAnimation.cover.key,
            label: t.page_turn_animation_cover,
          ),
          SettingsSegmentOption<String>(
            value: MangaPageAnimation.fade.key,
            label: t.page_turn_animation_fade,
          ),
          SettingsSegmentOption<String>(
            value: MangaPageAnimation.curl.key,
            label: t.page_turn_animation_curl,
          ),
        ],
        selected: (SettingsContext c) => mangaPageAnimationFromKey(
          c.appModel.prefsRepo.mangaPageAnimation,
        ).key,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaPageAnimation(value),
        defaultValue: kMangaPageAnimationDefault.key,
      ),
      // 速度只在有动画时才有意义，随效果显隐（同点击热区布局的口径）；跟手与
      // 效果无关（BUG-3624，对齐 Mihon），恒显示。
      SettingsSegmentedItem<String>(
        id: 'manga.page_animation_speed',
        title: t.page_turn_animation_speed,
        icon: FushiIcons.speed,
        visible: (SettingsContext c) =>
            mangaPageAnimationFromKey(
              c.appModel.prefsRepo.mangaPageAnimation,
            ) !=
            PageTurnAnimation.none,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: PageTurnAnimationSpeed.fast.key,
            label: t.page_turn_animation_speed_fast,
          ),
          SettingsSegmentOption<String>(
            value: PageTurnAnimationSpeed.normal.key,
            label: t.page_turn_animation_speed_normal,
          ),
          SettingsSegmentOption<String>(
            value: PageTurnAnimationSpeed.slow.key,
            label: t.page_turn_animation_speed_slow,
          ),
        ],
        selected: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaPageAnimationSpeed,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaPageAnimationSpeed(value),
        defaultValue: PageTurnAnimationSpeed.normal.key,
      ),
      SettingsSwitchItem(
        id: 'manga.page_turn_follow_drag',
        title: t.page_turn_follow_drag,
        subtitle: t.page_turn_follow_drag_description,
        icon: FushiIcons.swipe,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaPageTurnFollowDrag,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaPageTurnFollowDrag(value),
        defaultValue: kMangaPageTurnFollowDragDefault,
      ),
      // 滑动翻页灵敏度（R721ZgWVSB 选 b：漫画单独一个偏好）：值越大越灵敏，缩放跟手与
      // 不跟手两组提交阈值（manga_swipe_thresholds.dart），值域 / 语义照小说同名设置。
      SettingsSliderItem(
        id: 'manga.swipe_page_turn_sensitivity',
        titleReadout: true,
        title: t.swipe_page_turn_sensitivity,
        icon: FushiIcons.swipe,
        min: kMangaSwipePageTurnSensitivityMin,
        max: kMangaSwipePageTurnSensitivityMax,
        divisions: 25,
        commitOnRelease: true,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaSwipePageTurnSensitivity,
        label: (double value) => value.toStringAsFixed(1),
        onChanged: (SettingsContext c, double value) =>
            c.appModel.prefsRepo.setMangaSwipePageTurnSensitivity(value),
        defaultValue: kMangaSwipePageTurnSensitivityDefault,
      ),
      SettingsSwitchItem(
        id: 'manga.tap_zone_paging',
        title: t.manga_tap_zone_paging,
        subtitle: t.manga_tap_zone_paging_subtitle,
        icon: Icons.touch_app_outlined,
        value: (SettingsContext c) => c.appModel.prefsRepo.mangaTapZonePaging,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaTapZonePaging(value),
        defaultValue: true,
      ),
      // 热区布局只在点击翻页开启时才有意义，故随开关显隐——关着还留一排预设
      // 会让人以为选了就能用。
      SettingsSegmentedItem<String>(
        id: 'manga.tap_zone_layout',
        title: t.manga_tap_zone_layout,
        subtitle: t.manga_tap_zone_layout_subtitle,
        icon: Icons.grid_view_outlined,
        visible: (SettingsContext c) => c.appModel.prefsRepo.mangaTapZonePaging,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: MangaTapZoneLayout.leftRight.key,
            label: t.manga_tap_zone_layout_left_right,
          ),
          SettingsSegmentOption<String>(
            value: MangaTapZoneLayout.lShaped.key,
            label: t.manga_tap_zone_layout_l_shaped,
          ),
          SettingsSegmentOption<String>(
            value: MangaTapZoneLayout.kindle.key,
            label: t.manga_tap_zone_layout_kindle,
          ),
          SettingsSegmentOption<String>(
            value: MangaTapZoneLayout.topBottom.key,
            label: t.manga_tap_zone_layout_top_bottom,
          ),
        ],
        selected: (SettingsContext c) => MangaTapZoneLayoutKey.fromKey(
          c.appModel.prefsRepo.mangaTapZoneLayout,
        ).key,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaTapZoneLayout(value),
        defaultValue: kMangaTapZoneLayoutDefault,
      ),
      // 只影响在线漫画（有章节的条目）；本地卷恒按书级位置恢复，两种口径一致。
      SettingsSegmentedItem<String>(
        id: 'manga.resume_target',
        title: t.manga_resume_target,
        subtitle: t.manga_resume_target_subtitle,
        icon: FushiIcons.bookmark,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: MangaResumeTarget.furthestProgress.key,
            label: t.manga_resume_target_furthest,
          ),
          SettingsSegmentOption<String>(
            value: MangaResumeTarget.lastPosition.key,
            label: t.manga_resume_target_last,
          ),
        ],
        selected: (SettingsContext c) => MangaResumeTargetKey.fromKey(
          c.appModel.prefsRepo.mangaResumeTarget,
        ).key,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaResumeTarget(value),
        defaultValue: kMangaResumeTargetDefault,
      ),
      // 反转键盘左右键翻页方向：漫画自己的一份，与小说「阅读控制」里的同名开关分开
      // （维护者 2026-11-23 拍板，反馈 uz_2m0E_Eu ④）。只管键盘，手柄十字键不受影响。
      SettingsSwitchItem(
        id: 'manga.reverse_arrow_page_turn',
        title: t.manga_reverse_arrow_page_turn,
        subtitle: t.manga_reverse_arrow_page_turn_subtitle,
        icon: FushiIcons.swap,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaReverseArrowPageTurn,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaReverseArrowPageTurn(value),
        defaultValue: false,
      ),
      // 音量键只有 Android 侧 `MainActivity.dispatchKeyEvent` 会拦截并转发
      // （见 VolumeKeyChannel），iOS 与桌面端均没有实现，故只在 Android 显示。
      SettingsSwitchItem(
        id: 'manga.volume_key_paging',
        title: t.manga_volume_key_paging,
        subtitle: t.manga_volume_key_paging_subtitle,
        icon: Icons.volume_up_outlined,
        visible: (_) => hostPlatform.isAndroid,
        value: (SettingsContext c) => c.appModel.prefsRepo.mangaVolumeKeyPaging,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaVolumeKeyPaging(value),
        defaultValue: true,
      ),
    ],
  );
}

/// 显示与缩放：缩放方式 / 默认缩放 / 缩放灵敏度 / 底色 / 顶栏悬浮。默认收起。
SettingsSection _mangaDisplaySection() {
  return SettingsSection(
    id: 'manga.section.display',
    presentation: SettingsSectionPresentation.collapsed,
    title: t.manga_section_display,
    summaryBuilder: (SettingsContext c) =>
        settingsSectionModifiedSummary(_mangaDisplaySection(), c),
    items: <SettingsItem>[
      SettingsSegmentedItem<String>(
        id: 'manga.reader_scale',
        title: t.manga_reader_scale,
        icon: Icons.aspect_ratio_outlined,
        options: <SettingsSegmentOption<String>>[
          for (final MangaScaleType scale in MangaScaleType.values)
            SettingsSegmentOption<String>(
              value: scale.key,
              label: switch (scale) {
                MangaScaleType.fitScreen => t.manga_scale_fit_screen,
                MangaScaleType.stretch => t.manga_scale_stretch,
                MangaScaleType.fitWidth => t.manga_scale_fit_width,
                MangaScaleType.fitHeight => t.manga_scale_fit_height,
                MangaScaleType.original => t.manga_scale_original,
                MangaScaleType.smart => t.manga_scale_smart,
              },
            ),
        ],
        selected: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaReaderPreferences.scaleType.key,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaReaderPreferences(
              c.appModel.prefsRepo.mangaReaderPreferences.copyWithJson(
                <String, Object?>{'scaleType': value},
              ),
            ),
        defaultValue: MangaScaleType.fitScreen.key,
      ),
      SettingsSliderItem(
        id: 'manga.default_zoom',
        title: t.manga_default_zoom,
        icon: Icons.zoom_in_outlined,
        min: kMangaZoomMinPercent.toDouble(),
        max: kMangaZoomMaxPercent.toDouble(),
        divisions: (kMangaZoomMaxPercent - kMangaZoomMinPercent) ~/ 10,
        step: 10,
        titleReadout: true,
        commitOnRelease: true,
        label: (double v) => '${v.round()}%',
        value: (SettingsContext c) => c.appModel.prefsRepo.mangaZoomPercent
            .clamp(kMangaZoomMinPercent, kMangaZoomMaxPercent)
            .toDouble(),
        onChanged: (SettingsContext c, double value) =>
            c.appModel.prefsRepo.setMangaZoomPercent(value.round()),
        defaultValue: 100,
      ),
      // 灵敏度：滚轮/捏合每一步缩放多少的倍率。旧实现丢弃滚轮 delta 幅值、
      // 恒定 ±10 个百分点，触控板与鼠标同等对待，是「缩放极其不灵敏」的主因；
      // 算法已改成按 delta 比例的乘法缩放，这里让用户再微调总倍率。
      SettingsSliderItem(
        id: 'manga.zoom_sensitivity',
        title: t.manga_zoom_sensitivity,
        icon: Icons.tune_outlined,
        min: kMangaZoomSensitivityMin.toDouble(),
        max: kMangaZoomSensitivityMax.toDouble(),
        divisions: (kMangaZoomSensitivityMax - kMangaZoomSensitivityMin) ~/ 25,
        step: 25,
        titleReadout: true,
        commitOnRelease: true,
        label: (double v) => '${v.round()}%',
        value: (SettingsContext c) => c.appModel.prefsRepo.mangaZoomSensitivity
            .clamp(kMangaZoomSensitivityMin, kMangaZoomSensitivityMax)
            .toDouble(),
        onChanged: (SettingsContext c, double value) =>
            c.appModel.prefsRepo.setMangaZoomSensitivity(value.round()),
        defaultValue: kMangaZoomSensitivityDefault.toDouble(),
      ),
      // 底色：此前恒黑，两处硬编码（WebView 文档的 html,body 与页面 Scaffold）。
      SettingsSegmentedItem<String>(
        id: 'manga.background',
        title: t.manga_background,
        icon: Icons.format_color_fill_outlined,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: MangaBackground.black.key,
            label: t.manga_background_black,
          ),
          SettingsSegmentOption<String>(
            value: MangaBackground.white.key,
            label: t.manga_background_white,
          ),
          SettingsSegmentOption<String>(
            value: MangaBackground.gray.key,
            label: t.manga_background_gray,
          ),
          SettingsSegmentOption<String>(
            value: MangaBackground.theme.key,
            label: t.manga_background_theme,
          ),
        ],
        selected: (SettingsContext c) => MangaBackgroundKey.fromKey(
          c.appModel.prefsRepo.mangaBackground,
        ).key,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaBackground(value),
        defaultValue: kMangaBackgroundDefault,
      ),
      // 顶栏悬浮/常驻：与 EPUB 阅读器「点空白隐藏控制栏」同一模型（悬浮 = 不占
      // 布局、默认收起、点页面中央或顶边悬停唤出后自动收起；关 = 常驻并让位）。
      SettingsSwitchItem(
        id: 'manga.chrome_floating',
        title: t.manga_chrome_floating,
        subtitle: t.manga_chrome_floating_subtitle,
        icon: Icons.vertical_align_top_outlined,
        value: (SettingsContext c) => c.appModel.prefsRepo.mangaChromeFloating,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaChromeFloating(value),
        defaultValue: true,
      ),
      // 漫画阅读器工具栏按钮布局（与小说阅读器的「阅读器按钮布局」同一套编辑器
      // 手感）：顶栏 / 底部工具栏 / 更多 / 移出。写偏好后开着的漫画下次重建即换布局；
      // 阅读器内「阅读设置 → 工具栏布局」入口改动立即生效。
      // 编辑器收进独立子页（反馈 JONk4qmF8V：自定义布局集中管理，「设置 › 外观 ›
      // 自定义布局」链到同一子页）。
      SettingsNavigationItem(
        id: 'manga.open_toolbar_layout',
        title: t.manga_reader_control_layout,
        subtitle: t.settings_custom_layouts_manga_toolbar_hint,
        icon: FushiIcons.dashboardCustomize,
        child: buildMangaToolbarLayoutDestination,
      ),
    ],
  );
}

/// 「漫画 › 工具栏布局」子页：拖放编辑器本体。子页共用父分类 id。
SettingsDestination buildMangaToolbarLayoutDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.manga,
    title: t.manga_reader_control_layout,
    summary: t.settings_custom_layouts_manga_toolbar_hint,
    icon: FushiIcons.dashboardCustomize,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'manga.section.toolbar_layout',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        items: <SettingsItem>[
          SettingsCustomItem(
            id: 'manga.controls_editor',
            searchTitle: t.manga_reader_control_layout,
            cliValue: mangaControlLayoutCli,
            builder: buildMangaControlLayoutEditor,
          ),
        ],
      ),
    ],
  );
}

/// 漫画工具栏布局在控制通道上的读写：`{"wide": <布局 JSON>, "compact": <布局
/// JSON>}`（任一段可省略，省略的不改）。与小说阅读器 `readerControlLayoutCli` 同形；
/// 布局解码器对坏输入静默回落出厂布局，所以写入前先校验结构。
final SettingsCliValue mangaControlLayoutCli = SettingsCliValue(
  help:
      '{"wide": <布局 JSON，含 slots>, "compact": <布局 JSON>}'
      '（config get 的输出可改后原样写回）',
  read: (SettingsContext c) => jsonEncode(<String, Object?>{
    'wide': jsonDecode(
      c.appModel.mangaControlLayoutFor(compact: false).encode(),
    ),
    'compact': jsonDecode(
      c.appModel.mangaControlLayoutFor(compact: true).encode(),
    ),
  }),
  write: (SettingsContext c, String raw) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (e) {
      throw FormatException('不是 JSON：${e.message}');
    }
    if (decoded is! Map<String, dynamic> ||
        !(decoded.containsKey('wide') || decoded.containsKey('compact'))) {
      throw const FormatException('写成 {"wide": …, "compact": …}');
    }
    MangaControlLayout? parse(Object? layout, String name) {
      if (layout == null) return null;
      if (layout is! Map<String, dynamic> || layout['slots'] is! Map) {
        throw FormatException('$name 布局必须含 slots 对象');
      }
      return MangaControlLayout.decode(jsonEncode(layout));
    }

    final MangaControlLayout? wide = parse(decoded['wide'], 'wide');
    final MangaControlLayout? compact = parse(decoded['compact'], 'compact');
    if (wide != null) {
      await c.appModel.setMangaControlLayoutFor(compact: false, layout: wide);
    }
    if (compact != null) {
      await c.appModel.setMangaControlLayoutFor(compact: true, layout: compact);
    }
  },
);

/// 「工具栏布局」编辑器（设置 → 漫画 → 显示与缩放）：手机 / 平板与桌面两份布局。
Widget buildMangaControlLayoutEditor(SettingsContext context) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          t.manga_reader_control_layout_hint,
          style: controlLayoutEditorHintStyle(context.context),
        ),
      ),
      MangaControlLayoutTargetEditor(
        read: (bool compact) =>
            context.appModel.mangaControlLayoutFor(compact: compact),
        write: (bool compact, MangaControlLayout layout) => context.appModel
            .setMangaControlLayoutFor(compact: compact, layout: layout),
        isTouchControls: !isDesktopPlatform,
      ),
    ],
  );
}

/// 跨页与分格：跨页偏移 / 宽页独占 / 分格导航与制卡裁切两个行为开关，最后是分镜模型入口
/// （子页只管模型下载 / 校验 / 删除）。默认收起。
SettingsSection _mangaSpreadPanelsSection() {
  return SettingsSection(
    id: 'manga.section.spread_panels',
    presentation: SettingsSectionPresentation.collapsed,
    title: t.manga_section_spread_panels,
    summaryBuilder: (SettingsContext c) =>
        settingsSectionModifiedSummary(_mangaSpreadPanelsSection(), c),
    items: <SettingsItem>[
      // 跨页偏移：封面算不算「第 0 页」各家扫描不统一，选错整卷左右页全反。
      SettingsSegmentedItem<int>(
        id: 'manga.spread_offset',
        title: t.manga_spread_offset,
        subtitle: t.manga_spread_offset_subtitle,
        icon: Icons.import_contacts_outlined,
        options: <SettingsSegmentOption<int>>[
          SettingsSegmentOption<int>(
            value: 1,
            label: t.manga_spread_offset_cover,
          ),
          SettingsSegmentOption<int>(
            value: 0,
            label: t.manga_spread_offset_none,
          ),
        ],
        selected: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaSpreadOffset >= 1 ? 1 : 0,
        onChanged: (SettingsContext c, int value) =>
            c.appModel.prefsRepo.setMangaSpreadOffset(value),
        defaultValue: kMangaSpreadOffsetDefault,
      ),
      SettingsSwitchItem(
        id: 'manga.wide_page_solo',
        title: t.manga_wide_page_solo,
        subtitle: t.manga_wide_page_solo_subtitle,
        icon: Icons.panorama_horizontal_outlined,
        value: (SettingsContext c) => c.appModel.prefsRepo.mangaWidePageSolo,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaWidePageSolo(value),
        defaultValue: kMangaWidePageSoloDefault,
      ),
      SettingsSwitchItem(
        id: 'manga.panel_navigation',
        title: t.manga_panel_navigation,
        subtitle: t.manga_panel_navigation_subtitle,
        icon: Icons.view_carousel_outlined,
        value: (SettingsContext c) => c.appModel.prefsRepo.mangaPanelNavigation,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaPanelNavigation(value),
        defaultValue: kMangaPanelNavigationDefault,
      ),
      SettingsSwitchItem(
        id: 'manga.mining_crop_to_panel',
        title: t.manga_mining_crop_to_panel,
        subtitle: t.manga_mining_crop_to_panel_hint,
        icon: FushiIcons.crop,
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaMiningCropToPanel,
        onChanged: (SettingsContext c, bool value) =>
            c.appModel.prefsRepo.setMangaMiningCropToPanel(value),
        defaultValue: kMangaMiningCropToPanelDefault,
      ),
      SettingsSegmentedItem<String>(
        id: 'manga.mining_sentence_scope',
        title: t.manga_mining_sentence_scope,
        subtitle: t.manga_mining_sentence_scope_hint,
        icon: Icons.format_quote_outlined,
        options: <SettingsSegmentOption<String>>[
          SettingsSegmentOption<String>(
            value: MangaMiningSentenceScope.sentence.key,
            label: t.manga_mining_sentence_scope_sentence,
          ),
          SettingsSegmentOption<String>(
            value: MangaMiningSentenceScope.neighbors.key,
            label: t.manga_mining_sentence_scope_neighbors,
          ),
          SettingsSegmentOption<String>(
            value: MangaMiningSentenceScope.whole.key,
            label: t.manga_mining_sentence_scope_whole,
          ),
        ],
        selected: (SettingsContext c) => MangaMiningSentenceScope.fromKey(
          c.appModel.prefsRepo.mangaMiningSentenceScope,
        ).key,
        onChanged: (SettingsContext c, String value) =>
            c.appModel.prefsRepo.setMangaMiningSentenceScope(value),
        defaultValue: kMangaMiningSentenceScopeDefault,
      ),
      SettingsNavigationItem(
        id: 'manga.panel_model',
        title: t.settings_manga_panel_model_title,
        subtitle: t.manga_panel_model_desc,
        icon: FushiIcons.modelTraining,
        child: () => SettingsDestination(
          id: SettingsDestinationId.manga,
          title: t.settings_manga_panel_model_title,
          icon: FushiIcons.modelTraining,
          sections: const <SettingsSection>[],
          body: (_) => const MangaPanelModelSettings(),
        ),
      ),
    ],
  );
}
