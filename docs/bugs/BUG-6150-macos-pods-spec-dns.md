## BUG-6150 · macOS 构建在 CocoaPods 拉取 ZIPFoundation 规格时解析域名失败
- **报告**：2026-12-14。#5164 [macos](https://github.com/hajisensai/Fushi/actions/runs/49000816039/job/150727928838) 日志 3537–3558、3777–3778。
- **真实性**：✅ 已核实。.github/workflows/build-multiplatform.yml:1417 的 flutter build macos --debug 调用 pod install，ZIPFoundation 的 21 条 podspec 请求均在 cdn.jsdelivr.net 报 Couldn't resolve host name，作业退出 1。已确认解析失败，尚未确定是 runner 网络还是上游服务异常。
- [ ] ① 核对 runner 的解析日志与依赖缓存，区分外部获取失败与编译失败。
- [ ] ② 在相同镜像验证冷缓存安装后能完成 macOS debug 构建。
