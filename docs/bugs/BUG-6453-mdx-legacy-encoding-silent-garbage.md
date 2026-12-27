## BUG-6453 · GBK / Big5 编码的 MDX 词典导入报成功，但查不到词、释义乱码
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5729；BUG-5578 备注里提过，未单独登记）
- **真实性**：✅ 真 bug。`mdx_reader.cpp` 读出了头部的 `Encoding`，之后只区分是不是 UTF-16，其余编码的原始字节都当 UTF-8 入库：既不转码也不报错，词条数正常、导入报成功，中文词全部查不到、释义是乱码。
- **[x] ① 已修复** — 头部声明的不是 UTF-8 / UTF-16、且词头或释义不是合法 UTF-8 时，导入失败并在错误里写明是哪种编码（`unsupported text encoding "GBK"; …`），不留半成品目录。按内容而不只按声明判：声明 GBK 的纯 ASCII 词典本来就能用，照常导入。`.mdd` 不受影响（记录是二进制文件）。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/mdx_legacy_encoding_test.cpp`（ctest `mdx_legacy_encoding_test`）：GBK 词头、GB18030 / Big5 释义都要失败并点名编码；声明 GBK 的纯 ASCII、UTF-8 / utf8 照常可查。撤掉修复后前三种都报成功。
- **单字节代码页内置转码（2026-12-25 合并审查）** — 上面的修法把声明 ISO8859-1 的西文词典也一并拒绝了：这类词典词头几乎全是 ASCII，以前能用，变成整本导不进来。新增 `util/single_byte_encoding.hpp`（Windows-1250 / 1251 / 1252 三张 128 项的表，ISO8859-1 按 Windows-1252 解），`mdx_reader.cpp` 对这几种编码把词头、释义、`@@@LINK=` 目标统一转成 UTF-8；GBK / GB18030 / Big5 等照旧明确报错。是不是 UTF-8 按整本词典判（`text_is_utf8`），不再逐条判：cp1251 的「Её」（C5 B8）恰好也是合法 UTF-8，逐条判会单独漏掉它。测试加了 ISO8859-1（`café`、弯引号、跳转）、windows-1251、声明 ISO8859-1 实为 UTF-8 三例；撤掉转码后前两例导入失败。
- **备注**：GBK / GB18030 / Big5 没有做转码。C++ 引擎里没有 GBK / GB18030 / Big5 码表（`native/fushi_compute` 的 `legacy_text` 用的是 Rust `encoding_rs`，在另一个动态库里），要支持得自带码表。以前导入的乱码词典需要删掉，换 UTF-8 / UTF-16 版本。
