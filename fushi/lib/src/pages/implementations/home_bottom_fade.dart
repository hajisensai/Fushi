import 'package:material_ui/material_ui.dart';

/// 手机内容底部渐隐：从底栏上沿（底部 [inset] = 悬浮底栏 + 安全区）起
/// 渐到透明，到底栏中线全透明——内容滑到底栏下面时淡出，不被拦腰硬切。渐隐
/// 只落在底栏占的那一段里；列表末尾本来就留了 [inset] + 间距的空白，静止在
/// 底部时最后一块完全不受影响。
LinearGradient homeBottomFadeGradient({
  required double height,
  required double inset,
}) {
  if (height <= 0) {
    return const LinearGradient(colors: <Color>[Colors.white, Colors.white]);
  }
  final double end = ((height - inset * 0.5) / height).clamp(0.0, 1.0);
  final double start = ((height - inset) / height).clamp(0.0, end);
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: const <Color>[Colors.white, Colors.white, Color(0x00FFFFFF)],
    stops: <double>[0, start, end],
  );
}
