import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';

/// 各类别「随它走的表」与 [backupCategoryRulesSince] 的对齐守卫。
///
/// 备份清单的行数（[BackupMeta.progressCount] 等）是导出方按它那一版的 [backupTableRules]
/// 数的。某类别的表集合一变，旧包清单里那一项就不再是本版口径：导入若照信，就会把换了类别
/// 的表数漏、不出开关、覆盖导入时整表剥掉（v182 包不勾「进度」时随「书」走的
/// `manga_chapter_states` 就是这么丢的）。[BackupMeta.currentRuleRowCount] 靠
/// [backupCategoryRulesSince] 认出这种旧口径、改为窥探（包内库先迁到当前 schema）现数。
///
/// 门控只对 [BackupMeta.rowCountedCategories] 生效；其余类别（「书」「设置」）也钉在这里，
/// 是为了让表集合的每次变动都留下登记，读代码时不要以为它们的开关受版本门控。
///
/// 这里钉住每个类别的表集合和它登记的版本：改了某类别的表集合，这个用例红；修法是把
/// [backupCategoryRulesSince] 里该类别登记成改动所在的 schema 版本（[kFushiDbSchemaVersion]），
/// 再同步更新下面的 `since` 与表清单。只改表清单、不动 `since` 等于让旧包按错口径导入。
typedef _Pinned = ({int? since, List<String> tables});

const Map<BackupCategory, _Pinned> _pinned = <BackupCategory, _Pinned>{
  BackupCategory.books: (
    since: 183,
    tables: <String>[
      'adaptation_progress_anchors',
      'book_custom_css',
      'book_tombstones',
      'collection_book_aliases',
      'collection_member_tombstones',
      'favorite_sentences',
      'manga_reader_overrides',
      'media_links',
      'media_tracking_ignored',
      'media_tracking_mappings',
      'media_tracking_outbox',
      'media_tracking_remote_episodes',
      'media_tracking_suggestions',
      'revealed_images',
      'series',
    ],
  ),
  BackupCategory.games: (
    since: null,
    tables: <String>['media_links', 'person_identity_bridges'],
  ),
  BackupCategory.music: (
    since: null,
    tables: <String>[
      'music_lyrics',
      'music_play_events',
      'music_playlist_entries',
      'music_playlists',
      'music_remote_tracks',
      'music_resume_points',
      'music_videos',
      'person_identity_bridges',
    ],
  ),
  BackupCategory.profiles: (
    since: null,
    tables: <String>[
      'book_profiles',
      'language_profiles',
      'media_type_profiles',
      'profile_settings',
    ],
  ),
  BackupCategory.progress: (
    since: 183,
    tables: <String>[
      'audiobook_progress',
      'bookmarks',
      'manga_chapter_states',
      'media_open_history',
      'reader_positions',
      'tts_resume_points',
      'video_progress',
      'web_browser_bookmarks',
      'web_browser_history',
    ],
  ),
  BackupCategory.settings: (
    since: 183,
    tables: <String>[
      'anki_mappings',
      'audiobook_playback_settings',
      'galgame_capture_memories',
      'galgame_lookup_surfaces',
      'video_collection_playback_settings',
      'video_playback_settings',
    ],
  ),
  BackupCategory.statistics: (
    since: 183,
    tables: <String>[
      'activity_events',
      'favorite_words',
      'galgame_sessions',
      'lookup_mining_counters',
      'media_play_coverage',
      'mined_sentences',
      'mining_statistics',
      'reading_hourly_logs',
      'reading_statistics',
      'statistics_tombstones',
      'study_segment_tombstones',
      'study_segments',
      'video_hourly_logs',
      'video_watch_statistics',
    ],
  ),
  BackupCategory.videos: (
    since: 193,
    tables: <String>[
      'adaptation_progress_anchors',
      'anidb_file_identities',
      'collection_member_tombstones',
      'media_links',
      'media_tracking_ignored',
      'media_tracking_mappings',
      'media_tracking_outbox',
      'media_tracking_remote_episodes',
      'media_tracking_suggestions',
      'person_identity_bridges',
      'series',
      'video_collection_section_overrides',
      'video_directory_seasons',
      'video_episode_binding_overrides',
      'video_metadata_characters',
      'video_metadata_credits',
      'video_metadata_episodes',
      'video_metadata_extras',
      'video_metadata_images',
      'video_metadata_people',
      'video_metadata_provider_identities',
      'video_metadata_raw_snapshots',
      'video_metadata_seasons',
      'video_metadata_terms',
      'video_metadata_work_terms',
      'video_metadata_works',
      'video_scrape_meta',
      'video_sidecar_artifacts',
      'video_source_scrape_runs',
      'video_source_scrape_settings',
      'video_subtitle_glossaries',
      'video_subtitle_text_overrides',
    ],
  ),
};

void main() {
  test('各类别的 follows 表集合与钉住的版本一致', () {
    final Map<BackupCategory, List<String>> actual =
        <BackupCategory, List<String>>{};
    for (final MapEntry<String, BackupTableRule> e
        in backupTableRules.entries) {
      if (e.value.fate != BackupTableFate.followsCategories) continue;
      for (final BackupCategory c in e.value.categories) {
        (actual[c] ??= <String>[]).add(e.key);
      }
    }
    for (final List<String> tables in actual.values) {
      tables.sort();
    }
    expect(
      actual.keys.toSet(),
      _pinned.keys.toSet(),
      reason: '有表 follows 的类别集合变了：新类别要在这里钉住，并按需登记 backupCategoryRulesSince',
    );
    for (final BackupCategory c in _pinned.keys) {
      expect(
        actual[c],
        _pinned[c]!.tables,
        reason:
            '类别 ${c.name} 的表集合变了：把 backupCategoryRulesSince[${c.name}] 登记成改动'
            '所在的 schema 版本（当前 $kFushiDbSchemaVersion），再更新这里的 since 与表清单',
      );
      expect(
        backupCategoryRulesSince[c],
        _pinned[c]!.since,
        reason: '类别 ${c.name} 登记的版本与钉住的不一致',
      );
    }
  });

  test('登记的版本不超过当前 schema，且只登记有 follows 表的类别', () {
    for (final MapEntry<BackupCategory, int> e
        in backupCategoryRulesSince.entries) {
      expect(
        e.value,
        lessThanOrEqualTo(kFushiDbSchemaVersion),
        reason: e.key.name,
      );
      expect(_pinned.containsKey(e.key), isTrue, reason: e.key.name);
    }
  });
}
