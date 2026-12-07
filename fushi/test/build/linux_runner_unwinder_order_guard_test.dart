import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-5634 守卫：Linux 可执行文件的 DT_NEEDED 里 libgcc_s 必须排在 libflutter_linux_gtk.so 前面。
///
/// 引擎库导出了半套 LLVM libunwind（`_Unwind_RaiseException`、`_Unwind_Resume`、
/// `_Unwind_GetGR` 等 10 个，没有 `_Unwind_GetIPInfo`），动态链接器按装载顺序取第一个定义：
/// libflutter 在前时，g++ 编的代码（插件、runner）一抛 C++ 异常，展开从 LLVM 的 unwinder 开始，
/// libstdc++ 的 personality 却拿 LLVM 的上下文去问 libgcc 的 unwinder，永远找不到处理器——
/// 有匹配的 try/catch 也照样 std::terminate（缺 /dev/input 时 gamepads_linux 让 app 启动即崩）。
/// 仓库里抛异常的 Linux 插件不止一个（flutter_inappwebview_linux、flutter_onnxruntime、
/// gamepads_linux 补丁），所以修在链接顺序这一层，不在各插件里绕开异常。
///
/// 这里守源码两处；真实的 ELF 顺序由 tool/linux/build_bundle.sh 在出包时用 readelf 校验。
void main() {
  String read(String path) {
    final File f = File(path);
    expect(f.existsSync(), isTrue, reason: path);
    return f.readAsStringSync();
  }

  /// CMake 源码去掉 `#` 注释行尾（本文件只扫命令，不扫说明文字）。
  String cmakeCode(String src) => src
      .split('\n')
      .map((String line) {
        final int hash = line.indexOf('#');
        return hash == -1 ? line : line.substring(0, hash);
      })
      .join('\n');

  test('runner 把 libgcc_s 链在 flutter 之前，且不受 --as-needed 影响', () {
    final String code = cmakeCode(read('linux/runner/CMakeLists.txt'));
    final RegExpMatch? option = RegExp(
      r'target_link_options\(\s*\$\{BINARY_NAME\}\s+BEFORE\s+PRIVATE\s+'
      r'"LINKER:--push-state,--no-as-needed"\s+"-lgcc_s"\s+"LINKER:--pop-state"\s*\)',
    ).firstMatch(code);
    expect(
      option,
      isNotNull,
      reason:
          'libflutter 在 DT_NEEDED 里排在 libgcc_s 前面时，插件里的 C++ 异常全部 std::terminate',
    );
    final int flutterLink = code.indexOf(
      r'target_link_libraries(${BINARY_NAME} PRIVATE flutter)',
    );
    expect(flutterLink, isNot(-1));
    expect(option!.start, lessThan(flutterLink));
  });

  test('出包脚本校验可执行文件的 DT_NEEDED 顺序', () {
    final String script = read('../tool/linux/build_bundle.sh');
    expect(script, contains(r'readelf -d "$BUNDLE/fushi"'));
    expect(script, contains("grep -n -x 'libgcc_s.so.1'"));
    expect(script, contains("grep -n -x 'libflutter_linux_gtk.so'"));
    expect(
      RegExp(r'"\$gcc_at" -gt "\$flutter_at"').hasMatch(script),
      isTrue,
      reason: 'libgcc_s 排在 libflutter 之后必须让出包失败',
    );
  });
}
