## BUG-5660 · audiobook-kind-app-surface
- **报告**：2026-12-01（用户：架构重构 E1/E2 遗留，代理登记）
- **真实性**：✅ 缺口（拍板 E6：有声书是独立库种类）。`packages/fushi_core/lib/src/database/source_library_kind.dart` 里 `SourceLibraryKind.audiobook` 在 app 上登记为 `SourceKindDeferred`；扫描引擎已能扫有声书来源（`packages/fushi_engine/lib/media/library_scan/audiobook_source_scan.dart`），但 app 没有能力表行（`fushi/lib/src/media/source_library/source_kind_ui.dart` 的 `sourceKindUiOf` 返回 null）、没有来源页 / 模块入口，用户在 app 上加不了有声书来源。
- **[ ] ① 未修复** — 要做的：设计 app 上有声书来源的入口（归哪个模块、来源页文案、计数口径、app 上的缺失策略），把登记里的 `_app` 改为 `SourceKindHosted(...)`，补 `sourceKindUiOf` 行；对齐守卫 `source_kind_registry_alignment_test.dart` 会随之要求各能力面接上。涉及用户可见行为，先上拍板台。
- **[ ] ② 未加自动化测试** — 接上时由对齐守卫覆盖。
- **备注**：
