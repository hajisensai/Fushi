package app.fushi.reader.mihon

import kotlinx.serialization.json.Json
import kotlinx.serialization.protobuf.ProtoBuf
import uy.kohesive.injekt.api.InjektScope
import uy.kohesive.injekt.api.get
import uy.kohesive.injekt.registry.default.DefaultRegistrar
import kotlin.test.Test
import kotlin.test.assertSame
import kotlin.test.assertTrue

/**
 * 扩展按 `Injekt.get<Json>()` / `Injekt.get<ProtoBuf>()` 取解析器。文本守卫只看得出「写了
 * 注册」，看不出类型键对不对：`addSingletonFactory { ProtoBuf }` 会注册在 ProtoBuf.Default
 * 键下，文本上与正确写法无异，运行时照样 InjektionException。这里按扩展的取法真解析一遍。
 */
class MihonInjektModuleTest {
    private fun scope(): InjektScope =
        InjektScope(DefaultRegistrar()).apply { importModule(MihonSerializerInjektModule) }

    @Test
    fun protoBufResolvesUnderTheTypeExtensionsAskFor() {
        assertSame<ProtoBuf>(ProtoBuf, scope().get<ProtoBuf>())
    }

    @Test
    fun jsonResolvesWithTheLenientMihonConfiguration() {
        val json = scope().get<Json>()
        assertTrue(json.configuration.ignoreUnknownKeys)
        assertTrue(json.configuration.coerceInputValues)
    }
}
