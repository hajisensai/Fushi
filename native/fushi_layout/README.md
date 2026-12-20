# fushi-layout native view host

本目录用于放置由 `hajisensai/fushi-layout`（`crates/fl_host`）构建出的独立渲染宿主二进制（例如 Windows 下的 `prebuilt/windows-x64/fl_view_host.exe`）。

## 构建方式

在 `fushi-layout` 仓库根目录执行：

```bash
cargo build --locked --release -p fl_host --example fl_view_host
```

随后将生成的 `target/release/examples/fl_view_host.exe` 拷贝到：

```text
native/fushi_layout/prebuilt/windows-x64/fl_view_host.exe
```

Windows CMake 构建会自动以 `OPTIONAL` 方式将其随 `fushi.exe` 打包进运行目录；运行期也可以通过环境变量 `FL_VIEW_HOST_EXE` 指定自定义路径。若宿主二进制缺失，EPUB 阅读器与查词弹窗将自动回退至 WebView，不影响正常启动与使用。
