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
// 插空格（「日 本 語」）。行文本自己拼：只有交界至少一侧是「用空格分词的文字」（ASCII、
// 带重音拉丁、西里尔、希腊、谚文、天城文、阿拉伯……）时才插一个空格，其余直接相连。
// 判据只列前者：中日文行里会出现的符号（・ · ♪ ★ ① → × Ⅱ ○ ♥ …）列不完，列漏一个就在
// 日文中间插出空格；而用空格分词的文字都有固定的码段。按交界字符而不是整词判断，
// 「AI技術」「技術AI」这种混写词也拼得对。
inline bool IsSpaceDelimitedUnit(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return c < 0x80 ||                                   // ASCII
         c == 0xAA || c == 0xB5 || c == 0xBA ||        // ª µ º
         (c >= 0xC0 && c <= 0x02AF && c != 0xD7 && c != 0xF7) ||  // 拉丁扩展 / IPA（× ÷ 是符号）
         (c >= 0x0300 && c <= 0x036F) ||               // 组合附加符（NFD 的 é 以它结尾）
         (c >= 0x0370 && c <= 0x0DFF) ||  // 希腊 / 西里尔 / 亚美尼亚 / 希伯来 / 阿拉伯 / 天城文等印度系
         (c >= 0x10A0 && c <= 0x177F) ||  // 格鲁吉亚 / 谚文字母 / 埃塞俄比亚 / 切罗基 / 加拿大音节等
         (c >= 0x1800 && c <= 0x18FF) ||  // 蒙古文 / 加拿大音节扩展
         (c >= 0x1C80 && c <= 0x1FFF) ||  // 西里尔 / 格鲁吉亚 / 吠陀 / 音标 / 拉丁 / 希腊扩展
         (c >= 0x2C60 && c <= 0x2DFF) ||  // 拉丁扩展 C / 科普特 / 提非纳 / 埃塞俄比亚扩展
         (c >= 0x3130 && c <= 0x318F) ||  // 谚文兼容字母
         (c >= 0xA640 && c <= 0xA69F) ||  // 西里尔扩展 B
         (c >= 0xA720 && c <= 0xA7FF) ||  // 拉丁扩展 D
         (c >= 0xA8E0 && c <= 0xA8FF) ||  // 天城文扩展
         (c >= 0xA960 && c <= 0xA97F) ||  // 谚文字母扩展 A
         (c >= 0xAB00 && c <= 0xD7FF) ||  // 埃塞俄比亚 / 拉丁扩展 E / 谚文音节
         (c >= 0xFB00 && c <= 0xFDFF) ||  // 拉丁 / 希伯来 / 阿拉伯表现形式
         (c >= 0xFE70 && c <= 0xFEFE) ||  // 阿拉伯表现形式 B
         (c >= 0xFFA0 && c <= 0xFFDC);    // 半角谚文
}

// 不用空格分词的文字与它们自己的标点（中日文 / 假名 / 全角 / 泰老缅高棉 / 扩展区汉字）。
// 只用来在两个中性符号相接时找它们各属于哪边的文字（见 NeedsSpaceBetween）。
inline bool IsSpaceFreeScriptUnit(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return !IsSpaceDelimitedUnit(unit) &&
         ((c >= 0x2E80 && c <= 0x9FFF) ||  // CJK 部首 / 标点 / 假名 / 注音 / 圈符 / 汉字
          (c >= 0xF900 && c <= 0xFAFF) ||  // CJK 兼容汉字
          (c >= 0xFE10 && c <= 0xFE1F) ||  // 竖排标点
          (c >= 0xFE30 && c <= 0xFE6F) ||  // CJK 兼容形式 / 小写变体
          (c >= 0xFF00 && c <= 0xFFEF) ||  // 全角 ASCII / 标点 / 半角片假名 / 全角符号
          (c >= 0x0E00 && c <= 0x0EFF) ||  // 泰文 / 老挝文
          (c >= 0x1000 && c <= 0x109F) ||  // 缅甸文
          (c >= 0x1780 && c <= 0x17FF) ||  // 高棉文
          (c >= 0xD800 && c <= 0xDFFF) ||  // Windows UTF-16 代理对（扩展区汉字等）
          (c >= 0x20000 && c <= 0x3FFFF));  // UTF-32（Linux）扩展区汉字
}

// — ― ‥ …：连写成一条线，相接时不拆开（「だって――」「Wait……what」）。
inline bool IsDashOrLeader(wchar_t unit) {
  const auto c = static_cast<uint32_t>(unit);
  return c == 0x2014 || c == 0x2015 || c == 0x2025 || c == 0x2026;
}

inline bool IsSpaceUnit(wchar_t unit) {
  return unit == L' ' || unit == L'\t' || unit == L'\r' || unit == L'\n' ||
         unit == 0x3000;  // 全角空格
}

// 从交界往里走，跳过中性符号后遇到的第一个字符是不是「用空格分词的文字」；先遇到空白、
// 中日文或走到头都不是。
template <typename Iterator>
bool NeutralRunBelongsToSpacedText(Iterator it, Iterator end) {
  for (; it != end; ++it) {
    if (IsSpaceUnit(*it) || IsSpaceFreeScriptUnit(*it)) {
      return false;
    }
    if (IsSpaceDelimitedUnit(*it)) {
      return true;
    }
  }
  return false;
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
  if (IsSpaceDelimitedUnit(tail) || IsSpaceDelimitedUnit(head)) {
    return true;
  }
  if (IsSpaceFreeScriptUnit(tail) || IsSpaceFreeScriptUnit(head) ||
      (IsDashOrLeader(tail) && IsDashOrLeader(head))) {
    return false;
  }
  // 两个中性符号相接（“Hello”|“world”）：两边都贴着用空格分词的文字才是词界。
  return NeutralRunBelongsToSpacedText(previous.rbegin(), previous.rend()) &&
         NeutralRunBelongsToSpacedText(next.begin(), next.end());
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
