import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show CompilationUnit, VariableDeclaration;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/reader/reader_settings_ia.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/reader_settings_panel_harness.dart';

/// 阅读设置面板的信息架构：标签页集合、打开落点、登记表的完整性。
void main() {
  group('readerSettingsTabs', () {
    test('书籍模式：外观 → 排版 → 操作 → 听书 → 查词', () {
      expect(
        readerSettingsTabs(lyricsMode: false, listeningEnabled: true),
        ReaderSettingsTab.values,
      );
    });

    test('歌词模式隐藏排版页；听书模块关掉时不出听书页', () {
      expect(
        readerSettingsTabs(lyricsMode: true, listeningEnabled: true),
        isNot(contains(ReaderSettingsTab.layout)),
      );
      expect(
        readerSettingsTabs(lyricsMode: false, listeningEnabled: false),
        isNot(contains(ReaderSettingsTab.listening)),
      );
    });
  });

  group('readerSettingsInitialLanding', () {
    ReaderSettingsLanding land({
      String remembered = '',
      String? requested,
      bool lyricsMode = false,
      bool lyricsAvailable = true,
      bool listening = true,
    }) => readerSettingsInitialLanding(
      readerSettingsTabs(lyricsMode: lyricsMode, listeningEnabled: listening),
      remembered: remembered,
      requested: requested,
      lyricsMode: lyricsMode,
      lyricsAvailable: lyricsAvailable,
    );

    test('旧版本记忆的每个 id 都还有落点', () {
      expect(land(remembered: 'appearance').tab, ReaderSettingsTab.appearance);
      expect(land(remembered: 'layout').tab, ReaderSettingsTab.layout);
      expect(land(remembered: 'behavior').tab, ReaderSettingsTab.controls);
      expect(land(remembered: 'listening').tab, ReaderSettingsTab.listening);
      expect(land(remembered: 'lookup').tab, ReaderSettingsTab.lookup);
      // 旧「歌词模式」标签页 → 听书页里的歌词子页。
      expect(land(remembered: 'lyrics'), (
        tab: ReaderSettingsTab.listening,
        subPage: ReaderSettingsSubPage.lyrics,
      ));
      for (final String unknown in <String>['', 'nope']) {
        expect(land(remembered: unknown), (
          tab: ReaderSettingsTab.appearance,
          subPage: null,
        ));
      }
    });

    test('歌词模式：没有可用的记忆就直达歌词子页，有就沿用', () {
      for (final String remembered in <String>['', 'layout']) {
        expect(
          land(remembered: remembered, lyricsMode: true).subPage,
          ReaderSettingsSubPage.lyrics,
        );
      }
      expect(land(remembered: 'lookup', lyricsMode: true), (
        tab: ReaderSettingsTab.lookup,
        subPage: null,
      ));
    });

    test('定向入口优先于记忆；目标不可用时忽略它', () {
      expect(
        land(
          remembered: 'lookup',
          requested: 'lyrics',
          lyricsMode: true,
        ).subPage,
        ReaderSettingsSubPage.lyrics,
      );
      expect(
        land(
          remembered: 'behavior',
          requested: 'lyrics',
          lyricsAvailable: false,
        ),
        (tab: ReaderSettingsTab.controls, subPage: null),
      );
    });

    test('听书页不在时歌词子页跟着小节回落到操作页', () {
      expect(land(remembered: 'lyrics', listening: false), (
        tab: ReaderSettingsTab.controls,
        subPage: ReaderSettingsSubPage.lyrics,
      ));
    });
  });

  group('kReaderSettingsSections', () {
    test('小节 id 唯一；默认折叠的只有标点与高级、歌词版式、词典显示', () {
      final List<String> ids = <String>[
        for (final ReaderSettingsSectionSpec s in kReaderSettingsSections) s.id,
      ];
      expect(ids.toSet(), hasLength(ids.length));
      expect(
        <String>{
          for (final ReaderSettingsSectionSpec s in kReaderSettingsSections)
            if (s.collapsed) s.id,
        },
        <String>{'layout_punctuation', 'lyrics_layout', 'lookup_advanced'},
      );
    });

    test('标签页里一项只出现一次；只有歌词子页重复列了两项', () {
      final Map<String, String> owner = <String, String>{};
      final Set<String> repeated = <String>{};
      for (final ReaderSettingsSectionSpec s in kReaderSettingsSections) {
        for (final String id in s.itemIds) {
          if (owner.containsKey(id)) {
            expect(
              s.subPage,
              ReaderSettingsSubPage.lyrics,
              reason: '$id 同时登记在 ${owner[id]} 与 ${s.id}',
            );
            repeated.add(id);
          }
          owner[id] = s.id;
        }
      }
      expect(repeated, <String>{
        ReaderPanelItemIds.highlightSweep,
        'listening.image_pause',
      });
    });

    test('面板自绘行：每个 id 都登记了位置，面板也都画了', () {
      final DartSource ia = DartSource.library(
        'lib/src/reader/reader_settings_ia.dart',
      );
      final String sheet = File(
        'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
      ).readAsStringSync();
      final List<VariableDeclaration> declared = <VariableDeclaration>[
        for (final CompilationUnit unit in ia.units)
          for (final VariableDeclaration v in nodesOf<VariableDeclaration>(
            unit,
          ))
            if (ownerOf(v) == 'ReaderPanelItemIds') v,
      ];
      expect(declared, isNotEmpty);
      for (final VariableDeclaration v in declared) {
        final String name = declarationName(v)!;
        final String id = stringValue(v.initializer!);
        expect(
          kReaderSettingsSections.any(
            (ReaderSettingsSectionSpec s) => s.claims(id),
          ),
          isTrue,
          reason: '$name 没有登记位置',
        );
        expect(
          sheet,
          contains('ReaderPanelItemIds.$name,'),
          reason: '面板没有画 $name',
        );
      }
    });

    testWidgets('带 ReaderPlacement 的 schema 项全部登记；表里没有失效的 id', (
      WidgetTester tester,
    ) async {
      late List<SettingsItem> items;
      await pumpReaderSettingsHost(
        tester,
        builder: (BuildContext context, WidgetRef ref) {
          items = <SettingsItem>[
            for (final List<SettingsItem> group in collectReaderItems(
              SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              ),
            ).values)
              ...group,
          ];
          return const SizedBox.shrink();
        },
      );
      expect(items.length, greaterThan(60), reason: '没收集到 schema 项，守卫本身塌了');
      expect(
        <String>[
          for (final SettingsItem item in unregisteredReaderSettings(items))
            item.id,
        ],
        isEmpty,
        reason:
            '新加的阅读设置项要在 reader_settings_ia.dart 的 '
            'kReaderSettingsSections 里登记它放在哪一页、哪一小节',
      );
      final Set<String> known = <String>{
        for (final SettingsItem item in items) item.id,
      };
      expect(<String>{
        for (final ReaderSettingsSectionSpec s in kReaderSettingsSections)
          for (final String id in s.itemIds)
            if (!id.startsWith('panel.') && !known.contains(id)) id,
      }, isEmpty);

      // 不靠守卫也不会丢：没登记的项落在所属组默认页末尾。
      const SettingsActionItem stray = SettingsActionItem(
        id: 'reading_controls.brand_new',
        title: 'brand new',
        onTap: _noop,
        reader: ReaderPlacement(group: ReaderGroup.behavior, order: 0),
      );
      expect(
        buildReaderSettingsSections(
          <SettingsItem>[...items, stray],
          ReaderSettingsTab.controls,
          onOpenSubPage: (_) {},
        ).last.items.single.id,
        stray.id,
      );
    });
  });
}

Future<void> _noop(SettingsContext _) async {}
