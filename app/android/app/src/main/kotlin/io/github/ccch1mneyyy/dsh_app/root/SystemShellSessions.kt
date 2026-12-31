package io.github.ccch1mneyyy.dsh_app.root

import android.content.Context
import io.github.ccch1mneyyy.dsh_app.phone.PhoneSystemShell
import java.util.concurrent.ConcurrentHashMap

/** Each native task owns one PTY, independent of the Flutter plugin and its tabs. */
internal class SystemShellSessions(
    override val uid: Int,
    private val create: (() -> Boolean) -> RootPtyManager,
) : PhoneSystemShell {
    constructor(app: Context, uid: Int) : this(uid, { active ->
        RootPtyManager(app, active, { _, delivered -> delivered() },
            systemShell = RootPtyManager.SystemShell(uid, app.filesDir, app.cacheDir))
    })

    private val sessions = ConcurrentHashMap<Long, RootPtyManager>()

    fun cancel(task: Long) { sessions.remove(task)?.shutdown() }
    fun cancelAll() { sessions.keys.forEach(::cancel) }

    override fun execute(task: Long, request: PhoneSystemShell.Request, live: () -> Boolean): Map<String, Any?> {
        fun fail(code: String) = mapOf("errorCode" to code)
        val action = request.action
        val once = action == "exec"
        val starting = once || action == "open"
        val id = task.toString()
        val terminal = if (starting) {
            lateinit var fresh: RootPtyManager
            fresh = create { sessions[task] === fresh }
            if (sessions.putIfAbsent(task, fresh) != null) {
                fresh.shutdown()
                return fail("terminalAlreadyOpen")
            }
            fresh
        } else sessions[task] ?: return fail("terminalNotOpen")
        var keep = false
        try {
            if (!live()) return fail("cancelled")
            when (action) {
                "close" -> return mapOf("running" to false)
                "open", "exec" -> terminal.create(id, command = request.command)
                "write" -> if (!terminal.write(id, (request.command + "\n").toByteArray())) return fail("ptyWriteFailed")
            }
            // Interactive calls wait a short interval for output. Only exec waits for shell exit.
            val deadline = System.nanoTime() + request.timeoutMs * 1_000_000
            while (terminal.activeCount() > 0 && live()) {
                val left = (deadline - System.nanoTime()) / 1_000_000
                if (left <= 0) break
                Thread.sleep(minOf(left, 50L))
            }
            if (!live()) return fail("cancelled")
            val result = terminal.drain(id)
            if (result["running"] == true) {
                if (once) return result + mapOf("running" to false, "errorCode" to "timeout", "timedOut" to true)
                keep = true
            }
            return result
        } catch (e: RootPtyException) {
            return fail(if (live()) e.code else "cancelled")
        } finally {
            if (!keep && sessions.remove(task, terminal)) terminal.shutdown()
        }
    }
}
