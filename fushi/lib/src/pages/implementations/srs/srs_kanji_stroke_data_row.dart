/// 外观页「汉字笔顺」下面的数据状态行（拍板台 MrB2IVwbj_）：没下载 / 下载中（进度、取消）/
/// 失败（原因、重试）/ 已就绪。下载本身归全应用的 `ModelAssetManager`，离开页面照跑。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/kanji_stroke_data_asset.dart';
import 'package:fushi/src/srs/kanji_stroke_library.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

/// 见文件头。
class SrsKanjiStrokeDataRow extends ConsumerStatefulWidget {
  const SrsKanjiStrokeDataRow({super.key});

  @override
  ConsumerState<SrsKanjiStrokeDataRow> createState() =>
      _SrsKanjiStrokeDataRowState();
}

class _SrsKanjiStrokeDataRowState extends ConsumerState<SrsKanjiStrokeDataRow> {
  late final KanjiStrokeLibrary _library = ref.read(kanjiStrokeLibraryProvider);

  @override
  void initState() {
    super.initState();
    // 首次进来读一次就绪状态（库只在被问到时读盘）。
    unawaited(
      _library.isReady().then((bool _) {
        if (mounted) setState(() {});
      }),
    );
  }

  void _download() => unawaited(
    _library.ensure().drain<void>().catchError((Object _) {
      // 原因由管理器记在 lastError，本行据此显示。
    }),
  );

  String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _library,
    builder: (BuildContext context, Widget? _) {
      final ModelAssetProgress? progress = _library.progress;
      final String? error = _library.lastError;
      final bool ready = _library.readyHint ?? false;
      final String size = _mb(kKanjiVgManifest.bytes);
      final String subtitle;
      Widget? trailing;
      if (_library.installing) {
        subtitle = t.srs_kanji_strokes_data_downloading(
          percent: ((progress?.fraction ?? 0) * 100).round(),
        );
        trailing = FushiTextButton(
          key: const ValueKey<String>('srs-kanji-strokes-data-cancel'),
          onPressed: () => unawaited(_library.cancel()),
          child: Text(t.cancel),
        );
      } else if (ready) {
        subtitle = t.srs_kanji_strokes_data_ready(
          version: kKanjiVgManifest.release,
        );
        trailing = FushiTextButton(
          key: const ValueKey<String>('srs-kanji-strokes-data-delete'),
          onPressed: () => unawaited(_library.delete()),
          child: Text(t.dialog_delete),
        );
      } else if (error != null) {
        subtitle = t.srs_kanji_strokes_data_failed(reason: error);
        trailing = FushiTextButton(
          key: const ValueKey<String>('srs-kanji-strokes-data-retry'),
          onPressed: _download,
          child: Text(t.retry),
        );
      } else {
        subtitle = t.srs_kanji_strokes_data_missing(size: size);
        trailing = FushiTextButton(
          key: const ValueKey<String>('srs-kanji-strokes-data-download'),
          onPressed: _download,
          child: Text(t.srs_kanji_strokes_data_download),
        );
      }
      return AdaptiveSettingsRow(
        key: const ValueKey<String>('srs-kanji-strokes-data'),
        title: t.srs_kanji_strokes_data,
        subtitle: subtitle,
        animateSubtitle: true,
        subtitleMaxLines: 3,
        trailing: trailing,
      );
    },
  );
}
