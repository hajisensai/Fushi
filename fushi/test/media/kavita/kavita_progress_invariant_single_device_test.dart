import 'kavita_progress_invariant_test.dart'
    show KavitaInvariantPart, kavitaProgressInvariantTests;

/// 只有本机一台设备时从不弹冲突。
void main() => kavitaProgressInvariantTests(KavitaInvariantPart.alone);
