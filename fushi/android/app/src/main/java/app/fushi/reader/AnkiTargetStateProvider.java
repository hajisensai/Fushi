package app.fushi.reader;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

/**
 * 「Anki 应用」目标选择的主进程跨进程入口（同 uid、不导出）。
 *
 * <p>{@code :popup} 与 {@code :second_screen} 各自运行在独立进程；Android 的普通
 * {@code SharedPreferences} 不支持跨进程同步，在主进程切换到 kuma3 Anki 后，已常驻的
 * 辅助进程继续读本地 prefs 会停留在旧目标。本 provider 固定跑在主进程，参考
 * {@link CrossAppAudioProvider} 用 {@link #call} 暴露同步 RPC，内部直接调用
 * {@link AnkiDroidTarget}（禁止递归经过 {@link AnkiTargetAccess}），持久化文件名与键
 * 保持 {@code fushi_anki_target} / {@code preferred_package} 不变。
 */
public final class AnkiTargetStateProvider extends ContentProvider {
    static final String AUTHORITY_SUFFIX = ".anki_target_state";
    static final String METHOD_RESOLVE = "resolve";
    static final String METHOD_GET_PREFERRED = "get_preferred";
    static final String METHOD_SET_PREFERRED = "set_preferred";
    static final String KEY_PACKAGE = "package";
    static final String KEY_ACCEPTED = "accepted";

    static Uri uri(@NonNull Context context) {
        return Uri.parse("content://" + context.getPackageName() + AUTHORITY_SUFFIX);
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Nullable
    @Override
    public Bundle call(@NonNull String method, @Nullable String arg, @Nullable Bundle extras) {
        final Context context = getContext();
        if (context == null) return null;
        return handleCall(context, method, arg);
    }

    /** 供本类与 JVM 契约测试共用的纯分发入口（直接调 {@link AnkiDroidTarget}）。 */
    @Nullable
    static Bundle handleCall(@NonNull Context context, @NonNull String method, @Nullable String arg) {
        final Bundle out = new Bundle();
        switch (method) {
            case METHOD_RESOLVE: {
                final AnkiDroidTarget resolved = AnkiDroidTarget.resolve(context);
                if (resolved != null) {
                    out.putString(KEY_PACKAGE, resolved.packageName);
                }
                return out;
            }
            case METHOD_GET_PREFERRED: {
                final String preferred = AnkiDroidTarget.preferredPackage(context);
                if (preferred != null) {
                    out.putString(KEY_PACKAGE, preferred);
                }
                return out;
            }
            case METHOD_SET_PREFERRED: {
                final boolean accepted = AnkiDroidTarget.setPreferredPackage(context, arg);
                out.putBoolean(KEY_ACCEPTED, accepted);
                return out;
            }
            default:
                return null;
        }
    }

    @Nullable
    @Override
    public Cursor query(@NonNull Uri uri, @Nullable String[] projection, @Nullable String selection,
            @Nullable String[] selectionArgs, @Nullable String sortOrder) {
        return null;
    }

    @Nullable
    @Override
    public String getType(@NonNull Uri uri) {
        return null;
    }

    @Nullable
    @Override
    public Uri insert(@NonNull Uri uri, @Nullable ContentValues values) {
        return null;
    }

    @Override
    public int delete(@NonNull Uri uri, @Nullable String selection,
            @Nullable String[] selectionArgs) {
        return 0;
    }

    @Override
    public int update(@NonNull Uri uri, @Nullable ContentValues values, @Nullable String selection,
            @Nullable String[] selectionArgs) {
        return 0;
    }
}
