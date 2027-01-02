import 'scan_scope_declaration_guard_test.dart'
    show ScanScopePart, scanScopeDeclarationTests;

/// 经 package: 引进来的产品代码里列仓库目录的。
void main() => scanScopeDeclarationTests(ScanScopePart.packages);
