## BUG-5620 · Windows 上原子写的锁文件正被别的进程删掉时，写入与读取以「拒绝访问」失败
- **报告**：2026-11-28（集成验证：整机多个 worktree 同时跑测试时
  `packages/fushi_engine/test/utils/atomic_text_file_concurrent_test.dart`「一个读者循环读、
  一个写者循环写同一个目标」红了，单独跑是绿的）
- **真实性**：✅ 真 bug。根因 `packages/fushi_engine/lib/utils/misc/atomic_text_file.dart:157`
  （修之前的行号）—— `_withWindowsTargetLock` 每次读写都 `open` 一次整机共用的固定锁文件
  `%TEMP%\fushi-atomic-write.lock`，把「打不开」一律当成失败抛出去。可是这个文件正被别的进程
  删掉的那一刻，打不开是个会自己结束的过渡状态：
  - `ERROR_SHARING_VIOLATION`（errno 32）：删除方为了删它开着一个带 `DELETE` 权限的句柄，
    `dart:io` 的打开不带 `FILE_SHARE_DELETE`，与它不相容；
  - `ERROR_ACCESS_DENIED`（errno 5）：删除方已经打上删除标记、句柄还没关。`DeleteFile` 的文档
    原话是文件在最后一个句柄关闭时才真正删除，在那之前对它的 `CreateFile` 以
    `ERROR_ACCESS_DENIED` 失败。
  - 原注释写的「被清理工具删掉也无妨，下次用到时重新建出来」只对「删完之后再来开」成立，
    对「正在删的时候来开」不成立。
  - 本机实测（Flutter 3.50.0 自带的 Dart VM，NTFS）：四个进程循环「打开—锁—解锁—关闭」，没有删除方时
    约 7 万次打开 0 次失败；加一个循环删锁文件的进程后，每个进程约 1.35 万次打开里 errno 5
    约 470 次、errno 32 约 350 次（约 6%）。排除掉的其它猜测：`FileMode.append` 的打开方式
    之间互不冲突（上面 0 次失败那一组）；有人开着锁文件时删不掉它（删除方拿到 errno 32），
    所以锁不会被删成两份、互斥本身没破。
  - 谁在删：仓库里是 `atomic_text_file_concurrent_windows_test.dart` 的「锁文件被清理工具删掉」
    用例，它直接 `deleteSync` 整机共用的那一份——别的 worktree 的测试进程、正在跑的 app 用的都是
    它，于是一个 worktree 的测试把另一个 worktree 的测试打红。产品里是任何清理 `%TEMP%` 的
    程序（存储感知、磁盘清理、第三方清理工具），撞上的窗口很短但每次读写都开一次窗口。
  - 日志里跟在后面的读者 `PathNotFoundException`（errno 3）是连带的：写者失败后用例的
    `tearDown` 把目录删了，还在循环的读者读不到目标。
- **[x] ① 已修复** — 锁文件的打开收进 `_openWindowsReplaceLockFile`
  （`atomic_text_file.dart`）：打开以 errno 5 / 32 失败时等删除过去再开（间隔从 1 毫秒起翻倍
  到 64 毫秒），最多等 `kAtomicWriteLockFileOpenWaitLimit`（5 秒），过了还打不开就把最后一次
  的错误原样抛出去；别的错误（系统临时目录不存在等）不等，立刻抛。
  - 为什么这里的「隔一会儿再开」不是拿重试盖症状：这两个错误码在这个文件上表示「名字正在
    被删」，删除方关句柄就结束，结束之后名字空出来、再开就是新建；系统不提供「等一个名字删完」
    的通知，等它过去只有再开这一个办法。它与紧接着的阻塞等字节锁（`LockFileEx`）是同一件事
    ——等别人把占着的东西放开。此刻目标的临时文件早已写完、替换还没开始，没有任何做到一半的
    操作被重做。
  - 为什么有上限：同样的错误码也可能是长久的（`%TEMP%` 不可写、锁文件被设了拒绝访问的
    ACL），从错误码上分不出来。上限之内当过渡状态等，过了上限按原来的语义报错（BUG-4801
    备注里「依赖 `%TEMP%` 可用」那一条不变，只是这种环境下报错晚 5 秒）。
  - 没走的路：
    - 每个 isolate 长期开着一个锁文件句柄（开着就删不掉）：`dart:io` 的句柄是同步句柄，同一
      句柄上一个阻塞等锁的 `LockFileEx` 会把这个句柄上别的锁 / 解锁请求都卡在后面，「一个
      目标卡住不耽误别的目标」就破了；而且每个 isolate 第一次打开仍然有同一个窗口。
    - 打开时带 `FILE_SHARE_DELETE`：`dart:io` 不提供；带上之后有人开着也能被删，两拨人会
      各锁各的文件，互斥悄悄失效。
    - 把锁文件挪出 `%TEMP%`：哪里都可能被删，窗口还在；BUG-4801 备注已说明不注入目录的
      原因。
  - 同类盘点：仓库里另外四处文件锁（`fushi_server` 的 `server_data_lock.dart`、
    `local_audio_manager.dart` 的迁移锁、`obfuscating_sync_backend.dart` 的注册锁与槽位锁、
    `mihon_sidecar_temp_dir.dart`）。前三处的锁文件自己的代码从不删（注释里都写了「删文件会让
    两边锁住不同文件」），也不是每次读写开一次；mihon 那处用的是每次一个新名字，并且已经按
    「锁上之前被清扫方删掉就换名重来」设计。没有第二处「固定名共用锁文件 + 有人会删 + 高频
    打开」。
  - 测试自己的问题一并改掉：删锁文件的用例不再碰整机共用的那一份，挪到用私有系统临时目录的
    子进程里（见②），`atomic_text_file_concurrent_windows_test.dart` 文件头写明「只许开、
    不许删」。
- **[x] ② 已加自动化测试** —
  - `packages/fushi_engine/test/utils/atomic_text_file_lock_contention_windows_test.dart`
    （`@TestOn('windows')`，多进程，1 条）：四个写者进程各对同一个目标原子写 1000 次、一个读者
    进程循环读、两个进程循环删锁文件，子进程的 `TMP` / `TEMP` 指到本测试私有的目录（子进程
    入口 `atomic_text_file_lock_contention_worker.dart` 先核对 `Directory.systemTemp` 确实是
    它）。断言：全部进程退出码 0、写满次数、锁文件确实被删掉过、读者读成过、目标是完整内容、
    不留临时文件。修之前连跑 8 次 8 次红（写者或读者以 errno 5 / 32 退出），修之后连跑 8 次
    8 次绿。
  - `packages/fushi_engine/test/utils/atomic_text_file_concurrent_windows_test.dart`
    「BUG-5620 锁文件打不开」组 3 条（按剧本返回打开结果的锁文件，确定性）：先 32 再 5 之后
    第三次打开成功、写入成功；一直 errno 5 时等满上限后抛 errno 5、不无限等、不留临时文件；
    errno 3 只开一次就抛。原先那条直接删整机锁文件的「锁文件被清理工具删掉：下一次写入照常」
    删掉，它要钉的事由上面的多进程用例钉（删掉过、之后的写入全部成功）。
- **备注**：
  - **真机复测未做**：只在本机用 `dart test` 的多进程用例验过，没在真 app 里配合清理工具验。
  - 杀软 / 备份软件以独占方式短暂打开锁文件时也是 errno 32，同样被等过去；这类外部占用超过
    5 秒时仍会失败并原样报错。
  - `%TEMP%` 不可写这种本来就写不成的环境，现在每次原子写 / 读要等满 5 秒才报错（原先立刻
    报错）。
