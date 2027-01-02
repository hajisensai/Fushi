## BUG-7110 · 转交给共用调度器的作业：事件在中间缓存，作业可能在补跑的批次开跑前就算做完
- **报告**：2027-01-02（修 BUG-7109 时盘点同类发现）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_client.dart` `_DaemonJob` 在事件被取走的那一刻才判断 `jobDone` 是否已被后来的 `more()` 作废；`_DeferredJob`（私有检出把作业交给共用调度器）和 #6400 的 `_HandoverJobHandle` 各自提前取走、再放进自己的缓冲。使用方正忙着处理上一个事件时，`jobDone` 先过了判断，随后才来 `more()`，这条作废的 `jobDone` 照样送到，作业被当成做完，补跑的批次丢掉。同样的间隙里 `more()` 还会抛「too late」。
- **[x] ① 已修复** — 新增唯一的 `SchedEventRelay`：不缓存，使用方暂停时上游一起暂停，事件在被取走的那一刻才经过判断；「作业已结束」也在送达时才成立。两处都改用它。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_handover_test.dart`（使用方忙时补单元、转发器逐个送达）。
- **备注**：
