package im.nfc.ccid

import android.os.Handler
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService

/** Owns the slot independently of card power. Called on the platform thread. */
internal class SlotWatch(
    val name: String,
    val id: Int,
    val device: Ccid,
    private val channel: MethodChannel,
    private val main: Handler,
    private val io: ExecutorService
) {
    private var state = if (device.initialStatus == 2) "absent" else "present"
    private var revision = 0
    @Volatile private var powered = false
    @Volatile private var closed = false
    private var polling = false

    fun snapshot() = mapOf("reader" to name, "id" to id, "state" to state)

    fun start() {
        device.observeChanges(
            { present -> main.post { changed(if (present) "present" else "absent", true) } },
            { main.post { polling = true } }
        )
        // Reconcile the gap between the initial status and arming Interrupt IN.
        poll()
    }

    private fun poll() {
        if (closed) return
        val observed = revision
        io.execute {
            val next = try {
                if (device.slotStatus() == 2) "absent" else "present"
            } catch (_: Exception) {
                "unknown"
            }
            main.post {
                if (closed) return@post
                if (observed == revision) changed(next, false)
                // Slow watchdog for devices advertising a silent interrupt pipe.
                main.postDelayed({ poll() }, if (polling) 500L else 3000L)
            }
        }
    }

    private fun changed(next: String, edge: Boolean) {
        if (closed || (!edge && next == state)) return
        powered = false
        revision++
        state = next
        channel.invokeMethod("slotStatus", snapshot() + ("replaced" to edge))
    }

    fun connect(result: MethodChannel.Result) {
        if (closed || state != "present" || powered) {
            result.error("NO_CARD", "Slot is not ready", null)
            return
        }
        val observed = revision
        io.execute {
            val atr = try { device.iccPowerOn() } catch (_: Exception) { null }
            main.post {
                if (atr == null || closed || observed != revision) {
                    result.error("NO_CARD", "Card missing or changed", null)
                } else {
                    powered = true
                    channel.invokeMethod("slotStatus", snapshot() + ("atr" to atr))
                    result.success(null)
                }
            }
        }
    }

    fun checkConnected() {
        if (!powered || closed) throw CcidException("Card changed")
    }

    fun disconnect(result: MethodChannel.Result) {
        if (!powered) {
            result.success(null)
            return
        }
        powered = false
        io.execute {
            try {
                device.iccPowerOff()
                main.post { result.success(null) }
            } catch (error: Exception) {
                main.post { result.error("CCID_POWER_OFF_ERROR", error.message, null) }
            }
        }
    }

    fun close() {
        changed("unavailable", false)
        closed = true
        io.execute { device.close() }
    }
}
