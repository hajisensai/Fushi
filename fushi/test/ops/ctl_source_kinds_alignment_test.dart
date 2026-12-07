import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/source_library/source_kind_ui.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi_cli/fushi_cli.dart' show kLibrarySourceKinds;
import 'package:fushi_core/fushi_core.dart';

/// 命令行控制通道收的来源种类（`library.source.*` / `library scan --kind`）对齐：值域只从
/// 种类登记派生（[kCtlSourceKinds]），CLI 的 `--kind` 选项（不依赖 app，只能写字面量）
/// 与之逐项一致；ctl 的模块门与来源页同一个模块（拍板 design-arch-audiobook-kind：有声书
/// 文件夹接入 app 后 ctl 一并收，不再各写一份 book / video / manga）。
void main() {
  test('CLI 的 --kind 值域与 app 派生的 kCtlSourceKindWireNames 逐项一致', () {
    expect(kLibrarySourceKinds, kCtlSourceKindWireNames);
  });

  test('ctl 收的种类都是 app 已接的种类，且含有声书', () {
    for (final SourceLibraryKind kind in kCtlSourceKinds) {
      expect(kind.isHostedOn(LibraryHost.app), isTrue, reason: kind.dbValue);
    }
    expect(kCtlSourceKinds, contains(SourceLibraryKind.audiobook));
  });

  test('ctl 对来源种类的模块门与来源页能力表同一个模块', () {
    for (final SourceLibraryKind kind in kCtlSourceKinds) {
      expect(
        libraryCtlKindOfSource(kind)!.module,
        sourceKindUiOf(kind)!.module,
        reason: kind.dbValue,
      );
    }
  });
}
