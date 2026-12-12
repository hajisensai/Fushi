import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';

import '../../helpers/source_guard.dart';

void main() {
  // TODO-274 phase 0: data model foundation for full 9-slot drag customization.
  // These tests pin the new VideoControlLayout model and, critically, the lossless
  // v1->v2 migration that upgrades existing users config without data loss.
  group('VideoControlSlot enum', () {
    test('has exactly the 9 documented slots', () {
      expect(VideoControlSlot.values, hasLength(9));
      expect(VideoControlSlot.values, <VideoControlSlot>[
        VideoControlSlot.bottomLeft,
        VideoControlSlot.bottomCenter,
        VideoControlSlot.bottomRight,
        VideoControlSlot.screenLeft,
        VideoControlSlot.screenRight,
        VideoControlSlot.topLeft,
        VideoControlSlot.topCenter,
        VideoControlSlot.topRight,
        VideoControlSlot.hidden,
      ]);
    });

    test('only hidden is off-player; storage round-trips', () {
      for (final VideoControlSlot slot in VideoControlSlot.values) {
        expect(slot.isOnPlayer, slot != VideoControlSlot.hidden);
        expect(VideoControlSlot.fromStorage(slot.storageValue), slot);
      }
      expect(VideoControlSlot.fromStorage('nope'), isNull);
    });
  });

  group('VideoControlItem button library', () {
    test('catalogs both transport keys and learning keys', () {
      for (final VideoControlButton legacy in VideoControlButton.values) {
        final VideoControlItem? item = VideoControlItem.fromLegacy(legacy);
        expect(
          item,
          isNotNull,
          reason: 'missing item for legacy ${legacy.name}',
        );
        expect(item!.legacyButton, legacy);
      }
      for (final VideoControlItem t in <VideoControlItem>[
        VideoControlItem.playPause,
        VideoControlItem.seekBackward,
        VideoControlItem.seekForward,
        VideoControlItem.previousCue,
        VideoControlItem.nextCue,
        VideoControlItem.volume,
        VideoControlItem.fullscreen,
        VideoControlItem.screenshot,
        VideoControlItem.clipExport,
        VideoControlItem.subtitleTrack,
        VideoControlItem.audioTrack,
        VideoControlItem.episodeList,
        VideoControlItem.title,
        VideoControlItem.positionIndicator,
      ]) {
        expect(VideoControlItem.values, contains(t));
        expect(
          t.legacyButton,
          isNull,
          reason: 'transport keys have no legacy peer',
        );
      }
    });

    test('special-render and pinned flags are set on the right items', () {
      const Set<VideoControlItem> special = <VideoControlItem>{
        VideoControlItem.playPause,
        VideoControlItem.volume,
        VideoControlItem.title,
        VideoControlItem.positionIndicator,
      };
      const Set<VideoControlItem> pinned = <VideoControlItem>{
        VideoControlItem.playPause,
      };
      for (final VideoControlItem item in VideoControlItem.values) {
        expect(
          item.isSpecialRender,
          special.contains(item),
          reason: 'isSpecialRender mismatch for ${item.name}',
        );
        expect(
          item.pinnedRequired,
          pinned.contains(item),
          reason: 'pinnedRequired mismatch for ${item.name}',
        );
        expect(VideoControlItem.fromStorage(item.storageValue), item);
      }
      expect(VideoControlItem.fromStorage('nope'), isNull);
    });
  });

  group('TODO-492 volume placement constraints', () {
    test(
      'volume is editor-visible but only allowed on bottom left or right',
      () {
        expect(VideoControlItem.volume.isChipRenderable, isTrue);
        expect(
          VideoControlItem.customizableItems,
          contains(VideoControlItem.volume),
        );

        final VideoControlLayout base = VideoControlLayout.currentChrome;
        expect(
          base.slotOf(VideoControlItem.volume),
          VideoControlSlot.bottomRight,
        );

        final VideoControlLayout onLeft = base.moveItem(
          VideoControlItem.volume,
          VideoControlSlot.bottomLeft,
        );
        expect(
          onLeft.slotOf(VideoControlItem.volume),
          VideoControlSlot.bottomLeft,
        );

        for (final VideoControlSlot forbidden in <VideoControlSlot>[
          VideoControlSlot.topLeft,
          VideoControlSlot.topRight,
          VideoControlSlot.screenLeft,
          VideoControlSlot.screenRight,
          VideoControlSlot.hidden,
        ]) {
          expect(
            onLeft.moveItem(VideoControlItem.volume, forbidden),
            onLeft,
            reason: 'volume must reject ${forbidden.name} instead of moving',
          );
        }
      },
    );

    test(
      'decode drops invalid volume slots and restores one bottom fallback',
      () {
        final String invalidOnly = jsonEncode(<String, Object>{
          'version': 2,
          'slots': <String, List<String>>{
            'topRight': <String>['volume'],
            'screenRight': <String>['volume'],
            'hidden': <String>['volume'],
          },
        });
        final VideoControlLayout recovered = VideoControlLayout.decode(
          invalidOnly,
        );
        expect(recovered.slotsOf(VideoControlItem.volume), <VideoControlSlot>[
          VideoControlSlot.bottomRight,
        ]);
      },
    );

    test(
      'decode preserves volume on both bottom slots but dedupes one slot',
      () {
        final String duplicated = jsonEncode(<String, Object>{
          'version': 2,
          'slots': <String, List<String>>{
            'bottomLeft': <String>['volume', 'volume'],
            'bottomRight': <String>['volume'],
            'topLeft': <String>['volume'],
          },
        });
        final VideoControlLayout decoded = VideoControlLayout.decode(
          duplicated,
        );
        expect(decoded.slotsOf(VideoControlItem.volume), <VideoControlSlot>[
          VideoControlSlot.bottomLeft,
          VideoControlSlot.bottomRight,
        ]);
        expect(
          decoded
              .itemsIn(VideoControlSlot.bottomLeft)
              .where((VideoControlItem i) => i == VideoControlItem.volume),
          hasLength(1),
        );
      },
    );
  });

  group('VideoControlLayout per-slot ordered model', () {
    test('defaults: favorite buttons land in bottomRight (user decision)', () {
      final VideoControlLayout d = VideoControlLayout.defaults;
      expect(
        d.slotOf(VideoControlItem.favoriteSentence),
        VideoControlSlot.bottomRight,
      );
      expect(
        d.slotOf(VideoControlItem.playPause),
        VideoControlSlot.bottomCenter,
      );
      expect(d.slotOf(VideoControlItem.title), VideoControlSlot.topCenter);
      expect(
        d.slotOf(VideoControlItem.subtitleList),
        VideoControlSlot.screenRight,
      );
      expect(
        d.slotOf(VideoControlItem.clipExport),
        VideoControlSlot.bottomRight,
      );
      final List<VideoControlItem> bottomRight = d.itemsIn(
        VideoControlSlot.bottomRight,
      );
      expect(
        bottomRight.indexOf(VideoControlItem.clipExport),
        bottomRight.indexOf(VideoControlItem.screenshot) + 1,
        reason: '片段导出默认应紧挨截图按钮，保持源片段导出语义',
      );
    });

    test('every button is placed in exactly one slot (no loss, no dup)', () {
      final VideoControlLayout d = VideoControlLayout.defaults;
      final List<VideoControlItem> seen = <VideoControlItem>[];
      for (final VideoControlSlot slot in VideoControlSlot.values) {
        seen.addAll(d.itemsIn(slot));
      }
      // 弹幕开关默认不在播放器上（落 removed），也算「有着落」。
      seen.addAll(d.removedItems);
      expect(seen.toSet(), VideoControlItem.values.toSet());
      expect(seen, hasLength(VideoControlItem.values.length));
    });

    test(
      'current chrome keeps screenshot in the top bar; clip export folds into ⋯',
      () {
        final List<VideoControlItem> topRight = VideoControlLayout.currentChrome
            .itemsIn(VideoControlSlot.topRight);
        expect(topRight, contains(VideoControlItem.screenshot));
        // 2026-10-06 遮挡最小化：片段导出默认移出播放器、常驻右上「⋯」。
        expect(topRight, isNot(contains(VideoControlItem.clipExport)));
        expect(
          VideoControlLayout.currentChrome.removedItems,
          contains(VideoControlItem.clipExport),
        );
      },
    );

    test('moveItem reorders within a slot and across slots', () {
      VideoControlLayout layout = VideoControlLayout.defaults;
      layout = layout.moveItem(
        VideoControlItem.speed,
        VideoControlSlot.bottomLeft,
        index: 0,
      );
      expect(
        layout.slotOf(VideoControlItem.speed),
        VideoControlSlot.bottomLeft,
      );
      expect(
        layout.itemsIn(VideoControlSlot.bottomLeft).first,
        VideoControlItem.speed,
      );
      expect(
        layout.itemsIn(VideoControlSlot.bottomRight),
        isNot(contains(VideoControlItem.speed)),
      );
    });

    test(
      'moveItem to hidden removes a non-required button from the player',
      () {
        final VideoControlLayout layout = VideoControlLayout.defaults.moveItem(
          VideoControlItem.speed,
          VideoControlSlot.hidden,
        );
        expect(layout.isOnPlayer(VideoControlItem.speed), isFalse);
        expect(layout.removedItems, contains(VideoControlItem.speed));
        expect(
          layout.itemsIn(VideoControlSlot.hidden),
          isNot(contains(VideoControlItem.speed)),
        );
      },
    );
  });

  group('required-button guard (playPause cannot be removed)', () {
    test('moveItem refuses to hide playPause but allows settings removal', () {
      final VideoControlLayout base = VideoControlLayout.defaults;
      final VideoControlLayout afterSettings = base.moveItem(
        VideoControlItem.settings,
        VideoControlSlot.hidden,
      );
      expect(afterSettings.isOnPlayer(VideoControlItem.settings), isFalse);
      expect(afterSettings.removedItems, contains(VideoControlItem.settings));

      final VideoControlLayout afterPlay = base.moveItem(
        VideoControlItem.playPause,
        VideoControlSlot.hidden,
      );
      expect(afterPlay.isOnPlayer(VideoControlItem.playPause), isTrue);
      expect(
        afterPlay.hiddenItems,
        isNot(contains(VideoControlItem.playPause)),
      );
    });

    test('decoding a layout that hides a required key bounces it back', () {
      final String blob = jsonEncode(<String, Object>{
        'version': 2,
        'slots': <String, List<String>>{
          'hidden': <String>['settings', 'playPause'],
        },
      });
      final VideoControlLayout layout = VideoControlLayout.decode(blob);
      expect(layout.isOnPlayer(VideoControlItem.settings), isFalse);
      expect(layout.removedItems, contains(VideoControlItem.settings));
      expect(layout.isOnPlayer(VideoControlItem.playPause), isTrue);
    });
  });

  group('encode/decode round-trip (v3)', () {
    test('preserves per-slot order through a round trip', () {
      final VideoControlLayout layout = VideoControlLayout.defaults
          .moveItem(VideoControlItem.speed, VideoControlSlot.topLeft, index: 0)
          .moveItem(
            VideoControlItem.fullscreen,
            VideoControlSlot.topLeft,
            index: 0,
          );
      final String encoded = layout.encode();
      expect(jsonDecode(encoded), containsPair('version', 3));
      final VideoControlLayout decoded = VideoControlLayout.decode(encoded);
      expect(decoded, layout);
      expect(decoded.itemsIn(VideoControlSlot.topLeft), <VideoControlItem>[
        VideoControlItem.fullscreen,
        VideoControlItem.speed,
        VideoControlItem.back,
      ]);
    });

    test(
      'bad / empty storage falls back to current chrome without throwing',
      () {
        expect(
          VideoControlLayout.decode('{not json}'),
          VideoControlLayout.currentChrome,
          reason: 'bad data must preserve the existing player chrome',
        );
        expect(
          VideoControlLayout.decode(''),
          VideoControlLayout.currentChrome,
          reason: 'first-run users should not see controls move',
        );
        expect(
          VideoControlLayout.decode('[]'),
          VideoControlLayout.currentChrome,
        );
      },
    );

    test('decode backfills buttons missing from a partial v2 blob', () {
      final String blob = jsonEncode(<String, Object>{
        'version': 2,
        'slots': <String, List<String>>{
          'topLeft': <String>['speed'],
        },
      });
      final VideoControlLayout layout = VideoControlLayout.decode(blob);
      expect(layout.slotOf(VideoControlItem.speed), VideoControlSlot.topLeft);
      expect(
        layout.slotOf(VideoControlItem.playPause),
        VideoControlSlot.bottomCenter,
      );
      expect(
        layout.slotOf(VideoControlItem.screenshot),
        VideoControlSlot.topRight,
        reason: 'missing transport keys should backfill to current chrome',
      );
      expect(
        layout.slotOf(VideoControlItem.settings),
        VideoControlSlot.screenRight,
        reason: 'missing legacy keys should backfill to current chrome',
      );
      // TODO-642：每个按钮要么在可见槽、要么在 removedItems（默认精简右上角后，
      // prev/next 4 个导航键 backfill 到 removed，仍可从编辑器拖回，不是孤儿）。
      final List<VideoControlItem> placed = <VideoControlItem>[
        for (final VideoControlSlot slot in VideoControlSlot.values)
          ...layout.itemsIn(slot),
        ...layout.removedItems,
      ];
      expect(placed.toSet(), VideoControlItem.values.toSet());
    });

    test(
      'removed buttons encode outside slots and decode without hidden items',
      () {
        final VideoControlLayout layout = VideoControlLayout.currentChrome
            .moveItem(VideoControlItem.speed, VideoControlSlot.hidden);
        final Map<String, dynamic> encoded =
            jsonDecode(layout.encode()) as Map<String, dynamic>;
        expect(encoded['version'], 3);
        expect(encoded['removed'], contains('speed'));
        final Map<String, dynamic> slots =
            encoded['slots'] as Map<String, dynamic>;
        expect(slots.containsKey('hidden'), isFalse);
        expect(
          slots.values.expand((Object? raw) => raw as List<dynamic>),
          isNot(contains('speed')),
        );

        final VideoControlLayout decoded = VideoControlLayout.decode(
          jsonEncode(encoded),
        );
        expect(decoded.isOnPlayer(VideoControlItem.speed), isFalse);
        expect(decoded.removedItems, contains(VideoControlItem.speed));
        expect(decoded.itemsIn(VideoControlSlot.hidden), isEmpty);
      },
    );

    test('palette restore removes the item from removed set', () {
      final VideoControlLayout removed = VideoControlLayout.currentChrome
          .moveItem(VideoControlItem.speed, VideoControlSlot.hidden);
      final VideoControlLayout restored = removed.addItemToSlot(
        VideoControlItem.speed,
        VideoControlSlot.bottomRight,
      );
      expect(restored.isOnPlayer(VideoControlItem.speed), isTrue);
      expect(restored.removedItems, isNot(contains(VideoControlItem.speed)));
      expect(
        restored.itemsIn(VideoControlSlot.bottomRight),
        contains(VideoControlItem.speed),
      );
    });

    test('old v2 hidden entries migrate to removed items', () {
      final String blob = jsonEncode(<String, Object>{
        'version': 2,
        'slots': <String, List<String>>{
          'hidden': <String>['speed'],
        },
      });
      final VideoControlLayout layout = VideoControlLayout.decode(blob);
      expect(layout.isOnPlayer(VideoControlItem.speed), isFalse);
      expect(layout.removedItems, contains(VideoControlItem.speed));
      expect(layout.itemsIn(VideoControlSlot.hidden), isEmpty);
      expect(layout.isOnPlayer(VideoControlItem.playPause), isTrue);
    });

    // TODO-598 / BUG-339 regression guard: the v2 layout had a single `hidden`
    // slot listing EVERY button the user had taken off the player. v3 dropped
    // that slot for an explicit `removed` set. The v2->v3 migration must carry
    // ALL of those hidden keys across as removed (still restorable from the
    // palette), never silently dropping any one of them on upgrade -- a hidden
    // key that vanishes from both the player AND the removed tray is data loss
    // the user can never recover. Pins the multi-key path
    // (`_migrateV2HiddenKeysAsRemoved` in decode), not just a single key.
    test(
      'TODO-598: every v2 hidden key survives migration as a removed key',
      () {
        // All four learning keys hidden at once (the realistic worst case for an
        // upgrading user who customized the v2 controls heavily). `settings` is
        // pinnedOnTouch but still removable cross-platform, so it must survive.
        const List<VideoControlItem> hiddenInV2 = <VideoControlItem>[
          VideoControlItem.speed,
          VideoControlItem.subtitleList,
          VideoControlItem.favoriteSentence,
          VideoControlItem.settings,
        ];
        final String blob = jsonEncode(<String, Object>{
          'version': 2,
          'slots': <String, List<String>>{
            'hidden': <String>[
              for (final VideoControlItem item in hiddenInV2) item.storageValue,
            ],
          },
        });

        final VideoControlLayout layout = VideoControlLayout.decode(blob);

        for (final VideoControlItem item in hiddenInV2) {
          expect(
            layout.isOnPlayer(item),
            isFalse,
            reason: '${item.name} was hidden in v2 and must stay off-player',
          );
          expect(
            layout.removedItems,
            contains(item),
            reason: '${item.name} must land in the removed tray, not vanish',
          );
        }
        // None of the hidden keys leak into the legacy hidden slot (v3 stops
        // persisting it) and they are all recoverable from the removed set.
        expect(layout.itemsIn(VideoControlSlot.hidden), isEmpty);
        // The required transport key stays on the player regardless.
        expect(layout.isOnPlayer(VideoControlItem.playPause), isTrue);
      },
    );

    test('TODO-598: a v2-hidden key stays removed after a full v3 encode round '
        'trip', () {
      // Decode an old v2 blob, re-encode to v3, decode again: the hidden key
      // must remain removed through the upgrade write-back so it does not
      // reappear on the player the next time the layout is loaded.
      final String v2Blob = jsonEncode(<String, Object>{
        'version': 2,
        'slots': <String, List<String>>{
          'hidden': <String>['subtitleList'],
        },
      });
      final VideoControlLayout migrated = VideoControlLayout.decode(v2Blob);
      final VideoControlLayout reloaded = VideoControlLayout.decode(
        migrated.encode(),
      );

      expect(reloaded, migrated, reason: 'migration must be a stable fixpoint');
      expect(reloaded.isOnPlayer(VideoControlItem.subtitleList), isFalse);
      expect(reloaded.removedItems, contains(VideoControlItem.subtitleList));
    });
  });

  group('v1 -> v2 migration (backward compatibility iron rule)', () {
    // Build a v1 wire blob ({"version":1,"placements":{...}}) exactly as the old
    // 3-tier picker persisted it: start from the legacy defaults (speed=bottom,
    // the rest=rightRail) and apply per-button overrides. The old holder class is
    // gone, but the surviving enums + the on-disk format it wrote are what
    // [VideoControlLayout.decode] must still migrate losslessly.
    String legacyV1(Map<VideoControlButton, VideoControlPlacement> overrides) {
      const Map<VideoControlButton, VideoControlPlacement> defaults =
          <VideoControlButton, VideoControlPlacement>{
            VideoControlButton.speed: VideoControlPlacement.bottom,
            VideoControlButton.subtitleList: VideoControlPlacement.rightRail,
            VideoControlButton.favoriteSentence:
                VideoControlPlacement.rightRail,
            VideoControlButton.settings: VideoControlPlacement.rightRail,
          };
      final Map<VideoControlButton, VideoControlPlacement> merged =
          <VideoControlButton, VideoControlPlacement>{
            ...defaults,
            ...overrides,
          };
      return jsonEncode(<String, Object>{
        'version': 1,
        'placements': <String, String>{
          for (final MapEntry<VideoControlButton, VideoControlPlacement> e
              in merged.entries)
            e.key.storageValue: e.value.storageValue,
        },
      });
    }

    test('legacy bottom maps to bottomRight', () {
      final VideoControlLayout migrated = VideoControlLayout.decode(
        legacyV1(<VideoControlButton, VideoControlPlacement>{
          VideoControlButton.speed: VideoControlPlacement.bottom,
        }),
      );
      expect(
        migrated.slotOf(VideoControlItem.speed),
        VideoControlSlot.bottomRight,
      );
    });

    test('legacy rightRail maps to screenRight', () {
      final VideoControlLayout migrated = VideoControlLayout.decode(
        legacyV1(<VideoControlButton, VideoControlPlacement>{
          VideoControlButton.subtitleList: VideoControlPlacement.rightRail,
        }),
      );
      expect(
        migrated.slotOf(VideoControlItem.subtitleList),
        VideoControlSlot.screenRight,
      );
    });

    test('legacy settingsOnly maps to removed', () {
      final VideoControlLayout migrated = VideoControlLayout.decode(
        legacyV1(<VideoControlButton, VideoControlPlacement>{
          VideoControlButton.speed: VideoControlPlacement.settingsOnly,
        }),
      );
      expect(migrated.slotOf(VideoControlItem.speed), VideoControlSlot.hidden);
      expect(migrated.isOnPlayer(VideoControlItem.speed), isFalse);
      expect(migrated.removedItems, contains(VideoControlItem.speed));
      expect(migrated.itemsIn(VideoControlSlot.hidden), isEmpty);
    });

    test(
      'full legacy default config migrates every learning key correctly',
      () {
        final VideoControlLayout migrated = VideoControlLayout.decode(
          legacyV1(const <VideoControlButton, VideoControlPlacement>{}),
        );
        expect(
          migrated.slotOf(VideoControlItem.speed),
          VideoControlSlot.bottomRight,
        );
        for (final VideoControlItem item in <VideoControlItem>[
          VideoControlItem.subtitleList,
          VideoControlItem.favoriteSentence,
          VideoControlItem.settings,
        ]) {
          expect(
            migrated.slotOf(item),
            VideoControlSlot.screenRight,
            reason: 'legacy rightRail must map to screenRight for ${item.name}',
          );
        }
      },
    );

    test(
      'a customized legacy config upgrades losslessly (mixed placements)',
      () {
        final String v1 = legacyV1(<VideoControlButton, VideoControlPlacement>{
          VideoControlButton.speed: VideoControlPlacement.rightRail,
          VideoControlButton.subtitleList: VideoControlPlacement.settingsOnly,
          VideoControlButton.favoriteSentence: VideoControlPlacement.bottom,
          VideoControlButton.settings: VideoControlPlacement.bottom,
        });
        final VideoControlLayout migrated = VideoControlLayout.decode(v1);
        expect(
          migrated.slotOf(VideoControlItem.speed),
          VideoControlSlot.screenRight,
        );
        expect(
          migrated.slotOf(VideoControlItem.subtitleList),
          VideoControlSlot.hidden,
        );
        expect(migrated.removedItems, contains(VideoControlItem.subtitleList));
        expect(
          migrated.slotOf(VideoControlItem.favoriteSentence),
          VideoControlSlot.bottomRight,
        );
        expect(
          migrated.slotOf(VideoControlItem.settings),
          VideoControlSlot.bottomRight,
        );
        expect(
          migrated.slotOf(VideoControlItem.playPause),
          VideoControlSlot.bottomCenter,
        );
        expect(
          migrated.slotOf(VideoControlItem.title),
          VideoControlSlot.topCenter,
        );
        expect(
          migrated.slotOf(VideoControlItem.clipExport),
          VideoControlSlot.topRight,
          reason:
              'v1 migration should keep transport buttons in current chrome',
        );
      },
    );

    test('migration leaves every button placed (no orphan)', () {
      final VideoControlLayout migrated = VideoControlLayout.decode(
        legacyV1(const <VideoControlButton, VideoControlPlacement>{}),
      );
      // TODO-642：「无孤儿」= 每个按钮要么在某可见槽、要么在 removedItems（默认精简
      // 右上角后，prev/next 4 个导航键迁移落 removed，可恢复，不是数据丢失）。两者
      // 互不重叠且并集覆盖全集才算无孤儿。
      final List<VideoControlItem> visible = <VideoControlItem>[
        for (final VideoControlSlot slot in VideoControlSlot.values)
          ...migrated.itemsIn(slot),
      ];
      final List<VideoControlItem> removed = migrated.removedItems;
      final List<VideoControlItem> placed = <VideoControlItem>[
        ...visible,
        ...removed,
      ];
      expect(placed.toSet(), VideoControlItem.values.toSet());
      expect(
        visible.toSet().intersection(removed.toSet()),
        isEmpty,
        reason: '一个按钮不能同时既可见又被移除',
      );
      expect(
        placed,
        hasLength(VideoControlItem.values.length),
        reason: '可见槽 + removed 恰好覆盖全集，无重复无丢失',
      );
    });
  });

  group(
    'TODO-399: one button in multiple slots (addItemToSlot / removeItemFromSlot)',
    () {
      test(
        'addItemToSlot copies a button into an extra slot (keeps original)',
        () {
          // speed defaults to bottomRight; add it to topLeft as well.
          final VideoControlLayout layout = VideoControlLayout.defaults
              .addItemToSlot(VideoControlItem.speed, VideoControlSlot.topLeft);
          expect(
            layout.itemsIn(VideoControlSlot.bottomRight),
            contains(VideoControlItem.speed),
            reason: 'original placement preserved (this is a copy, not a move)',
          );
          expect(
            layout.itemsIn(VideoControlSlot.topLeft),
            contains(VideoControlItem.speed),
          );
          expect(layout.slotsOf(VideoControlItem.speed), <VideoControlSlot>[
            VideoControlSlot.bottomRight,
            VideoControlSlot.topLeft,
          ]);
        },
      );

      test(
        'addItemToSlot is idempotent (no duplicate within the same slot)',
        () {
          final VideoControlLayout once = VideoControlLayout.defaults
              .addItemToSlot(VideoControlItem.speed, VideoControlSlot.topLeft);
          final VideoControlLayout twice = once.addItemToSlot(
            VideoControlItem.speed,
            VideoControlSlot.topLeft,
          );
          expect(
            twice
                .itemsIn(VideoControlSlot.topLeft)
                .where((VideoControlItem i) => i == VideoControlItem.speed),
            hasLength(1),
          );
        },
      );

      test('removeItemFromSlot drops only that copy', () {
        final VideoControlLayout layout = VideoControlLayout.defaults
            .addItemToSlot(VideoControlItem.speed, VideoControlSlot.topLeft)
            .removeItemFromSlot(
              VideoControlItem.speed,
              VideoControlSlot.topLeft,
            );
        expect(
          layout.itemsIn(VideoControlSlot.topLeft),
          isNot(contains(VideoControlItem.speed)),
        );
        expect(
          layout.itemsIn(VideoControlSlot.bottomRight),
          contains(VideoControlItem.speed),
          reason: 'the other copy survives',
        );
      });

      test('removing the last visible copy marks the button removed', () {
        // speed only sits in bottomRight by default; remove it -> removed set.
        final VideoControlLayout layout = VideoControlLayout.defaults
            .removeItemFromSlot(
              VideoControlItem.speed,
              VideoControlSlot.bottomRight,
            );
        expect(layout.isOnPlayer(VideoControlItem.speed), isFalse);
        expect(layout.removedItems, contains(VideoControlItem.speed));
        expect(layout.itemsIn(VideoControlSlot.hidden), isEmpty);
      });

      test(
        'removeItemFromSlot refuses to remove the last copy of a required key',
        () {
          // playPause is pinnedRequired: removing its only copy must be rejected.
          final VideoControlSlot home = VideoControlLayout.defaults.slotOf(
            VideoControlItem.playPause,
          );
          final VideoControlLayout layout = VideoControlLayout.defaults
              .removeItemFromSlot(VideoControlItem.playPause, home);
          expect(layout.isOnPlayer(VideoControlItem.playPause), isTrue);
          expect(layout.slotOf(VideoControlItem.playPause), home);
        },
      );

      test('a required key with two copies can still drop one copy', () {
        final VideoControlSlot home = VideoControlLayout.defaults.slotOf(
          VideoControlItem.playPause,
        );
        final VideoControlLayout layout = VideoControlLayout.defaults
            .addItemToSlot(VideoControlItem.playPause, VideoControlSlot.topLeft)
            .removeItemFromSlot(
              VideoControlItem.playPause,
              VideoControlSlot.topLeft,
            );
        expect(layout.slotsOf(VideoControlItem.playPause), <VideoControlSlot>[
          home,
        ]);
        expect(layout.isOnPlayer(VideoControlItem.playPause), isTrue);
      });

      test('settings can be removed and restored through the palette', () {
        final VideoControlLayout removed = VideoControlLayout.defaults.moveItem(
          VideoControlItem.settings,
          VideoControlSlot.hidden,
        );
        expect(removed.isOnPlayer(VideoControlItem.settings), isFalse);
        expect(removed.removedItems, contains(VideoControlItem.settings));

        final VideoControlLayout restored = removed.addItemToSlot(
          VideoControlItem.settings,
          VideoControlSlot.screenRight,
        );
        expect(restored.isOnPlayer(VideoControlItem.settings), isTrue);
        expect(
          restored.removedItems,
          isNot(contains(VideoControlItem.settings)),
        );
      });

      test('encode/decode preserves a button placed in multiple slots', () {
        final VideoControlLayout layout = VideoControlLayout.defaults
            .addItemToSlot(
              VideoControlItem.fullscreen,
              VideoControlSlot.topRight,
            )
            .addItemToSlot(
              VideoControlItem.fullscreen,
              VideoControlSlot.bottomLeft,
            );
        final VideoControlLayout decoded = VideoControlLayout.decode(
          layout.encode(),
        );
        expect(decoded, layout);
        expect(
          decoded.itemsIn(VideoControlSlot.topRight),
          contains(VideoControlItem.fullscreen),
        );
        expect(
          decoded.itemsIn(VideoControlSlot.bottomLeft),
          contains(VideoControlItem.fullscreen),
        );
        expect(
          decoded.slotsOf(VideoControlItem.fullscreen).length,
          greaterThanOrEqualTo(3),
        );
      });

      test(
        'decoding a v2 blob that lists a button in two slots keeps both',
        () {
          final String blob = jsonEncode(<String, Object>{
            'version': 2,
            'slots': <String, List<String>>{
              'topLeft': <String>['speed'],
              'bottomRight': <String>['speed'],
            },
          });
          final VideoControlLayout layout = VideoControlLayout.decode(blob);
          expect(
            layout.itemsIn(VideoControlSlot.topLeft),
            contains(VideoControlItem.speed),
          );
          expect(
            layout.itemsIn(VideoControlSlot.bottomRight),
            contains(VideoControlItem.speed),
          );
        },
      );

      test('slotsOf returns hidden-only for a removed button', () {
        final VideoControlLayout layout = VideoControlLayout.defaults.moveItem(
          VideoControlItem.speed,
          VideoControlSlot.hidden,
        );
        expect(layout.slotsOf(VideoControlItem.speed), <VideoControlSlot>[
          VideoControlSlot.hidden,
        ]);
        expect(layout.itemsIn(VideoControlSlot.hidden), isEmpty);
      });
    },
  );

  group(
    'TODO-399 decision 2: the center transport block can be moved away',
    () {
      test('playPause can be moved out of bottomCenter to another slot', () {
        final VideoControlLayout layout = VideoControlLayout.defaults.moveItem(
          VideoControlItem.playPause,
          VideoControlSlot.topLeft,
        );
        expect(
          layout.slotOf(VideoControlItem.playPause),
          VideoControlSlot.topLeft,
        );
        expect(
          layout.itemsIn(VideoControlSlot.bottomCenter),
          isNot(contains(VideoControlItem.playPause)),
        );
      });

      test('playPause still cannot be fully hidden (pinned guard)', () {
        final VideoControlLayout layout = VideoControlLayout.defaults.moveItem(
          VideoControlItem.playPause,
          VideoControlSlot.hidden,
        );
        expect(layout.isOnPlayer(VideoControlItem.playPause), isTrue);
      });

      test('bottomCenter is an editable slot now (decision 2)', () {
        expect(
          VideoControlSlot.editableSlots,
          contains(VideoControlSlot.bottomCenter),
        );
      });
    },
  );

  group('TODO-399 decision 3b: transport / nav keys are customizable too', () {
    test('customizableItems includes transport/nav keys', () {
      final List<VideoControlItem> items = VideoControlItem.customizableItems;
      for (final VideoControlItem transport in <VideoControlItem>[
        VideoControlItem.playPause,
        VideoControlItem.seekBackward,
        VideoControlItem.seekForward,
        VideoControlItem.previousCue,
        VideoControlItem.nextCue,
        VideoControlItem.screenshot,
        VideoControlItem.clipExport,
        VideoControlItem.subtitleTrack,
        VideoControlItem.audioTrack,
        VideoControlItem.episodeList,
        VideoControlItem.fullscreen,
        VideoControlItem.speed,
        VideoControlItem.subtitleList,
        VideoControlItem.settings,
      ]) {
        expect(
          items,
          contains(transport),
          reason: '${transport.name} should be customizable',
        );
      }
    });

    test('title is editable as a text chip while position stays out', () {
      // Volume has a bespoke player widget, but the editor can represent its
      // bottom-left/right placement with an icon chip. Title is a single
      // movable/removable text control, but position stays a dedicated readout.
      final List<VideoControlItem> items = VideoControlItem.customizableItems;
      expect(items, contains(VideoControlItem.volume));
      expect(items, contains(VideoControlItem.title));
      expect(items, isNot(contains(VideoControlItem.positionIndicator)));
    });
  });

  group('TODO-504/505 title placement and deletion semantics', () {
    test('title only moves among top title slots or hidden', () {
      expect(VideoControlItem.title.isChipRenderable, isTrue);
      expect(
        VideoControlItem.customizableItems,
        contains(VideoControlItem.title),
      );

      for (final VideoControlSlot allowed in <VideoControlSlot>[
        VideoControlSlot.topLeft,
        VideoControlSlot.topCenter,
        VideoControlSlot.topRight,
        VideoControlSlot.hidden,
      ]) {
        expect(
          VideoControlItem.title.canMoveToSlot(allowed),
          isTrue,
          reason: 'title should accept ${allowed.name}',
        );
      }

      for (final VideoControlSlot forbidden in <VideoControlSlot>[
        VideoControlSlot.bottomLeft,
        VideoControlSlot.bottomCenter,
        VideoControlSlot.bottomRight,
        VideoControlSlot.screenLeft,
        VideoControlSlot.screenRight,
      ]) {
        expect(
          VideoControlItem.title.canMoveToSlot(forbidden),
          isFalse,
          reason: 'title should reject ${forbidden.name}',
        );
      }

      expect(
        VideoControlItem.speed.canMoveToSlot(VideoControlSlot.topCenter),
        isFalse,
        reason: 'topCenter is title-only, not a generic button slot',
      );
    });

    test('title moves as one instance, can hide, and can be restored', () {
      final VideoControlLayout left = VideoControlLayout.currentChrome.moveItem(
        VideoControlItem.title,
        VideoControlSlot.topLeft,
      );
      expect(left.slotsOf(VideoControlItem.title), <VideoControlSlot>[
        VideoControlSlot.topLeft,
      ]);
      expect(
        left.itemsIn(VideoControlSlot.topCenter),
        isNot(contains(VideoControlItem.title)),
      );

      final VideoControlLayout hidden = left.moveItem(
        VideoControlItem.title,
        VideoControlSlot.hidden,
      );
      expect(hidden.slotsOf(VideoControlItem.title), <VideoControlSlot>[
        VideoControlSlot.hidden,
      ]);
      expect(hidden.isOnPlayer(VideoControlItem.title), isFalse);
      expect(hidden.itemsIn(VideoControlSlot.hidden), isEmpty);

      final VideoControlLayout restored = hidden.addItemToSlot(
        VideoControlItem.title,
        VideoControlSlot.topRight,
      );
      expect(restored.slotsOf(VideoControlItem.title), <VideoControlSlot>[
        VideoControlSlot.topRight,
      ]);
      expect(
        restored.itemsIn(VideoControlSlot.hidden),
        isNot(contains(VideoControlItem.title)),
      );
    });

    test('decode keeps explicit hidden title but restores missing title', () {
      final VideoControlLayout hidden = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 2,
          'slots': <String, List<String>>{
            'hidden': <String>['title'],
          },
        }),
      );
      expect(hidden.slotsOf(VideoControlItem.title), <VideoControlSlot>[
        VideoControlSlot.hidden,
      ]);
      expect(hidden.itemsIn(VideoControlSlot.hidden), isEmpty);

      final VideoControlLayout missing = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 2,
          'slots': <String, List<String>>{
            'topLeft': <String>['speed'],
          },
        }),
      );
      expect(missing.slotsOf(VideoControlItem.title), <VideoControlSlot>[
        VideoControlSlot.topCenter,
      ]);
    });

    test('decode normalizes invalid or duplicated title to one valid slot', () {
      final VideoControlLayout invalid = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 2,
          'slots': <String, List<String>>{
            'bottomLeft': <String>['title'],
          },
        }),
      );
      expect(invalid.slotsOf(VideoControlItem.title), <VideoControlSlot>[
        VideoControlSlot.topCenter,
      ]);

      final VideoControlLayout duplicated = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 2,
          'slots': <String, List<String>>{
            'topLeft': <String>['title'],
            'topRight': <String>['title'],
          },
        }),
      );
      expect(duplicated.slotsOf(VideoControlItem.title), <VideoControlSlot>[
        VideoControlSlot.topLeft,
      ]);
    });
  });

  group('phase 2 editor catalog (slots + items the picker exposes)', () {
    test('editableSlots == 编辑器真正暴露的那一组槽（含 topCenter）', () {
      // TODO-388: top-area left/right floating rails joined the editable set so
      // learning buttons can also be placed near the top (rendered via the same
      // learning-button rail path).
      // TODO-399 decision 2: bottomCenter joined the editable set so the central
      // transport cluster can be moved.
      //
      // topCenter 此前被断言**排除**在外，但两个编辑器都一直把它画成可投放区域，
      // 且 canMoveToSlot 一直允许标题进 topCenter —— 这条断言当时钉住的是一个与
      // 真实能力相反的清单。清单的语义是「编辑器暴露哪些槽」，不是「每个槽收哪些
      // 按钮」；后者由 canMoveToSlot 单独负责（见下一条）。
      expect(VideoControlSlot.editableSlots, <VideoControlSlot>[
        VideoControlSlot.topLeft,
        VideoControlSlot.topCenter,
        VideoControlSlot.topRight,
        VideoControlSlot.bottomLeft,
        VideoControlSlot.bottomCenter,
        VideoControlSlot.bottomRight,
        VideoControlSlot.screenLeft,
        VideoControlSlot.screenRight,
        VideoControlSlot.hidden,
      ]);
      expect(
        VideoControlSlot.editableSlots,
        contains(VideoControlSlot.bottomCenter),
      );
    });

    test('「区域可编辑」与「这个按钮能放这儿」是两个维度', () {
      // topCenter 进了 editableSlots，但它收谁不变：只收标题。两个维度分开之后，
      // 「区域存在」不再冒充「什么都能放」。
      expect(
        VideoControlItem.title.canMoveToSlot(VideoControlSlot.topCenter),
        isTrue,
        reason: '标题本来就能放顶栏中间——这正是 topCenter 必须被暴露的理由',
      );
      for (final VideoControlItem item in VideoControlItem.values) {
        if (item == VideoControlItem.title) continue;
        expect(
          item.canMoveToSlot(VideoControlSlot.topCenter),
          isFalse,
          reason: '$item 不该能放进顶栏中间——该槽的收件能力不因暴露而放宽',
        );
      }
    });

    test('两个编辑器的槽位表都来自唯一真相源，不再各自硬编码', () {
      // 画面内编辑覆盖层直接消费常量。
      final String overlay = File(
        'lib/src/media/video/video_control_layout_edit_overlay.dart',
      ).readAsStringSync();
      expect(
        overlay,
        contains('VideoControlSlot.editableSlots'),
        reason: '覆盖层必须消费 editableSlots，而不是再抄一份槽位表',
      );

      // 设置页编辑器按三行分组排版（那是版式，不是成员资格），所以只断言
      // 「它提到的槽位集合 == 真相源」：多一个少一个都会红。
      final String editor = File(
        'lib/src/media/video/video_control_layout_editor.dart',
      ).readAsStringSync();
      final Set<String> mentioned = RegExp(r'VideoControlSlot\.([a-zA-Z]+)')
          .allMatches(maskComments(editor))
          .map((RegExpMatch m) => m.group(1)!)
          .where(
            (String name) => VideoControlSlot.values.any(
              (VideoControlSlot s) => s.name == name,
            ),
          )
          .toSet();
      expect(
        mentioned,
        VideoControlSlot.editableSlots
            .map((VideoControlSlot s) => s.name)
            .toSet(),
        reason:
            '设置页编辑器呈现的槽位集合必须与 editableSlots 逐个对齐——'
            '新增槽位时漏改其中一处，用户就会看到一个「画出来了却不存在」的区域',
      );
    });

    test(
      'customizableLearning == exactly the 4 learning keys (have a legacy peer)',
      () {
        final List<VideoControlItem> learning =
            VideoControlItem.customizableLearning;
        expect(learning, <VideoControlItem>[
          VideoControlItem.speed,
          VideoControlItem.subtitleList,
          VideoControlItem.favoriteSentence,
          VideoControlItem.settings,
        ]);
        for (final VideoControlItem item in learning) {
          expect(item.legacyButton, isNotNull);
        }
        // No transport key leaks into the editable set.
        expect(learning, isNot(contains(VideoControlItem.playPause)));
        expect(learning, isNot(contains(VideoControlItem.volume)));
      },
    );

    test('学习键能移进每一个「它被允许进」的可编辑槽', () {
      // 判据是 canMoveToSlot，而不是「editableSlots 里的每一个」。两者是不同维度：
      // 槽被编辑器暴露 ≠ 任意按钮都能进（topCenter 就只收标题）。用能力谓词做判据
      // 之后，这条测试对「今后再暴露一个收件受限的槽」也保持正确。
      int honored = 0;
      for (final VideoControlItem item
          in VideoControlItem.customizableLearning) {
        for (final VideoControlSlot slot in VideoControlSlot.editableSlots) {
          final VideoControlLayout moved = VideoControlLayout.defaults.moveItem(
            item,
            slot,
          );
          if (item.canMoveToSlot(slot)) {
            expect(
              moved.slotOf(item),
              slot,
              reason: '${item.name} should move into ${slot.name}',
            );
            honored++;
          } else {
            expect(
              moved.slotOf(item),
              isNot(slot),
              reason: '${item.name} 不该被放进 ${slot.name}（该槽拒收它）',
            );
          }
        }
      }
      expect(honored, greaterThan(0), reason: '断言不能空转');
    });
  });

  group('TODO-554 settings stays reachable on touch controls', () {
    test(
      'settings is pinnedOnTouch but not pinnedRequired (desktop can remove)',
      () {
        // pinnedRequired = removable on no platform (playPause).
        // pinnedOnTouch  = removable on desktop only (settings).
        expect(VideoControlItem.settings.pinnedRequired, isFalse);
        expect(VideoControlItem.settings.pinnedOnTouch, isTrue);
        expect(VideoControlItem.playPause.pinnedRequired, isTrue);
        expect(VideoControlItem.playPause.pinnedOnTouch, isFalse);
      },
    );

    test('canMoveToSlot forbids hiding settings only on touch controls', () {
      // Desktop default (isTouchControls: false) keeps settings removable so the
      // right-click `Icons.tune` menu can restore it.
      expect(
        VideoControlItem.settings.canMoveToSlot(VideoControlSlot.hidden),
        isTrue,
      );
      // Touch controls forbid it: settings is the sole in-player settings entry,
      // and there is no right-click fallback, so hiding it would soft-lock the
      // user out of the panel / on-screen editor (the regression dd988f477 let
      // this through after dropping settings' pinnedRequired flag).
      expect(
        VideoControlItem.settings.canMoveToSlot(
          VideoControlSlot.hidden,
          isTouchControls: true,
        ),
        isFalse,
      );
    });

    test('canRemoveFromPlayer mirrors the touch gate for settings', () {
      expect(VideoControlItem.settings.canRemoveFromPlayer(), isTrue);
      expect(
        VideoControlItem.settings.canRemoveFromPlayer(isTouchControls: true),
        isFalse,
      );
    });

    test('touch gate only affects the hidden target, not visible slots', () {
      // settings can still be dragged to any visible slot on touch controls.
      for (final VideoControlSlot slot in <VideoControlSlot>[
        VideoControlSlot.topLeft,
        VideoControlSlot.topRight,
        VideoControlSlot.bottomLeft,
        VideoControlSlot.bottomCenter,
        VideoControlSlot.bottomRight,
        VideoControlSlot.screenLeft,
        VideoControlSlot.screenRight,
      ]) {
        expect(
          VideoControlItem.settings.canMoveToSlot(slot, isTouchControls: true),
          isTrue,
          reason: 'settings should still reach ${slot.name} on touch',
        );
      }
    });

    test(
      'touch gate does not loosen other items (non-pinnedOnTouch removable)',
      () {
        // A plain learning key stays removable on both surfaces.
        expect(
          VideoControlItem.speed.canMoveToSlot(VideoControlSlot.hidden),
          isTrue,
        );
        expect(
          VideoControlItem.speed.canMoveToSlot(
            VideoControlSlot.hidden,
            isTouchControls: true,
          ),
          isTrue,
        );
        // playPause stays non-removable on both surfaces (model-layer pin).
        expect(
          VideoControlItem.playPause.canMoveToSlot(VideoControlSlot.hidden),
          isFalse,
        );
        expect(
          VideoControlItem.playPause.canMoveToSlot(
            VideoControlSlot.hidden,
            isTouchControls: true,
          ),
          isFalse,
        );
      },
    );

    test(
      'persisted model stays cross-platform identical (decode unaffected)',
      () {
        // Decoding a saved layout that removed settings must NOT depend on the
        // current platform: the pure model still removes it (the UI gate, not the
        // model, keeps it on the player for touch users).
        final VideoControlLayout decoded = VideoControlLayout.decode(
          jsonEncode(<String, Object>{
            'version': 3,
            'slots': <String, List<String>>{
              'bottomRight': <String>['speed'],
            },
            'removed': <String>['settings'],
          }),
        );
        expect(decoded.isOnPlayer(VideoControlItem.settings), isFalse);
        expect(decoded.removedItems, contains(VideoControlItem.settings));
      },
    );
  });

  group('TODO-1098 frame-step buttons', () {
    test('frameBackward / frameForward are catalogued transport keys', () {
      for (final VideoControlItem item in <VideoControlItem>[
        VideoControlItem.frameBackward,
        VideoControlItem.frameForward,
      ]) {
        expect(VideoControlItem.values, contains(item));
        // Transport keys (no legacy peer) that are freely placeable chips.
        expect(item.legacyButton, isNull);
        expect(item.isChipRenderable, isTrue);
        expect(VideoControlItem.customizableItems, contains(item));
        expect(VideoControlItem.fromStorage(item.storageValue), item);
      }
      expect(VideoControlItem.frameBackward.storageValue, 'frameBackward');
      expect(VideoControlItem.frameForward.storageValue, 'frameForward');
    });

    test(
      'both frame keys default into the bottom-center transport cluster',
      () {
        // 2026-10-06 遮挡最小化：[currentChrome] 把逐帧键移出播放器（进右下「⋯」），
        // 只有 [defaults] 仍把它们放在底栏中簇。
        expect(
          VideoControlLayout.currentChrome.removedItems,
          containsAll(<VideoControlItem>[
            VideoControlItem.frameBackward,
            VideoControlItem.frameForward,
          ]),
        );
        for (final VideoControlLayout layout in <VideoControlLayout>[
          VideoControlLayout.defaults,
        ]) {
          final List<VideoControlItem> center = layout.itemsIn(
            VideoControlSlot.bottomCenter,
          );
          expect(center, contains(VideoControlItem.frameBackward));
          expect(center, contains(VideoControlItem.frameForward));
          // Symmetric layout around the cluster pivot: play in [defaults]; the
          // replay-current-line key in [currentChrome] (2026-10-05 M3E rework
          // moved play to the bottom-left episode group).
          final VideoControlItem pivot =
              center.contains(VideoControlItem.playPause)
              ? VideoControlItem.playPause
              : VideoControlItem.replayCue;
          expect(
            center.indexOf(VideoControlItem.frameBackward),
            lessThan(center.indexOf(pivot)),
            reason:
                'frameBackward must sit before $pivot in ${layout.hashCode}',
          );
          expect(
            center.indexOf(VideoControlItem.frameForward),
            greaterThan(center.indexOf(pivot)),
            reason: 'frameForward must sit after $pivot in ${layout.hashCode}',
          );
        }
      },
    );

    test('empty pref decodes to currentChrome with both frame keys in ⋯', () {
      // 2026-10-06 遮挡最小化：逐帧键默认移出播放器（常驻右下「⋯」），可拖回。
      final VideoControlLayout fresh = VideoControlLayout.decode('');
      expect(fresh.isOnPlayer(VideoControlItem.frameBackward), isFalse);
      expect(fresh.isOnPlayer(VideoControlItem.frameForward), isFalse);
      expect(
        fresh.removedItems,
        containsAll(<VideoControlItem>[
          VideoControlItem.frameBackward,
          VideoControlItem.frameForward,
        ]),
      );
    });

    test('existing v3 layout backfills the new frame keys (no silent drop)', () {
      // A user saved before TODO-1098 has no frame keys in their slots; decode
      // must backfill them onto the player (their currentChrome fallback slot),
      // never leave them missing from both player and removed tray.
      final VideoControlLayout decoded = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 3,
          'slots': <String, List<String>>{
            'bottomCenter': <String>['playPause'],
          },
        }),
      );
      expect(decoded.isOnPlayer(VideoControlItem.frameBackward), isTrue);
      expect(decoded.isOnPlayer(VideoControlItem.frameForward), isTrue);
      expect(
        decoded.removedItems,
        isNot(contains(VideoControlItem.frameBackward)),
      );
      expect(
        decoded.removedItems,
        isNot(contains(VideoControlItem.frameForward)),
      );
    });
  });

  // 反馈 X3ozgOAx8v：「识别当前画面」按钮默认不在任何布局里，用户自行加。
  // 长步进（第二档 seek）：默认隐藏，用户在控件布局编辑器里拖上来才出现。
  group('long seek control items', () {
    const List<VideoControlItem> longSeek = <VideoControlItem>[
      VideoControlItem.longSeekBackward,
      VideoControlItem.longSeekForward,
    ];

    test('round-trip their storage ids and are offered in the palette', () {
      for (final VideoControlItem item in longSeek) {
        expect(VideoControlItem.fromStorage(item.storageValue), item);
        expect(VideoControlItem.customizableItems, contains(item));
        expect(item.isChipRenderable, isTrue);
      }
      expect(
        VideoControlItem.longSeekBackward.storageValue,
        'longSeekBackward',
      );
      expect(VideoControlItem.longSeekForward.storageValue, 'longSeekForward');
    });

    test('defaults, factory chrome and old saved layouts keep them hidden', () {
      final VideoControlLayout fresh = VideoControlLayout.decode('');
      final VideoControlLayout legacy = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 3,
          'slots': <String, List<String>>{
            'bottomCenter': <String>[
              'seekBackward',
              'playPause',
              'seekForward',
            ],
            'bottomRight': <String>['volume', 'fullscreen'],
          },
        }),
      );
      for (final VideoControlItem item in longSeek) {
        expect(VideoControlLayout.defaults.isOnPlayer(item), isFalse);
        expect(VideoControlLayout.currentChrome.isOnPlayer(item), isFalse);
        expect(fresh.isOnPlayer(item), isFalse);
        expect(fresh.removedItems, contains(item));
        expect(legacy.isOnPlayer(item), isFalse, reason: 'old saved layout');
        expect(legacy.removedItems, contains(item));
      }
    });

    test('can be dragged onto the player and survive encode/decode', () {
      VideoControlLayout placed = VideoControlLayout.currentChrome;
      for (final VideoControlItem item in longSeek) {
        placed = placed.moveItem(item, VideoControlSlot.bottomRight);
      }
      final VideoControlLayout reloaded = VideoControlLayout.decode(
        placed.encode(),
      );
      expect(
        reloaded.itemsIn(VideoControlSlot.bottomRight),
        containsAll(longSeek),
      );
    });
  });

  group('ocrFrame control item', () {
    test('round-trips its storage id', () {
      expect(VideoControlItem.ocrFrame.storageValue, 'ocrFrame');
      expect(
        VideoControlItem.fromStorage('ocrFrame'),
        VideoControlItem.ocrFrame,
      );
    });

    test('is offered in the editor palette', () {
      expect(
        VideoControlItem.customizableItems,
        contains(VideoControlItem.ocrFrame),
      );
    });

    test(
      'factory, current and old saved layouts all leave it off the player',
      () {
        expect(
          VideoControlLayout.defaults.isOnPlayer(VideoControlItem.ocrFrame),
          isFalse,
        );
        final VideoControlLayout fresh = VideoControlLayout.decode('');
        expect(fresh.isOnPlayer(VideoControlItem.ocrFrame), isFalse);
        expect(fresh.removedItems, contains(VideoControlItem.ocrFrame));
        final VideoControlLayout decoded = VideoControlLayout.decode(
          jsonEncode(<String, Object>{
            'version': 3,
            'slots': <String, List<String>>{
              'bottomCenter': <String>['playPause'],
              'bottomRight': <String>['volume', 'fullscreen'],
            },
          }),
        );
        expect(decoded.isOnPlayer(VideoControlItem.ocrFrame), isFalse);
      },
    );

    test('can be dragged onto the player and survives encode/decode', () {
      final VideoControlLayout placed = VideoControlLayout.currentChrome
          .moveItem(VideoControlItem.ocrFrame, VideoControlSlot.bottomRight);
      final VideoControlLayout reloaded = VideoControlLayout.decode(
        placed.encode(),
      );
      expect(
        reloaded.itemsIn(VideoControlSlot.bottomRight),
        contains(VideoControlItem.ocrFrame),
      );
    });
  });

  // 2026-10-06 用户请求：弹幕开关是可选控件——默认不出现，但能拖进任意可编辑槽位。
  group('danmaku toggle control item', () {
    test('round-trips its storage id', () {
      expect(VideoControlItem.danmaku.storageValue, 'danmaku');
      expect(VideoControlItem.fromStorage('danmaku'), VideoControlItem.danmaku);
    });

    test('is offered in the editor palette', () {
      expect(VideoControlItem.danmaku.isChipRenderable, isTrue);
      expect(
        VideoControlItem.customizableItems,
        contains(VideoControlItem.danmaku),
      );
      expect(VideoControlItem.danmaku.canRemoveFromPlayer(), isTrue);
      expect(
        VideoControlItem.danmaku.canRemoveFromPlayer(isTouchControls: true),
        isTrue,
      );
    });

    test('factory chrome leaves it off the player', () {
      final VideoControlLayout fresh = VideoControlLayout.decode('');
      expect(fresh.isOnPlayer(VideoControlItem.danmaku), isFalse);
      expect(fresh.removedItems, contains(VideoControlItem.danmaku));
      expect(
        VideoControlLayout.defaults.isOnPlayer(VideoControlItem.danmaku),
        isFalse,
      );
    });

    test('a saved layout from before the item existed does not surface it', () {
      final VideoControlLayout decoded = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 3,
          'slots': <String, List<String>>{
            'bottomCenter': <String>['playPause'],
            'bottomRight': <String>['volume', 'fullscreen'],
          },
        }),
      );
      expect(decoded.isOnPlayer(VideoControlItem.danmaku), isFalse);
      expect(decoded.removedItems, contains(VideoControlItem.danmaku));
    });

    test('a v1 legacy layout does not surface it either', () {
      final VideoControlLayout migrated = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 1,
          'placements': <String, String>{'speed': 'bottom'},
        }),
      );
      expect(migrated.isOnPlayer(VideoControlItem.danmaku), isFalse);
    });

    test('can be dragged onto the player and survives encode/decode', () {
      final VideoControlLayout placed = VideoControlLayout.currentChrome
          .moveItem(VideoControlItem.danmaku, VideoControlSlot.bottomRight);
      expect(placed.isOnPlayer(VideoControlItem.danmaku), isTrue);
      expect(placed.removedItems, isNot(contains(VideoControlItem.danmaku)));
      final VideoControlLayout reloaded = VideoControlLayout.decode(
        placed.encode(),
      );
      expect(
        reloaded.itemsIn(VideoControlSlot.bottomRight),
        contains(VideoControlItem.danmaku),
      );
    });

    test('an unknown future id in a saved layout is skipped, not a crash', () {
      final VideoControlLayout decoded = VideoControlLayout.decode(
        jsonEncode(<String, Object>{
          'version': 3,
          'slots': <String, List<String>>{
            'bottomRight': <String>['danmaku', 'notARealButton', 'volume'],
          },
          'removed': <String>['alsoNotReal'],
        }),
      );
      expect(
        decoded.itemsIn(VideoControlSlot.bottomRight),
        contains(VideoControlItem.danmaku),
      );
    });
  });

  test('player page keeps the danmaku toggle out of the ⋯ overflow menu', () {
    final String page = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();
    final int start = page.indexOf('List<VideoBarEntry> _foldedBarEntries(');
    expect(start, greaterThan(0));
    final String body = page.substring(start, start + 1500);
    expect(
      body,
      contains('item != VideoControlItem.danmaku'),
      reason: '弹幕开关默认不出现：被移出播放器时不能混进「⋯」菜单',
    );
    // 按钮复用设置面板同一出口，不新增平行状态。
    expect(
      page,
      contains(
        '_setVideoDanmakuEnabled(!appModel.prefsRepo.videoDanmakuEnabled)',
      ),
    );
  });
}
