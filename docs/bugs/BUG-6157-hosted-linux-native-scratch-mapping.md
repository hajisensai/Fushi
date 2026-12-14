## BUG-6157 · Linux 短命 isolate 退出后，NativeScratch 的旧地址仍有映射
- **报告**：2026-12-14。[linux-server](https://github.com/hajisensai/Fushi/runs/151185545145) 的 native_scratch_lifetime_test.dart:128 在 cb45b0dd4e 上期望 false，得到 true。
- **真实性**：✅ 已核实。packages/fushi_compute/test/native_scratch_lifetime_test.dart:75–79、125–131 在退出通知后对旧地址探测一次，只能确认页仍有映射，不能据此区分地址复用和未释放。本包和直接依赖与此前通过的 #5164 一致。
- [ ] ① 定位分配与释放的实际时序，判断是生命周期缺陷还是测量误判。
- [ ] ② 在 Linux 上验证测试能区分复用、已释放和泄漏。
