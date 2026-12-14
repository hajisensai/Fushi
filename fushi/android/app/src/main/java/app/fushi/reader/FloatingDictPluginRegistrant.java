package app.fushi.reader;

import androidx.annotation.NonNull;
import io.flutter.Log;
import io.flutter.embedding.engine.FlutterEngine;

final class FloatingDictPluginRegistrant {
    private static final String TAG = "FloatingDictPluginReg";

    private FloatingDictPluginRegistrant() {}

    /**
     * 副引擎（{@code :popup} / 第二块屏面板 / 无界面复习写入）的第三方插件白名单。app 自有
     * 通道不在这里：由 {@link app.fushi.reader.constants.FushiEngineChannels} 按通道清单
     * 生成的绑定接口注册（见 {@link SecondaryEngineChannelBindings}）。
     */
    static void registerPlugins(@NonNull FlutterEngine flutterEngine) {
        try {
            flutterEngine.getPlugins().add(
                new dev.fluttercommunity.plus.device_info.DeviceInfoPlusPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin device_info_plus", e);
        }
        // 默认主题 system-theme 取壁纸色板（AppModel.initialiseForDictionaryPopup →
        // refreshSystemPalette）。不注册时 getCorePalette 抛 MissingPluginException
        // 被吞成 null，第二块屏面板 / 弹窗退回种子色，和主屏配色对不上。
        try {
            flutterEngine.getPlugins().add(
                new io.material.plugins.dynamic_color.DynamicColorPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin dynamic_color", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new io.flutter.plugins.flutter_plugin_android_lifecycle.FlutterAndroidLifecyclePlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin flutter_plugin_android_lifecycle", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new dev.fluttercommunity.plus.packageinfo.PackageInfoPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin package_info_plus", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new io.flutter.plugins.pathprovider.PathProviderPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin path_provider_android", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin shared_preferences_android", e);
        }
        // 句子音频选了 MP3（拍板 KVaud-OVEf）：Android 的 MediaCodec 没有 MP3 编码器，
        // 应用外查词（:popup）制卡的句子音频改走 ffmpeg-kit 编码。插件挂上时不加载原生库，
        // 第一次真正调用（探编码器表 / 编码）才加载，选 AAC 的用户不付这份开销。
        try {
            flutterEngine.getPlugins().add(
                new com.arthenica.ffmpegkit.flutter.FFmpegKitFlutterPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin ffmpeg_kit_next_flutter", e);
        }
        try {
            flutterEngine.getPlugins().add(new com.tekartik.sqflite.SqflitePlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin sqflite", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new io.github.ponnamkarthik.toast.fluttertoast.FlutterToastPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin fluttertoast", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new com.pichillilorenzo.flutter_inappwebview_android.InAppWebViewFlutterPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin flutter_inappwebview_android", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new io.flutter.plugins.urllauncher.UrlLauncherPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin url_launcher_android", e);
        }
        try {
            flutterEngine.getPlugins().add(
                new dev.fluttercommunity.plus.share.SharePlusPlugin());
        } catch (Exception e) {
            Log.e(TAG, "Error registering plugin share_plus", e);
        }
    }
}
