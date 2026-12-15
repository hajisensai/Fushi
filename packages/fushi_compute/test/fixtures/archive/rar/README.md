# RAR 夹具

`native/fushi_compute/src/archive/rar.rs` 的单测、`packages/fushi_compute/test/archive_test.dart`
与 `packages/fushi_engine`、`fushi` 里走归档解包点的测试共用。

全部原样取自 `rars` 0.13.4（<https://github.com/bitplane/rars>，Apache-2.0）的
`tests/fixtures/`，只取该项目自己制作的那部分（合成内容，用真实 RAR 编码器打包），没有取它
转载的第三方夹具。原始说明见上游 `tests/fixtures/LICENSES.md` 与各目录 README。

| 文件 | 上游路径 | 打包器 | 内容 / 口令 |
|---|---|---|---|
| `compressed_text_rar300.rar` | `rar15_40/rar300/` | RAR 3.00 | `text.txt`（2400 字节，LZSS） |
| `ppmd_lorem_rar300.rar` | `rar15_40/ppmd/` | RAR 3.00 | `lorem_127k.txt`（130048 字节，PPMd） |
| `solid_rar300.rar` | `rar15_40/rar300/` | RAR 3.00 | 固实包：`hello.txt`、`tiny.txt`、`bigtext_64k.bin` |
| `multivol_oldnaming_rar300.rar` + `.r00` | `rar15_40/rar300/` | RAR 3.00 | 老式分卷，`bigtext_64k.bin` |
| `multivol_newnaming_rar300.part01.rar` / `.part02.rar` | `rar15_40/rar300/` | RAR 3.00 | `.partNN.rar` 分卷，`bigtext_64k.bin` |
| `rar4_password.rar` | `rar15_40/encrypted/` | RAR 3.93 `-ppassword` | `file1.txt` = `file1\n`，口令 `password` |
| `rar4_header_encrypted.rar` | `rar15_40/encrypted/` | RAR 3.93 `-hppassword` | 条目表加密，同上 |
| `rar4_mixed_visible_names_password.rar` | `rar15_40/encrypted/` | WinRAR 4.20 | `1File.txt`（不加密）、`2中文.txt`、`3Sec.txt`，口令 `known-pass` |
| `m3_default.rar` | `rar50/` | RAR 5 `-m3` | `bigtext_64k.bin` |
| `password_aes.rar` | `rar50/` | RAR 5 | `hello.txt`，口令 `password` |
| `header_encrypted.rar` | `rar50/` | RAR 5 `-hp` | 条目表加密，`hello.txt`，口令 `password` |
| `multivol.part1.rar` … `part3.rar` | `rar50/` | RAR 5 | 分卷，`random_4k.bin` |
| `flat_links.rar` | `rar50/` | RAR 7（macOS） | 两个普通文件 + 硬链接 / 文件副本 / 三个符号链接（含指向 `/etc/hosts` 与 `../` 的） |
| `rar723_unix_defaults.rar` | `rar50/` | RAR 7.23 | `first.txt`、`second.txt` |
| `rar723_rar5_compat_solid.rar` | `rar50/` | RAR 7.23 | 条目头声明 4224 MiB 字典（用来测内存上限） |

要自己定条目名 / 内容的用例（越界路径、页图包）不用这里的文件，用
`packages/fushi_engine/test/support/minimal_rar5.dart` 现拼的最小 RAR5。
