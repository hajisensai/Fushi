/// 小说阅读器（reader_fushi）「上次落盘的位置」基线：判一次进度采样是不是一次还没
/// 落盘的阅读移动（BUG-5630）。纯状态，与设计系统 / UI 无关。
///
/// 两个落库口共用这一个判据：
/// - 进度刷新的防抖保存（[shouldDebounceSave]）：同章、分数差 < [tolerance] 不算移动；
/// - 关书 / 退后台 / 进程退出的 flush（[shouldFlush]）：基线还是**开书落点**时按同一
///   容差判；本会话已经落过盘后照常交给仓储写（仓储自己比对落库三列，原样不写）。
///
/// 开书从已存位置恢复时，那个位置就是「已落盘」基线（[adoptLanding]）：只打开、不翻页
/// 不算一次阅读，不写进度、不换 `updatedAt`（阅读位置跨设备按它新者胜，书架最近阅读
/// 也按它排）。恢复落定后实时量出来的位置会因重排 / 字体缩放 settle 与存档差一点点，
/// 容差吸收这种漂移；flush 也用它，否则关书时把漂移后的同一位置当成移动写回去。书签 /
/// 有声书句位 / 首次打开（没有存档）的落点是导航或新位置，不当基线（[reset]），照常落盘。
class ReaderSavedPositionBaseline {
  /// 同章分数差小于它不算移动（与旧防抖判据同值：千分之一章）。
  static const double tolerance = 0.001;

  int _section = -1;
  double _progress = -1;
  bool _isLanding = false;

  /// 基线所在章；-1 = 没有基线（下一次采样必落盘）。
  int get section => _section;

  /// 基线的章内分数。
  double get progress => _progress;

  /// 基线是不是开书落点（本会话还没落过盘）。
  bool get isLanding => _isLanding;

  /// 开书落在已存位置：把它当成已落盘。
  void adoptLanding({required int section, required double progress}) {
    _section = section;
    _progress = progress;
    _isLanding = true;
  }

  /// 落点不是已存位置（书签跳转 / 有声书句位 / 没有存档）：清掉基线，下一次采样落盘。
  void reset() {
    _section = -1;
    _progress = -1;
    _isLanding = false;
  }

  /// 刚把 [section] / [progress] 交给仓储落盘。
  void markSaved({required int section, required double progress}) {
    _section = section;
    _progress = progress;
    _isLanding = false;
  }

  /// [section] / [progress] 与基线同章且分数差在容差内。
  bool isNear({required int section, required double progress}) =>
      section == _section && (progress - _progress).abs() < tolerance;

  /// 进度刷新的这次采样要不要进防抖保存。
  bool shouldDebounceSave({required int section, required double progress}) =>
      !isNear(section: section, progress: progress);

  /// 关书 / 退后台 / 进程退出时要不要把最新采样落盘。
  bool shouldFlush({required int section, required double progress}) =>
      !_isLanding || !isNear(section: section, progress: progress);
}
