// tests-for-changes: fushi/test/tools/**

import 'suite_inputs_test.dart' show SuiteInputsPart, suiteInputsTests;

/// 套件跑的时候看过的文件、目录与资产包。
void main() => suiteInputsTests(SuiteInputsPart.looks);
