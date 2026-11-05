package com.nexuspad.nexuspad_app

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.drawable.Drawable
import android.os.Handler
import android.os.Looper
import android.view.MotionEvent
import android.view.View
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

internal class NativeGamepadView(
    context: android.content.Context,
    requestedMode: String,
    customLayoutJson: String? = null,
    private val linearTriggers: Boolean = false,
    private val editorMode: Boolean = false,
    private val onExitRequested: () -> Unit,
) : View(context) {
    var onLayoutReady: (() -> Unit)? = null
    var onEditorSelectionChanged: ((NativeCustomElement?) -> Unit)? = null

    private val density = resources.displayMetrics.density
    private val scaledDensity = resources.displayMetrics.scaledDensity
    private val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = NEU_BG }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(1.4f)
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textAlign = Paint.Align.CENTER
        typeface = android.graphics.Typeface.create(android.graphics.Typeface.DEFAULT, android.graphics.Typeface.BOLD)
    }
    private val path = Path()
    private val iconDrawables = mutableMapOf<Int, Drawable>()
    private val customLayout = if (requestedMode == "custom") NativeCustomLayout.parse(customLayoutJson) else null
    private var mode = customLayout?.family?.wireValue ?: requestedMode
    private val customBounds = linkedMapOf<String, RectF>()
    private var selectedElementId: String? = customLayout?.elements?.firstOrNull()?.id
    private var editorPointerId: Int? = null
    private var editorDragOffsetX = 0f
    private var editorDragOffsetY = 0f
    private var layout = GamepadLayout.empty()
    private val activeControls = mutableSetOf<String>()
    private val activeDpad = mutableSetOf<String>()
    private var leftPointer: Int? = null
    private var rightPointer: Int? = null
    private var leftTriggerPointer: Int? = null
    private var rightTriggerPointer: Int? = null
    private var lx = 0f
    private var ly = 0f
    private var rx = 0f
    private var ry = 0f
    private var ltValue = 0f
    private var rtValue = 0f
    private val handler = Handler(Looper.getMainLooper())
    private var guideHeld = false
    private val exitRunnable = Runnable {
        if (guideHeld) onExitRequested()
    }

    init {
        isFocusable = true
        isFocusableInTouchMode = true
        setBackgroundColor(NEU_BG)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        layout = customLayout?.let { buildCustomLayout(w.toFloat(), h.toFloat(), it) }
            ?: buildLayout(w.toFloat(), h.toFloat())
        onLayoutReady?.invoke()
    }

    fun nativeConfig(): Map<String, Any>? {
        if (layout.width <= 0f || layout.height <= 0f) return null
        return mapOf(
            "linearTriggers" to linearTriggers,
            "sticks" to listOf(
                stickConfig("left", layout.leftStick),
                stickConfig("right", layout.rightStick),
            ).filter { (it["maxR"] as? Number)?.toFloat()?.let { value -> value > 0f } == true },
            "triggers" to listOf(
                rectConfig(layout.lt.rect, id = "lt"),
                rectConfig(layout.rt.rect, id = "rt"),
            ).filter {
                val left = (it["left"] as? Number)?.toFloat() ?: 0f
                val top = (it["top"] as? Number)?.toFloat() ?: 0f
                val right = (it["right"] as? Number)?.toFloat() ?: 0f
                val bottom = (it["bottom"] as? Number)?.toFloat() ?: 0f
                right > left && bottom > top
            },
            "buttons" to layout.buttons.filter { it.bit >= 0 }.map {
                rectConfig(it.rect, bit = it.bit) + mapOf(
                    "exclusive" to (it.kind != ButtonKind.FACE),
                    "circular" to (it.kind == ButtonKind.FACE),
                )
            },
            "dpads" to if (layout.dpad.isEmpty) {
                emptyList()
            } else {
                val dpadRect = if (mode == "ps") expandedFromCenter(layout.dpad, 1.15f) else layout.dpad
                listOf(rectConfig(dpadRect) + ("sector" to (mode == "ps")))
            },
        )
    }

    fun handleMotionEvent(event: MotionEvent) {
        if (editorMode) {
            handleEditorMotionEvent(event)
            return
        }
        val action = event.actionMasked
        when (action) {
            MotionEvent.ACTION_DOWN,
            MotionEvent.ACTION_POINTER_DOWN -> acquirePointer(event, event.actionIndex)
            MotionEvent.ACTION_CANCEL -> {
                clearVisualState()
                return
            }
        }

        val excluded = if (action == MotionEvent.ACTION_POINTER_UP) event.actionIndex else -1
        recomputeVisualState(event, excluded)

        when (action) {
            MotionEvent.ACTION_POINTER_UP -> releasePointer(event.getPointerId(event.actionIndex))
            MotionEvent.ACTION_UP -> clearVisualState()
        }
        invalidate()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!editorMode) return super.onTouchEvent(event)
        handleMotionEvent(event)
        return true
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        canvas.drawColor(NEU_BG)
        if (!layout.lt.rect.isEmpty) drawTrigger(canvas, layout.lt)
        if (!layout.rt.rect.isEmpty) drawTrigger(canvas, layout.rt)
        for (button in layout.buttons) {
            when (button.kind) {
                ButtonKind.FACE -> drawFaceButton(canvas, button)
                ButtonKind.GUIDE -> drawGuideButton(canvas, button)
                ButtonKind.CENTER -> drawRoundButton(canvas, button, activeControls.contains(button.key), NEU_AC)
                ButtonKind.SHOULDER -> drawRoundButton(canvas, button, activeControls.contains(button.key), NEU_AC)
                ButtonKind.STICK_PRESS -> drawRoundButton(canvas, button, activeControls.contains(button.key), NEU_AC)
                ButtonKind.TOUCH_SURFACE -> drawTouchSurface(canvas, button.rect)
            }
        }
        if (!layout.dpad.isEmpty) drawDpad(canvas, layout.dpad)
        if (layout.leftStick.size > 0f) drawStick(canvas, layout.leftStick, lx, ly)
        if (layout.rightStick.size > 0f) drawStick(canvas, layout.rightStick, rx, ry)
        if (editorMode) drawEditorSelection(canvas)
    }

    fun customLayoutJson(): String? = customLayout?.toJsonString()

    fun customFamily(): NativeGamepadFamily? = customLayout?.family

    fun selectedCustomElement(): NativeCustomElement? {
        return customLayout?.elements?.firstOrNull { it.id == selectedElementId }
    }

    fun setCustomFamily(family: NativeGamepadFamily) {
        val custom = customLayout ?: return
        if (custom.family == family) return
        custom.family = family
        mode = family.wireValue
        custom.elements.removeAll { !it.isCustom }
        selectedElementId = custom.elements.firstOrNull()?.id
        rebuildCustomLayout()
        onEditorSelectionChanged?.invoke(selectedCustomElement())
    }

    fun addOrSelectCustomControl(controlId: String) {
        val custom = customLayout ?: return
        val existing = custom.elements.firstOrNull { it.controlId == controlId }
        if (existing != null) {
            selectedElementId = existing.id
            invalidate()
            onEditorSelectionChanged?.invoke(existing)
            return
        }
        if (NativeControlCatalog.definition(custom.family, controlId) == null) return
        val element = NativeCustomElement(
            id = java.util.UUID.randomUUID().toString(),
            controlId = controlId,
            x = 0.5f,
            y = 0.62f,
            sizePercent = 50f,
        )
        custom.elements += element
        selectedElementId = element.id
        rebuildCustomLayout()
        onEditorSelectionChanged?.invoke(element)
    }

    fun moveSelectedByPixels(dx: Float, dy: Float) {
        val element = selectedCustomElement() ?: return
        if (width <= 0 || height <= 0) return
        element.x = (element.x + dx / width.toFloat()).coerceIn(0f, 1f)
        element.y = (element.y + dy / height.toFloat()).coerceIn(0f, 1f)
        rebuildCustomLayout()
        onEditorSelectionChanged?.invoke(element)
    }

    fun setSelectedSizePercent(value: Float) {
        val element = selectedCustomElement() ?: return
        element.sizePercent = value.coerceIn(0f, 200f)
        rebuildCustomLayout()
        onEditorSelectionChanged?.invoke(element)
    }

    fun deleteSelectedCustomControl(): Boolean {
        val custom = customLayout ?: return false
        val element = selectedCustomElement() ?: return false
        if (element.isCustom) return false
        custom.elements.remove(element)
        selectedElementId = custom.elements.firstOrNull()?.id
        rebuildCustomLayout()
        onEditorSelectionChanged?.invoke(selectedCustomElement())
        return true
    }

    private fun rebuildCustomLayout() {
        val custom = customLayout ?: return
        if (width <= 0 || height <= 0) return
        layout = buildCustomLayout(width.toFloat(), height.toFloat(), custom)
        invalidate()
    }

    private fun handleEditorMotionEvent(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                val x = event.x
                val y = event.y
                val hit = customLayout?.elements?.asReversed()?.firstOrNull { element ->
                    customBounds[element.id]?.contains(x, y) == true
                }
                selectedElementId = hit?.id
                editorPointerId = if (hit == null) null else event.getPointerId(0)
                val bounds = hit?.let { customBounds[it.id] }
                editorDragOffsetX = if (bounds == null) 0f else x - bounds.centerX()
                editorDragOffsetY = if (bounds == null) 0f else y - bounds.centerY()
                invalidate()
                onEditorSelectionChanged?.invoke(hit)
            }
            MotionEvent.ACTION_MOVE -> {
                val pointerId = editorPointerId ?: return
                val index = event.findPointerIndex(pointerId)
                val element = selectedCustomElement()
                if (index < 0 || element == null || width <= 0 || height <= 0) return
                element.x = ((event.getX(index) - editorDragOffsetX) / width.toFloat()).coerceIn(0f, 1f)
                element.y = ((event.getY(index) - editorDragOffsetY) / height.toFloat()).coerceIn(0f, 1f)
                rebuildCustomLayout()
                onEditorSelectionChanged?.invoke(element)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> editorPointerId = null
        }
    }

    private fun drawEditorSelection(canvas: Canvas) {
        val bounds = selectedElementId?.let { customBounds[it] } ?: return
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = dp(2f)
        strokePaint.color = NEU_AC
        strokePaint.pathEffect = android.graphics.DashPathEffect(floatArrayOf(dp(6f), dp(4f)), 0f)
        val outline = RectF(bounds)
        outline.inset(-dp(6f), -dp(6f))
        canvas.drawRoundRect(outline, dp(8f), dp(8f), strokePaint)
        strokePaint.pathEffect = null
    }

    private fun buildLayout(w: Float, h: Float): GamepadLayout {
        if (w <= 0f || h <= 0f) return GamepadLayout.empty()
        val triggerTop = dp(8f)
        val side = dp(16f)
        val gap = dp(6f)
        val triggerH = dp(42f)
        val triggerW = max(dp(60f), (w - side * 2f - gap) / 4f)
        val lt = TriggerSpec("lt", "LT".takeIf { mode == "xbox" } ?: "L2", RectF(side, triggerTop, side + triggerW, triggerTop + triggerH))
        val rt = TriggerSpec("rt", "RT".takeIf { mode == "xbox" } ?: "R2", RectF(w - side - triggerW, triggerTop, w - side, triggerTop + triggerH))

        val shoulderY = triggerTop + triggerH + dp(6f)
        val shoulderW = dp(76f)
        val shoulderH = triggerH
        val buttons = mutableListOf<ButtonSpec>()
        buttons += ButtonSpec("lb", 8, "LB".takeIf { mode == "xbox" } ?: "L1", RectF(lt.rect.right - shoulderW, shoulderY, lt.rect.right, shoulderY + shoulderH), NEU_AC, ButtonKind.SHOULDER)
        buttons += ButtonSpec("rb", 9, "RB".takeIf { mode == "xbox" } ?: "R1", RectF(rt.rect.left, shoulderY, rt.rect.left + shoulderW, shoulderY + shoulderH), NEU_AC, ButtonKind.SHOULDER)

        val mainTop = shoulderY + shoulderH + dp(4f)
        val mainBottom = h - dp(10f)
        val mainH = max(dp(220f), mainBottom - mainTop)
        val mainSide = dp(14f)
        val mainW = w - mainSide * 2f
        val leftW = mainW * 0.32f
        val rightW = mainW * 0.32f
        val centerLeft = mainSide + leftW
        val centerRight = w - mainSide - rightW
        val centerW = centerRight - centerLeft
        val logicalMainH = mainH / density

        val jsSize = clamp(logicalMainH * 0.4f, 80f, 125f) * density
        val baseDpadSize = clamp(logicalMainH * 0.3f, 62f, 96f) * density
        val dpSize = if (mode == "xbox") jsSize else baseDpadSize * 1.5f
        val cnSize = clamp(logicalMainH * if (mode == "xbox") 0.09f else 0.085f, if (mode == "xbox") 28f else 24f, if (mode == "xbox") 36f else 34f) * density
        val hmSize = clamp(logicalMainH * 0.22f, 56f, 74f) * density
        val tpH = clamp(logicalMainH * 0.09f, 26f, 36f) * density

        val topCenterY = mainTop + mainH * 0.25f
        val bottomCenterY = mainTop + mainH * 0.75f
        val leftX = mainSide + leftW * 0.5f
        val rightX = w - mainSide - rightW * 0.5f

        val leftStick: StickSpec
        val rightStick: StickSpec
        val dpad: RectF
        if (mode == "xbox") {
            leftStick = StickSpec("left", leftX, topCenterY, jsSize, "L")
            rightStick = StickSpec("right", rightX, bottomCenterY, jsSize, "R")
            dpad = centeredSquare(leftX, bottomCenterY, dpSize)
            addXboxCenterButtons(buttons, centerLeft, centerW, mainTop, hmSize, cnSize)
            addFaceButtons(buttons, rightX, topCenterY, dpSize, xbox = true)
            buttons += stickPress("ls", 10, "LS", leftW / 2f + jsSize / 2f + dp(20f), mainTop + mainH / 4f - dp(17f))
            buttons += stickPress("rs", 11, "RS", w - (rightW / 2f + jsSize / 2f + dp(20f)) - dp(40f), mainTop + mainH * 0.75f - dp(12f))
        } else {
            val psLeftStickX = leftX + dp(45f)
            val psRightStickX = rightX - dp(45f)
            leftStick = StickSpec("left", psLeftStickX, bottomCenterY, jsSize, "L")
            rightStick = StickSpec("right", psRightStickX, bottomCenterY, jsSize, "R")
            dpad = centeredSquare(leftX - dp(30f), topCenterY, dpSize)
            addPsCenterButtons(buttons, centerLeft, centerW, mainTop, mainH, hmSize, cnSize, tpH, leftW, rightW, w)
            addFaceButtons(buttons, rightX + dp(30f), topCenterY, dpSize * 1.15f, xbox = false)
            buttons += stickPress("ls", 10, "L3", psLeftStickX + jsSize / 2f + dp(20f), mainTop + (mainH - dp(4f)) * 0.75f - dp(12f))
            buttons += stickPress("rs", 11, "R3", psRightStickX - jsSize / 2f - dp(20f) - dp(40f), mainTop + (mainH - dp(4f)) * 0.75f - dp(12f))
        }

        return GamepadLayout(w, h, lt, rt, leftStick, rightStick, dpad, buttons)
    }

    private fun buildCustomLayout(w: Float, h: Float, custom: NativeCustomLayout): GamepadLayout {
        if (w <= 0f || h <= 0f) return GamepadLayout.empty()
        customBounds.clear()
        var lt = TriggerSpec("", "", RectF())
        var rt = TriggerSpec("", "", RectF())
        var leftStick = StickSpec("", 0f, 0f, 0f, "")
        var rightStick = StickSpec("", 0f, 0f, 0f, "")
        var dpad = RectF()
        val buttons = mutableListOf<ButtonSpec>()

        for (element in custom.elements) {
            val definition = NativeControlCatalog.definition(custom.family, element.controlId) ?: continue
            val scale = (element.sizePercent / 100f).coerceIn(0f, 2f)
            val controlW = dp(definition.baseWidthDp) * scale
            val controlH = dp(definition.baseHeightDp) * scale
            val halfX = (controlW / (2f * w)).coerceIn(0f, 0.5f)
            val halfY = (controlH / (2f * h)).coerceIn(0f, 0.5f)
            element.x = element.x.coerceIn(halfX, 1f - halfX)
            element.y = element.y.coerceIn(halfY, 1f - halfY)
            val cx = element.x * w
            val cy = element.y * h
            val rect = RectF(cx - controlW / 2f, cy - controlH / 2f, cx + controlW / 2f, cy + controlH / 2f)
            customBounds[element.id] = RectF(rect)

            when (element.controlId) {
                "left_stick" -> leftStick = StickSpec("left", cx, cy, max(controlW, controlH), "")
                "right_stick" -> rightStick = StickSpec("right", cx, cy, max(controlW, controlH), "")
                "dpad" -> dpad = centeredSquare(cx, cy, max(controlW, controlH))
                "lt" -> lt = TriggerSpec("lt", if (mode == "xbox") "LT" else "L2", rect)
                "rt" -> rt = TriggerSpec("rt", if (mode == "xbox") "RT" else "R2", rect)
                "lb" -> buttons += ButtonSpec("lb", 8, if (mode == "xbox") "LB" else "L1", rect, NEU_AC, ButtonKind.SHOULDER)
                "rb" -> buttons += ButtonSpec("rb", 9, if (mode == "xbox") "RB" else "R1", rect, NEU_AC, ButtonKind.SHOULDER)
                "ls" -> buttons += ButtonSpec("ls", 10, if (mode == "xbox") "LS" else "L3", rect, NEU_AC, ButtonKind.STICK_PRESS)
                "rs" -> buttons += ButtonSpec("rs", 11, if (mode == "xbox") "RS" else "R3", rect, NEU_AC, ButtonKind.STICK_PRESS)
                "view" -> buttons += ButtonSpec("back", 12, "", rect, NEU_AC, ButtonKind.CENTER, ControlIcon.VIEW)
                "create" -> buttons += ButtonSpec("back", 12, "", rect, NEU_AC, ButtonKind.CENTER, ControlIcon.CREATE)
                "menu" -> buttons += ButtonSpec("menu", 13, "", rect, NEU_AC, ButtonKind.CENTER, ControlIcon.MENU)
                NativeControlCatalog.CUSTOM_ID -> buttons += ButtonSpec("guide", 14, "", rect, NEU_AC, ButtonKind.GUIDE, ControlIcon.CUSTOM)
                "face_a" -> buttons += ButtonSpec("face_a", 0, "A", rect, XBOX_A, ButtonKind.FACE)
                "face_b" -> buttons += ButtonSpec("face_b", 1, "B", rect, XBOX_B, ButtonKind.FACE)
                "face_x" -> buttons += ButtonSpec("face_x", 2, "X", rect, XBOX_X, ButtonKind.FACE)
                "face_y" -> buttons += ButtonSpec("face_y", 3, "Y", rect, XBOX_Y, ButtonKind.FACE)
                "face_cross" -> buttons += ButtonSpec("face_a", 0, "×", rect, PS_CROSS, ButtonKind.FACE)
                "face_circle" -> buttons += ButtonSpec("face_b", 1, "○", rect, PS_CIRCLE, ButtonKind.FACE)
                "face_square" -> buttons += ButtonSpec("face_x", 2, "□", rect, PS_SQUARE, ButtonKind.FACE)
                "face_triangle" -> buttons += ButtonSpec("face_y", 3, "△", rect, PS_TRI, ButtonKind.FACE)
            }
        }
        return GamepadLayout(w, h, lt, rt, leftStick, rightStick, dpad, buttons)
    }

    private fun addXboxCenterButtons(
        buttons: MutableList<ButtonSpec>,
        centerLeft: Float,
        centerW: Float,
        mainTop: Float,
        hmSize: Float,
        cnSize: Float,
    ) {
        val guide = RectF(
            centerLeft + centerW / 2f - hmSize / 2f,
            mainTop,
            centerLeft + centerW / 2f + hmSize / 2f,
            mainTop + hmSize,
        )
        buttons += ButtonSpec("guide", 14, "", guide, XBOX_GREEN, ButtonKind.GUIDE, ControlIcon.XBOX)
        val y = mainTop + hmSize + dp(10f)
        buttons += ButtonSpec("back", 12, "", centeredSquare(centerLeft + centerW * 0.35f, y + cnSize / 2f, cnSize), NEU_AC, ButtonKind.CENTER, ControlIcon.VIEW)
        buttons += ButtonSpec("menu", 13, "", centeredSquare(centerLeft + centerW * 0.65f, y + cnSize / 2f, cnSize), NEU_AC, ButtonKind.CENTER, ControlIcon.MENU)
    }

    private fun addPsCenterButtons(
        buttons: MutableList<ButtonSpec>,
        centerLeft: Float,
        centerW: Float,
        mainTop: Float,
        mainH: Float,
        hmSize: Float,
        cnSize: Float,
        tpH: Float,
        leftW: Float,
        rightW: Float,
        w: Float,
    ) {
        val centerX = centerLeft + centerW / 2f
        val touchCenterY = mainTop + mainH - dp(10f) - tpH / 2f
        val guideSize = hmSize * 0.7f
        val guideCenterY = touchCenterY - tpH / 2f - dp(8f) - guideSize / 2f
        val surfaceW = clamp((w - dp(28f)) / density * 0.3f, 170f, 260f) * density + dp(65f)
        val surfaceH = clamp(mainH / density * 0.29f, 64f, 92f) * density * 2.5f - dp(10f)
        buttons += ButtonSpec("touch_surface", -1, "", RectF(centerX - surfaceW / 2f, dp(8f), centerX + surfaceW / 2f, dp(8f) + surfaceH), NEU_AC, ButtonKind.TOUCH_SURFACE)
                    buttons += ButtonSpec("guide", 14, "", centeredSquare(centerX, guideCenterY, guideSize), NEU_AC, ButtonKind.GUIDE, ControlIcon.DS4)
        val centerButtonW = cnSize * 0.72f
        val centerButtonH = cnSize * 1.45f
        val centerButtonTop = mainTop + dp(8f)
        val createRight = dp(16f) + (w - dp(38f)) / 4f
        val menuLeft = w - createRight
        buttons += ButtonSpec("back", 12, "", RectF(createRight - centerButtonW, centerButtonTop, createRight, centerButtonTop + centerButtonH), NEU_AC, ButtonKind.CENTER, ControlIcon.CREATE)
        buttons += ButtonSpec("menu", 13, "", RectF(menuLeft, centerButtonTop, menuLeft + centerButtonW, centerButtonTop + centerButtonH), NEU_AC, ButtonKind.CENTER, ControlIcon.MENU)
    }

    private fun addFaceButtons(buttons: MutableList<ButtonSpec>, cx: Float, cy: Float, cluster: Float, xbox: Boolean) {
        val size = cluster * 0.4f
        val top = RectF(cx - size / 2f, cy - cluster / 2f, cx + size / 2f, cy - cluster / 2f + size)
        val left = RectF(cx - cluster / 2f, cy - size / 2f, cx - cluster / 2f + size, cy + size / 2f)
        val right = RectF(cx + cluster / 2f - size, cy - size / 2f, cx + cluster / 2f, cy + size / 2f)
        val bottom = RectF(cx - size / 2f, cy + cluster / 2f - size, cx + size / 2f, cy + cluster / 2f)
        if (xbox) {
            buttons += ButtonSpec("face_y", 3, "Y", top, XBOX_Y, ButtonKind.FACE)
            buttons += ButtonSpec("face_x", 2, "X", left, XBOX_X, ButtonKind.FACE)
            buttons += ButtonSpec("face_b", 1, "B", right, XBOX_B, ButtonKind.FACE)
            buttons += ButtonSpec("face_a", 0, "A", bottom, XBOX_A, ButtonKind.FACE)
        } else {
            buttons += ButtonSpec("face_y", 3, "△", top, PS_TRI, ButtonKind.FACE)
            buttons += ButtonSpec("face_x", 2, "□", left, PS_SQUARE, ButtonKind.FACE)
            buttons += ButtonSpec("face_b", 1, "○", right, PS_CIRCLE, ButtonKind.FACE)
            buttons += ButtonSpec("face_a", 0, "✕", bottom, PS_CROSS, ButtonKind.FACE)
        }
    }

    private fun stickPress(key: String, bit: Int, label: String, x: Float, y: Float): ButtonSpec {
        return ButtonSpec(key, bit, label, RectF(x, y, x + dp(40f), y + dp(24f)), NEU_AC, ButtonKind.STICK_PRESS)
    }

    private fun recomputeVisualState(event: MotionEvent, excludedPointerIndex: Int) {
        activeControls.clear()
        activeDpad.clear()
        lx = 0f
        ly = 0f
        rx = 0f
        ry = 0f
        ltValue = 0f
        rtValue = 0f

        for (i in 0 until event.pointerCount) {
            if (i == excludedPointerIndex) continue
            val id = event.getPointerId(i)
            val x = event.getX(i)
            val y = event.getY(i)
            if (id == leftPointer) {
                val axis = axisFor(layout.leftStick, x, y)
                lx = axis.first
                ly = axis.second
            }
            if (id == rightPointer) {
                val axis = axisFor(layout.rightStick, x, y)
                rx = axis.first
                ry = axis.second
            }
            if (linearTriggers) {
                if (id == leftTriggerPointer) {
                    activeControls += "lt"
                    ltValue = triggerValue(layout.lt, x, left = true)
                }
                if (id == rightTriggerPointer) {
                    activeControls += "rt"
                    rtValue = triggerValue(layout.rt, x, left = false)
                }
            } else {
                if (layout.lt.rect.contains(x, y)) {
                    activeControls += "lt"
                    ltValue = 1f
                }
                if (layout.rt.rect.contains(x, y)) {
                    activeControls += "rt"
                    rtValue = 1f
                }
            }
            val triggerOwnsPointer = linearTriggers &&
                (id == leftTriggerPointer || id == rightTriggerPointer)
            if (!triggerOwnsPointer) {
                for (button in layout.buttons) {
                    if (button.bit < 0) continue
                    if (button.rect.contains(x, y)) activeControls += button.key
                }
                recordDpadVisual(x, y)
            }
        }

        if (!pointerExists(event, leftPointer, excludedPointerIndex)) leftPointer = null
        if (!pointerExists(event, rightPointer, excludedPointerIndex)) rightPointer = null
        if (!pointerExists(event, leftTriggerPointer, excludedPointerIndex)) leftTriggerPointer = null
        if (!pointerExists(event, rightTriggerPointer, excludedPointerIndex)) rightTriggerPointer = null
        updateGuideLongPress()
    }

    private fun clearVisualState() {
        activeControls.clear()
        activeDpad.clear()
        leftPointer = null
        rightPointer = null
        leftTriggerPointer = null
        rightTriggerPointer = null
        lx = 0f
        ly = 0f
        rx = 0f
        ry = 0f
        ltValue = 0f
        rtValue = 0f
        updateGuideLongPress()
        invalidate()
    }

    private fun acquirePointer(event: MotionEvent, pointerIndex: Int) {
        if (pointerIndex < 0 || pointerIndex >= event.pointerCount) return
        acquirePointerForPoint(
            event.getPointerId(pointerIndex),
            event.getX(pointerIndex),
            event.getY(pointerIndex),
        )
    }

    private fun acquirePointerForPoint(id: Int, x: Float, y: Float) {
        if (linearTriggers) {
            if (leftTriggerPointer == null && layout.lt.rect.contains(x, y)) {
                leftTriggerPointer = id
                return
            }
            if (rightTriggerPointer == null && layout.rt.rect.contains(x, y)) {
                rightTriggerPointer = id
                return
            }
        }
        if (isNonStickControlHit(x, y)) return
        if (leftPointer == null && layout.leftStick.hit(x, y)) {
            leftPointer = id
            return
        }
        if (rightPointer == null && layout.rightStick.hit(x, y)) {
            rightPointer = id
        }
    }

    private fun isNonStickControlHit(x: Float, y: Float): Boolean {
        if (layout.dpad.contains(x, y)) return true
        if (layout.lt.rect.contains(x, y) || layout.rt.rect.contains(x, y)) return true
        return layout.buttons.any { it.bit >= 0 && it.rect.contains(x, y) }
    }

    private fun releasePointer(pointerId: Int) {
        if (leftPointer == pointerId) leftPointer = null
        if (rightPointer == pointerId) rightPointer = null
        if (leftTriggerPointer == pointerId) leftTriggerPointer = null
        if (rightTriggerPointer == pointerId) rightTriggerPointer = null
    }

    private fun pointerExists(event: MotionEvent, pointerId: Int?, excludedPointerIndex: Int): Boolean {
        if (pointerId == null) return false
        for (i in 0 until event.pointerCount) {
            if (i == excludedPointerIndex) continue
            if (event.getPointerId(i) == pointerId) return true
        }
        return false
    }

    private fun axisFor(stick: StickSpec, x: Float, y: Float): Pair<Float, Float> {
        var dx = x - stick.cx
        var dy = y - stick.cy
        val maxR = stick.maxR
        val dist = sqrt(dx * dx + dy * dy)
        if (dist > maxR && dist > 0f) {
            dx = dx / dist * maxR
            dy = dy / dist * maxR
        }
        return Pair((dx / maxR).coerceIn(-1f, 1f), (dy / maxR).coerceIn(-1f, 1f))
    }

    private fun triggerValue(trigger: TriggerSpec, x: Float, left: Boolean): Float {
        if (trigger.rect.width() <= 0f) return 0f
        val fraction = if (left) {
            (x - trigger.rect.left) / trigger.rect.width()
        } else {
            (trigger.rect.right - x) / trigger.rect.width()
        }
        return fraction.coerceIn(0f, 1f)
    }

    private fun recordDpadVisual(x: Float, y: Float) {
        val r = if (mode == "ps") expandedFromCenter(layout.dpad, 1.15f) else layout.dpad
        if (!r.contains(x, y)) return
        if (mode == "ps") {
            val dx = x - r.centerX()
            val dy = y - r.centerY()
            activeDpad += if (kotlin.math.abs(dx) > kotlin.math.abs(dy)) {
                if (dx < 0f) "l" else "r"
            } else {
                if (dy < 0f) "u" else "d"
            }
            return
        }
        val aX = r.width() / 3f
        val aY = r.height() / 3f
        val localX = x - r.left
        val localY = y - r.top
        val middleX = localX >= aX && localX <= aX * 2f
        val middleY = localY >= aY && localY <= aY * 2f
        if (middleX && localY <= aY) activeDpad += "u"
        if (middleX && localY >= aY * 2f) activeDpad += "d"
        if (middleY && localX <= aX) activeDpad += "l"
        if (middleY && localX >= aX * 2f) activeDpad += "r"
    }

    private fun updateGuideLongPress() {
        val nowHeld = activeControls.contains("guide")
        if (nowHeld == guideHeld) return
        guideHeld = nowHeld
        handler.removeCallbacks(exitRunnable)
        if (guideHeld) {
            handler.postDelayed(exitRunnable, 1800)
        }
    }

    private fun drawTrigger(canvas: Canvas, trigger: TriggerSpec) {
        val active = activeControls.contains(trigger.key)
        if (!linearTriggers) {
            drawRaisedRoundRect(canvas, trigger.rect, dp(13f), active, if (active) NEU_AC else NEU_BG, NEU_AC)
            drawText(canvas, trigger.label, trigger.rect.centerX(), trigger.rect.centerY(), dp(13f), if (active) Color.WHITE else NEU_MUTED)
            return
        }

        val value = if (trigger.key == "lt") ltValue else rtValue
        drawRaisedRoundRect(canvas, trigger.rect, dp(13f), false, NEU_BG, NEU_AC)
        if (value > 0f) {
            drawLinearTriggerFill(canvas, trigger.rect, value, left = trigger.key == "lt")
        }
        drawText(
            canvas,
            trigger.label,
            trigger.rect.centerX(),
            trigger.rect.centerY(),
            dp(13f),
            if (active && value >= 0.48f) Color.WHITE else NEU_MUTED,
        )
    }

    private fun drawLinearTriggerFill(canvas: Canvas, rect: RectF, value: Float, left: Boolean) {
        val amount = value.coerceIn(0f, 1f)
        if (amount <= 0f) return
        val inset = dp(1f)
        val inner = RectF(rect).apply { inset(inset, inset) }
        val fillRect = if (left) {
            RectF(inner.left, inner.top, inner.left + inner.width() * amount, inner.bottom)
        } else {
            RectF(inner.right - inner.width() * amount, inner.top, inner.right, inner.bottom)
        }
        path.reset()
        path.addRoundRect(inner, dp(12f), dp(12f), Path.Direction.CW)
        canvas.save()
        canvas.clipPath(path)
        fillPaint.style = Paint.Style.FILL
        fillPaint.shader = LinearGradient(
            if (left) rect.left else rect.right,
            rect.centerY(),
            if (left) rect.right else rect.left,
            rect.centerY(),
            intArrayOf(alpha(NEU_AC, 10), alpha(NEU_AC, 209)),
            floatArrayOf(0f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawRect(fillRect, fillPaint)
        fillPaint.shader = null
        canvas.restore()
    }

    private fun drawRoundButton(canvas: Canvas, button: ButtonSpec, active: Boolean, activeColor: Int) {
        val radius = if (mode != "xbox" && button.kind == ButtonKind.CENTER) {
            button.rect.width() / 2f
        } else {
            dp(8f)
        }
        drawRaisedRoundRect(canvas, button.rect, radius, active, if (active) activeColor else NEU_BG, activeColor)
        val color = if (active) Color.WHITE else NEU_MUTED
        if (button.icon != null) {
            drawControlIcon(canvas, button.icon, button.rect, color)
        } else {
            drawText(canvas, button.label, button.rect.centerX(), button.rect.centerY(), dp(if (button.label.length > 4) 7.5f else 9.5f), color)
        }
    }

    private fun drawGuideButton(canvas: Canvas, button: ButtonSpec) {
        val active = activeControls.contains(button.key)
        val radius = button.rect.width() / 2f
        drawRaisedCircle(canvas, button.rect.centerX(), button.rect.centerY(), radius, active, if (active) darken(button.color) else NEU_BG, button.color)
        val color = if (active) Color.WHITE else button.color
        if (button.icon != null) {
            drawControlIcon(canvas, button.icon, button.rect, color)
        } else {
            drawText(canvas, button.label, button.rect.centerX(), button.rect.centerY(), dp(if (button.label.length > 1) 15f else 20f), color)
        }
    }

    private fun drawControlIcon(canvas: Canvas, icon: ControlIcon, rect: RectF, color: Int) {
        val inset = rect.width() * when (icon) {
            ControlIcon.XBOX, ControlIcon.DS4 -> 0.27f
            ControlIcon.CREATE -> 0.11f
            ControlIcon.VIEW, ControlIcon.MENU, ControlIcon.CUSTOM -> 0.24f
        }
        val iconRect = RectF(rect)
        iconRect.inset(inset, inset)
        if (icon == ControlIcon.CREATE) {
            iconRect.inset(-iconRect.width() * 0.25f, -iconRect.height() * 0.25f)
        }
        when (icon) {
            ControlIcon.XBOX -> drawVectorIcon(canvas, R.drawable.ic_np_xbox, iconRect, color)
            ControlIcon.DS4 -> drawVectorIcon(canvas, R.drawable.ic_np_ds4, iconRect, color)
            ControlIcon.VIEW -> drawVectorIcon(canvas, R.drawable.ic_np_view, iconRect, color)
            ControlIcon.MENU -> drawVectorIcon(canvas, R.drawable.ic_np_menu, iconRect, color)
            ControlIcon.CREATE -> drawVectorIcon(canvas, R.drawable.ic_np_create, iconRect, color)
            ControlIcon.CUSTOM -> drawVectorIcon(canvas, R.drawable.ic_np_custom, iconRect, color)
        }
    }

    private fun drawVectorIcon(canvas: Canvas, resId: Int, rect: RectF, color: Int) {
        val drawable = iconDrawables.getOrPut(resId) {
            resources.getDrawable(resId, context.theme).mutate()
        }
        drawable.setTint(color)
        drawable.setBounds(rect.left.toInt(), rect.top.toInt(), rect.right.toInt(), rect.bottom.toInt())
        drawable.draw(canvas)
    }

    private fun drawViewIcon(canvas: Canvas, rect: RectF, color: Int) {
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = max(dp(1.4f), rect.width() * 0.13f)
        strokePaint.strokeCap = Paint.Cap.ROUND
        strokePaint.strokeJoin = Paint.Join.ROUND
        strokePaint.color = color
        val w = rect.width() * 0.58f
        val h = rect.height() * 0.42f
        val r = dp(2f)
        canvas.drawRoundRect(RectF(rect.left, rect.centerY() - h * 0.35f, rect.left + w, rect.centerY() + h * 0.65f), r, r, strokePaint)
        canvas.drawRoundRect(RectF(rect.right - w, rect.centerY() - h * 0.65f, rect.right, rect.centerY() + h * 0.35f), r, r, strokePaint)
    }

    private fun drawMenuIcon(canvas: Canvas, rect: RectF, color: Int) {
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = max(dp(1.6f), rect.height() * 0.16f)
        strokePaint.strokeCap = Paint.Cap.ROUND
        strokePaint.color = color
        val x1 = rect.left
        val x2 = rect.right
        canvas.drawLine(x1, rect.top + rect.height() * 0.18f, x2, rect.top + rect.height() * 0.18f, strokePaint)
        canvas.drawLine(x1, rect.centerY(), x2, rect.centerY(), strokePaint)
        canvas.drawLine(x1, rect.bottom - rect.height() * 0.18f, x2, rect.bottom - rect.height() * 0.18f, strokePaint)
    }

    private fun drawCreateIcon(canvas: Canvas, rect: RectF, color: Int) {
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = max(dp(1.6f), rect.width() * 0.16f)
        strokePaint.strokeCap = Paint.Cap.ROUND
        strokePaint.strokeJoin = Paint.Join.ROUND
        strokePaint.color = color
        canvas.drawLine(rect.centerX(), rect.top, rect.centerX(), rect.bottom, strokePaint)
        canvas.drawLine(rect.left, rect.top + rect.height() * 0.2f, rect.centerX() - rect.width() * 0.18f, rect.bottom, strokePaint)
        canvas.drawLine(rect.right, rect.top + rect.height() * 0.2f, rect.centerX() + rect.width() * 0.18f, rect.bottom, strokePaint)
    }

    private fun drawTouchSurface(canvas: Canvas, rect: RectF) {
        drawSoftRoundRectShadow(canvas, rect, dp(10f), dp(3f), dp(4f), alpha(0xFF003457.toInt(), 38))
        fillPaint.style = Paint.Style.FILL
        fillPaint.color = alpha(0xFFC3D9EA.toInt(), 184)
        canvas.drawRoundRect(rect, dp(10f), dp(10f), fillPaint)
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = dp(1f)
        strokePaint.color = alpha(Color.WHITE, 235)
        canvas.drawRoundRect(rect, dp(10f), dp(10f), strokePaint)

        fillPaint.color = alpha(NEU_MUTED, 72)
        val spacing = dp(8f)
        val edgePadding = dp(8f)
        val rowCount = max(1, ((rect.height() - edgePadding * 2f) / spacing).toInt() + 1)
        val fullColumnCount = max(1, ((rect.width() - edgePadding * 2f) / spacing).toInt() + 1)
        val startY = rect.centerY() - (rowCount - 1) * spacing / 2f
        for (row in 0 until rowCount) {
            val columnCount = max(1, fullColumnCount - if (row % 2 == 0) 0 else 1)
            val startX = rect.centerX() - (columnCount - 1) * spacing / 2f
            val y = startY + row * spacing
            for (column in 0 until columnCount) {
                canvas.drawCircle(startX + column * spacing, y, dp(0.9f), fillPaint)
            }
        }
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = dp(1.5f)
        strokePaint.strokeCap = Paint.Cap.ROUND
        strokePaint.color = alpha(NEU_AC, 82)
        canvas.drawLine(rect.left + rect.width() * 0.12f, rect.top + dp(1.5f), rect.right - rect.width() * 0.12f, rect.top + dp(1.5f), strokePaint)
    }

    private fun drawFaceButton(canvas: Canvas, button: ButtonSpec) {
        val active = activeControls.contains(button.key)
        val r = button.rect.width() / 2f
        drawRaisedCircle(canvas, button.rect.centerX(), button.rect.centerY(), r, active, if (active) button.color else NEU_BG, button.color)
        drawText(canvas, button.label, button.rect.centerX(), button.rect.centerY(), dp(16f), if (active) Color.WHITE else button.color)
    }

    private fun drawStick(canvas: Canvas, stick: StickSpec, ax: Float, ay: Float) {
        val outerR = stick.size * 0.5f
        val wellR = stick.size * 0.3875f
        val capR = stick.size * 0.255f
        val innerR = stick.size * 0.205f
        val visualTravel = stick.maxR * 0.62f
        val capX = stick.cx + ax * visualTravel
        val capY = stick.cy + ay * visualTravel

        fillPaint.style = Paint.Style.FILL

        drawStickOuterShell(canvas, stick.cx, stick.cy, outerR)
        drawStickWell(canvas, stick.cx, stick.cy, wellR)
        drawStickCapShadow(canvas, capX, capY, capR, ax, ay)
        drawStickCap(canvas, capX, capY, capR, innerR)
        drawStickCenter(canvas, capX, capY, innerR)

        val dotR = innerR * 0.075f
        val dotD = innerR * 0.68f
        drawStickDot(canvas, capX, capY - dotD, dotR)
        drawStickDot(canvas, capX + dotD, capY, dotR)
        drawStickDot(canvas, capX, capY + dotD, dotR)
        drawStickDot(canvas, capX - dotD, capY, dotR)
    }

    private fun drawStickOuterShell(canvas: Canvas, cx: Float, cy: Float, r: Float) {
        drawSoftOvalShadow(canvas, cx + r * 0.06f, cy + r * 0.14f, r * 1.28f, r * 1.08f, alpha(NEU_DARK, 70))
        drawSoftCircleGlow(canvas, cx - r * 0.28f, cy - r * 0.32f, r * 1.08f, alpha(Color.WHITE, 86))

        fillPaint.color = Color.WHITE
        fillPaint.shader = LinearGradient(
            cx,
            cy - r,
            cx,
            cy + r,
            intArrayOf(0xFFA4AEB4.toInt(), 0xFFC7D2D8.toInt(), 0xFFF8FAFB.toInt()),
            floatArrayOf(0f, 0.48f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, r, fillPaint)
        fillPaint.shader = null
        clipCircle(canvas, cx, cy, r) {
            drawSoftCircleShadow(canvas, cx, cy - r * 0.56f, r * 0.86f, alpha(NEU_DARK, 38))
            drawSoftCircleGlow(canvas, cx, cy + r * 0.64f, r * 0.76f, alpha(Color.WHITE, 112))
        }
    }

    private fun drawStickWell(canvas: Canvas, cx: Float, cy: Float, r: Float) {
        fillPaint.color = Color.WHITE
        fillPaint.shader = RadialGradient(
            cx,
            cy,
            r,
            intArrayOf(0xFFEDF2F4.toInt(), 0xFFC9D3D8.toInt(), 0xFF89979E.toInt(), 0xFF43535B.toInt()),
            floatArrayOf(0f, 0.42f, 0.72f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, r, fillPaint)
        fillPaint.shader = null
        clipCircle(canvas, cx, cy, r) {
            drawSoftCircleShadow(canvas, cx, cy - r * 0.7f, r * 0.74f, alpha(Color.BLACK, 46))
            drawSoftCircleShadow(canvas, cx, cy + r * 0.78f, r * 0.64f, alpha(Color.BLACK, 18))
            drawSoftCircleGlow(canvas, cx, cy + r * 0.56f, r * 0.54f, alpha(Color.WHITE, 70))
        }
    }

    private fun drawStickCapShadow(canvas: Canvas, cx: Float, cy: Float, r: Float, ax: Float, ay: Float) {
        val oppositeX = -ax * r
        val oppositeY = -ay * r
        drawSoftOvalShadow(canvas, cx + oppositeX * 0.34f, cy + r * 0.44f + oppositeY * 0.34f, r * 1.12f, r * 0.58f, alpha(Color.BLACK, 128))
        drawSoftOvalShadow(canvas, cx + oppositeX * 0.62f, cy + r * 0.86f + oppositeY * 0.62f, r * 1.34f, r * 0.48f, alpha(Color.BLACK, 72))
        drawSoftOvalShadow(canvas, cx + oppositeX * 0.86f, cy + r * 1.42f + oppositeY * 0.86f, r * 1.5f, r * 0.38f, alpha(Color.BLACK, 42))
        drawSoftCircleGlow(canvas, cx - r * 0.18f, cy - r * 0.42f, r * 1.02f, alpha(Color.WHITE, 94))
    }

    private fun drawStickCap(canvas: Canvas, cx: Float, cy: Float, r: Float, innerR: Float) {
        fillPaint.color = Color.WHITE
        fillPaint.shader = LinearGradient(
            cx,
            cy - r,
            cx,
            cy + r,
            intArrayOf(0xFFF4F6F6.toInt(), 0xFFD1DBDF.toInt(), 0xFF9EADB4.toInt(), 0xFF7F9098.toInt()),
            floatArrayOf(0f, 0.34f, 0.74f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, r, fillPaint)
        fillPaint.shader = null

        clipCircle(canvas, cx, cy, r) {
            drawSoftCircleGlow(canvas, cx, cy - r * 0.66f, r * 0.94f, alpha(Color.WHITE, 150))
            drawSoftCircleShadow(canvas, cx, cy + r * 0.88f, r * 0.74f, alpha(NEU_DARK, 68))
            drawSoftCircleShadow(canvas, cx, cy + r * 1.16f, r * 0.58f, alpha(Color.BLACK, 26))
            drawSoftCircleGlow(canvas, cx, cy - innerR * 0.95f, innerR * 0.58f, alpha(Color.WHITE, 84))
        }
    }

    private fun drawStickCenter(canvas: Canvas, cx: Float, cy: Float, r: Float) {
        fillPaint.color = Color.WHITE
        fillPaint.shader = LinearGradient(
            cx,
            cy - r,
            cx,
            cy + r,
            intArrayOf(0xFF9EACB4.toInt(), 0xFFC2CDD2.toInt(), 0xFFE5EBED.toInt()),
            floatArrayOf(0f, 0.55f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, r, fillPaint)
        fillPaint.shader = null

        clipCircle(canvas, cx, cy, r) {
            drawSoftCircleShadow(canvas, cx, cy - r * 0.72f, r * 0.72f, alpha(NEU_DARK, 78))
            drawSoftCircleGlow(canvas, cx, cy + r * 0.7f, r * 0.62f, alpha(Color.WHITE, 86))
        }
    }

    private fun drawStickDot(canvas: Canvas, cx: Float, cy: Float, r: Float) {
        drawSoftCircleShadow(canvas, cx, cy + r * 1.15f, r * 2.0f, alpha(Color.BLACK, 70))
        fillPaint.color = Color.WHITE
        fillPaint.shader = LinearGradient(
            cx,
            cy - r,
            cx,
            cy + r,
            intArrayOf(0xFFFFFFFF.toInt(), 0xFFE8EEF1.toInt(), 0xFFB7C3C9.toInt()),
            floatArrayOf(0f, 0.55f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, r, fillPaint)
        fillPaint.shader = null
    }

    private fun drawDpad(canvas: Canvas, rect: RectF) {
        if (mode == "xbox") {
            drawXboxDpad(canvas, rect)
        } else {
            drawPsDpad(canvas, rect)
        }
    }

    private fun drawXboxDpad(canvas: Canvas, rect: RectF) {
        val cx = rect.centerX()
        val cy = rect.centerY()
        val size = rect.width()
        val r = size * 0.44f
        fillPaint.style = Paint.Style.FILL
        drawSoftCircleShadow(canvas, cx + dp(3.5f), cy + dp(5.5f), r * 1.12f, alpha(NEU_DARK, 54))
        fillPaint.color = Color.WHITE
        fillPaint.shader = RadialGradient(
            cx - r * 0.25f,
            cy - r * 0.34f,
            r * 1.2f,
            intArrayOf(0xFFF7FBFD.toInt(), 0xFFE1EDF5.toInt(), 0xFFC8D8E4.toInt()),
            floatArrayOf(0f, 0.6f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, r, fillPaint)
        fillPaint.shader = null
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = dp(1f)
        strokePaint.strokeJoin = Paint.Join.ROUND
        strokePaint.strokeCap = Paint.Cap.ROUND
        strokePaint.color = KEY_BORDER
        canvas.drawCircle(cx, cy, r, strokePaint)

        val cross = xboxDpadCrossPath(cx, cy, size)
        fillPaint.color = Color.WHITE
        fillPaint.shader = LinearGradient(
            cx,
            cy - r,
            cx,
            cy + r,
            intArrayOf(0xFFFBFDFE.toInt(), 0xFFEAF4FA.toInt(), 0xFFD0E0EA.toInt()),
            floatArrayOf(0f, 0.55f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawPath(cross, fillPaint)
        fillPaint.shader = null
        val activeFill = alpha(NEU_AC, 96)
        for (dir in activeDpad) {
            val activePath = xboxDpadArmPath(cx, cy, size, dir)
            fillPaint.color = activeFill
            canvas.drawPath(activePath, fillPaint)
            strokePaint.style = Paint.Style.STROKE
            strokePaint.strokeWidth = dp(1f)
            strokePaint.color = KEY_BORDER_ACTIVE
            canvas.drawPath(activePath, strokePaint)
        }
        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = dp(1f)
        strokePaint.strokeJoin = Paint.Join.ROUND
        strokePaint.strokeCap = Paint.Cap.ROUND
        strokePaint.color = KEY_BORDER
        canvas.drawPath(cross, strokePaint)
    }

    private fun drawPsDpad(canvas: Canvas, rect: RectF) {
        val cx = rect.centerX()
        val cy = rect.centerY()
        val size = rect.width()
        val dirs = listOf("u", "r", "d", "l")
        val fullShadow = Path()
        for (dir in dirs) {
            fullShadow.addPath(psDpadPetalPath(cx, cy, size, dir))
        }
        drawSoftPathShadow(canvas, fullShadow, dp(3.5f), dp(5.2f), alpha(NEU_DARK, 84))

        for (dir in dirs) {
            val petal = psDpadPetalPath(cx, cy, size, dir)
            val active = activeDpad.contains(dir)
            fillPaint.style = Paint.Style.FILL
            fillPaint.color = Color.WHITE
            fillPaint.shader = if (active) {
                LinearGradient(
                    cx,
                    cy - size * 0.42f,
                    cx,
                    cy + size * 0.42f,
                    intArrayOf(lighten(NEU_AC, 0.22f), NEU_AC, darken(NEU_AC)),
                    floatArrayOf(0f, 0.55f, 1f),
                    Shader.TileMode.CLAMP,
                )
            } else {
                LinearGradient(
                    cx,
                    cy - size * 0.42f,
                    cx,
                    cy + size * 0.42f,
                    intArrayOf(0xFFF1FAFF.toInt(), NEU_BG, 0xFFC5D9E8.toInt()),
                    floatArrayOf(0f, 0.5f, 1f),
                    Shader.TileMode.CLAMP,
                )
            }
            canvas.drawPath(petal, fillPaint)
            fillPaint.shader = null
            strokePaint.style = Paint.Style.STROKE
            strokePaint.strokeWidth = dp(1f)
            strokePaint.strokeJoin = Paint.Join.ROUND
            strokePaint.strokeCap = Paint.Cap.ROUND
            strokePaint.color = if (active) KEY_BORDER_ACTIVE else KEY_BORDER
            canvas.drawPath(petal, strokePaint)
        }
    }

    private fun xboxDpadCrossPath(cx: Float, cy: Float, size: Float): Path {
        val long = size * 0.34f
        val half = size * 0.13f
        val r = size * 0.04f
        return Path().apply {
            moveTo(cx - half, cy - long + r)
            quadTo(cx - half, cy - long, cx - half + r, cy - long)
            lineTo(cx + half - r, cy - long)
            quadTo(cx + half, cy - long, cx + half, cy - long + r)
            lineTo(cx + half, cy - half)
            lineTo(cx + long - r, cy - half)
            quadTo(cx + long, cy - half, cx + long, cy - half + r)
            lineTo(cx + long, cy + half - r)
            quadTo(cx + long, cy + half, cx + long - r, cy + half)
            lineTo(cx + half, cy + half)
            lineTo(cx + half, cy + long - r)
            quadTo(cx + half, cy + long, cx + half - r, cy + long)
            lineTo(cx - half + r, cy + long)
            quadTo(cx - half, cy + long, cx - half, cy + long - r)
            lineTo(cx - half, cy + half)
            lineTo(cx - long + r, cy + half)
            quadTo(cx - long, cy + half, cx - long, cy + half - r)
            lineTo(cx - long, cy - half + r)
            quadTo(cx - long, cy - half, cx - long + r, cy - half)
            lineTo(cx - half, cy - half)
            close()
        }
    }

    private fun xboxDpadArmPath(cx: Float, cy: Float, size: Float, dir: String): Path {
        val long = size * 0.32f
        val half = size * 0.115f
        val center = size * 0.02f
        val r = size * 0.035f
        val rect = when (dir) {
            "u" -> RectF(cx - half, cy - long, cx + half, cy - center)
            "d" -> RectF(cx - half, cy + center, cx + half, cy + long)
            "l" -> RectF(cx - long, cy - half, cx - center, cy + half)
            "r" -> RectF(cx + center, cy - half, cx + long, cy + half)
            else -> RectF(cx, cy, cx, cy)
        }
        return Path().apply {
            addRoundRect(rect, r, r, Path.Direction.CW)
        }
    }

    private fun psDpadPetalPath(cx: Float, cy: Float, size: Float, dir: String): Path {
        val baseArm = size / 3f
        val arm = baseArm * 1.5f
        val centerDistance = baseArm * 0.95f
        val left = cx - centerDistance - arm / 2f
        val top = cy - arm / 2f
        val scale = min(arm / 36f, arm / 28f)
        fun x(value: Float) = left + (arm - 36f * scale) / 2f + value * scale
        fun y(value: Float) = top + (arm - 28f * scale) / 2f + value * scale
        val p = Path().apply {
            moveTo(x(1f), y(13.959f))
            cubicTo(x(1.00015f), y(13.9306f), x(1.0003f), y(13.8877f), x(1.00098f), y(13.8311f))
            cubicTo(x(1.00233f), y(13.7173f), x(1.00502f), y(13.5478f), x(1.01074f), y(13.332f))
            cubicTo(x(1.02219f), y(12.9003f), x(1.04599f), y(12.2809f), x(1.09277f), y(11.5361f))
            cubicTo(x(1.1866f), y(10.0427f), x(1.37474f), y(8.06038f), x(1.74902f), y(6.08008f))
            cubicTo(x(2.4189f), y(2.53679f), x(5.0191f), y(1.00015f), x(7.65918f), y(1f))
            cubicTo(x(9.14848f), y(1f), x(12.7541f), y(1.18177f), x(16.3311f), y(1.50293f))
            cubicTo(x(18.1157f), y(1.66317f), x(19.8774f), y(1.85667f), x(21.3525f), y(2.07715f))
            cubicTo(x(22.8634f), y(2.30298f), x(23.97f), y(2.54288f), x(24.5127f), y(2.7666f))
            cubicTo(x(25.031f), y(2.98035f), x(25.9103f), y(3.58175f), x(27.0146f), y(4.48242f))
            cubicTo(x(28.0881f), y(5.35793f), x(29.2877f), y(6.44324f), x(30.4238f), y(7.53613f))
            cubicTo(x(31.5596f), y(8.62871f), x(32.6203f), y(9.71769f), x(33.416f), y(10.5957f))
            cubicTo(x(33.8147f), y(11.0356f), x(34.1387f), y(11.4138f), x(34.3701f), y(11.708f))
            cubicTo(x(34.4862f), y(11.8556f), x(34.5717f), y(11.973f), x(34.6289f), y(12.0596f))
            cubicTo(x(34.6564f), y(12.1011f), x(34.6713f), y(12.1276f), x(34.6787f), y(12.1406f))
            cubicTo(x(34.8334f), y(12.5947f), x(34.917f), y(13.0601f), x(34.959f), y(13.4238f))
            cubicTo(x(34.98f), y(13.6062f), x(34.99f), y(13.7569f), x(34.9951f), y(13.8594f))
            cubicTo(x(34.9976f), y(13.9105f), x(34.9994f), y(13.9494f), x(35f), y(13.9736f))
            lineTo(x(35f), y(14.0264f))
            cubicTo(x(34.9994f), y(14.0506f), x(34.9976f), y(14.0895f), x(34.9951f), y(14.1406f))
            cubicTo(x(34.99f), y(14.2431f), x(34.98f), y(14.3938f), x(34.959f), y(14.5762f))
            cubicTo(x(34.9169f), y(14.9402f), x(34.8336f), y(15.406f), x(34.6787f), y(15.8604f))
            cubicTo(x(34.6712f), y(15.8736f), x(34.6559f), y(15.8997f), x(34.6289f), y(15.9404f))
            cubicTo(x(34.5717f), y(16.027f), x(34.4862f), y(16.1444f), x(34.3701f), y(16.292f))
            cubicTo(x(34.1387f), y(16.5862f), x(33.8147f), y(16.9644f), x(33.416f), y(17.4043f))
            cubicTo(x(32.6203f), y(18.2823f), x(31.5596f), y(19.3713f), x(30.4238f), y(20.4639f))
            cubicTo(x(29.2877f), y(21.5568f), x(28.0881f), y(22.6421f), x(27.0146f), y(23.5176f))
            cubicTo(x(25.9103f), y(24.4182f), x(25.031f), y(25.0197f), x(24.5127f), y(25.2334f))
            cubicTo(x(23.97f), y(25.4571f), x(22.8634f), y(25.697f), x(21.3525f), y(25.9229f))
            cubicTo(x(19.8774f), y(26.1433f), x(18.1157f), y(26.3368f), x(16.3311f), y(26.4971f))
            cubicTo(x(12.7541f), y(26.8182f), x(9.14848f), y(27f), x(7.65918f), y(27f))
            cubicTo(x(5.0191f), y(26.9998f), x(2.41891f), y(25.4632f), x(1.74902f), y(21.9199f))
            cubicTo(x(1.37474f), y(19.9396f), x(1.1866f), y(17.9573f), x(1.09277f), y(16.4639f))
            cubicTo(x(1.04599f), y(15.7191f), x(1.02219f), y(15.0997f), x(1.01074f), y(14.668f))
            cubicTo(x(1.00502f), y(14.4522f), x(1.00233f), y(14.2827f), x(1.00098f), y(14.1689f))
            cubicTo(x(1.0003f), y(14.1123f), x(1.00015f), y(14.0694f), x(1f), y(14.041f))
            lineTo(x(1f), y(13.959f))
            close()
        }
        val angle = when (dir) {
            "u" -> 90f
            "r" -> 180f
            "d" -> 270f
            else -> 0f
        }
        if (angle != 0f) {
            val matrix = Matrix()
            matrix.setRotate(angle, cx, cy)
            p.transform(matrix)
        }
        return p
    }

    private fun drawDpadArm(
        canvas: Canvas,
        key: String,
        rect: RectF,
        top: Boolean = false,
        bottom: Boolean = false,
        left: Boolean = false,
        right: Boolean = false,
    ) {
        val active = activeDpad.contains(key)
        val r = dp(7f)
        path.reset()
        val radii = floatArrayOf(
            if (left || top) r else dp(3f), if (left || top) r else dp(3f),
            if (right || top) r else dp(3f), if (right || top) r else dp(3f),
            if (right || bottom) r else dp(3f), if (right || bottom) r else dp(3f),
            if (left || bottom) r else dp(3f), if (left || bottom) r else dp(3f),
        )
        path.addRoundRect(rect, radii, Path.Direction.CW)
        drawRaisedPath(canvas, path, active, if (active) NEU_AC else NEU_BG, NEU_AC)
    }

    private fun drawSoftCircleShadow(canvas: Canvas, cx: Float, cy: Float, radius: Float, color: Int) {
        val a = Color.alpha(color)
        fillPaint.style = Paint.Style.FILL
        fillPaint.color = Color.WHITE
        fillPaint.shader = RadialGradient(
            cx,
            cy,
            radius,
            intArrayOf(alpha(color, a), alpha(color, (a * 0.34f).toInt()), alpha(color, 0)),
            floatArrayOf(0f, 0.58f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, radius, fillPaint)
        fillPaint.shader = null
    }

    private fun drawSoftCircleGlow(canvas: Canvas, cx: Float, cy: Float, radius: Float, color: Int) {
        val a = Color.alpha(color)
        fillPaint.style = Paint.Style.FILL
        fillPaint.color = Color.WHITE
        fillPaint.shader = RadialGradient(
            cx,
            cy,
            radius,
            intArrayOf(alpha(color, a), alpha(color, (a * 0.28f).toInt()), alpha(color, 0)),
            floatArrayOf(0f, 0.5f, 1f),
            Shader.TileMode.CLAMP,
        )
        canvas.drawCircle(cx, cy, radius, fillPaint)
        fillPaint.shader = null
    }

    private fun drawSoftOvalShadow(canvas: Canvas, cx: Float, cy: Float, radiusX: Float, radiusY: Float, color: Int) {
        if (radiusX <= 0f || radiusY <= 0f) return
        canvas.save()
        canvas.scale(1f, radiusY / radiusX, cx, cy)
        drawSoftCircleShadow(canvas, cx, cy, radiusX, color)
        canvas.restore()
    }

    private inline fun clipCircle(canvas: Canvas, cx: Float, cy: Float, radius: Float, draw: () -> Unit) {
        path.reset()
        path.addCircle(cx, cy, radius, Path.Direction.CW)
        canvas.save()
        canvas.clipPath(path)
        draw()
        canvas.restore()
    }

    private fun drawSoftPathShadow(canvas: Canvas, path: Path, dx: Float, dy: Float, color: Int) {
        fillPaint.style = Paint.Style.FILL
        fillPaint.color = alpha(color, (Color.alpha(color) * 0.52f).toInt())
        canvas.save()
        canvas.translate(dx, dy)
        canvas.drawPath(path, fillPaint)
        canvas.restore()
        fillPaint.color = Color.WHITE
    }

    private fun drawSoftRoundRectShadow(canvas: Canvas, rect: RectF, radius: Float, dx: Float, dy: Float, color: Int) {
        fillPaint.style = Paint.Style.FILL
        val shadowRect = RectF(rect).apply {
            inset(-dp(1.2f), -dp(1.2f))
            offset(dx, dy)
        }
        fillPaint.color = color
        canvas.drawRoundRect(shadowRect, radius + dp(1.2f), radius + dp(1.2f), fillPaint)
        fillPaint.color = Color.WHITE
    }

    private fun drawRaisedRoundRect(canvas: Canvas, rect: RectF, radius: Float, active: Boolean, fill: Int, accent: Int) {
        fillPaint.style = Paint.Style.FILL
        drawSoftRoundRectShadow(canvas, rect, radius, dp(3f), dp(4f), alpha(0xFF5E7280.toInt(), if (active) 66 else 48))
        val highlightRect = RectF(rect).apply { offset(-dp(1.2f), -dp(1.2f)) }
        fillPaint.color = alpha(Color.WHITE, if (active) 38 else 54)
        canvas.drawRoundRect(highlightRect, radius, radius, fillPaint)

        fillPaint.color = Color.WHITE
        fillPaint.shader = if (active) {
            LinearGradient(
                rect.centerX(),
                rect.top,
                rect.centerX(),
                rect.bottom,
                intArrayOf(lighten(accent, 0.18f), accent, darken(accent)),
                floatArrayOf(0f, 0.55f, 1f),
                Shader.TileMode.CLAMP,
            )
        } else {
            LinearGradient(
                rect.centerX(),
                rect.top,
                rect.centerX(),
                rect.bottom,
                intArrayOf(0xFFF1FAFF.toInt(), fill, 0xFFC5D9E8.toInt()),
                floatArrayOf(0f, 0.55f, 1f),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawRoundRect(rect, radius, radius, fillPaint)
        fillPaint.shader = null

        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = dp(1f)
        strokePaint.strokeCap = Paint.Cap.BUTT
        strokePaint.strokeJoin = Paint.Join.ROUND
        strokePaint.color = if (active) KEY_BORDER_ACTIVE else KEY_BORDER
        canvas.drawRoundRect(rect, radius, radius, strokePaint)
    }

    private fun drawRaisedCircle(canvas: Canvas, cx: Float, cy: Float, radius: Float, active: Boolean, fill: Int, accent: Int) {
        fillPaint.style = Paint.Style.FILL
        drawSoftCircleShadow(canvas, cx + dp(2.8f), cy + dp(3.8f), radius * 1.12f, alpha(0xFF5E7280.toInt(), if (active) 76 else 58))
        drawSoftCircleGlow(canvas, cx - dp(1.8f), cy - dp(1.8f), radius * 1.04f, alpha(Color.WHITE, if (active) 48 else 66))

        fillPaint.color = Color.WHITE
        fillPaint.shader = if (active) {
            RadialGradient(
                cx - radius * 0.25f,
                cy - radius * 0.35f,
                radius * 1.1f,
                intArrayOf(lighten(accent, 0.26f), accent, darken(accent)),
                floatArrayOf(0f, 0.6f, 1f),
                Shader.TileMode.CLAMP,
            )
        } else {
            RadialGradient(
                cx - radius * 0.25f,
                cy - radius * 0.35f,
                radius * 1.15f,
                intArrayOf(0xFFF3FBFF.toInt(), fill, 0xFFC2D6E5.toInt()),
                floatArrayOf(0f, 0.58f, 1f),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawCircle(cx, cy, radius, fillPaint)
        fillPaint.shader = null

        strokePaint.style = Paint.Style.STROKE
        strokePaint.strokeWidth = dp(0.85f)
        strokePaint.strokeCap = Paint.Cap.BUTT
        strokePaint.strokeJoin = Paint.Join.ROUND
        strokePaint.color = alpha(accent, if (active) 118 else 46)
        canvas.drawCircle(cx, cy, radius, strokePaint)
    }

    private fun drawRaisedPath(canvas: Canvas, path: Path, active: Boolean, fill: Int, accent: Int) {
        fillPaint.color = if (active) fill else NEU_DS
        if (!active) {
            canvas.save()
            canvas.translate(dp(3f), dp(3f))
            canvas.drawPath(path, fillPaint)
            canvas.restore()
            fillPaint.color = alpha(Color.WHITE, 140)
            canvas.save()
            canvas.translate(-dp(3f), -dp(3f))
            canvas.drawPath(path, fillPaint)
            canvas.restore()
        }
        fillPaint.color = fill
        canvas.drawPath(path, fillPaint)
        if (!active) {
            strokePaint.color = alpha(accent, 45)
            canvas.drawPath(path, strokePaint)
        }
    }

    private fun drawText(canvas: Canvas, text: String, cx: Float, cy: Float, textSizePx: Float, color: Int) {
        textPaint.color = color
        textPaint.textSize = textSizePx * scaledDensity / density
        val baseline = cy - (textPaint.descent() + textPaint.ascent()) / 2f
        canvas.drawText(text, cx, baseline, textPaint)
    }

    private fun stickConfig(id: String, stick: StickSpec): Map<String, Any> {
        return mapOf(
            "id" to id,
            "cx" to stick.cx,
            "cy" to stick.cy,
            "maxR" to stick.maxR,
            "activationR" to stick.size * 0.5f,
        )
    }

    private fun rectConfig(rect: RectF, id: String? = null, bit: Int? = null): Map<String, Any> {
        val item = mutableMapOf<String, Any>(
            "left" to rect.left,
            "top" to rect.top,
            "right" to rect.right,
            "bottom" to rect.bottom,
        )
        if (id != null) item["id"] = id
        if (bit != null) item["bit"] = bit
        return item
    }

    private fun centeredSquare(cx: Float, cy: Float, size: Float): RectF {
        return RectF(cx - size / 2f, cy - size / 2f, cx + size / 2f, cy + size / 2f)
    }

    private fun expandedFromCenter(rect: RectF, scale: Float): RectF {
        val halfWidth = rect.width() * scale / 2f
        val halfHeight = rect.height() * scale / 2f
        return RectF(
            rect.centerX() - halfWidth,
            rect.centerY() - halfHeight,
            rect.centerX() + halfWidth,
            rect.centerY() + halfHeight,
        )
    }

    private fun dp(value: Float): Float = value * density

    private fun clamp(value: Float, min: Float, max: Float): Float = min(max(value, min), max)

    private fun alpha(color: Int, alpha: Int): Int {
        return Color.argb(alpha.coerceIn(0, 255), Color.red(color), Color.green(color), Color.blue(color))
    }

    private fun darken(color: Int): Int {
        return Color.rgb(
            (Color.red(color) * 0.78f).toInt().coerceIn(0, 255),
            (Color.green(color) * 0.78f).toInt().coerceIn(0, 255),
            (Color.blue(color) * 0.78f).toInt().coerceIn(0, 255),
        )
    }

    private fun lighten(color: Int, amount: Float): Int {
        val a = amount.coerceIn(0f, 1f)
        return Color.rgb(
            (Color.red(color) + (255 - Color.red(color)) * a).toInt().coerceIn(0, 255),
            (Color.green(color) + (255 - Color.green(color)) * a).toInt().coerceIn(0, 255),
            (Color.blue(color) + (255 - Color.blue(color)) * a).toInt().coerceIn(0, 255),
        )
    }

    private data class GamepadLayout(
        val width: Float,
        val height: Float,
        val lt: TriggerSpec,
        val rt: TriggerSpec,
        val leftStick: StickSpec,
        val rightStick: StickSpec,
        val dpad: RectF,
        val buttons: List<ButtonSpec>,
    ) {
        companion object {
            fun empty(): GamepadLayout {
                val emptyRect = RectF()
                val trigger = TriggerSpec("", "", emptyRect)
                val stick = StickSpec("", 0f, 0f, 0f, "")
                return GamepadLayout(0f, 0f, trigger, trigger, stick, stick, emptyRect, emptyList())
            }
        }
    }

    private data class StickSpec(
        val id: String,
        val cx: Float,
        val cy: Float,
        val size: Float,
        val label: String,
    ) {
        val maxR: Float get() = size * 0.27f
        fun hit(x: Float, y: Float): Boolean {
            val dx = x - cx
            val dy = y - cy
            val r = size * 0.5f
            return dx * dx + dy * dy <= r * r
        }
    }

    private data class TriggerSpec(
        val key: String,
        val label: String,
        val rect: RectF,
    )

    private data class ButtonSpec(
        val key: String,
        val bit: Int,
        val label: String,
        val rect: RectF,
        val color: Int,
        val kind: ButtonKind,
        val icon: ControlIcon? = null,
    )

    private enum class ControlIcon {
        XBOX,
        DS4,
        VIEW,
        MENU,
        CREATE,
        CUSTOM,
    }

    private enum class ButtonKind {
        FACE,
        GUIDE,
        CENTER,
        SHOULDER,
        STICK_PRESS,
        TOUCH_SURFACE,
    }

    companion object {
        private const val NEU_BG = 0xFFD3E4F3.toInt()
        private const val NEU_DS = 0xFFA9BCCE.toInt()
        private const val NEU_AC = 0xFF1B8EF2.toInt()
        private const val NEU_MUTED = 0xFF6A8EAA.toInt()
        private const val NEU_DARK = 0xFF26333D.toInt()
        private const val KEY_BORDER = 0xFFC4D9F0.toInt()
        private const val KEY_BORDER_ACTIVE = 0xFF1565C0.toInt()
        private const val XBOX_GREEN = 0xFF43A047.toInt()
        private const val XBOX_A = 0xFF43A047.toInt()
        private const val XBOX_B = 0xFFE53935.toInt()
        private const val XBOX_X = 0xFF1B8EF2.toInt()
        private const val XBOX_Y = 0xFFF5A623.toInt()
        private const val PS_TRI = 0xFF5CC49A.toInt()
        private const val PS_SQUARE = 0xFFC46BC4.toInt()
        private const val PS_CIRCLE = 0xFFE06060.toInt()
        private const val PS_CROSS = 0xFF6EA8DE.toInt()
    }
}
