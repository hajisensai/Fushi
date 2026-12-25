## BUG-6474 · 界面截图测试把宿主机临时目录画进基准图，TEMP 路径长短不同的机器必红
- **报告**：2026-12-25（给一台 Windows dist 节点登记 `golden` 能力前，在它上面跑整套截图测试时查出：40 条里只有「sync & backup page · wide」红，差 7.27%；同一张基准图在托管 CI 上是绿的）
- **真实性**：✅ 真 bug，在测试夹具里，不是界面回归。`fushi/test/goldens/sync_settings_layout_golden_test.dart` 的 `_pumpDetail` 用 `Directory.systemTemp.createTempSync` 建数据目录；「备份文件夹」一行（`fushi/lib/src/sync/sync_settings_schema/auto_backup.part.dart` `_AutoBackupFolderRow.build`）把 `<数据目录>/restore_points` 显示在副标题里。路径长短随机器的 TEMP 变：基准图里折成三行，`TEMP=D:\temp-user` 的机器上只折两行，这一行以下整页上移，超过 0.5% 容差。
- **[x] ① 已修复** — 数据目录改用 `build/` 下固定的相对路径，每台机器显示的文字相同；长度与基准图里的折行一致，基准图不用重出。
- **[x] ② 已加自动化测试** — `golden_test_helpers.dart` 新增 `expectNoHostPathRendered`：屏上出现宿主机临时目录或当前目录的真实路径就报错，同步 / 互联四张整页截图都过它。
- **备注**：`test/goldens` 下只有这个夹具把宿主路径送进界面；`golden_tolerance_comparator_test.dart` 也用临时目录，但不渲染它。
