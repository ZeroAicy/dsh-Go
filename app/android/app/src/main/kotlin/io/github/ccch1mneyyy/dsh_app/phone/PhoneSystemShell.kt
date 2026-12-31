package io.github.ccch1mneyyy.dsh_app.phone

/** The host supplies the task identity. A model cannot name a user tab or another run. */
interface PhoneSystemShell {
    val uid: Int
    fun execute(task: Long, request: Request, live: () -> Boolean): Map<String, Any?>

    data class Request(val action: String, val command: String?, val timeoutMs: Long)

    companion object {
        fun parse(args: Args): Request? {
            val action = if (args.provided("action")) args.strictText("action") ?: return null else "exec"
            if (action == "exec") return when (val parsed = PhoneAndroidShell.parse(Args(args.map - "action"))) {
                is Either.Left -> null
                is Either.Right -> Request(action, parsed.value.command, parsed.value.timeoutMs)
            }
            if (action == "close") return if (args.onlyKeys("action")) Request(action, null, 0) else null
            if (action !in listOf("open", "write", "read")) return null
            val command = if (action == "write") {
                if (!args.onlyKeys("action", "command", "timeout_ms")) return null
                args.strictText("command")?.takeIf(PhoneAndroidShell::validCommand) ?: return null
            } else {
                if (!args.onlyKeys("action", "timeout_ms")) return null
                null
            }
            val wait = if (args.provided("timeout_ms")) args.strictInt("timeout_ms") ?: return null else 250
            if (wait !in 100..60000) return null
            return Request(action, command, wait.toLong())
        }

        fun run(request: Request, owner: PhoneTasks.Owner, tasks: PhoneTasks, scope: SerialWorker.Scope,
                env: PhoneEnv): Map<String, Any?> {
            fun live() = tasks.isCurrent(owner) && !tasks.isPaused && env.enabled() && !env.isLocked() &&
                !Thread.currentThread().isInterrupted
            fun fail(code: String) = mapOf("errorCode" to code)
            val shell = env.systemShell() ?: return fail("systemShellUnavailable")
            if (!live()) return fail("cancelled")
            if (request.action !in listOf("read", "close")) {
                val prompt = ConfirmRequest(env.uiText().get("phone_shell_confirm",
                    "Android System Shell (%1\$s, UID %2\$s)\n\n%3\$s", "App · " + request.action, shell.uid.toString(),
                    request.command ?: "/system/bin/sh"), null, null, false, allowRound = false, owner = owner)
                val decision = scope.userWait { if (live()) env.gate()?.confirm(prompt) ?: Decision.UNAVAILABLE else Decision.STOP }
                if (decision != Decision.ALLOW_ONCE) return fail(PhoneAndroidShell.confirmationError(decision) ?: "confirmationDenied")
            }
            if (!live()) return fail("cancelled")
            val result = shell.execute(owner.taskId, request, ::live)
            return if (live()) result + ("uid" to shell.uid) else fail("cancelled")
        }
    }
}
