package io.github.ccch1mneyyy.dsh_app.runtime

import java.io.File
import java.io.IOException

internal object ProotLinkerConfig {
    private const val DIRECTORY = "/linkerconfig"

    fun adapt(
        argv: List<String>,
        directoryVisible: Boolean = File(DIRECTORY).isDirectory,
        mounts: File = File("/proc/self/mounts"),
        readable: (String) -> Boolean = { File(it).canRead() },
    ): List<String> {
        if (directoryVisible) return argv
        val command = argv.indexOf("/usr/bin/env")
        val index = (1 until command).firstOrNull { argv[it - 1] == "-b" && argv[it] == DIRECTORY } ?: return argv
        val files = linkedSetOf("$DIRECTORY/ld.config.txt", "$DIRECTORY/apex.libraries.config.txt")
        try {
            mounts.forEachLine { line ->
                val path = line.substringAfter(' ').substringBefore(' ')
                if (path.startsWith("/apex/") && path.count { it == '/' } == 2 && '@' !in path) {
                    files += "$DIRECTORY/${path.substringAfterLast('/')}/ld.config.txt"
                }
            }
        } catch (_: IOException) {
            files += "$DIRECTORY/com.android.art/ld.config.txt"
            files += "$DIRECTORY/com.android.runtime/ld.config.txt"
        }
        return argv.take(index - 1) + files.filter(readable).flatMap { listOf("-b", it) } + argv.drop(index + 1)
    }
}
