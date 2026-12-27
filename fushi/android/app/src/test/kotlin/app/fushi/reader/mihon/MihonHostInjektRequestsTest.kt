package app.fushi.reader.mihon

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import androidx.preference.PreferenceScreen
import eu.kanade.tachiyomi.animesource.ConfigurableAnimeSource
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import java.io.File
import java.lang.reflect.ParameterizedType
import java.lang.reflect.Proxy
import java.lang.reflect.Type
import java.util.jar.JarFile
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertSame
import kotlin.test.assertTrue
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.FullTypeReference
import uy.kohesive.injekt.api.InjektScope
import uy.kohesive.injekt.registry.default.DefaultRegistrar

/**
 * 编进宿主的 source-api（构建时从钉住的 Mihon commit 拿，不在仓库里）自己也从 Injekt 取东西，
 * 取哪个类型由那个 commit 决定。升 commit 时它从 `Injekt.get<Application>()` 换成
 * `Injekt.get<Context>()`，宿主没跟着注册，带设置项的源就全部 InjektionException（BUG-6786）。
 * 源码不在仓库里，文本守卫看不到，所以在这里对着编出来的 class 验。
 */
class MihonHostInjektRequestsTest {
    private val app: RecordingApplication = allocateWithoutConstructor(RecordingApplication::class.java)
    private val scope = InjektScope(DefaultRegistrar()).apply { importModule(MihonInjektModule(app)) }
    private lateinit var previous: InjektScope

    @BeforeTest
    fun installScope() {
        previous = Injekt
        Injekt = scope
    }

    @AfterTest
    fun restoreScope() {
        Injekt = previous
    }

    @Test
    fun configurableMangaSourceReadsItsPreferences() {
        assertSame(app.preferences, MangaSourceWithSettings.getSourcePreferences())
        assertEquals("source_42", app.requestedName)
    }

    @Test
    fun configurableAnimeSourceReadsItsPreferences() {
        assertSame(app.preferences, AnimeSourceWithSettings.getSourcePreferences())
        assertEquals("source_43", app.requestedName)
    }

    /** 宿主里每一处 `Injekt.get<T>()` / `injectLazy<T>()` 要的类型都必须注册过。 */
    @Test
    fun everyTypeTheCompiledHostRequestsIsRegistered() {
        val requested = requestedTypes()
        // 防空转：扫描本身失灵（类路径形状变了、内联方式变了）时这里先红。
        assertTrue(
            requested.keys.containsAll(listOf<Type>(Context::class.java, NetworkHelper::class.java)),
            "scan found only ${requested.keys}",
        )
        val missing = requested.filterKeys { type -> !scope.hasFactory(typeReference(type)) }
        assertTrue(missing.isEmpty(), "requested from Injekt but not registered: $missing")
    }

    /** 类型 → 要它的类。`Injekt.get<T>()` 内联成 `object : FullTypeReference<T>() {}`，类型实参在父类签名里。 */
    private fun requestedTypes(): Map<Type, List<String>> {
        val loader = ConfigurableSource::class.java.classLoader!!
        return HOST_CLASSES
            .map { type -> File(type.protectionDomain.codeSource.location.toURI()) }
            .distinct()
            .flatMap(::classNames)
            .filter { name -> name.startsWith("eu.kanade.tachiyomi.") || name.startsWith("app.fushi.reader.mihon.") }
            // Injekt 的引用对象一定是匿名类；只加载匿名类，不碰依赖平台实现的其它类。
            .filter { name -> name.substringAfterLast('$', "").toIntOrNull() != null }
            .map { name -> Class.forName(name, false, loader) }
            .filter { type -> type.superclass == FullTypeReference::class.java }
            .groupBy(
                { type -> (type.genericSuperclass as ParameterizedType).actualTypeArguments.single() },
                { type -> type.name },
            )
    }

    private fun classNames(location: File): List<String> {
        val entries = if (location.isDirectory) {
            location.walkTopDown().filter(File::isFile)
                .map { file -> file.relativeTo(location).invariantSeparatorsPath }.toList()
        } else {
            JarFile(location).use { jar -> jar.entries().asSequence().map { entry -> entry.name }.toList() }
        }
        return entries.filter { name -> name.endsWith(".class") }
            .map { name -> name.removeSuffix(".class").replace('/', '.') }
    }

    private fun typeReference(requested: Type): FullTypeReference<Any> =
        object : FullTypeReference<Any>() {
            override val type: Type = requested
        }

    /** android.jar 桩的构造函数只会抛异常，所以不经构造函数造；只用到下面覆写的方法。 */
    private class RecordingApplication : Application() {
        var requestedName: String? = null
        private var store: SharedPreferences? = null
        val preferences: SharedPreferences
            get() = store ?: (
                Proxy.newProxyInstance(javaClass.classLoader, arrayOf(SharedPreferences::class.java)) { _, method, _ ->
                    error("unexpected call: $method")
                } as SharedPreferences
                ).also { created -> store = created }

        override fun getSharedPreferences(name: String?, mode: Int): SharedPreferences {
            requestedName = name
            return preferences
        }
    }

    private object MangaSourceWithSettings : ConfigurableSource {
        override val id: Long = 42
        override val name: String = "manga"
        override val supportsLatest: Boolean = false
        override fun setupPreferenceScreen(screen: PreferenceScreen) = Unit
        override suspend fun getPopularManga(page: Int): MangasPage = error("unused")
        override suspend fun getLatestUpdates(page: Int): MangasPage = error("unused")
        override suspend fun getSearchManga(page: Int, query: String, filters: FilterList): MangasPage =
            error("unused")

        override suspend fun getMangaUpdate(
            manga: SManga,
            chapters: List<SChapter>,
            fetchDetails: Boolean,
            fetchChapters: Boolean,
        ): SMangaUpdate = error("unused")

        override suspend fun getPageList(chapter: SChapter): List<Page> = error("unused")
    }

    private object AnimeSourceWithSettings : ConfigurableAnimeSource {
        override val id: Long = 43
        override val name: String = "anime"
        override fun setupPreferenceScreen(screen: PreferenceScreen) = Unit
    }

    private companion object {
        val HOST_CLASSES = listOf(ConfigurableSource::class.java, MihonInjektModule::class.java)

        fun <T> allocateWithoutConstructor(type: Class<T>): T {
            val unsafeClass = Class.forName("sun.misc.Unsafe")
            val unsafe = unsafeClass.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null)
            return type.cast(unsafeClass.getMethod("allocateInstance", Class::class.java).invoke(unsafe, type))
        }
    }
}
