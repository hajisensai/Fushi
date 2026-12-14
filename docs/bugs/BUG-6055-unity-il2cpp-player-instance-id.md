## BUG-6055 · Unity 6 IL2CPP 缺少 m_InstanceID 时无法在游戏内点词
- **报告**：2026-12-13。MANOSABA 1.0.3 的外部面板能抓词查词，游戏内点台词不弹卡。
- **真实性**：✅ 真 bug。Unity 6000.0.48f1 x64 的玩家构建保留了 `Object.GetInstanceID()` 和 `m_CachedPtr`，但没有托管的 `m_InstanceID` 字段。旧版日志显示 GC 句柄接口齐全，两种排版来源却都报 `sites-unresolved / gchandle`。`native/galgame_hook/hook/adapters/unity_mono_lookup_core.h:323` 原先要求该字段存在，第 609 行因此拒绝了返回对象的绑定。
- **[x] ① 修复** — 在 `unity_il2cpp_api.h:447` 的 IL2CPP 适配层解析唯一的无参数实例方法 `int GetInstanceID()`，仅在字段缺失时使用。保留字段路径和假空对象的句柄释放规则。签名不符、方法有歧义或入口无效时拒绝使用。
- **[x] ② 自动化测试** — `native/galgame_hook/tests/unity_il2cpp_lookup_test.cpp` 中的 `TestUnity6PlayerInstanceId` 在修复前复现了 TMP 解析失败，覆盖 TMP、UI.Text、正常与空对象及不可用的访问器。补上原来未从两套测试入口调用的 Unity 6 用例。
- **备注**：用户在开发版验证了点字弹卡，日志记录了命中与卡片显示。个别句子的排版与已选文本不一致时仍拒绝查词。没有做全流程证据核验、触屏及制卡验收，支持状态维持 `implemented_unverified`。悬停反馈另见 BUG-6056。
