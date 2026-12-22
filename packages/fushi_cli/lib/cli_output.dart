/// 全仓 CLI 的输出约定（退出码、`--json`、输出端、人读文案语言），实现在 `src/cli_output.dart`。
library;

export 'src/cli_output.dart';
export 'src/ctl_write_outcome.dart'
    show batchExitCode, ctlBatchOutcome, writeOutcomeExitCode;
