import 'dart:io';

import 'package:external_app_launcher/external_app_launcher.dart';
import 'package:fushi_anki/fushi_anki.dart' show activeAnkiDroidPackageOrMain;
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

class AnkiIntegration {
  static const MethodChannel methodChannel = FushiChannels.anki;

  Future<void> requestPermissions() async {
    if (!Platform.isAndroid) return;
    await methodChannel.invokeMethod('requestAnkidroidPermissions');
  }

  Future<void> showApiMessage(BuildContext? ctx) async {
    await requestPermissions();
    if (ctx == null || !ctx.mounted) return;
    await showAppDialog(
      context: ctx,
      builder: (context) => AnkiApiMessageDialog(
        onLaunch: () async {
          final navigator = Navigator.of(context);
          if (Platform.isAndroid) {
            await LaunchApp.openApp(
              androidPackageName: await activeAnkiDroidPackageOrMain(
                methodChannel,
              ),
              openStore: true,
            );
          }
          navigator.pop();
        },
      ),
    );
  }

  Future<List<String>> getDecks(BuildContext? ctx) async {
    try {
      Map<dynamic, dynamic> result = await methodChannel.invokeMethod(
        'getDecks',
      );
      List<String> decks = result.values.toList().cast<String>();
      decks.sort((a, b) => a.compareTo(b));
      return decks;
    } catch (e) {
      if (ctx != null && ctx.mounted) await showApiMessage(ctx);
      rethrow;
    }
  }

  Future<List<String>> getModelList(BuildContext? ctx) async {
    try {
      Map<dynamic, dynamic> result = await methodChannel.invokeMethod(
        'getModelList',
      );
      List<String> models = result.values.toList().cast<String>();
      models.sort((a, b) => a.compareTo(b));
      return models;
    } catch (e) {
      if (ctx != null && ctx.mounted) await showApiMessage(ctx);
      rethrow;
    }
  }

  Future<List<String>> getFieldList(String model, BuildContext? ctx) async {
    try {
      return List<String>.from(
        await methodChannel.invokeMethod('getFieldList', <String, dynamic>{
          'model': model,
        }),
      );
    } catch (e) {
      if (ctx != null && ctx.mounted) showApiMessage(ctx);
      rethrow;
    }
  }
}

@visibleForTesting
class AnkiApiMessageDialog extends StatelessWidget {
  const AnkiApiMessageDialog({required this.onLaunch, super.key});

  final VoidCallback onLaunch;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 460,
      maxHeightFactor: 0.78,
      child: FushiModalSheetFrame(
        title: t.error_ankidroid_api,
        leadingIcon: Icons.error_outline,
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
        body: Text(
          t.error_ankidroid_api_content,
          style: tokens.type.listSubtitle,
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            adaptiveDialogAction(
              context: context,
              child: Text(t.dialog_close),
              onPressed: () => Navigator.pop(context),
            ),
            adaptiveDialogAction(
              context: context,
              child: Text(t.dialog_launch_ankidroid),
              onPressed: onLaunch,
            ),
          ],
        ),
      ),
    );
  }
}
