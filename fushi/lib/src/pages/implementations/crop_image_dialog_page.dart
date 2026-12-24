import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crop_image/crop_image.dart';
import 'package:fushi_core/fushi_core.dart' show scratchSessionDirectory;
import 'package:path/path.dart' as p;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// The content of the dialog when using the crop image enhancement.
///
/// 普通 [StatefulWidget]，不挂 `BasePage`：对话框不读 AppModel / CreatorModel，
/// 挂上 BasePage 只会把它（以及只为裁剪 import 它的横幅面板等）拖进 AppModel 的
/// import 环（`test/build/import_cycle_guard_test.dart`）。
class CropImageDialogPage extends StatefulWidget {
  /// Create an instance of this page.
  const CropImageDialogPage({
    required this.imageFile,
    required this.onCrop,
    this.aspectRatio,
    this.maxDimension,
    super.key,
  });

  /// Initial file.
  final File imageFile;

  /// On crop action.
  final Function(File) onCrop;

  /// 锁定裁剪框宽高比；null = 自由裁剪。
  ///
  /// 应用图标传 1：图标最终是按正方形渲染的，自由裁出来的长条会被系统拉伸变形，
  /// 用户以为自己裁歪了。
  final double? aspectRatio;

  /// 源图解码与裁剪输出的长边上限（像素）；null = 原分辨率。
  ///
  /// 应用图标最终只用到几百像素，按原分辨率解码 + 全尺寸裁剪 + PNG 编码 +
  /// 整张交给原生，在低内存手机上整段峰值过高（BUG-3601）。
  final int? maxDimension;

  @override
  State<CropImageDialogPage> createState() => _CropImageDialogPageState();
}

class _CropImageDialogPageState extends State<CropImageDialogPage>
    with StateResourceScope<CropImageDialogPage> {
  late final CropController _controller = CropController(
    aspectRatio: widget.aspectRatio,
  );
  late final ImageProvider _provider = cropSourceImageProvider(
    widget.imageFile,
    maxDimension: widget.maxDimension,
  );

  /// BUG-2496：[CropImage] 只拿传入 `Image` 的 provider 自己 `resolve`，从不把那个
  /// `Image` 挂进树，所以 `errorBuilder` 在这里是死代码；它自己挂的监听器又没有
  /// `onError`——坏文件（截断/非图片字节）解码失败时 completer 上没有任何错误监听者，
  /// 只能走 `FlutterError.reportError` 变成致命错误，裁剪框还永远转圈。这里由对话框
  /// 自己在同一个 completer 上挂带 `onError` 的监听者接住：留诊断痕迹、切成占位、
  /// 禁用「裁剪」。
  late final ImageStreamListener _decodeListener = ImageStreamListener(
    _onDecoded,
    onError: _onDecodeError,
  );
  Object? _decodeError;

  /// 源图解出来了没有：[CropController] 在那之前没有位图，裁剪会撞空值断言，「裁剪」
  /// 先不可点。
  bool _decoded = false;

  @override
  void initState() {
    super.initState();
    final ImageStream stream = _provider.resolve(ImageConfiguration.empty);
    stream.addListener(_decodeListener);
    onTeardown(() => stream.removeListener(_decodeListener));
  }

  void _onDecoded(ImageInfo info, bool synchronousCall) {
    info.dispose();
    if (_decoded || !mounted) return;
    setState(() => _decoded = true);
  }

  void _onDecodeError(Object error, StackTrace? stack) {
    ErrorLogService.instance.logDiagnostic(
      'CropImageDialogPage.coverDecode',
      '${widget.imageFile.path}: $error',
    );
    if (!mounted) return;
    setState(() => _decodeError = error);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 720,
      maxHeightFactor: 0.86,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.creator_enhancement_crop_image,
        leadingIcon: FushiIcons.image,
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
        body: SizedBox(width: double.maxFinite, child: buildContent()),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: actions,
        ),
      ),
    );
  }

  List<Widget> get actions => [buildCancelButton(), buildCropButton()];

  Widget buildContent() {
    if (_decodeError != null) {
      // M3E 错误态：errorContainer 色块图标 + 说明（坏文件 / 非图片字节）。
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.brokenImage,
          message: t.creator_crop_image_unreadable,
          tone: FushiPlaceholderTone.error,
        ),
      );
    }
    // 裁剪画布放进 M3E 卡片圆角（20）的中性色块里，与对话框面板分出层级；
    // 网格线用主色，拖动把手更醒目。
    return ClipRRect(
      borderRadius: FushiM3eShape.cardRadius,
      child: ColoredBox(
        color: fushiNeutralBlockColor(context),
        child: Padding(
          padding: EdgeInsets.all(FushiDesignTokens.of(context).spacing.gap),
          child: Center(
            child: CropImage(
              minimumImageSize: 25,
              gridColor: Theme.of(context).colorScheme.primary,
              controller: _controller,
              image: Image(image: _provider),
            ),
          ),
        ),
      ),
    );
  }

  Widget buildCropButton() {
    return adaptiveDialogAction(
      context: context,
      isDefaultAction: true,
      onPressed: _decoded && _decodeError == null ? executeCrop : null,
      child: Text(t.dialog_crop),
    );
  }

  Widget buildCancelButton() {
    return adaptiveDialogAction(
      context: context,
      child: Text(t.dialog_cancel),
      onPressed: () => Navigator.pop(context),
    );
  }

  void executeCrop() async {
    final navigator = Navigator.of(context);
    ui.Image croppedImage = await _controller.croppedBitmap(
      maxSize: widget.maxDimension?.toDouble(),
    );
    ByteData? data = await croppedImage.toByteData(
      format: ui.ImageByteFormat.png,
    );
    Uint8List bytes = data!.buffer.asUint8List();

    final File imageFile = _newCropFile()..writeAsBytesSync(bytes);

    widget.onCrop(imageFile);
    navigator.pop();
  }
}

/// 裁剪对话框的源图：给了 [maxDimension] 就按长边上限等比解码（不放大），
/// 否则原图。
ImageProvider<Object> cropSourceImageProvider(File file, {int? maxDimension}) {
  final FileImage source = FileImage(file);
  if (maxDimension == null) return source;
  return ResizeImage(
    source,
    width: maxDimension,
    height: maxDimension,
    policy: ResizeImagePolicy.fit,
    allowUpscaling: false,
  );
}

int _cropSerial = 0;

/// 这次裁剪自己的在途文件（进程会话临时目录里，名字不重复）。
///
/// 每次一份、互不覆盖：上一次裁好的可能还被制卡编辑器拿着（到导出才读），别处再裁一张不能
/// 把它删掉。
File _newCropFile() => File(
  p.join(
    scratchSessionDirectory().path,
    'fushi_crop_${DateTime.now().microsecondsSinceEpoch}_${_cropSerial++}',
  ),
);

/// 裁好的文件用完了：删掉。删不掉的不算失败，进程退出后随会话临时目录回收。
Future<void> discardCroppedImage(File cropped) async {
  try {
    await cropped.delete();
  } on FileSystemException catch (e) {
    ErrorLogService.instance.logDiagnostic('CropImageDialogPage.discard', '$e');
  }
}

/// 弹出裁剪对话框，返回裁好的文件；用户取消返回 null。
///
/// 返回的文件归调用方：每次都是新的一份，用完由调用方 [discardCroppedImage]。
///
/// [CropImageDialogPage] 本身是回调式的（`onCrop` + 自己 pop），三个调用点各写一遍
/// 「用局部变量接住回调结果」很容易漏掉取消分支。这里收敛成一个 Future 接口。
Future<File?> showCropImageDialog(
  BuildContext context,
  File source, {
  double? aspectRatio,
  int? maxDimension,
}) async {
  File? cropped;
  await showAppDialog<void>(
    context: context,
    builder: (_) => CropImageDialogPage(
      imageFile: source,
      aspectRatio: aspectRatio,
      maxDimension: maxDimension,
      onCrop: (File file) => cropped = file,
    ),
  );
  return cropped;
}
