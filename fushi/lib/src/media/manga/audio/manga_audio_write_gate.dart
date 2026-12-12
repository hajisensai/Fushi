import 'package:fushi_core/entity_write_gate.dart';

/// 漫画制作在同一应用 isolate 内按卷串行。锁覆盖读稿、处理文件、写回和登记；
/// 单个文件的原子改名不保护这个区间。快照与撤销也在此区间内进行。
///
/// 非重入。持锁方只排任务，不等待任务执行。取消并等待在拿锁之前做。
/// 多卷导入一次同步预订全部卷，不交叉持有等待，也不会阻塞其它卷。
final EntityWriteGate<String> mangaAudioWriteGate = EntityWriteGate<String>();
