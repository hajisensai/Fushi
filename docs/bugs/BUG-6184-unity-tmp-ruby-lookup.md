## BUG-6184 · Unity TMP 含振假名的台词无法高亮与点击查词
- **报告**：2026-12-14。MANOSABA 普通台词选择 Naninovel 正文来源后可以点击，带振假名时整句没有高亮、点击也不弹卡。另一个来源会保留字面量 `<br>`。
- **真实性**：✅ 真 bug。`native/galgame_hook/hook/adapters/unity_mono_lookup.inc:914` 把 TMP 排版中带独立链接的读音也当作正文字框。原来仅忽略 CR/LF 的比对在第 2164 行找不到与正文一致的实例，点击和悬停都没有可用布局。保留换行标签的取词来源也会触发这个拒绝条件。
- **[x] ① 修复** — 复用 TMP 元数据解析和既有画布采样。只有可验证的 `NANINOVEL.RUBY` 链接范围排除在正文字框外，不按字符种类或字号猜测。先尝试原有比对，再按确切注音范围和实际换行核对正文。保留原始标签的来源还要逐字核对读音及基字。点击和悬停共用原始行中的 UTF-16 索引。其他排版来源和歧义拒绝规则不变。
- **[x] ② 自动化测试** — `native/galgame_hook/tests/unity_mono_lookup_test.cpp` 的 `TestTmpRubyLinksAreOptionalAndTyped` 和 `TestTmpRubyBodyOffsets` 覆盖可选字段、错误类型与步长、多处注音、正文重复假名、换行标签前后索引、越界、相交和错句。结构测试约束取样路径及两阶段比对。
- **备注**：Windows x64 / Win32 离线测试通过。用户在 Windows x64 的 MANOSABA 1.0.3 实机上使用 Naninovel RevealableText 正文来源，确认修复后带振假名的台词可以悬停高亮和点击查词。未验收语音配对、截图与制卡全流程。支持状态维持 `implemented_unverified`。
