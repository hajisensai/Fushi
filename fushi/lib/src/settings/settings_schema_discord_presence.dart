/// 「通用 › Discord 动态」：在 Discord 资料上显示正在 Fushi 里读 / 看 / 听什么
/// （设计 `docs/specs/2026-11-28-discord-presence.md`）。只在桌面端、且本构建配置了
/// Discord 应用 ID 时出现。私密 / 上锁 / NSFW 作品一律不发是硬规则，这里只放一行说明，
/// 不给开关。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/presence/discord_presence_controller.dart'
    show discordPresenceConfigured;
import 'package:fushi/src/presence/discord_presence_payload.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 本机能用 Discord 动态（桌面 × 配置了应用 ID）。
bool get discordPresenceSettingsVisible =>
    isDesktopPlatform && discordPresenceConfigured;

bool _visible(SettingsContext _) => discordPresenceSettingsVisible;

bool _enabled(SettingsContext c) => c.prefs.discordPresenceEnabled;

/// 同一分区内保留「分享这些活动」的搜索落点。
List<SettingsSection> buildDiscordPresenceSections() => <SettingsSection>[
  SettingsSection(
    id: 'general.section.discord_presence',
    presentation: SettingsSectionPresentation.alwaysExpanded,
    title: t.discord_presence_section,
    footer: t.discord_presence_footer,
    visible: _visible,
    items: <SettingsItem>[
      SettingsSwitchItem(
        id: 'general.discord_presence_enabled',
        title: t.discord_presence_enabled,
        subtitle: t.discord_presence_enabled_hint,
        icon: FushiIcons.share,
        value: _enabled,
        onChanged: (SettingsContext c, bool value) async {
          await c.prefs.setDiscordPresenceEnabled(value);
          c.refresh();
        },
        defaultValue: false,
      ),
      SettingsSegmentedItem<DiscordPresenceDetail>(
        id: 'general.discord_presence_detail',
        title: t.discord_presence_detail,
        subtitle: t.discord_presence_detail_hint,
        icon: FushiIcons.title,
        visibleParentId: 'general.discord_presence_enabled',
        visible: _enabled,
        options: <SettingsSegmentOption<DiscordPresenceDetail>>[
          SettingsSegmentOption<DiscordPresenceDetail>(
            value: DiscordPresenceDetail.full,
            label: t.discord_presence_detail_full,
          ),
          SettingsSegmentOption<DiscordPresenceDetail>(
            value: DiscordPresenceDetail.title,
            label: t.discord_presence_detail_title,
          ),
          SettingsSegmentOption<DiscordPresenceDetail>(
            value: DiscordPresenceDetail.kind,
            label: t.discord_presence_detail_kind,
          ),
        ],
        selected: (SettingsContext c) =>
            DiscordPresenceDetail.parse(c.prefs.discordPresenceDetail),
        onChanged: (SettingsContext c, DiscordPresenceDetail value) async {
          await c.prefs.setDiscordPresenceDetail(value.name);
          c.refresh();
        },
        defaultValue: DiscordPresenceDetail.full,
      ),
      SettingsSegmentedItem<DiscordPresenceName>(
        id: 'general.discord_presence_name',
        title: t.discord_presence_name,
        subtitle: t.discord_presence_name_hint,
        icon: FushiIcons.person,
        visibleParentId: 'general.discord_presence_enabled',
        visible: _enabled,
        options: <SettingsSegmentOption<DiscordPresenceName>>[
          SettingsSegmentOption<DiscordPresenceName>(
            value: DiscordPresenceName.fushi,
            label: t.discord_presence_name_fushi,
          ),
          SettingsSegmentOption<DiscordPresenceName>(
            value: DiscordPresenceName.title,
            label: t.discord_presence_name_title,
          ),
          SettingsSegmentOption<DiscordPresenceName>(
            value: DiscordPresenceName.none,
            label: t.discord_presence_name_none,
          ),
        ],
        selected: (SettingsContext c) =>
            DiscordPresenceName.parse(c.prefs.discordPresenceName),
        onChanged: (SettingsContext c, DiscordPresenceName value) async {
          await c.prefs.setDiscordPresenceName(value.name);
          c.refresh();
        },
        defaultValue: DiscordPresenceName.fushi,
      ),
      SettingsSwitchItem(
        id: 'general.discord_presence_cover',
        title: t.discord_presence_cover,
        subtitle: t.discord_presence_cover_hint,
        icon: FushiIcons.image,
        visibleParentId: 'general.discord_presence_enabled',
        visible: _enabled,
        value: (SettingsContext c) => c.prefs.discordPresenceCover,
        onChanged: (SettingsContext c, bool value) async {
          await c.prefs.setDiscordPresenceCover(value);
          c.refresh();
        },
        defaultValue: true,
      ),
      SettingsSwitchItem(
        id: 'general.discord_presence_elapsed',
        title: t.discord_presence_elapsed,
        subtitle: t.discord_presence_elapsed_hint,
        icon: FushiIcons.timer,
        visibleParentId: 'general.discord_presence_enabled',
        visible: _enabled,
        value: (SettingsContext c) => c.prefs.discordPresenceElapsed,
        onChanged: (SettingsContext c, bool value) async {
          await c.prefs.setDiscordPresenceElapsed(value);
          c.refresh();
        },
        defaultValue: true,
      ),
      SettingsSwitchItem(
        id: 'general.discord_presence_buttons',
        title: t.discord_presence_buttons,
        subtitle: t.discord_presence_buttons_hint,
        icon: FushiIcons.link,
        visibleParentId: 'general.discord_presence_enabled',
        visible: _enabled,
        value: (SettingsContext c) => c.prefs.discordPresenceButtons,
        onChanged: (SettingsContext c, bool value) async {
          await c.prefs.setDiscordPresenceButtons(value);
          c.refresh();
        },
        defaultValue: true,
      ),
      SettingsStatusItem(
        id: 'general.section.discord_presence_kinds',
        title: t.discord_presence_kinds_section,
        visible: _enabled,
      ),
      for (final PresenceKind kind in PresenceKind.values) _kindItem(kind),
    ],
  ),
];

SettingsSwitchItem _kindItem(PresenceKind kind) => SettingsSwitchItem(
  id: 'general.discord_presence_kind_${kind.name}',
  title: discordPresenceKindLabel(kind),
  icon: switch (kind) {
    PresenceKind.book => FushiIcons.books,
    PresenceKind.manga => FushiIcons.manga,
    PresenceKind.video => FushiIcons.video,
    PresenceKind.music => FushiIcons.music,
    PresenceKind.audiobook => FushiIcons.audiobook,
    PresenceKind.game => FushiIcons.games,
    PresenceKind.review => FushiIcons.ankiCard,
  },
  visibleParentId: 'general.discord_presence_enabled',
  visible: _enabled,
  value: (SettingsContext c) =>
      !c.prefs.discordPresenceKindsOff.contains(kind.name),
  onChanged: (SettingsContext c, bool value) async {
    final Set<String> off = c.prefs.discordPresenceKindsOff.toSet();
    value ? off.remove(kind.name) : off.add(kind.name);
    final List<String> ordered = <String>[
      for (final PresenceKind k in PresenceKind.values)
        if (off.contains(k.name)) k.name,
    ];
    await c.prefs.setDiscordPresenceKindsOff(ordered);
    c.refresh();
  },
  defaultValue: true,
);

/// 设置里每一类活动的名字。
String discordPresenceKindLabel(PresenceKind kind) => switch (kind) {
  PresenceKind.book => t.discord_presence_kind_book,
  PresenceKind.manga => t.discord_presence_kind_manga,
  PresenceKind.video => t.discord_presence_kind_video,
  PresenceKind.music => t.discord_presence_kind_music,
  PresenceKind.audiobook => t.discord_presence_kind_audiobook,
  PresenceKind.game => t.discord_presence_kind_game,
  PresenceKind.review => t.discord_presence_kind_review,
};

/// 发给 Discord 的文案（跟随 app 界面语言）。
DiscordPresenceStrings discordPresenceStrings() => DiscordPresenceStrings(
  neutralName: (PresenceKind kind) => switch (kind) {
    PresenceKind.book => t.discord_presence_neutral_book,
    PresenceKind.manga => t.discord_presence_neutral_manga,
    PresenceKind.video => t.discord_presence_neutral_video,
    PresenceKind.music => t.discord_presence_neutral_music,
    PresenceKind.audiobook => t.discord_presence_neutral_audiobook,
    PresenceKind.game => t.discord_presence_neutral_game,
    PresenceKind.review => t.discord_presence_neutral_review,
  },
  activityLine: (PresenceKind kind) => switch (kind) {
    PresenceKind.book => t.discord_presence_activity_book,
    PresenceKind.manga => t.discord_presence_activity_manga,
    PresenceKind.video => t.discord_presence_activity_video,
    PresenceKind.music => t.discord_presence_activity_music,
    PresenceKind.audiobook => t.discord_presence_activity_audiobook,
    PresenceKind.game => t.discord_presence_activity_game,
    PresenceKind.review => t.discord_presence_activity_review,
  },
  chapter: (String chapter) => t.discord_presence_progress_chapter(n: chapter),
  chapterOf: (int chapter, int count) =>
      t.discord_presence_progress_chapter_of(n: chapter, total: count),
  volume: (String volume) => t.discord_presence_progress_volume(n: volume),
  page: (int page) => t.discord_presence_progress_page(n: page),
  pageOf: (int page, int count) =>
      t.discord_presence_progress_page_of(n: page, total: count),
  seasonEpisode: (int season, int episode) =>
      t.discord_presence_progress_season_episode(s: season, e: episode),
  episode: (int episode) => t.discord_presence_progress_episode(e: episode),
  byArtist: (String artist) => t.discord_presence_progress_by(artist: artist),
  cardsLeft: (int count) => t.discord_presence_progress_cards_left(n: count),
  appName: 'Fushi',
  buttonProfile: t.discord_presence_button_profile,
  buttonGetApp: t.discord_presence_button_get_app,
  buttonWork: t.discord_presence_button_work,
);

/// 「检测到 Discord，可以开启」一次性提示的文案（提示本体在 `discord_presence_wiring.dart`）。
String get discordPresenceOfferText => t.discord_presence_offer;
String get discordPresenceOfferTurnOn => t.discord_presence_offer_turn_on;
