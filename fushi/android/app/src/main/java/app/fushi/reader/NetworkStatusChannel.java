package app.fushi.reader;

import android.content.Context;
import android.net.ConnectivityManager;
import android.util.Log;

import androidx.annotation.NonNull;

import app.fushi.reader.constants.FushiEngineChannels;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * 当前默认网络是否不计流量（{@code app.fushi.reader/network_status}；Dart 门面
 * {@code sync/auto_backup/backup_folder_platform.dart} 的 {@code currentNetworkUnmetered}）。
 *
 * <p>{@code isUnmetered} → bool：有活动网络且 {@code isActiveNetworkMetered()} 为 false。按流量计费的
 * Wi-Fi（含手机热点）系统会标成计流量；查不出来一律按计流量回（宁可晚传，不偷用移动数据）。
 * 一次 ConnectivityManager 查询，很快，在主线程当场回。
 */
final class NetworkStatusChannel implements FushiEngineChannels.NetworkStatusMethodHandler {
    private static final String TAG = "NetworkStatusChannel";

    private final Context context;

    private NetworkStatusChannel(Context context) {
        this.context = context;
    }

    @NonNull
    static FushiEngineChannels.NetworkStatusMethodHandler handler(@NonNull Context context) {
        return new NetworkStatusChannel(context);
    }

    @Override
    public void networkStatusIsUnmetered(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        boolean unmetered = false;
        try {
            final ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
            unmetered = cm != null && cm.getActiveNetwork() != null && !cm.isActiveNetworkMetered();
        } catch (Throwable t) {
            Log.e(TAG, "isUnmetered failed", t);
        }
        result.success(unmetered);
    }
}
