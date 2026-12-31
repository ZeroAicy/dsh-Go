package io.github.ccch1mneyyy.dsh_app.runtime

import java.io.File
import java.io.IOException
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.COPY_ATTRIBUTES
import java.nio.file.attribute.BasicFileAttributes

/** Partial reset drops /root/.uphl_store. Materialize only the names being kept, before
 * retirement, so an interrupted reset can still retry against the original store. */
internal object UprootLinks {
    private val target = Regex("""/root/\.uphl_store/(\.uphl_[0-9a-fA-F]{16})""")

    // Direct uses physical host paths, so the kernel cannot follow guest-absolute links.
    fun needsGuestPaths(rootfs: File): Boolean = listOf("root/.uphl_store", ".uphl_store").any {
        val store = File(rootfs, it).toPath()
        !Files.notExists(store, NOFOLLOW_LINKS) && (!Files.isDirectory(store, NOFOLLOW_LINKS) ||
            Files.newDirectoryStream(store).use { entries -> entries.iterator().hasNext() })
    }

    fun keep(home: File, paths: List<String>, sync: () -> Unit) {
        val root = home.toPath()
        val store = root.resolve(".uphl_store")
        if (paths.isEmpty() || Files.notExists(store, NOFOLLOW_LINKS)) return
        check(Files.isDirectory(root, NOFOLLOW_LINKS) && Files.isDirectory(store, NOFOLLOW_LINKS)) {
            "keep: invalid uProot home or link store"
        }
        var changed = false
        for (relative in paths) {
            val start = root.resolve(relative.removePrefix("root/"))
            if (Files.notExists(start, NOFOLLOW_LINKS)) continue
            // A retained profile may itself be a symlink. Never walk through a linked parent.
            if (start.parent.toRealPath() != root.toRealPath().resolve(root.relativize(start.parent))) {
                throw KeepFailed(relative)
            }
            Files.walkFileTree(start, object : SimpleFileVisitor<Path>() {
                override fun visitFile(file: Path, attrs: BasicFileAttributes): FileVisitResult {
                    if (!attrs.isSymbolicLink) return FileVisitResult.CONTINUE
                    val match = target.matchEntire(Files.readSymbolicLink(file).toString())
                        ?: return FileVisitResult.CONTINUE
                    val obj = store.resolve(match.groupValues[1])
                    if (!Files.isRegularFile(obj, NOFOLLOW_LINKS)) throw IOException("keep: missing uProot link object")
                    val tmp = Files.createTempFile(file.parent, ".dsh-uproot-", ".tmp")
                    try {
                        Files.copy(obj, tmp, NOFOLLOW_LINKS, COPY_ATTRIBUTES, java.nio.file.StandardCopyOption.REPLACE_EXISTING)
                        Files.move(tmp, file, ATOMIC_MOVE)
                        changed = true
                    } finally {
                        Files.deleteIfExists(tmp)
                    }
                    return FileVisitResult.CONTINUE
                }
            })
        }
        if (changed) sync()
    }
}
