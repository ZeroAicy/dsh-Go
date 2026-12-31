package io.github.ccch1mneyyy.dsh_app.runtime

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Paths
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class UprootLaunchTest {
    private val root = Files.createTempDirectory("uproot").toFile().canonicalFile
    private val home = File(root, "root").apply { mkdir() }
    private val store = File(home, ".uphl_store").apply { mkdir() }
    private val name = ".uphl_0123456789abcdef"
    private val target = Paths.get("/root/.uphl_store/$name")

    @After fun clean() { root.deleteRecursively() }

    @Test fun keepsGuestAndStorageButDropsProotEnvironment() {
        val guest = listOf("/usr/bin/env", "-i", "HOME=/root", "/bin/sh", "-c", "echo hello")
        val flags = listOf("--link2symlink", "--rootfs=$root", "-b", "/data", "-b", "/storage")
        val input = listOf("/lib/libproot.so") + flags + guest
        val plan = UprootLaunch.prepare(root, "/lib", input,
            mapOf("PATH" to "/system/bin", "PROOT_LOADER" to "loader", "LD_LIBRARY_PATH" to "/lib"))
        assertEquals(listOf("/lib/libuproot.so") + flags + listOf("-b", "$home:/root") + guest, plan.argv)
        assertEquals(mapOf("PATH" to "/system/bin"), plan.environment)
        assertEquals("/lib/libproot.so", input.first())
    }

    @Test fun partialResetKeepsOnlySelectedFilesEvenWithoutStore() {
        val obj = File(store, name).apply { writeText("ok") }
        val kept = File(home, ".dsh/skills").apply { mkdirs() }
        val file = Files.createSymbolicLink(File(kept, "tool").toPath(), target)
        val other = Files.createSymbolicLink(File(home, "other").toPath(), target)
        val normal = Files.createSymbolicLink(File(kept, "alias").toPath(), Paths.get("tool"))
        var syncs = 0
        repeat(2) { UprootLinks.keep(home, listOf("root/.dsh/skills")) { syncs++ } }
        assertEquals(1, syncs)
        assertTrue(Files.isSymbolicLink(other))
        assertTrue(Files.isSymbolicLink(normal))
        assertTrue(obj.delete())
        assertEquals("ok", file.toFile().readText())
    }

    @Test fun onlyNonemptyStoresNeedGuestPaths() {
        assertFalse(UprootLinks.needsGuestPaths(root))
        val obj = File(store, name).apply { writeText("test") }
        assertTrue(UprootLinks.needsGuestPaths(root))
        assertTrue(obj.delete())
        File(root, ".uphl_store").apply { mkdir() }.resolve(name).writeText("test")
        assertTrue(UprootLinks.needsGuestPaths(root))
    }

    @Test fun partialResetDoesNotFollowParentIntoAnotherProfile() {
        File(store, name).writeText("test")
        val elsewhere = File(home, "other").apply { mkdir() }
        val file = Files.createSymbolicLink(elsewhere.resolve("tool").toPath(), target)
        Files.createSymbolicLink(home.resolve("profile").toPath(), elsewhere.toPath())
        assertThrows(KeepFailed::class.java) { UprootLinks.keep(home, listOf("root/profile/tool")) {} }
        assertEquals(target, Files.readSymbolicLink(file))
    }

    @Test fun missingOrLinkedObjectCannotReplaceKeptName() {
        val file = Files.createSymbolicLink(File(home, "entry").toPath(), target)
        for (linked in listOf(false, true)) {
            if (linked) Files.createSymbolicLink(File(store, name).toPath(), Paths.get("/dev/null"))
            assertThrows(IOException::class.java) { UprootLinks.keep(home, listOf("root/entry")) {} }
            assertEquals(target, Files.readSymbolicLink(file))
        }
    }
}
