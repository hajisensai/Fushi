## BUG-6238 · 合并门流程缺口（2026-12-17 合并批次登记）
- **报告**：2026-12-17（合并会话登记；不挡当次合并，只登记）
- **真实性**：✅ 均在 2026-12-17 合并 #5354 / #5358 / #5360 时实测撞到
- **[ ] ① 未修复** — 四项互相独立，各自修：
  1. **Launchpad PPA 503 打断 linux 作业**：`.github/actions/jammy-gcc14/action.yml` 依赖 `ppa:ubuntu-toolchain-r/test`，PPA 返回 503 时 linux 作业与 native-cache-warm 整体红，和 PR 内容无关。需要不依赖 PPA 在线的 gcc14 来源（缓存 .deb 或换镜像源）。
  2. **本机门有只能在单节点跑的套件**：`fushi/tool/local_gate.dart` 里部分套件只有 wight-mac 能跑；该节点不健康（2026-12-17 磁盘仅 18 GB，低于 20 GB 门槛）时本机门退出 75 / 报 NOT RUN，给不出结论，只能退回托管 CI。
  3. **`bugs_per_file_guard_test` 在 PR 上因跨分支撞号变红**：规则说同号由 develop 上的 `settle` 自动改号、PR 不用管，但集成分支合 develop 后守卫立即红（#5358 第二轮、#5360），只能手工 renumber；且 `renumber` 会把 develop 上同号 BUG 的引用一起改走（#5360 的 BUG-6230 扩展存储注释），需手工还原。守卫与 settle 的分工要对齐。
  4. **Windows appSmoke 大面积退出 255**：多条 PR 上非必需的 Windows 冒烟退出码 255，与改动无关，信号已失效。
- **[ ] ② 未加自动化测试** —
- **备注**：登记来源为 2026-12-17 合并会话（#5354、#5358、#5360、#5363）。
