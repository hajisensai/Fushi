import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/profile/combo/combo_editing.dart';
import 'package:fushi/src/profile/combo/combo_node_widgets.dart'
    show comboLayerLabel;
import 'package:fushi/src/profile/combo/combo_repository.dart' show ComboScope;
import 'package:fushi/src/profile/combo/work_combo_panel.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarItem;
import 'package:fushi_core/fushi_core.dart' show ProfileMediaKind;

/// 阅读器 / 播放器「⋯」里的「本作品配置：…」（拍板台 design-avatar-combo-placement ④，随组合
/// 阶段 6 做）：来源摘要按 作品 → 媒体类型 → 语言 列出命中的绑定层，没有命中 = 跟随默认；只有一份
/// 配置且没有绑定、或页面还没进作品会话时不出菜单项。
void main() {
  const WorkComboContext work = WorkComboContext(
    bookUid: 'book-1',
    mediaType: ProfileMediaKind.epub,
  );

  test('没有命中任何绑定层 = 跟随默认组合', () {
    expect(
      workComboSourceSummary(
        layers: const <ComboScope, int>{},
        listedNames: const <int, String>{1: 'Default', 2: 'Video'},
        defaultName: 'Default',
      ),
      t.profile_combo_source_default(name: 'Default'),
    );
  });

  test('按 作品 → 媒体类型 → 语言 列出命中的层；不在配置列表里的作品层组合是「仅此作品」', () {
    expect(
      workComboSourceSummary(
        layers: const <ComboScope, int>{
          ComboScope.language: 2,
          ComboScope.work: 9,
        },
        listedNames: const <int, String>{1: 'Default', 2: 'Japanese'},
        defaultName: 'Default',
      ),
      '${t.profile_combo_source_layer(layer: comboLayerLabel(ComboScope.work), name: t.profile_combo_work_local_label)}'
      ' · '
      '${t.profile_combo_source_layer(layer: comboLayerLabel(ComboScope.language), name: 'Japanese')}',
    );
  });

  test('菜单项：只有一份配置且没有绑定、或没进作品会话时不出现', () {
    expect(
      workComboToolbarItem(
        work: work,
        layers: const <ComboScope, int>{},
        listedNames: const <int, String>{1: 'Default'},
        defaultName: 'Default',
        onOpen: () {},
      ),
      isNull,
    );
    expect(
      workComboToolbarItem(
        work: null,
        layers: const <ComboScope, int>{ComboScope.work: 9},
        listedNames: const <int, String>{1: 'Default', 2: 'Video'},
        defaultName: 'Default',
        onOpen: () {},
      ),
      isNull,
    );
  });

  test('菜单项：两份以上配置时出现，文字带来源，点它打开生效值表', () {
    int opened = 0;
    final FushiToolbarItem? item = workComboToolbarItem(
      work: work,
      layers: const <ComboScope, int>{ComboScope.mediaType: 2},
      listedNames: const <int, String>{1: 'Default', 2: 'Video'},
      defaultName: 'Default',
      onOpen: () => opened++,
    );
    expect(item, isNotNull);
    expect(
      item!.label,
      t.profile_combo_work_menu_item(
        source: t.profile_combo_source_layer(
          layer: comboLayerLabel(ComboScope.mediaType),
          name: 'Video',
        ),
      ),
    );
    item.onPressed!();
    expect(opened, 1);
  });

  test('只有一份配置但作品上直接拆过（匿名组合）时也出现', () {
    expect(
      workComboToolbarItem(
        work: work,
        layers: const <ComboScope, int>{ComboScope.work: 9},
        listedNames: const <int, String>{1: 'Default'},
        defaultName: 'Default',
        onOpen: () {},
      ),
      isNotNull,
    );
  });
}
