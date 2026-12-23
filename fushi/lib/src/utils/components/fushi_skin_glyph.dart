import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:material_ui/material_ui.dart';

/// 面板里原来直接写 [Icon] 的图标（音乐面板、浏览器字幕面板共用）：M3E 照旧是同一个 [Icon]（不补可变字体
/// 轴值，像素不变），Apple 换成 [FushiIcon] 的 SF 字形。
class FushiSkinGlyph extends StatelessWidget {
  const FushiSkinGlyph(this.icon, {super.key, this.size, this.color});

  final IconData icon;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: (BuildContext context) => Icon(icon, size: size, color: color),
    apple: (BuildContext context) => FushiIcon(icon, size: size, color: color),
  );
}
