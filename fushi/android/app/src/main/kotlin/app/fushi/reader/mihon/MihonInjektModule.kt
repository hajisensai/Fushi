package app.fushi.reader.mihon

import android.app.Application
import eu.kanade.tachiyomi.network.NetworkHelper
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json
import kotlinx.serialization.protobuf.ProtoBuf
import uy.kohesive.injekt.api.InjektModule
import uy.kohesive.injekt.api.InjektRegistrar
import uy.kohesive.injekt.api.addSingleton
import uy.kohesive.injekt.api.addSingletonFactory

/**
 * Android 宿主给 Mihon 扩展的 Injekt 注册表。扩展在静态初始化里 `Injekt.get<T>()`，
 * 漏注册（或注册在错的类型键下）就是 ExceptionInInitializerError 从协程线程冒出来杀进程
 * （反馈 BFmPfkQzDz 等）。注册集合必须与桌面 sidecar 的 AppModule.kt 一致，由
 * mihon_injekt_registration_parity_guard_test.dart 守住；类型键由 JVM 单测
 * MihonInjektModuleTest 真解析一遍。
 */
internal class MihonInjektModule(private val app: Application) : InjektModule {
    override fun InjektRegistrar.registerInjectables() {
        addSingleton(app)
        addSingletonFactory { NetworkHelper(app) }
        importModule(MihonSerializerInjektModule)
    }
}

/**
 * 与 Android 框架无关的那半：JVM 单测（android.jar 桩里造不出 Application）直接把它装进
 * 一个 InjektScope，按扩展请求的类型键取。
 */
internal object MihonSerializerInjektModule : InjektModule {
    @OptIn(ExperimentalSerializationApi::class)
    override fun InjektRegistrar.registerInjectables() {
        addSingletonFactory {
            Json {
                ignoreUnknownKeys = true
                explicitNulls = false
                coerceInputValues = true
            }
        }
        // 显式类型实参不能省：`ProtoBuf` 这里是伴生对象，推断会把它注册在 ProtoBuf.Default
        // 键下，扩展按 ProtoBuf 取仍是 InjektionException。Mihon 注册的就是默认实例，扩展按
        // 这个行为编译，所以保持不配置。
        addSingletonFactory<ProtoBuf> { ProtoBuf }
    }
}
