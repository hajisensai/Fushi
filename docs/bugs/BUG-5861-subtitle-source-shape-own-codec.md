## BUG-5861 · subtitle-source-shape-own-codec
- **报告**：2026-12-05（第 4 批收口：b4-close 全量里 `subtitle_track_ref_codec_guard_test` 红；develop 尖端同样红，b3 D2 带入，非第 4 批引入）
- **真实性**：✅ 真问题。`packages/fushi_core/lib/src/storage/stored_path_shape.dart:62/65` 的 `SubtitleSourceShape` 自己又写了一份字幕选择编码（`off:` / `embedded:` 哨兵），与 `packages/fushi_cli/lib/subtitle_track_ref.dart:127-129` 的 `SubtitleTrackRefCodec` 两套并存；而且漏了 `hostsidecar:`（`subtitle_track_ref.dart:129`）——换根改写时 `hostsidecar:<路径>` 会被当成一条普通路径交给 `map.path` 改写，主机侧外挂字幕的选择被改坏。`packages/fushi_core/lib/src/storage/root_registry.dart:309` 一带的 `StoredSubtitleSource` 也是同一类重复。
  - 守卫 `fushi/test/media/video/subtitle_track_ref_codec_guard_test.dart` 规定「字幕选择编码只由 SubtitleTrackRefCodec 解释」，判红正确。
- **[ ] ① 未修复** — 根本解要把编码收成一处，但 `fushi_core`（drift / sqlite）不能依赖 `fushi_cli`，`fushi_cli`（args / path / shelf）也不该为一份编码背上 `fushi_core`：要么把 `SubtitleTrackRef` 编解码下沉到两者都依赖的最底层包（新包或 `fushi_failures` 同级），要么让 `fushi_core` 只依赖一个只含编码的小包。涉及包依赖方向，待上拍板台（`design-subtitle-ref-codec-home`，建议新建只含编码的最底层小包），拍板后一次做完并删掉 `SubtitleSourceShape` 的私有哨兵。
- **[ ] ② 未加自动化测试** — 现有守卫兜住；修时补「`hostsidecar:` 值换根不被改写」的 `fushi_core` 用例。
- **备注**：同类：`root_registry.dart` 里的 `StoredSubtitleSource`，修时一并收进同一编码。
