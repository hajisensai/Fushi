#ifndef RUNNER_CAPTION_IDLE_REVEAL_H_
#define RUNNER_CAPTION_IDLE_REVEAL_H_

// 游戏台词浮窗「平时收起，鼠标移上去才显示」（拍板台 JnKf8WFk7T）的状态机：给出此刻该用
// 多大的不透明度画。不碰窗口、不碰时钟，时间由调用方传进来。

#include <algorithm>
#include <cstdint>

namespace fushi {

// 取值与 Dart 偏好 `gal_hook_text_idle_mode` 一致。
enum class CaptionIdleMode { kOff = 0, kDim = 1, kHide = 2 };

inline CaptionIdleMode CaptionIdleModeFromInt(int value) {
  return value == 1   ? CaptionIdleMode::kDim
         : value == 2 ? CaptionIdleMode::kHide
                      : CaptionIdleMode::kOff;
}

class CaptionIdleReveal {
 public:
  // 浮窗刚出来（或刚打开这个设置）时先完整亮这么久：让人看见它在哪，再收起。
  static constexpr uint64_t kIntroMs = 2500;
  // 鼠标移开、查词卡关掉之后再留这么久，擦着边缘移动时不会一闪一闪。
  static constexpr uint64_t kLingerMs = 600;
  static constexpr float kDimOpacity = 0.25f;

  // |enter_ms| 显示、|exit_ms| 收起的淡变时长；0 = 直接到位（减弱动态 / 墨水屏）。
  void Configure(CaptionIdleMode mode, int enter_ms, int exit_ms,
                 uint64_t now) {
    enter_ms_ = static_cast<uint64_t>(std::max(0, enter_ms));
    exit_ms_ = static_cast<uint64_t>(std::max(0, exit_ms));
    if (mode == mode_) return;
    mode_ = mode;
    keep_until_ms_ = now + kIntroMs;
  }

  // 浮窗从隐藏变成显示：从完整显示开始，过了 kIntroMs 才收起。
  void OnShown(uint64_t now) {
    keep_until_ms_ = now + kIntroMs;
    from_ = target_ = 1.0f;
    changed_at_ms_ = now;
  }

  // 按现在的情况定目标。|held| = 不管鼠标在哪都不能收（正在拖动、查词卡开着、有提示要
  // 看）。返回 true 表示目标变了，要从现在起逐帧重画到 Animating() 为 false。
  bool Update(uint64_t now, bool cursor_inside, bool held) {
    if (cursor_inside || held) {
      keep_until_ms_ = std::max(keep_until_ms_, now + kLingerMs);
    }
    const float target =
        mode_ == CaptionIdleMode::kOff || now < keep_until_ms_ ? 1.0f
        : mode_ == CaptionIdleMode::kDim                       ? kDimOpacity
                                                               : 0.0f;
    if (target == target_) return false;
    from_ = Opacity(now);
    target_ = target;
    changed_at_ms_ = now;
    return true;
  }

  float Opacity(uint64_t now) const {
    const uint64_t duration = Duration();
    const uint64_t elapsed = now - changed_at_ms_;
    if (elapsed >= duration) return target_;
    const float t = static_cast<float>(elapsed) / static_cast<float>(duration);
    return from_ + (target_ - from_) * t;
  }

  bool Animating(uint64_t now) const {
    return now - changed_at_ms_ < Duration();
  }

 private:
  uint64_t Duration() const { return target_ > from_ ? enter_ms_ : exit_ms_; }

  CaptionIdleMode mode_ = CaptionIdleMode::kOff;
  uint64_t enter_ms_ = 0;
  uint64_t exit_ms_ = 0;
  uint64_t keep_until_ms_ = 0;
  float from_ = 1.0f;
  float target_ = 1.0f;
  uint64_t changed_at_ms_ = 0;
};

}  // namespace fushi

#endif  // RUNNER_CAPTION_IDLE_REVEAL_H_
