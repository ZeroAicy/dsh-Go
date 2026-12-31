package io.github.ccch1mneyyy.dsh_app.runtime

import java.io.File

/** uProot consumes the existing PRoot command line, including storage and guest overlays. */
internal object UprootLaunch {
    const val LIBRARY = "libuproot.so"
    const val FAILED = "uprootFailed"
    const val NOT_BUNDLED = "uprootNotBundled"

    fun available(nativeDir: String) = File(nativeDir, LIBRARY).canExecute()

    fun prepare(rootfs: File, nativeDir: String, argv: List<String>, env: Map<String, String>): DirectLaunch.Plan {
        val guest = argv.indexOf("/usr/bin/env")
        check(guest > 0) { "uProot needs a guest command" }
        val command = argv.toMutableList()
        command[0] = File(nativeDir, LIBRARY).path
        // uProot puts .uphl_store at the mount root. Only /root moves with a rootfs upgrade.
        command.addAll(guest, listOf("-b", "${rootfs.canonicalPath}/root:/root"))
        val host = env.filterKeys { !it.startsWith("PROOT_") && it != "LD_LIBRARY_PATH" }
        return DirectLaunch.Plan(command, host, rootfs)
    }
}
