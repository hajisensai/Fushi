// 每条用例扫一组故障，正常几秒；本机满载时磁盘会停顿几十秒，默认的 30 秒会误报。
@Timeout(Duration(minutes: 3))
library;

import 'package:flutter_test/flutter_test.dart';

import 'data_root_migrator_rollback_fault_test.dart'
    show DataRootPlanShape, dataRootRollbackFaultSweep;

/// 整树一次改名的根：搬移与回滚的每一步各失败一次。
void main() => dataRootRollbackFaultSweep(DataRootPlanShape.wholeTree);
