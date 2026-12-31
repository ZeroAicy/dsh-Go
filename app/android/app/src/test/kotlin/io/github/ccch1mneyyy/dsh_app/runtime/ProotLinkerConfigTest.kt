package io.github.ccch1mneyyy.dsh_app.runtime

import org.junit.Assert.assertEquals
import org.junit.Test

class ProotLinkerConfigTest {
    private val prefix = listOf("proot", "-b", "/data")
    private val tail = listOf("-b", "/system", "/usr/bin/env", "-i", "sh", "-b", "/linkerconfig")
    private val plan = prefix + listOf("-b", "/linkerconfig") + tail

    @Test fun visibleDirectoryStaysBound() {
        val argv = ProotLinkerConfig.adapt(plan, directoryVisible = true) { error("unexpected file check") }
        assertEquals(plan, argv)
    }

    @Test fun inaccessibleDirectoryUsesReadableSystemAndActiveApexFilesOnly() {
        val mounts = kotlin.io.path.createTempFile().toFile()
        try {
            mounts.writeText(listOf("/apex/com.android.art", "/apex/com.android.art@42", "/apex/com.android.art",
                "/apex/vendor.runtime", "/apex/vendor.runtime/lib", "/system").joinToString("\n") { "device $it ext4 ro 0 0" })
            var argv = plan
            repeat(2) {
                argv = ProotLinkerConfig.adapt(argv, false, mounts) { !it.endsWith("apex.libraries.config.txt") }
            }
            assertEquals(prefix + listOf("-b", "/linkerconfig/ld.config.txt", "-b", "/linkerconfig/com.android.art/ld.config.txt",
                "-b", "/linkerconfig/vendor.runtime/ld.config.txt") + tail, argv)
        } finally { mounts.delete() }
    }

    @Test fun missingMountTableStillAllowsCoreConfigsAndSkipsAbsentFiles() {
        val missing = java.io.File("/proc/self/no-mounts")
        val argv = ProotLinkerConfig.adapt(plan, false, missing) { it.endsWith("/com.android.runtime/ld.config.txt") }
        assertEquals(prefix + listOf("-b", "/linkerconfig/com.android.runtime/ld.config.txt") + tail, argv)
        val legacy = ProotLinkerConfig.adapt(plan, false, missing) { false }
        assertEquals(prefix + tail, legacy)
    }
}
