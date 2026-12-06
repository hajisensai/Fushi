import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/creator/enhancement.dart';
import 'package:fushi/src/creator/fields/sentence_field.dart';
import 'package:fushi/src/creator/fields/term_field.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/creator/creator_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/lookup/popup_dictionary_entry.dart';

/// An enhancement used to pick an appropriate term from a text field easily.
class TextSegmentationEnhancement extends Enhancement {
  /// Initialise this enhancement with the hardset parameters.
  TextSegmentationEnhancement({required super.field})
    : super(
        uniqueKey: key,
        label: 'Text Segmentation',
        description: 'Search or select a new term from segmented text.',
        icon: Icons.account_tree_outlined,
      );

  /// Used to identify this enhancement and to allow a constant value for the
  /// default mappings value of [AnkiMapping].
  static const String key = 'text_segmentation';

  @override
  String getLocalisedLabel(AppModel appModel) =>
      t.creator_enhancement_text_segmentation;

  @override
  Future<void> enhanceCreatorParams({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required EnhancementTriggerCause cause,
  }) async {
    String sourceText = creatorModel.getFieldController(field).text;

    if (sourceText.trim().isEmpty) {
      FushiToast.show(
        msg: t.no_text,
        toastLength: Toast.LENGTH_SHORT,
        gravity: ToastGravity.BOTTOM,
        severity: ToastSeverity.error,
      );
      return;
    }

    final PopupDictionaryEntry popupDictionary = ref.read(
      popupDictionaryEntryProvider,
    );
    await appModel.openTextSegmentationDialog(
      sourceText: sourceText,
      onSearch: (selection) {
        if (field is SentenceField) {
          creatorModel.setSentenceAndCloze(selection);
        }
        popupDictionary.openPopupDictionaryLookup(
          searchTerm: selection.textInside,
        );
      },
      onSelect: (selection) {
        if (field is SentenceField) {
          creatorModel.setSentenceAndCloze(selection);
        }
        creatorModel.getFieldController(TermField.instance).text =
            selection.textInside;
        Navigator.pop(context);
      },
    );
  }
}
