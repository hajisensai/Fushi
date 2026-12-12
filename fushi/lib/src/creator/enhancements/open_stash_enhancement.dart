import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/creator/enhancement.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/creator/creator_model.dart';
import 'package:fushi/src/lookup/popup_dictionary_entry.dart';

/// An enhancement used to view and manage the Stash.
///
/// HBK-AUDIT-079: file renamed from pick_from_stash_enhancement.dart to match
/// this class name and its `open_stash` key.
class OpenStashEnhancement extends Enhancement {
  /// Initialise this enhancement with the hardset parameters.
  OpenStashEnhancement({required super.field})
    : super(
        uniqueKey: key,
        label: 'Open Stash',
        description: 'View and manage previously stashed text.',
        icon: Icons.collections_bookmark_outlined,
      );

  /// Used to identify this enhancement and to allow a constant value for the
  /// default mappings value of [AnkiMapping].
  static const String key = 'open_stash';

  @override
  String getLocalisedLabel(AppModel appModel) =>
      t.creator_enhancement_open_stash;

  @override
  Future<void> enhanceCreatorParams({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required EnhancementTriggerCause cause,
  }) async {
    final PopupDictionaryEntry popupDictionary = ref.read(
      popupDictionaryEntryProvider,
    );
    appModel.openStash(
      onSelect: (selection) {
        creatorModel.getFieldController(field).text = selection;
      },
      onSearch: (selection) {
        popupDictionary.openPopupDictionaryLookup(searchTerm: selection);
      },
    );
  }
}
