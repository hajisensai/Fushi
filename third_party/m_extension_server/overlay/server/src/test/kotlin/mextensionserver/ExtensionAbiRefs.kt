package mextensionserver

import java.lang.reflect.Field
import java.lang.reflect.Method

/**
 * Resolves the host-ABI fixtures (`*-extension-abi-refs.txt`, written by
 * `tool/mihon/extract_extension_abi_refs.py`) against the host classpath.
 *
 * A dex links by descriptor: a reshaped data class, a moved `suspend` modifier or a missing
 * nested type compiles fine on the host and then dies with `NoSuchMethodError` /
 * `NoClassDefFoundError` the first time an extension calls it. Source-level compatibility
 * proves nothing, so every line is looked up with its exact JVM descriptor.
 *
 * Line format: `C L<class>;` (the class must exist: a missing superclass, interface or cast
 * target fails the whole extension class), `M L<owner>;-><name><descriptor>` or
 * `F L<owner>;-><name>:<type>`. A member reference
 * an extension makes through its own class names that class's nearest host ancestors,
 * `L<a>;|L<b>;->...`; it resolves when any of them provides the member.
 */
object ExtensionAbiRefs {
    private val loader: ClassLoader = ExtensionAbiRefs::class.java.classLoader

    /** The fixture's reference lines (comments and blank lines dropped). */
    fun lines(resource: String): List<String> =
        requireNotNull(ExtensionAbiRefs::class.java.getResourceAsStream(resource)) { "missing fixture $resource" }
            .bufferedReader()
            .readLines()
            .map(String::trim)
            .filter { it.isNotEmpty() && !it.startsWith("#") }

    /** The lines of [resource] the host does not provide. */
    fun missing(resource: String): List<String> = lines(resource).filterNot(::resolves)

    private fun resolves(line: String): Boolean {
        val kind = line.substringBefore(' ')
        val ref = line.substringAfter(' ')
        if (kind == "C") return classFor(ref) != null
        val member = ref.substringAfter("->")
        return ref.substringBefore("->").split('|').any { owner -> resolves(kind, owner, member) }
    }

    private fun resolves(
        kind: String,
        ownerDescriptor: String,
        member: String,
    ): Boolean {
        val owner = classFor(ownerDescriptor) ?: return false
        return when (kind) {
            "F" -> {
                val name = member.substringBefore(':')
                val type = classFor(member.substringAfter(':')) ?: return false
                hierarchy(owner).any { cls -> cls.declaredFields.any { it.matches(name, type) } }
            }
            "M" -> {
                val name = member.substringBefore('(')
                val descriptor = member.substring(name.length)
                val params = parseParams(descriptor.substring(1, descriptor.indexOf(')'))) ?: return false
                val returns = classFor(descriptor.substringAfter(')')) ?: return false
                if (name == "<init>") {
                    owner.declaredConstructors.any { it.parameterTypes.contentEquals(params) }
                } else {
                    hierarchy(owner).any { cls -> cls.declaredMethods.any { it.matches(name, params, returns) } }
                }
            }
            else -> false
        }
    }

    private fun Field.matches(
        name: String,
        type: Class<*>,
    ) = this.name == name && this.type == type

    private fun Method.matches(
        name: String,
        params: Array<Class<*>>,
        returns: Class<*>,
    ) = this.name == name && parameterTypes.contentEquals(params) && returnType == returns

    private fun hierarchy(start: Class<*>): Sequence<Class<*>> =
        sequence {
            val seen = HashSet<Class<*>>()
            val queue = ArrayDeque(listOf(start))
            while (queue.isNotEmpty()) {
                val cls = queue.removeFirst()
                if (!seen.add(cls)) continue
                yield(cls)
                cls.superclass?.let(queue::add)
                queue.addAll(cls.interfaces)
            }
        }

    private fun parseParams(spec: String): Array<Class<*>>? {
        val result = mutableListOf<Class<*>>()
        var i = 0
        while (i < spec.length) {
            var end = i
            while (spec[end] == '[') end++
            end = if (spec[end] == 'L') spec.indexOf(';', end) + 1 else end + 1
            result += classFor(spec.substring(i, end)) ?: return null
            i = end
        }
        return result.toTypedArray()
    }

    private fun classFor(descriptor: String): Class<*>? =
        when (descriptor) {
            "V" -> Void.TYPE
            "Z" -> java.lang.Boolean.TYPE
            "B" -> java.lang.Byte.TYPE
            "C" -> Character.TYPE
            "S" -> java.lang.Short.TYPE
            "I" -> Integer.TYPE
            "J" -> java.lang.Long.TYPE
            "F" -> java.lang.Float.TYPE
            "D" -> java.lang.Double.TYPE
            else ->
                try {
                    if (descriptor.startsWith("[")) {
                        Class.forName(descriptor.replace('/', '.'), false, loader)
                    } else {
                        Class.forName(descriptor.substring(1, descriptor.length - 1).replace('/', '.'), false, loader)
                    }
                } catch (_: ClassNotFoundException) {
                    null
                } catch (_: LinkageError) {
                    null
                }
        }
}
