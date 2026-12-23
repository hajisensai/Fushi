/// 媒体检查：复习媒体目录的只读盘点与预览——没人要的文件、卡片引用却不在的文件、不确定的文件，各占多少空间。
/// 归类规则见 fushi_engine `srs_media_inventory.dart`。**本页没有删除**：看完结论之后怎么处理由用户决定。
library;

import 'dart:io';

import 'package:fushi_engine/srs/srs_media_inventory.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';

/// 能直接出缩略图的扩展名（Flutter 自带解码器认的）。
const Set<String> _kThumbnailExtensions = <String>{
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'bmp',
};
const Set<String> _kAudioExtensions = <String>{
  'mp3',
  'm4a',
  'aac',
  'ogg',
  'opus',
  'oga',
  'wav',
  'flac',
};

class SrsMediaCheckPage extends StatefulWidget {
  const SrsMediaCheckPage({required this.take, required this.media, super.key});

  /// 盘一遍（打开页面与每次「重新检查」各一次）。
  final Future<SrsMediaInventory> Function() take;

  /// 出缩略图用；null = 只给类型图标。
  final SrsMediaStore? media;

  @override
  State<SrsMediaCheckPage> createState() => _SrsMediaCheckPageState();
}

class _SrsMediaCheckPageState extends State<SrsMediaCheckPage> {
  late Future<SrsMediaInventory> _inventory = widget.take();

  void _again() => setState(() {
    _inventory = widget.take();
  });

  @override
  Widget build(BuildContext context) => FutureBuilder<SrsMediaInventory>(
    future: _inventory,
    builder: (BuildContext context, AsyncSnapshot<SrsMediaInventory> state) {
      final bool busy = state.connectionState != ConnectionState.done;
      return FushiPageScaffold(
        title: t.srs_media_check_title,
        actions: <Widget>[
          FushiIconButton(
            key: const ValueKey<String>('srs-media-check-again'),
            icon: FushiIcons.refresh,
            tooltip: t.srs_media_check_again,
            enabled: !busy,
            onTap: _again,
          ),
        ],
        body: Builder(
          builder: (BuildContext context) => busy
              ? const SafeArea(bottom: false, child: FushiLoadingView())
              : _buildBody(context, state),
        ),
      );
    },
  );

  Widget _buildBody(
    BuildContext context,
    AsyncSnapshot<SrsMediaInventory> state,
  ) {
    final SrsMediaInventory? inventory = state.data;
    if (inventory == null) {
      return SafeArea(
        bottom: false,
        child: Center(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.error,
            tone: FushiPlaceholderTone.error,
            message: t.error_load_failed,
            detail: '${state.error}',
          ),
        ),
      );
    }
    if (inventory.total.files == 0 && inventory.missing.isEmpty) {
      return SafeArea(
        bottom: false,
        child: Center(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.image,
            message: t.srs_media_check_empty,
          ),
        ),
      );
    }
    final List<WidgetBuilder> rows = _rows(inventory, widget.media);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiEntranceScope(
      child: ListView.builder(
        padding: withBottomSafeInset(
          context,
          EdgeInsets.fromLTRB(
            tokens.spacing.page,
            tokens.spacing.gap + MediaQuery.paddingOf(context).top,
            tokens.spacing.page,
            tokens.spacing.section,
          ),
        ),
        itemCount: rows.length,
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int i) => rows[i](context),
        ),
      ),
    );
  }

  /// 整页拍平成一个惰性列表：未引用 / 不确定可能各有几万个文件。
  List<WidgetBuilder> _rows(
    SrsMediaInventory v,
    SrsMediaStore? store,
  ) => <WidgetBuilder>[
    (BuildContext context) => FushiInlineNotice(
      key: const ValueKey<String>('srs-media-check-read-only'),
      message: t.srs_media_check_read_only,
    ),
    for (final SrsMediaUnreadableSource s in v.unreadable)
      (BuildContext context) => Padding(
        padding: EdgeInsets.only(
          top: FushiDesignTokens.of(context).spacing.gap,
        ),
        child: FushiInlineNotice(
          severity: FushiNoticeSeverity.warning,
          message: t.srs_media_check_unreadable(
            source: s.label,
            reason: '${s.error}',
          ),
        ),
      ),
    ..._summary(v),
    ..._section(
      key: 'unreferenced',
      title: t.srs_media_check_unreferenced,
      files: v.unreferenced.length,
      bytes: SrsMediaInventory.bytesOf(v.unreferenced),
      empty: t.srs_media_check_unreferenced_none,
      row: (int i) => _fileRow(v.unreferenced[i], store),
    ),
    if (v.uncertain.isNotEmpty)
      ..._section(
        key: 'uncertain',
        title: t.srs_media_check_uncertain,
        files: v.uncertain.length,
        bytes: SrsMediaInventory.bytesOf(
          v.uncertain.map(((SrsMediaInventoryFile, SrsMediaDoubt) e) => e.$1),
        ),
        row: (int i) => _fileRow(
          v.uncertain[i].$1,
          store,
          note: _doubtText(v.uncertain[i].$2),
        ),
      ),
    if (v.missing.isNotEmpty)
      ..._section(
        key: 'missing',
        title: t.srs_media_check_missing,
        files: v.missing.length,
        row: (int i) => FushiListItem(
          leading: const FushiListLeadingIcon(
            FushiIcons.brokenImage,
            tone: FushiCardTone.neutral,
          ),
          title: Text(v.missing[i]),
          subtitle: Text(t.srs_media_check_missing_hint),
        ),
      ),
  ];

  List<WidgetBuilder> _summary(SrsMediaInventory v) {
    final List<(String, String, SrsMediaTally)> lines =
        <(String, String, SrsMediaTally)>[
          ('total', t.srs_media_check_total, v.total),
          ('used', t.srs_media_check_used, v.used),
          for (final MapEntry<SrsMediaKeeper, SrsMediaTally> e
              in v.kept.entries)
            if (e.value.files > 0)
              ('kept-${e.key.name}', _keeperText(e.key), e.value),
          if (v.cache.files > 0) ('cache', t.srs_media_check_cache, v.cache),
        ];
    return <WidgetBuilder>[
      (BuildContext context) =>
          FushiSectionTitle.group(t.srs_media_check_summary),
      for (int i = 0; i < lines.length; i++)
        (BuildContext context) => FushiGroupedListItem(
          key: ValueKey<String>('srs-media-check-${lines[i].$1}'),
          index: i,
          count: lines.length,
          child: FushiListItem(
            density: srsListDensityOf(context),
            title: Text(lines[i].$2),
            subtitle: SrsMetaLine(<String>[
              t.srs_media_check_files(n: lines[i].$3.files),
              FushiByteFormat.bytes(lines[i].$3.bytes),
            ]),
          ),
        ),
    ];
  }

  List<WidgetBuilder> _section({
    required String key,
    required String title,
    required int files,
    required Widget Function(int index) row,
    int? bytes,
    String? empty,
  }) => <WidgetBuilder>[
    (BuildContext context) => FushiSectionTitle.group(
      SrsMetaLine.join(<String>[
        title,
        if (files > 0) t.srs_media_check_files(n: files),
        if (files > 0 && bytes != null) FushiByteFormat.bytes(bytes),
      ]),
      key: ValueKey<String>('srs-media-check-$key'),
    ),
    if (files == 0 && empty != null)
      (BuildContext context) => FushiGroupedListItem(
        index: 0,
        count: 1,
        child: FushiListItem(title: Text(empty)),
      ),
    for (int i = 0; i < files; i++)
      (BuildContext context) => FushiGroupedListItem(
        key: ValueKey<String>('srs-media-check-$key-$i'),
        index: i,
        count: files,
        child: row(i),
      ),
  ];

  Widget _fileRow(
    SrsMediaInventoryFile f,
    SrsMediaStore? store, {
    String? note,
  }) => FushiListItem(
    leading: _FilePreview(file: f, store: store),
    title: Text(f.name),
    subtitle: SrsMetaLine(<String>[
      FushiByteFormat.bytes(f.bytes),
      srsFormatMoment(f.modifiedMs),
      ?note,
    ]),
  );

  static String _keeperText(SrsMediaKeeper k) => switch (k) {
    SrsMediaKeeper.deletedNote => t.srs_media_check_kept_deleted_note,
    SrsMediaKeeper.history => t.srs_media_check_kept_history,
    SrsMediaKeeper.syncQueue => t.srs_media_check_kept_sync_queue,
    SrsMediaKeeper.draft => t.srs_media_check_kept_draft,
    SrsMediaKeeper.restorePoint => t.srs_media_check_kept_restore_point,
  };

  static String _doubtText(SrsMediaDoubt d) => switch (d) {
    SrsMediaDoubt.unrecognizedName => t.srs_media_check_doubt_name,
    SrsMediaDoubt.recent => t.srs_media_check_doubt_recent,
    SrsMediaDoubt.unreadableSource => t.srs_media_check_doubt_unreadable,
  };
}

/// 图片出缩略图，别的给类型图标。内容层，与设计系统无关（圆角取公共 token）。
class _FilePreview extends StatelessWidget {
  const _FilePreview({required this.file, required this.store});

  final SrsMediaInventoryFile file;
  final SrsMediaStore? store;

  @override
  Widget build(BuildContext context) {
    final String ext = SrsMediaStore.extensionOf(file.name);
    final Widget icon = FushiListLeadingIcon(
      _kThumbnailExtensions.contains(ext)
          ? FushiIcons.image
          : _kAudioExtensions.contains(ext)
          ? FushiIcons.audio
          : FushiIcons.file,
      tone: FushiCardTone.neutral,
    );
    final File? image = _kThumbnailExtensions.contains(ext)
        ? store?.resolve(file.name)
        : null;
    if (image == null) return icon;
    return ClipRRect(
      borderRadius: FushiDesignTokens.of(context).radii.controlRadius,
      child: Image.file(
        image,
        width: 40,
        height: 40,
        fit: BoxFit.cover,
        cacheWidth: 120,
        errorBuilder: (_, _, _) => icon,
      ),
    );
  }
}
