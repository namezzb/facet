package com.facet.sdk

import androidx.annotation.Keep
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

// MARK: - Cancellation Token

class CancellationToken {
    @Volatile
    var isCancelled = false
        private set
    private val handlers = mutableListOf<() -> Unit>()
    private val lock = Any()

    fun cancel() {
        val toCall: List<() -> Unit>
        synchronized(lock) {
            if (isCancelled) return
            isCancelled = true
            toCall = handlers.toList()
            handlers.clear()
        }
        toCall.forEach { it() }
    }

    fun onCancel(handler: () -> Unit) {
        synchronized(lock) {
            if (isCancelled) { handler(); return }
            handlers.add(handler)
        }
    }
}

// MARK: - Capability Interface

// Adapters outside this SDK look this interface up with
// Class.forName("com.facet.sdk.DevicePluginCapability"), so the host's R8 must not
// rename it. @Keep is what survives a host that ignores our consumer-rules.pro.
@Keep
interface DevicePluginCapability {
    val capabilityId: String
    val capabilityVersion: String
    val pluginId: String
    val pluginVersion: String
    val methods: List<String>
    val events: List<String> get() = emptyList()
    val state: String get() = "ready"

    fun invoke(method: String, payload: JSONObject): JSONObject
    fun invoke(method: String, payload: JSONObject, cancellation: CancellationToken): JSONObject =
        invoke(method, payload)
}

// MARK: - Errors

class DevicePluginError(val code: String, message: String) : Exception(message)

// MARK: - Factory

interface DevicePluginFactory {
    val pluginId: String
    val pluginVersion: String
    val minimumRuntimeVersion: String
    fun create(context: DevicePluginContext): List<DevicePluginCapability>
}

// MARK: - Runtime

// Registration happens reflectively from the app's own adapters:
// Class.forName("com.facet.sdk.DevicePluginRuntime").getField("INSTANCE") plus
// getMethod("register", DevicePluginCapability). Class name, INSTANCE and every member
// name therefore have to survive the host's R8 — hence @Keep on the whole object.
@Keep
object DevicePluginRuntime {
    const val RUNTIME_VERSION = "1.0.0"

    private val capabilities = ConcurrentHashMap<String, DevicePluginCapability>()
    private val activeInvocations = ConcurrentHashMap<String, CancellationToken>()
    private val registeredPlugins = ConcurrentHashMap.newKeySet<String>()
    val diagnostics = ConcurrentHashMap<String, Pair<String, String>>()
    private val subscriptions = ConcurrentHashMap<String, EventSubscription>()
    private val eventSequence = AtomicLong(0)
    private val eventSenderLock = Any()
    private val eventSenders = LinkedHashMap<String, (eventName: String, payload: JSONObject) -> Unit>()
    var eventSender: ((eventName: String, payload: JSONObject) -> Unit)? = null
    private val scheduler = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "DevicePluginTimeout").apply { isDaemon = true }
    }

    private data class EventSubscription(
        val subscriptionId: String,
        val capabilityId: String,
        val events: List<String>,
    )

    fun register(capability: DevicePluginCapability) {
        capabilities[capability.capabilityId] = capability
    }

    fun registerEventSender(owner: String, sender: (eventName: String, payload: JSONObject) -> Unit) {
        synchronized(eventSenderLock) {
            eventSenders[owner] = sender
            refreshEventSenderLocked()
        }
    }

    fun unregisterEventSender(owner: String) {
        synchronized(eventSenderLock) {
            eventSenders.remove(owner)
            refreshEventSenderLocked()
        }
    }

    private fun refreshEventSenderLocked() {
        eventSender = if (eventSenders.isEmpty()) {
            null
        } else {
            { eventName, payload ->
                val senders = synchronized(eventSenderLock) { eventSenders.values.toList() }
                senders.forEach { sender ->
                    try {
                        sender(eventName, payload)
                    } catch (e: Exception) {
                        android.util.Log.w("DevicePluginRuntime", "event sender failed: ${e.message}")
                    }
                }
            }
        }
    }

    fun unregister(capabilityId: String) {
        capabilities.remove(capabilityId)
        subscriptions.entries.removeIf { it.value.capabilityId == capabilityId }
    }

    fun registerFactory(factory: DevicePluginFactory) {
        if (!registeredPlugins.add(factory.pluginId)) {
            val msg = "Duplicate plugin: ${factory.pluginId}"
            diagnostics[factory.pluginId] = "E_DUPLICATE_PLUGIN" to msg
            android.util.Log.w("DevicePluginRuntime", msg)
            return
        }
        if (!semverSatisfies(RUNTIME_VERSION, factory.minimumRuntimeVersion)) {
            val msg = "Plugin ${factory.pluginId} requires runtime >= ${factory.minimumRuntimeVersion}, current $RUNTIME_VERSION"
            diagnostics[factory.pluginId] = "E_VERSION_MISMATCH" to msg
            android.util.Log.w("DevicePluginRuntime", msg)
            return
        }
        try {
            val context = DevicePluginContext()
            val caps = factory.create(context)
            caps.forEach { register(it) }
            android.util.Log.i("DevicePluginRuntime", "registered factory ${factory.pluginId} (${caps.size} capabilities)")
        } catch (e: Exception) {
            val msg = "Factory ${factory.pluginId} create() failed: ${e.message}"
            diagnostics[factory.pluginId] = "E_FACTORY_FAILED" to msg
            android.util.Log.w("DevicePluginRuntime", msg)
        }
    }

    fun capabilityVersion(capabilityId: String): String? =
        capabilities[capabilityId]?.capabilityVersion

    fun listCapabilities(): JSONObject {
        val arr = JSONArray()
        for (cap in capabilities.values) {
            arr.put(JSONObject().apply {
                put("pluginId", cap.pluginId)
                put("pluginVersion", cap.pluginVersion)
                put("capabilityId", cap.capabilityId)
                put("capabilityVersion", cap.capabilityVersion)
                put("contractDigest", contractDigest(cap.methods, cap.events))
                put("methods", JSONArray(cap.methods))
                put("events", JSONArray(cap.events))
                put("state", cap.state)
                if (cap.state != "ready") {
                    diagnostics[cap.capabilityId]?.let { (code, msg) ->
                        put("diagnostics", JSONObject().apply {
                            put("code", code)
                            put("message", msg)
                        })
                    }
                }
            })
        }
        return JSONObject().put("capabilities", arr)
    }

    fun invoke(capabilityId: String, method: String, payload: JSONObject,
               requestId: String = "", timeoutMs: Long = 0): JSONObject {
        val cap = capabilities[capabilityId]
            ?: throw DevicePluginError("E_CAPABILITY_NOT_FOUND", "Capability not found: $capabilityId")

        val token = CancellationToken()
        if (requestId.isNotEmpty()) activeInvocations[requestId] = token

        var timeoutFuture: ScheduledFuture<*>? = null
        if (timeoutMs > 0) {
            timeoutFuture = scheduler.schedule({ token.cancel() }, timeoutMs, TimeUnit.MILLISECONDS)
        }

        return try {
            val result = cap.invoke(method, payload, token)
            timeoutFuture?.cancel(false)
            if (token.isCancelled) throw DevicePluginError("E_CANCELLED", "Invocation cancelled: $requestId")
            result
        } catch (e: Exception) {
            timeoutFuture?.cancel(false)
            if (token.isCancelled && e !is DevicePluginError) {
                throw DevicePluginError("E_TIMEOUT", "Invocation timed out: $requestId")
            }
            throw e
        } finally {
            if (requestId.isNotEmpty()) activeInvocations.remove(requestId)
        }
    }

    // MARK: Subscribe / Event

    fun subscribe(capabilityId: String, events: List<String>): String {
        val cap = capabilities[capabilityId]
            ?: throw DevicePluginError("E_CAPABILITY_NOT_FOUND", "Capability not found: $capabilityId")
        if (cap.state != "ready")
            throw DevicePluginError("E_DEVICE_PLUGIN_UNAVAILABLE", "Capability $capabilityId is ${cap.state}")
        if (cap.events.isEmpty())
            throw DevicePluginError("E_DEVICE_PLUGIN_EVENTS_UNSUPPORTED", "Capability $capabilityId declares no events")
        val resolvedEvents = if (events.isEmpty()) cap.events else events
        val invalid = resolvedEvents.filter { it !in cap.events }
        if (invalid.isNotEmpty())
            throw DevicePluginError("E_DEVICE_PLUGIN_EVENT_NOT_DECLARED", "Events $invalid not declared by $capabilityId")

        val subscriptionId = "sub:$capabilityId:${System.nanoTime().toString(36)}"
        subscriptions[subscriptionId] = EventSubscription(subscriptionId, capabilityId, resolvedEvents)
        return subscriptionId
    }

    fun unsubscribe(subscriptionId: String) {
        subscriptions.remove(subscriptionId)
    }

    fun emit(capabilityId: String, event: String, payload: JSONObject) {
        val matching = subscriptions.values.filter {
            it.capabilityId == capabilityId && (it.events.isEmpty() || event in it.events)
        }
        if (matching.isEmpty()) return
        val seq = eventSequence.incrementAndGet()
        val eventData = JSONObject().apply {
            put("capabilityId", capabilityId)
            put("event", event)
            put("sequence", seq)
            put("sessionId", "")
            put("payload", payload)
        }
        eventSender?.invoke("devicePluginEvent", eventData)
    }

    /** Broadcast a runtime-owned event over every active local/remote SDK transport. */
    internal fun broadcastTransportEvent(eventName: String, payload: JSONObject) {
        eventSender?.invoke(eventName, payload)
    }

    // MARK: Cancel

    fun cancelInvocation(requestId: String) {
        activeInvocations[requestId]?.cancel()
    }

    private fun semverSatisfies(actual: String, minimum: String): Boolean {
        val aParts = actual.split(".").map { it.toIntOrNull() ?: 0 }
        val mParts = minimum.split(".").map { it.toIntOrNull() ?: 0 }
        val len = maxOf(aParts.size, mParts.size)
        for (i in 0 until len) {
            val a = aParts.getOrElse(i) { 0 }
            val m = mParts.getOrElse(i) { 0 }
            if (a != m) return a > m
        }
        return true
    }

    private fun contractDigest(methods: List<String>, events: List<String>): String {
        val input = (methods.sorted() + events.sorted()).joinToString(",")
        var hash = 5381L
        for (c in input.toByteArray(Charsets.UTF_8)) {
            hash = hash * 33 + c.toLong()
        }
        return hash.toULong().toString(16)
    }
}

class DevicePluginContext {
    fun emit(capabilityId: String, event: String, payload: JSONObject = JSONObject()) {
        DevicePluginRuntime.emit(capabilityId, event, payload)
    }
}
