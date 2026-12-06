/// 连续（滚动）模式「章节无缝衔接」的引擎模块（反馈 R7k887yaJI ③，设计见
/// `docs/specs/2026-11-07-continuous-seamless-chapters-design.md`）。
///
/// 模型：活动章正文留在 `document.body` 的 light DOM（引擎所有索引只覆盖它），前后各一章
/// 挂在 `<fushi-seamless-chapter>` 宿主的 shadow root 里一起排版滚动。body 上的
/// TreeWalker / querySelectorAll / getElementById 看不到 shadow 里的内容，所以邻章不会
/// 混进字符偏移、学习单位、高亮、cue 的任何索引——边界由平台保证，而不是靠几十处 walker
/// 各自记得排除。视口中心被用户滚过邻章边界时「晋升」它：节点在 shadow 与 light 之间
/// 搬家、引擎重建索引、回调 Dart `onSeamlessChapterActivated(to, from, seq)`，Dart 换章号
/// 并按章重新下发 cue / 高亮，再 `ack(seq, generation)`。
///
/// 安装方式是**装饰**而不是改写：模块只在连续 shell 里、`C.seamlessChapters === true` 时
/// 安装，把需要感知「活动章边界」的几个方法（章首 / 章末落点、isAtEnd、首可见字、
/// 程序化滚动入口、换样式、重锚落定、恢复完成、进度快照）包一层。开关关闭时
/// `window.__fushiSeamless` 不存在、没有任何方法被包，连续 shell 的行为与原来逐字一致；
/// 分页 / VN shell 的源码里没有本模块。
library;

/// 宿主元素标签名（自定义元素名，必须含连字符）。
const String kSeamlessChapterHostTag = 'fushi-seamless-chapter';

/// 晋升迟滞带（CSS px）：视口中心越过邻章边界这么多才切换，来回抖动不会反复切。
const int kSeamlessPromoteHysteresisPx = 24;

/// 轻点判定半径（CSS px），与 `ReaderSettings.tapSlopPx` 同量级。
const int kSeamlessTapSlopPx = 12;
