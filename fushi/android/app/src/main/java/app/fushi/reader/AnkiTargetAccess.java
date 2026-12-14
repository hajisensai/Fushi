package app.fushi.reader;

import android.content.Context;
import android.os.Bundle;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.util.List;

/**
 * 跨进程一致的 Anki 目标访问层。
 *
 * <p>主进程直接调用 {@link AnkiDroidTarget}（零额外 IPC）；辅助进程（{@code :popup}、
 * {@code :second_screen}）经主进程的未导出 {@link AnkiTargetStateProvider} 读取已解析
 * 的目标或写入用户选择，确保主 app 切换「Anki 应用」后常驻辅助进程立即同步。IPC 失败
 * 显式抛出 {@link IllegalStateException}，绝不静默伪装成「自动」或回退到另一份收藏。
 */
public final class AnkiTargetAccess {

    private AnkiTargetAccess() {}

    @Nullable
    public static AnkiDroidTarget resolve(@NonNull Context context) {
        return resolve(context, isMainProcess(context));
    }

    @Nullable
    public static String preferredPackage(@NonNull Context context) {
        return preferredPackage(context, isMainProcess(context));
    }

    public static boolean setPreferredPackage(@NonNull Context context, @Nullable String packageName) {
        return setPreferredPackage(context, packageName, isMainProcess(context));
    }

    @NonNull
    public static List<AnkiDroidTarget> installed(@NonNull Context context) {
        return AnkiDroidTarget.installed(context);
    }

    @Nullable
    static AnkiDroidTarget resolve(@NonNull Context context, boolean mainProcess) {
        if (mainProcess) {
            return AnkiDroidTarget.resolve(context);
        }
        final Bundle reply = callMainProcess(context, AnkiTargetStateProvider.METHOD_RESOLVE, null);
        final String packageName = reply.getString(AnkiTargetStateProvider.KEY_PACKAGE);
        if (packageName == null || packageName.isEmpty()) {
            return null;
        }
        // 不在辅助进程另写一套优先级回退：按主进程裁定的包名在当前已装候选中定位。
        for (final AnkiDroidTarget candidate : AnkiDroidTarget.installed(context)) {
            if (packageName.equals(candidate.packageName)) {
                return candidate;
            }
        }
        return null;
    }

    @Nullable
    static String preferredPackage(@NonNull Context context, boolean mainProcess) {
        if (mainProcess) {
            return AnkiDroidTarget.preferredPackage(context);
        }
        final Bundle reply = callMainProcess(
            context, AnkiTargetStateProvider.METHOD_GET_PREFERRED, null);
        final String stored = reply.getString(AnkiTargetStateProvider.KEY_PACKAGE);
        return AnkiDroidTarget.isCandidate(stored) ? stored : null;
    }

    static boolean setPreferredPackage(
            @NonNull Context context, @Nullable String packageName, boolean mainProcess) {
        if (packageName != null && !AnkiDroidTarget.isCandidate(packageName)) {
            return false;
        }
        if (mainProcess) {
            return AnkiDroidTarget.setPreferredPackage(context, packageName);
        }
        final Bundle reply = callMainProcess(
            context, AnkiTargetStateProvider.METHOD_SET_PREFERRED, packageName);
        return reply.getBoolean(AnkiTargetStateProvider.KEY_ACCEPTED, false);
    }

    private static Bundle callMainProcess(
            @NonNull Context context, @NonNull String method, @Nullable String arg) {
        final Bundle reply;
        try {
            reply = context.getContentResolver().call(
                AnkiTargetStateProvider.uri(context), method, arg, null);
        } catch (RuntimeException e) {
            throw new IllegalStateException(
                "Failed to query main-process Anki target state (" + method + "): "
                    + e.getMessage(),
                e);
        }
        if (reply == null) {
            throw new IllegalStateException(
                "Main-process Anki target state provider returned null for " + method);
        }
        return reply;
    }

    static boolean isMainProcess(@NonNull Context context) {
        final String pkg = context.getPackageName();
        return pkg != null && pkg.equals(JavaCrashCapture.currentProcessName(context));
    }
}
