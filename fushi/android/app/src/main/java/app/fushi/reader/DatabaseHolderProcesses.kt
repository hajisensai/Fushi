package app.fushi.reader

import android.app.ActivityManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 换库前让开着同一个库的辅助进程交出库（拍板 design-db-swap-handover）。
 *
 * 主进程要换掉 / 挪走库文件时（降级屏回滚、备份覆盖 / 合并导入、数据目录迁移），Dart 侧
 * `runDatabaseSwap` 先拿库旁 `fushi.db.open.lock` 的排他锁；`:popup` / `:second_screen`
 * 开着库就持着它的共享锁，拿不到。这里结束这些进程（同 uid，[Process.killProcess] 可结束），
 * **等到它们真的退出**（内核随之放掉它们的文件锁）才返回，Dart 侧再试一次排他锁。
 *
 * SQLite 的事务对进程被杀是原子的，被结束的进程没提交的写入随事务回滚；查词窗转交给主进程的
 * 复习写入走落盘的转交队列，不随进程丢。
 */
object DatabaseHolderProcesses {
    /**
     * 会开主库的辅助进程（AndroidManifest 里 `android:process` 的后缀）。新加一个开库的进程要
     * 登记在这里；漏登记时换库拿不到排他锁、整体拒绝（`DatabaseSwapBusyException`），不会丢数据。
     */
    private val HOLDER_PROCESS_SUFFIXES = listOf(":popup", ":second_screen")

    /**
     * 等被结束的进程退出的上限。SIGKILL 后内核回收通常是毫秒级；超过上限说明进程卡在不可
     * 中断的状态，照常返回，交给 Dart 侧按「还有连接开着」拒绝换库（什么都不动）。
     */
    private const val EXIT_WAIT_MS = 5000L
    private const val POLL_MS = 20L

    /** 在后台线程结束并等待，完成后在主线程回 [result]（不阻塞 UI 线程）。 */
    fun stopAll(context: Context, result: MethodChannel.Result) {
        val app = context.applicationContext
        Thread({
            val error: Throwable? = try {
                stopAndAwait(app)
                null
            } catch (e: Exception) {
                e
            }
            Handler(Looper.getMainLooper()).post {
                if (error == null) {
                    result.success(null)
                } else {
                    result.error("stop_failed", error.toString(), null)
                }
            }
        }, "fushi-db-holder-stop").start()
    }

    private fun stopAndAwait(context: Context) {
        val am = context.getSystemService(ActivityManager::class.java) ?: return
        val me = Process.myPid()
        val names = HOLDER_PROCESS_SUFFIXES.map { context.packageName + it }.toSet()
        val pids = am.runningAppProcesses.orEmpty()
            .filter { it.pid != me && it.processName in names }
            .map { it.pid }
        for (pid in pids) Process.killProcess(pid)
        val deadline = SystemClock.uptimeMillis() + EXIT_WAIT_MS
        for (pid in pids) {
            while (isAlive(pid) && SystemClock.uptimeMillis() < deadline) {
                SystemClock.sleep(POLL_MS)
            }
        }
    }

    /**
     * [pid] 还活着：`/proc/<pid>/stat` 在、且状态不是僵尸 / 已死（进程退出时内核已关掉它的
     * 全部文件、放掉文件锁，僵尸只是等父进程回收的壳）。
     */
    private fun isAlive(pid: Int): Boolean {
        val stat = try {
            File("/proc/$pid/stat").readText()
        } catch (e: Exception) {
            return false
        }
        val afterName = stat.substringAfterLast(')').trim()
        val state = afterName.firstOrNull() ?: return false
        return state != 'Z' && state != 'X'
    }
}
