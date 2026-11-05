package com.nexuspad.nexuspad_app

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal enum class NativeGamepadFamily(val wireValue: String, val displayName: String) {
    XBOX("xbox", "Xbox"),
    DS4("ps", "DualShock 4 Controller");

    companion object {
        fun parse(value: String?): NativeGamepadFamily = if (value == "ps") DS4 else XBOX
    }
}

internal enum class NativeControlKind {
    STICK,
    DPAD,
    TRIGGER,
    SHOULDER,
    STICK_PRESS,
    CENTER,
    GUIDE,
    FACE,
}

internal data class NativeControlDefinition(
    val id: String,
    val label: String,
    val kind: NativeControlKind,
    val baseWidthDp: Float,
    val baseHeightDp: Float,
)

internal data class NativeCustomElement(
    val id: String,
    val controlId: String,
    var x: Float,
    var y: Float,
    var sizePercent: Float,
) {
    val isCustom: Boolean get() = controlId == NativeControlCatalog.CUSTOM_ID

    fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("controlId", controlId)
        .put("x", x.coerceIn(0f, 1f).toDouble())
        .put("y", y.coerceIn(0f, 1f).toDouble())
        .put("sizePercent", sizePercent.coerceIn(0f, 200f).toDouble())
}

internal data class NativeCustomLayout(
    val id: String,
    var name: String,
    val createdAt: String,
    var family: NativeGamepadFamily,
    val elements: MutableList<NativeCustomElement>,
) {
    fun toJsonString(): String {
        val array = JSONArray()
        elements.forEach { array.put(it.toJson()) }
        return JSONObject()
            .put("schemaVersion", 2)
            .put("id", id)
            .put("name", name)
            .put("createdAt", createdAt)
            .put("family", family.wireValue)
            .put("elements", array)
            .toString()
    }

    fun ensureCustomElement() {
        if (elements.none { it.isCustom }) {
            elements.add(
                0,
                NativeCustomElement(
                    NativeControlCatalog.CUSTOM_ID,
                    NativeControlCatalog.CUSTOM_ID,
                    0.5f,
                    0.5f,
                    50f,
                ),
            )
        }
    }

    companion object {
        fun parse(value: String?): NativeCustomLayout {
            val json = try {
                if (value.isNullOrBlank()) JSONObject() else JSONObject(value)
            } catch (_: Exception) {
                JSONObject()
            }
            val family = NativeGamepadFamily.parse(json.optString("family", "xbox"))
            val elements = mutableListOf<NativeCustomElement>()
            val seenControlIds = mutableSetOf<String>()
            val seenElementIds = mutableSetOf<String>()
            val array = json.optJSONArray("elements") ?: JSONArray()
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index) ?: continue
                val controlId = item.optString("controlId", NativeControlCatalog.CUSTOM_ID)
                if (NativeControlCatalog.definition(family, controlId) == null) continue
                if (!seenControlIds.add(controlId)) continue
                val requestedId = item.optString("id", UUID.randomUUID().toString())
                val elementId = requestedId.takeIf(seenElementIds::add)
                    ?: UUID.randomUUID().toString().also(seenElementIds::add)
                elements += NativeCustomElement(
                    id = elementId,
                    controlId = controlId,
                    x = item.optDouble("x", 0.5).toFloat().coerceIn(0f, 1f),
                    y = item.optDouble("y", 0.5).toFloat().coerceIn(0f, 1f),
                    sizePercent = item.optDouble("sizePercent", 50.0)
                        .toFloat()
                        .coerceIn(0f, 200f),
                )
            }
            return NativeCustomLayout(
                id = json.optString("id", System.currentTimeMillis().toString()),
                name = json.optString("name", "新布局"),
                createdAt = json.optString("createdAt", java.time.Instant.now().toString()),
                family = family,
                elements = elements,
            ).apply { ensureCustomElement() }
        }
    }
}

internal object NativeControlCatalog {
    const val CUSTOM_ID = "custom"

    private val custom = NativeControlDefinition(CUSTOM_ID, "Custom", NativeControlKind.GUIDE, 64f, 64f)

    private val xbox = listOf(
        NativeControlDefinition("left_stick", "左摇杆", NativeControlKind.STICK, 112f, 112f),
        NativeControlDefinition("right_stick", "右摇杆", NativeControlKind.STICK, 112f, 112f),
        NativeControlDefinition("dpad", "D-PAD", NativeControlKind.DPAD, 110f, 110f),
        NativeControlDefinition("lt", "LT", NativeControlKind.TRIGGER, 120f, 42f),
        NativeControlDefinition("rt", "RT", NativeControlKind.TRIGGER, 120f, 42f),
        NativeControlDefinition("lb", "LB", NativeControlKind.SHOULDER, 76f, 42f),
        NativeControlDefinition("rb", "RB", NativeControlKind.SHOULDER, 76f, 42f),
        NativeControlDefinition("ls", "LS", NativeControlKind.STICK_PRESS, 48f, 42f),
        NativeControlDefinition("rs", "RS", NativeControlKind.STICK_PRESS, 48f, 42f),
        NativeControlDefinition("view", "VIEW", NativeControlKind.CENTER, 36f, 36f),
        NativeControlDefinition("menu", "MENU", NativeControlKind.CENTER, 36f, 36f),
        NativeControlDefinition("face_a", "A", NativeControlKind.FACE, 54f, 54f),
        NativeControlDefinition("face_b", "B", NativeControlKind.FACE, 54f, 54f),
        NativeControlDefinition("face_x", "X", NativeControlKind.FACE, 54f, 54f),
        NativeControlDefinition("face_y", "Y", NativeControlKind.FACE, 54f, 54f),
    )

    private val ds4 = listOf(
        NativeControlDefinition("left_stick", "左摇杆", NativeControlKind.STICK, 112f, 112f),
        NativeControlDefinition("right_stick", "右摇杆", NativeControlKind.STICK, 112f, 112f),
        NativeControlDefinition("dpad", "D-PAD", NativeControlKind.DPAD, 110f, 110f),
        NativeControlDefinition("lt", "L2", NativeControlKind.TRIGGER, 120f, 42f),
        NativeControlDefinition("rt", "R2", NativeControlKind.TRIGGER, 120f, 42f),
        NativeControlDefinition("lb", "L1", NativeControlKind.SHOULDER, 76f, 42f),
        NativeControlDefinition("rb", "R1", NativeControlKind.SHOULDER, 76f, 42f),
        NativeControlDefinition("ls", "L3", NativeControlKind.STICK_PRESS, 48f, 42f),
        NativeControlDefinition("rs", "R3", NativeControlKind.STICK_PRESS, 48f, 42f),
        NativeControlDefinition("create", "CREATE", NativeControlKind.CENTER, 36f, 36f),
        NativeControlDefinition("menu", "MENU", NativeControlKind.CENTER, 36f, 36f),
        NativeControlDefinition("face_cross", "×", NativeControlKind.FACE, 54f, 54f),
        NativeControlDefinition("face_circle", "○", NativeControlKind.FACE, 54f, 54f),
        NativeControlDefinition("face_square", "□", NativeControlKind.FACE, 54f, 54f),
        NativeControlDefinition("face_triangle", "△", NativeControlKind.FACE, 54f, 54f),
    )

    fun controls(family: NativeGamepadFamily): List<NativeControlDefinition> {
        return if (family == NativeGamepadFamily.XBOX) xbox else ds4
    }

    fun definition(id: String): NativeControlDefinition? {
        if (id == CUSTOM_ID) return custom
        return xbox.firstOrNull { it.id == id } ?: ds4.firstOrNull { it.id == id }
    }

    fun definition(family: NativeGamepadFamily, id: String): NativeControlDefinition? {
        if (id == CUSTOM_ID) return custom
        return controls(family).firstOrNull { it.id == id }
    }
}
