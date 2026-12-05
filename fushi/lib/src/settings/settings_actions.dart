import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/custom_theme_page.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show
        CustomThemeEntry,
        ThemeAccentOverrideSource,
        ThemeNotifier,
        ThemePreset,
        kCustomThemeDefaultSeed;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderThemeColors, kReaderPaperPresets, resolveReaderThemeColors;
import 'package:fushi/src/settings/settings_destination.dart'
    show SettingsCliValue;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/theme_preset_card.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_localisations.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';

const double _swatchSize = 48.0;

Future<void> pushSettingsPage(
  SettingsContext settingsContext,
  WidgetBuilder builder,
) async {
  await Navigator.of(
    settingsContext.context,
  ).push(adaptivePageRoute(context: settingsContext.context, builder: builder));
}

Future<void> showSettingsDialog(
  SettingsContext settingsContext,
  WidgetBuilder builder,
) async {
  await showAppDialog(context: settingsContext.context, builder: builder);
}

Future<bool> showSettingsConfirmationDialog(
  SettingsContext settingsContext, {
  required String title,
  required String body,
  String? cancelLabel,
  String? confirmLabel,
  bool destructive = false,
}) async {
  final BuildContext context = settingsContext.context;
  final bool? confirmed = await showAppDialog<bool>(
    context: context,
    builder: (BuildContext ctx) {
      final FushiDesignTokens tokens = FushiDesignTokens.of(ctx);
      return FushiDialogFrame(
        maxWidth: 420,
        maxHeightFactor: 0.86,
        insetPadding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.card,
          vertical: tokens.spacing.card,
        ),
        scrollable: false,
        child: FushiModalSheetFrame(
          title: title,
          scrollable: true,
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
          body: Text(body, style: tokens.type.listSubtitle),
          footer: Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacing.gap,
            runSpacing: tokens.spacing.gap,
            children: <Widget>[
              adaptiveDialogAction(
                context: ctx,
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(cancelLabel ?? t.dialog_cancel),
              ),
              adaptiveDialogAction(
                context: ctx,
                isDefaultAction: true,
                isDestructiveAction: destructive,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(confirmLabel ?? t.dialog_done),
              ),
            ],
          ),
        ),
      );
    },
  );
  return confirmed == true;
}

void notifyReaderSettingsChanged(SettingsContext settingsContext) {
  ReaderFushiSource.onSettingsChangedLive?.call();
  settingsContext.refresh();
}

/// Like [notifyReaderSettingsChanged], but for structural layout keys (writing
/// mode / view mode / page columns / spread mode / spread direction /
/// prioritize reader styles) whose effect needs a full chapter reload rather
/// than a live CSS re-injection. Fires the reader's layout-reload hook so the
/// pagination engine re-runs; the CSS-only path cannot express these changes.
void notifyReaderLayoutChanged(SettingsContext settingsContext) {
  ReaderFushiSource.onLayoutReloadLive?.call();
  settingsContext.refresh();
}

/// Like [notifyReaderSettingsChanged], but for pure Flutter chrome layout keys
/// (e.g. reverse reader bottom bar) that neither re-inject CSS nor reload the
/// chapter. Fires the reader's chrome-reload hook so the underlying reader page
/// rebuilds once and re-reads the preference live, instead of only refreshing
/// the quick-settings sheet (which left the reader stale until re-entry).
void notifyReaderChromeChanged(SettingsContext settingsContext) {
  ReaderFushiSource.onChromeReloadLive?.call();
  settingsContext.refresh();
}

/// Like [notifyReaderChromeChanged], but for chrome keys whose change alters the
/// reserved chrome HEIGHT fed to the WebView (TODO-975: toggling the top
/// progress bar on/off, or flipping the top/bottom chrome between squeeze and
/// floating mode). Fires the reader's chrome-reanchor hook so the page re-reads
/// the preference, re-applies the chrome insets, AND re-anchors the continuous-
/// mode scroll position (a bare rebuild would let the reflow zero scrollY and
/// bounce to chapter start). Pure floating reveal/hide does NOT use this — only
/// the mode/visibility-of-progress switches that move the reserve do.
void notifyReaderChromeReanchored(SettingsContext settingsContext) {
  ReaderFushiSource.onChromeReanchorLive?.call();
  settingsContext.refresh();
}

/// 关掉 / 开回阅读器的顶栏和底栏（设置开关、顶栏 / 底栏 / 悬浮球上的同一颗键
/// 共用这一个写入口）。栏关掉后由应用内悬浮球接管，偏好只在球开着时生效
/// （`readerToolbarsHidden`），所以关栏时球若关着就一并打开——否则开关拨过去
/// 什么都不会发生。开回栏不动球。调用方随后要让阅读器重下 chrome 预留
/// （设置页经 [notifyReaderChromeReanchored]，阅读器内直接同步）。
Future<void> setHideReaderToolbars(AppModel appModel, bool hide) async {
  if (hide && !appModel.prefsRepo.floatingBallInApp) {
    await appModel.prefsRepo.setFloatingBallInApp(true);
  }
  await ReaderFushiSource.instance.setHideToolbars(hide);
}

Future<void> setKeepScreenAwake(
  SettingsContext settingsContext,
  bool value,
) async {
  settingsContext.readerSource.toggleKeepScreenAwake();
  await setScreenWakelock(
    enable: settingsContext.readerSource.keepScreenAwake,
    source: 'settings',
  );
  notifyReaderSettingsChanged(settingsContext);
}

Future<void> setUpdateChannel(
  SettingsContext settingsContext,
  String value,
) async {
  final bool debug = value == 'debug';
  if (debug && !settingsContext.appModel.prefsRepo.updateDebugChannel) {
    final bool confirmed = await showSettingsConfirmationDialog(
      settingsContext,
      title: t.update_debug_channel,
      body: t.update_debug_channel_warning,
    );
    if (!confirmed) return;
  }

  await applyUpdateChannel(settingsContext.appModel, value);
  settingsContext.refresh();
}

/// 写入更新通道（`stable` / `beta` / `debug`）：debug 通道同时打开 beta（与
/// `appUpdateChannelOf` 的 debug > beta > stable 优先级对应）。确认框由调用方负责
/// ——设置页在 [setUpdateChannel] 里问，反馈详情页的「切换到调试通道」自己问。
Future<void> applyUpdateChannel(AppModel appModel, String value) async {
  final bool debug = value == 'debug';
  await appModel.prefsRepo.setUpdateDebugChannel(debug);
  await appModel.prefsRepo.setUpdateBetaChannel(value == 'beta' || debug);
}

Widget buildDesignSystemSelector(SettingsContext settingsContext) {
  // 历史值 cupertino / macos 对应的隐藏渲染器已整删；ThemeNotifier 会在加载、
  // 刷新和写入边界把这些旧值归一化为 auto。
  const List<String> visibleValues = <String>['auto', 'material', 'glass'];
  final String persisted = settingsContext
      .appModel
      .themeNotifier
      .designSystemPreference
      .designSystem;
  // 分段控件要求 selected 必须落在 segments 内；这里保留防御性钳制，持久层的
  // Apple / 未知旧值已由 ThemeNotifier 迁移为 auto。
  final String selected = visibleValues.contains(persisted)
      ? persisted
      : 'auto';
  return AdaptiveSettingsSegmentedRow<String>(
    title: t.design_system_label,
    subtitle: t.design_system_hint,
    icon: Icons.devices_outlined,
    segments: <ButtonSegment<String>>[
      ButtonSegment<String>(
        value: 'auto',
        label: Text(t.design_system_auto),
        tooltip: t.design_system_auto,
      ),
      const ButtonSegment<String>(
        value: 'material',
        label: Text('Material'),
        tooltip: 'Material',
      ),
      ButtonSegment<String>(
        value: 'glass',
        label: Text(t.design_system_glass),
        tooltip: t.design_system_glass,
      ),
    ],
    selected: selected,
    onChanged: (String value) async {
      await settingsContext.appModel.themeNotifier.designSystemPreference
          .setDesignSystem(value);
      settingsContext.refresh();
    },
  );
}

Widget buildProfilePickerRow(SettingsContext settingsContext) {
  final ProfileUiState uiState = settingsContext.ref.watch(
    profileViewModelProvider,
  );
  final ProfileViewModel viewModel = settingsContext.ref.read(
    profileViewModelProvider.notifier,
  );

  if (uiState.isLoading || uiState.profiles.isEmpty) {
    return AdaptiveSettingsRow(
      title: t.profile_label,
      icon: Icons.person_outline,
      trailing: SizedBox(
        width: 20,
        height: 20,
        child: adaptiveIndicator(
          context: settingsContext.context,
          strokeWidth: 2,
        ),
      ),
    );
  }

  final int activeId =
      uiState.profiles.any(
        (ProfileRow profile) => profile.id == uiState.activeProfileId,
      )
      ? uiState.activeProfileId
      : uiState.profiles.first.id;

  return AdaptiveSettingsPickerRow<int>(
    title: t.profile_label,
    icon: Icons.person_outline,
    selected: activeId,
    options: <AdaptiveSettingsPickerOption<int>>[
      for (final ProfileRow profile in uiState.profiles)
        AdaptiveSettingsPickerOption<int>(
          value: profile.id,
          label: profile.name,
        ),
    ],
    onChanged: (int profileId) {
      if (profileId == activeId) return;
      unawaited(
        viewModel
            .switchProfile(profileId)
            .then<void>((_) => settingsContext.refresh()),
      );
    },
  );
}

/// App-UI language picker. With 17 locales it crosses
/// [kSettingsPickerInlineLimit], so [AdaptiveSettingsPickerRow] renders a
/// chevron row that pushes the searchable full-page selector instead of an
/// overlay dropdown that would overflow the screen.
Widget buildLanguageSelector(SettingsContext settingsContext) {
  final AppModel appModel = settingsContext.appModel;
  final String current = appModel.appLocale.toLanguageTag();
  return AdaptiveSettingsPickerRow<String>(
    title: t.options_language,
    icon: Icons.translate_outlined,
    selected: current,
    options: <AdaptiveSettingsPickerOption<String>>[
      for (final MapEntry<String, String> entry
          in FushiLocalisations.localeNames.entries)
        AdaptiveSettingsPickerOption<String>(
          value: entry.key,
          label: entry.value,
        ),
    ],
    onChanged: (String tag) {
      appModel.setAppLocale(tag);
      settingsContext.refresh();
    },
  );
}

Widget buildThemeSelector(SettingsContext settingsContext) {
  final AppModel appModel = settingsContext.appModel;
  // 整行跟着 AppModel（转发 ThemeNotifier 的每次通知）重建：背景图取色是异步取完才
  // 生效的，副标题的来源提示、色卡选中态都要随它即时更新，不能停在构建那一刻。
  return ListenableBuilder(
    listenable: appModel,
    builder: (BuildContext context, Widget? _) {
      final Color systemColor =
          appModel.themeNotifier.systemPrimaryColor ?? const Color(0xFF1F4959);
      final FushiDesignTokens tokens = FushiDesignTokens.of(
        settingsContext.context,
      );
      // BUG-1894: 行尾「编辑」按钮的目标只能是**当前活跃的自定义主题**。解析一次放在
      // 这里，既给按钮的 onTap 用，也给它的 enabled 门用——两者必须读同一个值，否则
      // 又会长出「按钮亮着但没有目标」的状态。
      final String? activeCustomThemeId =
          appModel.themeNotifier.activeCustomThemeEntry?.id;
      // 2026-10 M3E：预设只决定种子色、不决定明暗——所有色卡按**当前**明暗（含
      // 「纯黑深色背景」）预览，与选中后真实生效的配色同源。
      final Brightness brightness = appModel.themeNotifier.isDarkMode
          ? Brightness.dark
          : Brightness.light;
      final bool pureBlack = appModel.themeNotifier.pureBlackDark;
      // 背景图取色 / 图标取色正在覆盖所选主题时，点色卡原本毫无可见反应。副标题说明
      // 配色来自哪里；点任一色卡走用户选主题的唯一入口 [AppModel.pickAppThemeKey]，
      // 先关掉覆盖再切主题。
      final ThemeAccentOverrideSource? overrideSource =
          appModel.themeNotifier.activeAccentOverrideSource;
      Future<void> pickTheme(String key) async {
        await appModel.themeNotifier.pickAppThemeKey(key);
        notifyReaderSettingsChanged(settingsContext);
        settingsContext.refresh();
      }

      return AdaptiveSettingsRow(
        title: t.reader_theme,
        // TODO-928: 提示自定义主题「点击切换 · 长按编辑」的发现性文案。
        subtitle: switch (overrideSource) {
          ThemeAccentOverrideSource.pageBackdrop =>
            t.theme_accent_override_page_backdrop,
          ThemeAccentOverrideSource.appIcon => t.theme_accent_override_app_icon,
          null => t.custom_theme_long_press_hint,
        },
        icon: Icons.color_lens_outlined,
        controlBelow: true,
        trailing: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final double cellWidth = themePresetCellWidth(
              constraints.maxWidth,
              tokens.spacing.gap,
            );
            return Wrap(
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                // 跟随系统取色（Material You 动态色）。
                FushiThemePresetCard(
                  cellWidth: cellWidth,
                  key: const ValueKey<String>('theme-preset-system-theme'),
                  seed: systemColor,
                  scheme: buildFushiColorScheme(
                    seedColor: systemColor,
                    brightness: brightness,
                    pureBlack: pureBlack,
                  ),
                  label: ThemeNotifier.themeLabel('system-theme'),
                  overlay: FushiIcons.ai,
                  selected:
                      appModel.themeNotifier.appThemeKey == 'system-theme',
                  onTap: () => pickTheme('system-theme'),
                ),
                // M3 经典种子预设（基线紫 + Google 经典色板 + 中性灰）。
                ...ThemeNotifier.themePresets.entries.map((
                  MapEntry<String, ThemePreset> entry,
                ) {
                  return FushiThemePresetCard(
                    cellWidth: cellWidth,
                    key: ValueKey<String>('theme-preset-${entry.key}'),
                    seed: entry.value.seed,
                    scheme: ThemeNotifier.buildPresetColorScheme(
                      entry.value,
                      brightness,
                      pureBlack: pureBlack,
                    ),
                    label: ThemeNotifier.themeLabel(entry.key),
                    selected: appModel.themeNotifier.appThemeKey == entry.key,
                    onTap: () => pickTheme(entry.key),
                  );
                }),
                // TODO-930 M1: 每个自定义主题一张卡。单击=切换到该主题
                // （写 app_theme_key=custom-theme:<id>），长按=进编辑页编辑该主题。
                // 预览读各 entry 的种子+角色色 + 当前真实全局明暗（自定义主题跟随
                // 全局明暗，custom_theme_dark 已停写、不是真值）。
                ...appModel.themeNotifier.customThemes.asMap().entries.map((
                  MapEntry<int, CustomThemeEntry> indexed,
                ) {
                  final CustomThemeEntry e = indexed.value;
                  final String key = 'custom-theme:${e.id}';
                  final Color seed = e.followSystemAccent
                      ? (appModel.themeNotifier.systemPrimaryColor ??
                            Color(e.primaryColor ?? e.seed))
                      : Color(e.primaryColor ?? e.seed);
                  return FushiThemePresetCard(
                    cellWidth: cellWidth,
                    key: ValueKey<String>('theme-preset-$key'),
                    seed: seed,
                    scheme: appModel.buildCustomThemeColorScheme(e, brightness),
                    label: e.name.trim().isNotEmpty
                        ? e.name.trim()
                        : t.custom_theme_default_name(n: indexed.key + 1),
                    // 选中 = 当前 app_theme_key 指向这个 entry（精确 custom-theme:<id>，
                    // 或裸 custom-theme 解析到的当前活跃 entry）。
                    selected:
                        appModel.themeNotifier.appThemeKey == key ||
                        (appModel.themeNotifier.appThemeKey == 'custom-theme' &&
                            appModel.themeNotifier.activeCustomThemeEntry?.id ==
                                e.id),
                    onTap: () => pickTheme(key),
                    onLongPress: () async {
                      await pushSettingsPage(
                        settingsContext,
                        (_) => CustomThemePage(themeId: e.id),
                      );
                      notifyReaderSettingsChanged(settingsContext);
                    },
                  );
                }),
                // TODO-930 M1: 末尾「+新建」卡。打开一个空草稿编辑页（种子取品牌默认色，
                // 沿用 928），用户点「应用」才写进列表。焦点/手柄用户单击（Enter / A）
                // 即可新建，无需长按。
                // BUG-1841：进编辑页前不得 upsert——否则只是点开看看也会多出一个主题。
                FushiThemePresetCard(
                  cellWidth: cellWidth,
                  key: const ValueKey<String>('theme-preset-new-custom'),
                  seed: const Color(kCustomThemeDefaultSeed),
                  scheme: buildFushiColorScheme(
                    seedColor: const Color(kCustomThemeDefaultSeed),
                    brightness: brightness,
                    pureBlack: pureBlack,
                  ),
                  label: t.custom_theme,
                  overlay: Icons.add,
                  selected: false,
                  onTap: () async {
                    await pushSettingsPage(
                      settingsContext,
                      (_) => const CustomThemePage(),
                    );
                    notifyReaderSettingsChanged(settingsContext);
                  },
                ),
                // TODO-930 M1: 焦点/手柄没有长按，故保留一个焦点可达的「编辑」按钮，编辑
                // 当前活跃的自定义主题（先切到某个自定义 swatch，再用此按钮编辑它）。
                // BUG-1894: 当前不在自定义主题上时**没有可编辑的对象**，按钮禁用。它以前
                // 回落到打开空草稿编辑页，与左邻「+」卡片逐字节等价——同一行里两个按钮做
                // 同一件事，其中挂着「编辑」图标的那个却在新建，和 tooltip 自相矛盾。修法
                // 是承认这个空状态而不是给它编个目标：enabled=false 会同时置灰图标、把
                // InkWell.onTap 置 null、并让 FushiFocusTarget(enabled: false) 把按钮摘出
                // 焦点/手柄遍历，于是新建入口唯一收敛在「+」卡片上。
                // Material 祖先：玻璃渲染器下没有 Material，FushiIconButton 的
                // InkWell 需要 Material 祖先；各 swatch 自带 Material，独立按钮要自己补。
                Material(
                  type: MaterialType.transparency,
                  child: FushiIconButton(
                    icon: Icons.edit_outlined,
                    tooltip: t.edit_custom_theme,
                    enabled: activeCustomThemeId != null,
                    constraints: BoxConstraints.tightFor(
                      width: _swatchSize,
                      height: _swatchSize,
                    ),
                    onTap: () async {
                      await pushSettingsPage(
                        settingsContext,
                        (_) => CustomThemePage(themeId: activeCustomThemeId),
                      );
                      notifyReaderSettingsChanged(settingsContext);
                    },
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

Widget buildBrightnessSelector(SettingsContext settingsContext) {
  return AdaptiveSettingsSegmentedRow<String>(
    title: t.dark_mode,
    icon: Icons.contrast_outlined,
    segments: <ButtonSegment<String>>[
      ButtonSegment<String>(
        value: 'light',
        icon: const FushiIcon(Icons.light_mode_outlined, size: 16),
        tooltip: t.dark_mode_light,
      ),
      ButtonSegment<String>(
        value: 'system',
        icon: const FushiIcon(Icons.brightness_auto_outlined, size: 16),
        tooltip: t.dark_mode_system,
      ),
      ButtonSegment<String>(
        value: 'dark',
        icon: const FushiIcon(Icons.dark_mode_outlined, size: 16),
        tooltip: t.dark_mode_dark,
      ),
    ],
    selected: settingsContext.appModel.themeNotifier.brightnessMode,
    onChanged: (String value) async {
      await settingsContext.appModel.themeNotifier.setBrightnessMode(value);
      notifyReaderSettingsChanged(settingsContext);
    },
  );
}

/// 「跟随主题」在 [dark] 明暗下的阅读器纸色（与阅读器同一条解析链）：给纸色行
/// 的跟随色卡预览用，所见即所得。
ReaderThemeColors readerFollowPaperPreview(
  AppModel appModel, {
  required bool dark,
}) {
  return resolveReaderThemeColors(
    themeKey: appModel.themeNotifier.storedAppThemeKey,
    presetMap: kReaderPaperPresets,
    scheme: appModel.themeNotifier.buildColorScheme(
      dark ? Brightness.dark : Brightness.light,
    ),
    customOverrides: (
      bg: appModel.themeNotifier.activeCustomThemeBackgroundColor,
      fg: appModel.themeNotifier.activeCustomThemeFontColor,
      selection: appModel.themeNotifier.activeCustomThemeSelectionColor,
      selectionText: appModel.themeNotifier.activeCustomThemeSelectionTextColor,
      link: appModel.themeNotifier.activeCustomThemeLinkColor,
    ),
  );
}

/// 纸色 id 的显示名（复用旧阅读主题文案）。
String readerPaperLabel(String key) => switch (key) {
  'ecru-theme' => t.reader_theme_ecru,
  'water-theme' => t.reader_theme_water,
  'eyecare-theme' => t.reader_theme_eyecare,
  'gray-theme' => t.reader_theme_gray,
  'dark-theme' => t.reader_theme_dark,
  'black-theme' => t.reader_theme_black,
  _ => key,
};

/// `config set` 的「跟随主题」写法。
const String readerPaperFollowToken = 'follow';

/// 阅读器纸色行（拍板台 vJSj4RsKFt）：[dark] 这一明暗下的阅读背景——「跟随主题」
/// （默认，按 app 主题配色派生）或直接选一种手调纸色（浅色：羊皮纸 / 水蓝 / 护眼；
/// 深色：灰 / 深色 / 纯黑），与 app 主题种子色无关。每张色卡用该纸的底色铺底、
/// 正文字色写「Aa」，选中态与按压缩放走设计系统色卡。
Widget buildReaderPaperSelector(
  SettingsContext settingsContext, {
  required bool dark,
}) {
  final AppModel appModel = settingsContext.appModel;
  return ListenableBuilder(
    listenable: appModel,
    builder: (BuildContext context, Widget? _) {
      final FushiDesignTokens tokens = FushiDesignTokens.of(context);
      final String? current = appModel.themeNotifier.readerPaperFor(dark: dark);
      final bool eink = appModel.themeNotifier.einkMode;
      final String side = dark ? 'dark' : 'light';
      Future<void> pick(String? key) async {
        await appModel.themeNotifier.setReaderPaper(dark: dark, key: key);
        notifyReaderSettingsChanged(settingsContext);
      }

      Widget paperCard({
        required String id,
        required ReaderThemeColors colors,
        required String label,
        required bool selected,
        required VoidCallback onTap,
      }) {
        return FushiPressScale(
          child: FushiColorSwatch(
            key: ValueKey<String>('reader-paper-$side-$id'),
            color: colors.bg,
            width: 64,
            height: 44,
            selected: selected,
            label: label,
            onTap: onTap,
            overlay: Text(
              'Aa',
              style: tokens.type.metadata.copyWith(color: colors.fg),
            ),
          ),
        );
      }

      return AdaptiveSettingsRow(
        title: dark ? t.reader_paper_dark : t.reader_paper_light,
        subtitle: eink
            ? t.reader_paper_eink_hint
            : (dark ? t.reader_paper_dark_hint : t.reader_paper_light_hint),
        icon: dark ? FushiIcons.darkMode : FushiIcons.lightMode,
        controlBelow: true,
        trailing: Wrap(
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            paperCard(
              id: readerPaperFollowToken,
              colors: readerFollowPaperPreview(appModel, dark: dark),
              label: t.reader_paper_follow,
              selected: current == null,
              onTap: () => pick(null),
            ),
            for (final String key in ThemeNotifier.readerPaperKeysFor(
              dark: dark,
            ))
              paperCard(
                id: key,
                colors: kReaderPaperPresets[key]!,
                label: readerPaperLabel(key),
                selected: current == key,
                onTap: () => pick(key),
              ),
          ],
        ),
      );
    },
  );
}

/// [buildReaderPaperSelector] 的控制通道读写（`fushi_cli config set
/// appearance.reader_paper_light ecru-theme` / `follow`）。
SettingsCliValue readerPaperCliValue({required bool dark}) {
  return SettingsCliValue(
    read: (SettingsContext c) =>
        c.appModel.themeNotifier.readerPaperFor(dark: dark) ??
        readerPaperFollowToken,
    write: (SettingsContext c, String raw) async {
      final String value = raw.trim();
      await c.appModel.themeNotifier.setReaderPaper(
        dark: dark,
        key: value == readerPaperFollowToken ? null : value,
      );
      notifyReaderSettingsChanged(c);
    },
    help:
        'follow | ${ThemeNotifier.readerPaperKeysFor(dark: dark).join(' | ')}',
    options: (SettingsContext _) => <String>[
      readerPaperFollowToken,
      ...ThemeNotifier.readerPaperKeysFor(dark: dark),
    ],
  );
}

// TODO-374 的「界面大小」自定义滑条行（buildAppUiScaleSelector /
// _AppUiScaleSliderRow）已删除：拖动解耦语义由通用的
// SettingsSliderItem(commitOnRelease: true) 承担（settings_schema_appearance
// 的 'appearance.app_ui_scale'），消掉 commit-on-release 双实现，并顺带获得
// 常驻标题读数与搜索索引。

// HBK-AUDIT-129: removed dead `customFontsTitle`. It computed a count-aware
// title ('${t.custom_fonts} (N)') but had zero callers — the custom-fonts row
// uses `customFontsTitlePlaceholder` (settings_schema.dart). Keeping both a
// static placeholder and an unused dynamic title is a maintenance trap, so the
// disconnected dynamic helper is deleted.
