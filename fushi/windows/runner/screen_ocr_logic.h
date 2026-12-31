#ifndef RUNNER_SCREEN_OCR_LOGIC_H_
#define RUNNER_SCREEN_OCR_LOGIC_H_

// 桌面应用外悬浮球「截屏识字」与 Windows 系统 OCR 的纯逻辑（无 Win32 / WinRT 调用），
// 契约：docs/specs/2026-09-30-desktop-system-floating-ball.md「截屏识字」。
// 抽成头文件是为了随每次 runner 构建跑一遍（tests/screen_ocr_logic_test.cpp）：
// 词拼接规则错了 Dart 拿到的行文本就和截图对不上（查的后缀错位），识别语言挑错了
// 就是「明明装了日语却报没装」，提示条 / 关闭钮的命中错了就是点关闭却查了词。

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace fushi {
namespace screen_ocr {

struct RectD {
  double left = 0;
  double top = 0;
  double right = 0;
  double bottom = 0;

  double Width() const { return right - left; }
  double Height() const { return bottom - top; }
  bool HasArea() const { return right > left && bottom > top; }
  bool Contains(double x, double y) const {
    return x >= left && x < right && y >= top && y < bottom;
  }
};

// ── OCR 结果整形 ───────────────────────────────────────────────────────────

// Windows OCR 把日文 / 中文按词（常常是逐字）拆成 OcrWord，OcrLine.Text 在每个词之间
// 插空格（「日 本 語」）。行文本自己拼：交界两侧都是无空格分词脚本（中日文 / 假名 /
// 全角标点 / 泰老缅高棉 / 扩展区汉字）时直接相连，否则插一个空格（拉丁、天城文、谚文、
// 西里尔等空格分词脚本，以及日英混排边界都保留空格）。按交界字符而不是整词判断，
// 「AI技術」「技術AI」这种混写词也拼得对。
inline bool IsSpaceFreeScriptUnit(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return (c >= 0x2E80 && c <= 0x30FF) ||  // CJK 部首 / 标点 / 平片假名
         (c >= 0x3100 && c <= 0x312F) ||  // 注音符号
         (c >= 0x3190 && c <= 0x31FF) ||  // 汉文 / 扩展假名（排除谚文 3130-318F）
         (c >= 0x3200 && c <= 0x9FFF) ||  // 圈符 / CJK 扩展 A / 汉字
         (c >= 0xF900 && c <= 0xFAFF) ||  // CJK 兼容汉字
         (c >= 0xFE10 && c <= 0xFE1F) ||  // 竖排标点
         (c >= 0xFE30 && c <= 0xFE6F) ||  // CJK 兼容形式 / 小写变体
         (c >= 0xFF00 && c <= 0xFF9F) ||  // 全角 ASCII / 标点 / 半角片假名（排除半角谚文 FFA0-FFDC）
         (c >= 0xFFE0 && c <= 0xFFEF) ||  // 全角符号
         (c >= 0x0E00 && c <= 0x0EFF) ||  // 泰文 / 老挝文
         (c >= 0x1000 && c <= 0x109F) ||  // 缅甸文
         (c >= 0x1780 && c <= 0x17FF) ||  // 高棉文
         (c >= 0xD800 && c <= 0xDFFF) ||  // Windows UTF-16 代理对（扩展区汉字等）
         (c >= 0x20000 && c <= 0x3FFFF);  // UTF-32（Linux）扩展区汉字
}

inline bool IsSharedOpeningQuote(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return c == 0x2018 ||  // ‘
         c == 0x201C;    // “
}

inline bool IsSharedClosingQuote(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return c == 0x2019 ||  // ’
         c == 0x201D;    // ”
}

inline bool IsSharedDashOrLeader(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return c == 0x2014 ||  // — EM DASH
         c == 0x2015 ||  // ― HORIZONTAL BAR
         c == 0x2025 ||  // ‥ TWO DOT LEADER
         c == 0x2026;    // … HORIZONTAL ELLIPSIS
}

// 中日文与拉丁 / 天城文共用的通用标点（省略号、破折号、参考号、弯引号）：
// 与 CJK 无缝相连，但不在「Wait… what」「“Hello” world」「है… तुम」里吞掉空格。
inline bool IsSharedCjkPunctuation(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return IsSharedDashOrLeader(unit) || IsSharedOpeningQuote(unit) ||
         IsSharedClosingQuote(unit) || c == 0x203B;  // ※ REFERENCE MARK
}

inline bool IsSpaceUnit(wchar_t unit) {
  return unit == L' ' || unit == L'\t' || unit == L'\r' || unit == L'\n' ||
         unit == 0x3000;  // 全角空格
}

inline std::optional<wchar_t> LastNonSharedPunct(const std::wstring& value) {
  for (size_t i = value.size(); i > 0; --i) {
    const wchar_t ch = value[i - 1];
    if (!IsSharedCjkPunctuation(ch)) {
      return ch;
    }
  }
  return std::nullopt;
}

inline std::optional<wchar_t> FirstNonSharedPunct(const std::wstring& value) {
  for (const wchar_t ch : value) {
    if (!IsSharedCjkPunctuation(ch)) {
      return ch;
    }
  }
  return std::nullopt;
}

inline bool NeedsSpaceBetween(const std::wstring& previous,
                              const std::wstring& next) {
  if (previous.empty() || next.empty()) {
    return false;
  }
  const wchar_t tail = previous.back();
  const wchar_t head = next.front();
  if (IsSpaceUnit(tail) || IsSpaceUnit(head)) {
    return false;
  }
  const bool tail_free = IsSpaceFreeScriptUnit(tail);
  const bool head_free = IsSpaceFreeScriptUnit(head);
  if (tail_free && head_free) {
    return false;
  }
  const bool tail_shared = IsSharedCjkPunctuation(tail);
  const bool head_shared = IsSharedCjkPunctuation(head);
  if (tail_shared && head_free) {
    if (IsSharedClosingQuote(tail)) {
      const auto anchor = LastNonSharedPunct(previous);
      return anchor.has_value() && !IsSpaceFreeScriptUnit(*anchor);
    }
    return false;
  }
  if (tail_free && head_shared) {
    if (IsSharedOpeningQuote(head)) {
      const auto anchor = FirstNonSharedPunct(next);
      return anchor.has_value() && !IsSpaceFreeScriptUnit(*anchor);
    }
    return false;
  }
  if (tail_shared && head_shared) {
    if (IsSharedDashOrLeader(tail) && IsSharedDashOrLeader(head)) {
      return false;
    }
    const auto prev_anchor = LastNonSharedPunct(previous);
    const auto next_anchor = FirstNonSharedPunct(next);
    if ((prev_anchor.has_value() && IsSpaceFreeScriptUnit(*prev_anchor)) ||
        (next_anchor.has_value() && IsSpaceFreeScriptUnit(*next_anchor))) {
      return false;
    }
  }
  return true;
}

// 同时记下每个词在拼好的行文本里的起点（UTF-16 码元下标，与 Dart String 下标同口径）；
// 空词记 -1。点字查词按词框定位被点的字（BUG-4367）：没有这张表就只能按字数等分
// 行框，日英混排 / 行内有空隙时点哪个字查的都是别的字。
inline std::wstring JoinOcrWordsWithOffsets(
    const std::vector<std::wstring>& words, std::vector<int>* offsets) {
  std::wstring joined;
  if (offsets != nullptr) {
    offsets->assign(words.size(), -1);
  }
  for (size_t i = 0; i < words.size(); ++i) {
    const std::wstring& word = words[i];
    if (word.empty()) {
      continue;
    }
    if (NeedsSpaceBetween(joined, word)) {
      joined.push_back(L' ');
    }
    if (offsets != nullptr) {
      (*offsets)[i] = static_cast<int>(joined.size());
    }
    joined += word;
  }
  return joined;
}

inline std::wstring JoinOcrWords(const std::vector<std::wstring>& words) {
  return JoinOcrWordsWithOffsets(words, nullptr);
}

// 行框 = 该行所有（有面积的）词框的并集；一个有效词框都没有时返回 nullopt。
inline std::optional<RectD> UnionOfRects(const std::vector<RectD>& rects) {
  std::optional<RectD> out;
  for (const RectD& r : rects) {
    if (!std::isfinite(r.left) || !std::isfinite(r.top) ||
        !std::isfinite(r.right) || !std::isfinite(r.bottom) || !r.HasArea()) {
      continue;
    }
    if (!out) {
      out = r;
      continue;
    }
    out->left = std::min(out->left, r.left);
    out->top = std::min(out->top, r.top);
    out->right = std::max(out->right, r.right);
    out->bottom = std::max(out->bottom, r.bottom);
  }
  return out;
}

// ── 识别语言 ───────────────────────────────────────────────────────────────

inline wchar_t AsciiLower(wchar_t c) {
  return (c >= L'A' && c <= L'Z') ? static_cast<wchar_t>(c - L'A' + L'a') : c;
}

inline std::wstring AsciiLowerString(const std::wstring& value) {
  std::wstring out = value;
  for (wchar_t& c : out) c = AsciiLower(c);
  return out;
}

inline std::wstring TrimAsciiWhitespace(const std::wstring& value) {
  size_t start = 0;
  while (start < value.size() &&
         (value[start] == L' ' || value[start] == L'\t' ||
          value[start] == L'\r' || value[start] == L'\n')) {
    ++start;
  }
  size_t end = value.size();
  while (end > start &&
         (value[end - 1] == L' ' || value[end - 1] == L'\t' ||
          value[end - 1] == L'\r' || value[end - 1] == L'\n')) {
    --end;
  }
  return value.substr(start, end - start);
}

// BCP-47 主标签（「ja-JP」→「ja」、「zh-Hans-CN」→「zh」），去首尾空白并小写。
inline std::wstring PrimarySubtag(const std::wstring& tag) {
  const std::wstring trimmed = TrimAsciiWhitespace(tag);
  const size_t dash = trimmed.find_first_of(L"-_");
  return AsciiLowerString(dash == std::wstring::npos
                              ? trimmed
                              : trimmed.substr(0, dash));
}

// Dart 送来的是主标签（`ja`），本机识别器的标签带地区（`ja-JP`、`zh-Hans-CN`）。
// 先找完全相同的标签（忽略大小写），再找主标签相同的第一个；都没有回 -1
// （= LANGUAGE_UNAVAILABLE：本机没装这门语言的 OCR 组件）。
inline int PickRecognizerLanguage(const std::vector<std::wstring>& available,
                                  const std::wstring& requested) {
  const std::wstring wanted = AsciiLowerString(TrimAsciiWhitespace(requested));
  if (wanted.empty()) {
    return -1;
  }
  for (size_t i = 0; i < available.size(); ++i) {
    if (AsciiLowerString(TrimAsciiWhitespace(available[i])) == wanted) {
      return static_cast<int>(i);
    }
  }
  const std::wstring wanted_primary = PrimarySubtag(wanted);
  if (wanted_primary.empty()) {
    return -1;
  }
  for (size_t i = 0; i < available.size(); ++i) {
    if (PrimarySubtag(available[i]) == wanted_primary) {
      return static_cast<int>(i);
    }
  }
  return -1;
}

// Windows OCR 有最大边长（OcrEngine.MaxImageDimension，实测 10000）。超出时整图等比
// 缩到上限内识别，坐标再按同一比例放回原图像素。返回缩放比（<= 1）。
inline double FitScaleForMaxDimension(unsigned width, unsigned height,
                                      unsigned max_dimension) {
  if (width == 0 || height == 0 || max_dimension == 0) {
    return 1.0;
  }
  const unsigned longest = std::max(width, height);
  if (longest <= max_dimension) {
    return 1.0;
  }
  return static_cast<double>(max_dimension) / static_cast<double>(longest);
}

// ── 冻结层 ─────────────────────────────────────────────────────────────────

// 截哪块显示器：anchor（球的屏幕矩形）中心所在的那块；没有 anchor 取光标位置。
struct ProbePoint {
  long x = 0;
  long y = 0;
};

inline ProbePoint MonitorProbePoint(const std::optional<RectD>& anchor,
                                    ProbePoint cursor) {
  if (!anchor || !std::isfinite(anchor->left) || !std::isfinite(anchor->top) ||
      !std::isfinite(anchor->right) || !std::isfinite(anchor->bottom)) {
    return cursor;
  }
  return ProbePoint{
      static_cast<long>(std::lround((anchor->left + anchor->right) / 2)),
      static_cast<long>(std::lround((anchor->top + anchor->bottom) / 2))};
}

// 冻结层上的绘制常量（DIP；乘显示器 scale 得物理像素）。
constexpr double kDimAlpha = 0.18;          // 截图上压一层 18% 黑
constexpr double kLineStrokeDip = 1.5;      // 行框描边
constexpr double kLineFillAlpha = 0.12;     // 行框填充（primary）
constexpr double kLineOutsetDip = 2.0;      // 行框比字框外扩一点，描边不压字
constexpr double kBannerTopDip = 24.0;      // 提示条距显示器顶
constexpr double kBannerSideMarginDip = 24.0;
constexpr double kBannerPadHDip = 16.0;
constexpr double kBannerPadVDip = 10.0;
constexpr double kBannerGapDip = 10.0;      // 文字与关闭钮之间
constexpr double kCloseSizeDip = 24.0;      // 关闭钮（圆）直径
constexpr double kBannerFontDip = 14.0;

struct BannerLayout {
  RectD banner;  // 圆角提示条整体（物理 px，冻结层客户区坐标 = 截图像素）
  RectD text;    // 文字框
  RectD close;   // 关闭钮命中区（圆的外接方框）
};

// |text_w| / |text_h| 是 DirectWrite 量出的文字尺寸（物理 px，已按
// MaxBannerTextWidth 限过宽）。提示条水平居中，关闭钮在文字右侧。
inline double MaxBannerTextWidth(double screen_width, double scale) {
  const double reserved =
      2 * kBannerSideMarginDip + 2 * kBannerPadHDip + kBannerGapDip +
      kCloseSizeDip;
  return std::max(1.0, screen_width - reserved * scale);
}

inline BannerLayout LayoutBanner(double screen_width, double scale,
                                 double text_w, double text_h) {
  const double s = scale > 0 ? scale : 1.0;
  text_w = std::clamp(text_w, 0.0, MaxBannerTextWidth(screen_width, s));
  const double close = kCloseSizeDip * s;
  const double content_h = std::max(text_h, close);
  const double width = kBannerPadHDip * s + text_w + kBannerGapDip * s +
                       close + kBannerPadHDip * s * 0.5;
  const double height = content_h + 2 * kBannerPadVDip * s;
  BannerLayout out;
  out.banner.left = std::round((screen_width - width) / 2);
  out.banner.top = std::round(kBannerTopDip * s);
  out.banner.right = out.banner.left + std::round(width);
  out.banner.bottom = out.banner.top + std::round(height);
  out.text.left = out.banner.left + kBannerPadHDip * s;
  out.text.top = out.banner.top + (height - text_h) / 2;
  out.text.right = out.text.left + text_w;
  out.text.bottom = out.text.top + text_h;
  out.close.left = out.text.right + kBannerGapDip * s;
  out.close.top = out.banner.top + (height - close) / 2;
  out.close.right = out.close.left + close;
  out.close.bottom = out.close.top + close;
  return out;
}

enum class OverlayClick {
  kTap,      // 交给 Dart 命中测试（screenOcrTap）
  kDismiss,  // 关闭钮：原生关层（screenOcrDismissed）
  kIgnore,   // 点在提示条本身（非关闭钮）：什么都不做
};

// 左键按在冻结层客户区 (x, y)（物理 px）上的含义。提示条盖住的那一小块截图不当作
// 点字——用户点提示条是想看清 / 点关闭，不是查被它挡住的字。
inline OverlayClick ClassifyLeftClick(const BannerLayout& layout, double x,
                                      double y) {
  if (layout.close.Contains(x, y)) {
    return OverlayClick::kDismiss;
  }
  if (layout.banner.Contains(x, y)) {
    return OverlayClick::kIgnore;
  }
  return OverlayClick::kTap;
}

}  // namespace screen_ocr
}  // namespace fushi

#endif  // RUNNER_SCREEN_OCR_LOGIC_H_
