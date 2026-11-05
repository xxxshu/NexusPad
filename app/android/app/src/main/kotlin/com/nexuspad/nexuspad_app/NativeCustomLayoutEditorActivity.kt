package com.nexuspad.nexuspad_app

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.GridLayout
import android.widget.LinearLayout
import android.widget.PopupWindow
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import kotlin.math.min
import kotlin.math.roundToInt

class NativeCustomLayoutEditorActivity : Activity() {
    companion object {
        const val EXTRA_LAYOUT_JSON = "layoutJson"
        private const val BG = 0xFFD3E4F3.toInt()
        private const val PANEL = 0xFFF4F8FD.toInt()
        private const val STROKE = 0xFFD3E7FA.toInt()
        private const val ACCENT_DARK = 0xFF3569A5.toInt()
    }

    private lateinit var gamepadView: NativeGamepadView
    private lateinit var familyDropdown: TextView
    private lateinit var controlDropdown: TextView
    private lateinit var sizeSlider: CompactSlider
    private lateinit var sizeValue: TextView
    private lateinit var deleteButton: TextView
    private lateinit var controlPanel: LinearLayout
    private lateinit var expandPanelButton: View
    private val repeatHandler = Handler(Looper.getMainLooper())
    private var suppressFamilyCallback = false
    private var suppressControlCallback = false
    private var suppressSizeCallback = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        requestHighestRefreshRate()
        window.decorView.systemUiVisibility =
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
                View.SYSTEM_UI_FLAG_FULLSCREEN or
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE

        val layoutJson = intent?.getStringExtra(EXTRA_LAYOUT_JSON)
        val root = FrameLayout(this).apply { setBackgroundColor(BG) }
        gamepadView = NativeGamepadView(
            this,
            "custom",
            layoutJson,
            editorMode = true,
        ) {}
        root.addView(
            gamepadView,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )

        controlPanel = buildControlPanel()
        root.addView(
            controlPanel,
            FrameLayout.LayoutParams(dp(360), ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                topMargin = dp(10)
            },
        )
        expandPanelButton = panelToggleButton(
            pointsDown = true,
            description = "展开控件板",
        ) { setControlPanelCollapsed(false) }.apply {
            visibility = View.GONE
            elevation = dp(7).toFloat()
        }
        root.addView(
            expandPanelButton,
            FrameLayout.LayoutParams(dp(58), dp(34)).apply {
                gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                topMargin = dp(8)
            },
        )
        setContentView(root)
        root.post {
            val responsiveWidth = min(dp(390), (root.width * 0.435f).roundToInt())
                .coerceAtLeast(dp(270))
                .coerceAtMost((root.width - dp(16)).coerceAtLeast(dp(1)))
            controlPanel.layoutParams = (controlPanel.layoutParams as FrameLayout.LayoutParams).apply {
                width = responsiveWidth
            }
        }

        gamepadView.onEditorSelectionChanged = { selection ->
            runOnUiThread { updateSelectionControls(selection) }
        }
        gamepadView.post { updateSelectionControls(gamepadView.selectedCustomElement()) }
    }

    override fun onResume() {
        super.onResume()
        requestHighestRefreshRate()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) requestHighestRefreshRate()
    }

    private fun requestHighestRefreshRate() {
        try {
            val modes = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display?.supportedModes
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay.supportedModes
            }
            val mode = modes
                ?.filter { it.refreshRate > 0f }
                ?.maxWithOrNull(
                    compareBy<android.view.Display.Mode> { it.refreshRate }
                        .thenBy { it.physicalWidth * it.physicalHeight },
                )
                ?: return
            val attrs = window.attributes
            attrs.preferredDisplayModeId = mode.modeId
            attrs.preferredRefreshRate = mode.refreshRate
            window.attributes = attrs
            if (Build.VERSION.SDK_INT >= 35) {
                window.decorView.setRequestedFrameRate(mode.refreshRate)
            }
        } catch (_: Exception) {
        }
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        return super.dispatchTouchEvent(event)
    }

    override fun onDestroy() {
        repeatHandler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private fun buildControlPanel(): LinearLayout {
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(1), dp(1), dp(1), dp(1))
            background = roundedBackground(PANEL, dp(8).toFloat(), STROKE, dp(1))
            elevation = dp(7).toFloat()
        }

        panel.addView(
            buildPanelHeader(panel),
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(32)),
        )

        val top = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(9), dp(3), dp(9), dp(5))
        }
        top.addView(buildNudgePad(), LinearLayout.LayoutParams(0, dp(126), 1f))
        top.addView(separator(vertical = true), LinearLayout.LayoutParams(dp(1), ViewGroup.LayoutParams.MATCH_PARENT))
        top.addView(buildActions(), LinearLayout.LayoutParams(0, dp(72), 1f).apply { leftMargin = dp(9) })
        panel.addView(top, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        panel.addView(separator(vertical = false))

        val controls = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(5), dp(12), dp(5))
        }
        controls.addView(label("控件"), LinearLayout.LayoutParams(dp(42), ViewGroup.LayoutParams.WRAP_CONTENT))
        familyDropdown = dropdownField("Xbox")
        controls.addView(familyDropdown, LinearLayout.LayoutParams(0, dp(31), 1f))
        controlDropdown = dropdownField("选择控件")
        controls.addView(controlDropdown, LinearLayout.LayoutParams(0, dp(31), 1f).apply { leftMargin = dp(7) })
        panel.addView(controls)
        panel.addView(separator(vertical = false))

        val sizeRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(4), dp(12), dp(5))
        }
        sizeRow.addView(label("大小"), LinearLayout.LayoutParams(dp(42), ViewGroup.LayoutParams.WRAP_CONTENT))
        sizeSlider = CompactSlider(this).apply { value = 50 }
        sizeRow.addView(sizeSlider, LinearLayout.LayoutParams(0, dp(26), 1f))
        sizeValue = label("50%").apply {
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            setTextColor(ACCENT_DARK)
        }
        sizeRow.addView(sizeValue, LinearLayout.LayoutParams(dp(38), dp(26)))
        panel.addView(sizeRow)

        configureFamilyDropdown()
        configureControlDropdown(gamepadView.customFamily() ?: NativeGamepadFamily.XBOX)
        sizeSlider.onValueChanged = { value ->
            sizeValue.text = "$value%"
            if (!suppressSizeCallback) gamepadView.setSelectedSizePercent(value * 2f)
        }
        return panel
    }

    private fun buildPanelHeader(panel: View): View {
        val header = FrameLayout(this)
        val dragIndicator = View(this).apply {
            background = roundedBackground(0xFFB9D3EE.toInt(), dp(4).toFloat())
        }
        val dragSurface = FrameLayout(this).apply {
            contentDescription = "拖动控件板"
            isClickable = true
            addView(
                dragIndicator,
                FrameLayout.LayoutParams(dp(112), dp(8), Gravity.CENTER),
            )
        }
        enablePanelDrag(dragSurface, panel) { pressed ->
            dragIndicator.background = roundedBackground(
                if (pressed) 0xFF4F91D5.toInt() else 0xFFB9D3EE.toInt(),
                dp(4).toFloat(),
            )
        }
        header.addView(
            dragSurface,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        header.addView(
            panelToggleButton(
                pointsDown = false,
                description = "折叠控件板",
            ) { setControlPanelCollapsed(true) },
            FrameLayout.LayoutParams(dp(38), ViewGroup.LayoutParams.MATCH_PARENT, Gravity.END),
        )
        return header
    }

    private fun panelToggleButton(
        pointsDown: Boolean,
        description: String,
        action: () -> Unit,
    ): View {
        return CenteredChevronView(this, ACCENT_DARK, pointsDown).apply {
            contentDescription = description
            background = pressedBackground(
                normalColor = 0xFFE6F1FC.toInt(),
                pressedColor = 0xFFCDE5FB.toInt(),
                radius = dp(6).toFloat(),
                strokeColor = STROKE,
                strokeWidth = dp(1),
            )
            setOnClickListener { action() }
        }
    }

    private fun setControlPanelCollapsed(collapsed: Boolean) {
        controlPanel.visibility = if (collapsed) View.GONE else View.VISIBLE
        expandPanelButton.visibility = if (collapsed) View.VISIBLE else View.GONE
        if (!collapsed) {
            controlPanel.post {
                val parent = controlPanel.parent as? View ?: return@post
                controlPanel.x = controlPanel.x.coerceIn(
                    0f,
                    (parent.width - controlPanel.width).coerceAtLeast(0).toFloat(),
                )
                controlPanel.y = controlPanel.y.coerceIn(
                    0f,
                    (parent.height - controlPanel.height).coerceAtLeast(0).toFloat(),
                )
            }
        }
    }

    private fun buildNudgePad(): View {
        val grid = GridLayout(this).apply {
            rowCount = 3
            columnCount = 3
            alignmentMode = GridLayout.ALIGN_BOUNDS
        }
        val entries = mapOf(
            1 to Triple("▲", 0f, -1f),
            3 to Triple("◀", -1f, 0f),
            5 to Triple("▶", 1f, 0f),
            7 to Triple("▼", 0f, 1f),
        )
        for (index in 0 until 9) {
            val entry = entries[index]
            val view = if (entry == null) {
                View(this)
            } else {
                makeNudgeButton(entry.first, entry.second, entry.third)
            }
            grid.addView(
                view,
                GridLayout.LayoutParams(
                    GridLayout.spec(index / 3, 1f),
                    GridLayout.spec(index % 3, 1f),
                ).apply {
                    width = 0
                    height = 0
                    setMargins(dp(3), dp(3), dp(3), dp(3))
                },
            )
        }
        return grid
    }

    private fun makeNudgeButton(text: String, dx: Float, dy: Float): TextView {
        val button = TextView(this).apply {
            this.text = text
            textSize = 11f
            gravity = Gravity.CENTER
            setTextColor(0xFF72A5D6.toInt())
            setPadding(0, 0, 0, 0)
            background = pressedBackground(
                normalColor = Color.WHITE,
                pressedColor = 0xFFDCEEFF.toInt(),
                radius = dp(8).toFloat(),
                strokeColor = 0xFFD2E5FA.toInt(),
                strokeWidth = dp(1),
            )
        }
        button.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    button.isPressed = true
                    gamepadView.moveSelectedByPixels(dx, dy)
                    val repeat = object : Runnable {
                        override fun run() {
                            gamepadView.moveSelectedByPixels(dx, dy)
                            repeatHandler.postDelayed(this, 45L)
                        }
                    }
                    button.tag = repeat
                    repeatHandler.postDelayed(repeat, 320L)
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    (button.tag as? Runnable)?.let(repeatHandler::removeCallbacks)
                    button.tag = null
                    button.isPressed = false
                    if (event.actionMasked == MotionEvent.ACTION_UP) button.performClick()
                    true
                }
                else -> true
            }
        }
        return button
    }

    private fun buildActions(): View {
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
        }
        val save = actionButton("保存", 0xFF3F8FF2.toInt()) {
            val json = gamepadView.customLayoutJson() ?: return@actionButton
            setResult(RESULT_OK, Intent().putExtra(EXTRA_LAYOUT_JSON, json))
            finish()
        }
        deleteButton = actionButton("删除", 0xFFF34E57.toInt()) {
            if (!gamepadView.deleteSelectedCustomControl()) {
                Toast.makeText(this, "Custom 控件不能删除", Toast.LENGTH_SHORT).show()
            }
        }
        column.addView(save, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { bottomMargin = dp(6) })
        column.addView(deleteButton, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        return column
    }

    private fun actionButton(text: String, color: Int, action: () -> Unit): TextView {
        return TextView(this).apply {
            this.text = text
            textSize = 13f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = pressedBackground(
                normalColor = color,
                pressedColor = darkenColor(color),
                radius = dp(7).toFloat(),
            )
            setOnClickListener { action() }
        }
    }

    private fun configureFamilyDropdown() {
        val families = NativeGamepadFamily.entries
        val current = gamepadView.customFamily() ?: NativeGamepadFamily.XBOX
        familyDropdown.text = current.displayName
        familyDropdown.setOnClickListener {
            showDropdown(familyDropdown, families.map { it.displayName }, families.indexOf(gamepadView.customFamily())) { position ->
                if (suppressFamilyCallback) return@showDropdown
                val selected = gamepadView.customFamily() ?: NativeGamepadFamily.XBOX
                val next = families[position]
                if (selected == next) return@showDropdown
                val hasFamilyControls = gamepadView.customLayoutJson()?.let {
                    NativeCustomLayout.parse(it).elements.any { element -> !element.isCustom }
                } == true
                if (!hasFamilyControls) {
                    applyFamily(next)
                    return@showDropdown
                }
                showFamilySwitchDialog(selected, next)
            }
        }
    }

    private fun showFamilySwitchDialog(
        selected: NativeGamepadFamily,
        next: NativeGamepadFamily,
    ) {
        val dialog = Dialog(this)
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(22), dp(20), dp(22), dp(18))
            background = roundedBackground(PANEL, dp(10).toFloat(), STROKE, dp(1))
            elevation = dp(12).toFloat()
        }
        content.addView(
            TextView(this).apply {
                text = "切换控件类型"
                textSize = 18f
                setTextColor(0xFF173B66.toInt())
                typeface = android.graphics.Typeface.DEFAULT_BOLD
            },
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )
        content.addView(
            TextView(this).apply {
                text = "切换后将移除当前类型的所有控件，仅保留 Custom。"
                textSize = 14f
                setTextColor(0xFF587694.toInt())
                setLineSpacing(0f, 1.12f)
            },
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                topMargin = dp(10)
                bottomMargin = dp(18)
            },
        )
        val actions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
        }
        actions.addView(
            dialogButton("取消", filled = false) {
                resetFamilyDropdown(selected)
                dialog.dismiss()
            },
            LinearLayout.LayoutParams(dp(92), dp(38)),
        )
        actions.addView(
            dialogButton("确认", filled = true) {
                applyFamily(next)
                dialog.dismiss()
            },
            LinearLayout.LayoutParams(dp(92), dp(38)).apply { leftMargin = dp(10) },
        )
        content.addView(actions)

        dialog.setContentView(content)
        dialog.setCanceledOnTouchOutside(true)
        dialog.setOnCancelListener { resetFamilyDropdown(selected) }
        dialog.window?.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        dialog.show()
        dialog.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            attributes = attributes.apply { dimAmount = 0.32f }
            setLayout(
                min(dp(380), (resources.displayMetrics.widthPixels - dp(32)).coerceAtLeast(dp(240))),
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
    }

    private fun dialogButton(text: String, filled: Boolean, action: () -> Unit): TextView {
        return TextView(this).apply {
            this.text = text
            textSize = 14f
            gravity = Gravity.CENTER
            typeface = android.graphics.Typeface.DEFAULT_BOLD
            setTextColor(if (filled) Color.WHITE else ACCENT_DARK)
            background = if (filled) {
                pressedBackground(
                    normalColor = 0xFF3F8FF2.toInt(),
                    pressedColor = 0xFF2876D5.toInt(),
                    radius = dp(7).toFloat(),
                )
            } else {
                pressedBackground(
                    normalColor = Color.WHITE,
                    pressedColor = 0xFFDCEEFF.toInt(),
                    radius = dp(7).toFloat(),
                    strokeColor = 0xFFCFE3F8.toInt(),
                    strokeWidth = dp(1),
                )
            }
            setOnClickListener { action() }
        }
    }

    private fun applyFamily(family: NativeGamepadFamily) {
        gamepadView.setCustomFamily(family)
        familyDropdown.text = family.displayName
        configureControlDropdown(family)
    }

    private fun resetFamilyDropdown(family: NativeGamepadFamily) {
        suppressFamilyCallback = true
        familyDropdown.text = family.displayName
        familyDropdown.post { suppressFamilyCallback = false }
    }

    private fun configureControlDropdown(family: NativeGamepadFamily) {
        val controls = NativeControlCatalog.controls(family)
        controlDropdown.text = "选择控件"
        controlDropdown.setOnClickListener {
            showDropdown(controlDropdown, controls.map { it.label }, -1) { position ->
                if (suppressControlCallback) return@showDropdown
                gamepadView.addOrSelectCustomControl(controls[position].id)
                controlDropdown.text = "选择控件"
            }
        }
    }

    private fun updateSelectionControls(selection: NativeCustomElement?) {
        val enabled = selection != null
        sizeSlider.isEnabled = enabled
        deleteButton.isEnabled = selection != null && !selection.isCustom
        deleteButton.alpha = if (deleteButton.isEnabled) 1f else 0.42f
        val value = selection
            ?.sizePercent
            ?.times(0.5f)
            ?.roundToInt()
            ?.coerceIn(0, 100)
            ?: 0
        suppressSizeCallback = true
        sizeSlider.value = value
        sizeValue.text = "$value%"
        suppressSizeCallback = false
    }

    private fun enablePanelDrag(
        handle: View,
        panel: View,
        onPressedChanged: (Boolean) -> Unit,
    ) {
        var downRawX = 0f
        var downRawY = 0f
        var startX = 0f
        var startY = 0f
        handle.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = event.rawX
                    downRawY = event.rawY
                    startX = panel.x
                    startY = panel.y
                    handle.isPressed = true
                    onPressedChanged(true)
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val parent = panel.parent as? View ?: return@setOnTouchListener true
                    panel.x = (startX + event.rawX - downRawX).coerceIn(0f, (parent.width - panel.width).coerceAtLeast(0).toFloat())
                    panel.y = (startY + event.rawY - downRawY).coerceIn(0f, (parent.height - panel.height).coerceAtLeast(0).toFloat())
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    handle.isPressed = false
                    onPressedChanged(false)
                    if (event.actionMasked == MotionEvent.ACTION_UP) handle.performClick()
                    true
                }
                else -> true
            }
        }
    }

    private fun label(value: String): TextView = TextView(this).apply {
        text = value
        textSize = 13f
        setTextColor(0xFF173B66.toInt())
        gravity = Gravity.CENTER_VERTICAL
        typeface = android.graphics.Typeface.DEFAULT_BOLD
    }

    private fun separator(vertical: Boolean): View = View(this).apply {
        setBackgroundColor(STROKE)
        layoutParams = if (vertical) {
            LinearLayout.LayoutParams(dp(1), ViewGroup.LayoutParams.MATCH_PARENT)
        } else {
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1))
        }
    }

    private fun dropdownField(value: String): TextView = TextView(this).apply {
        text = value
        textSize = 12.5f
        setTextColor(0xFF173B66.toInt())
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(12), 0, dp(10), 0)
        background = pressedBackground(
            normalColor = Color.WHITE,
            pressedColor = 0xFFDCEEFF.toInt(),
            radius = dp(7).toFloat(),
            strokeColor = 0xFFCFE3F8.toInt(),
            strokeWidth = dp(1),
        )
        compoundDrawablePadding = dp(8)
        val chevron = ChevronDrawable(0xFF7EA9D5.toInt(), dp(14), dp(8))
        setCompoundDrawables(null, null, chevron, null)
    }

    private fun showDropdown(anchor: TextView, items: List<String>, selected: Int, onSelect: (Int) -> Unit) {
        if (items.isEmpty()) return
        val list = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(4), dp(4), dp(4), dp(4))
            background = roundedBackground(Color.WHITE, dp(7).toFloat(), 0xFFCFE3F8.toInt(), dp(1))
        }
        lateinit var popup: PopupWindow
        items.forEachIndexed { index, item ->
            list.addView(TextView(this).apply {
                text = item
                textSize = 12.5f
                gravity = Gravity.CENTER_VERTICAL
                setTextColor(if (index == selected) 0xFF1B8EF2.toInt() else 0xFF173B66.toInt())
                setPadding(dp(12), 0, dp(12), 0)
                background = pressedBackground(
                    normalColor = if (index == selected) 0xFFEAF4FF.toInt() else Color.TRANSPARENT,
                    pressedColor = 0xFFD5EAFE.toInt(),
                    radius = dp(5).toFloat(),
                )
                setOnClickListener {
                    anchor.text = item
                    popup.dismiss()
                    onSelect(index)
                }
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40)))
        }
        val scroll = ScrollView(this).apply { addView(list) }
        popup = PopupWindow(
            scroll,
            anchor.width.coerceAtLeast(dp(140)),
            min(dp(244), dp(8) + items.size * dp(40)),
            true,
        ).apply {
            isOutsideTouchable = true
            elevation = dp(8).toFloat()
            setBackgroundDrawable(GradientDrawable().apply { setColor(Color.TRANSPARENT) })
        }
        popup.showAsDropDown(anchor, 0, dp(4))
    }

    private fun roundedBackground(
        color: Int,
        radius: Float,
        strokeColor: Int? = null,
        strokeWidth: Int = 0,
    ): GradientDrawable {
        return GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            setColor(color)
            cornerRadius = radius
            if (strokeColor != null && strokeWidth > 0) setStroke(strokeWidth, strokeColor)
        }
    }

    private fun pressedBackground(
        normalColor: Int,
        pressedColor: Int,
        radius: Float,
        strokeColor: Int? = null,
        strokeWidth: Int = 0,
    ): StateListDrawable {
        return StateListDrawable().apply {
            addState(
                intArrayOf(android.R.attr.state_pressed),
                roundedBackground(pressedColor, radius, strokeColor, strokeWidth),
            )
            addState(
                intArrayOf(),
                roundedBackground(normalColor, radius, strokeColor, strokeWidth),
            )
        }
    }

    private fun darkenColor(color: Int, factor: Float = 0.82f): Int {
        return Color.argb(
            Color.alpha(color),
            (Color.red(color) * factor).roundToInt(),
            (Color.green(color) * factor).roundToInt(),
            (Color.blue(color) * factor).roundToInt(),
        )
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).roundToInt()

}

private class CenteredChevronView(
    context: Context,
    color: Int,
    private val pointsDown: Boolean,
) : View(context) {
    private val density = resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        style = Paint.Style.STROKE
        strokeWidth = 2f * density
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val halfWidth = 8f * density
        val halfHeight = 4.5f * density
        val centerX = width / 2f
        val centerY = height / 2f
        val edgeY = centerY + if (pointsDown) -halfHeight else halfHeight
        val pointY = centerY + if (pointsDown) halfHeight else -halfHeight
        canvas.drawLine(centerX - halfWidth, edgeY, centerX, pointY, paint)
        canvas.drawLine(centerX, pointY, centerX + halfWidth, edgeY, paint)
    }
}

private class ChevronDrawable(
    private val color: Int,
    width: Int,
    height: Int,
    private val pointsDown: Boolean = true,
) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = this@ChevronDrawable.color
        style = Paint.Style.STROKE
        strokeWidth = 2f
        strokeCap = Paint.Cap.ROUND
    }

    init { setBounds(0, 0, width, height) }

    override fun draw(canvas: Canvas) {
        val top = bounds.height() * 0.32f
        val bottom = bounds.height() * 0.7f
        val edgeY = if (pointsDown) top else bottom
        val centerY = if (pointsDown) bottom else top
        canvas.drawLine(bounds.width() * 0.2f, edgeY, bounds.width() * 0.5f, centerY, paint)
        canvas.drawLine(bounds.width() * 0.5f, centerY, bounds.width() * 0.8f, edgeY, paint)
    }

    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity(): Int = android.graphics.PixelFormat.TRANSLUCENT
    override fun getIntrinsicWidth(): Int = bounds.width()
    override fun getIntrinsicHeight(): Int = bounds.height()
}

private class CompactSlider(context: Context) : View(context) {
    private val density = resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    var onValueChanged: ((Int) -> Unit)? = null
    var value: Int = 50
        set(newValue) {
            val next = newValue.coerceIn(0, 100)
            if (field == next) return
            field = next
            invalidate()
        }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val radius = 3f * density
        val thumbRadius = 8f * density
        val left = thumbRadius
        val right = width - thumbRadius
        val cy = height / 2f
        val fraction = value / 100f
        val thumbX = left + (right - left) * fraction
        paint.style = Paint.Style.FILL
        paint.color = 0xFFDCEAF8.toInt()
        canvas.drawRoundRect(left, cy - radius, right, cy + radius, radius, radius, paint)
        paint.color = 0xFF4C96EE.toInt()
        canvas.drawRoundRect(left, cy - radius, thumbX, cy + radius, radius, radius, paint)
        paint.color = Color.WHITE
        canvas.drawCircle(thumbX, cy, thumbRadius, paint)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = 2f * density
        paint.color = 0xFF397FDF.toInt()
        canvas.drawCircle(thumbX, cy, thumbRadius, paint)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!isEnabled) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE -> {
                parent?.requestDisallowInterceptTouchEvent(true)
                val thumbRadius = 8f * density
                val usable = (width - thumbRadius * 2f).coerceAtLeast(1f)
                val fraction = ((event.x - thumbRadius) / usable).coerceIn(0f, 1f)
                val next = (fraction * 100f).roundToInt()
                if (next != value) {
                    value = next
                    onValueChanged?.invoke(next)
                }
                return true
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                parent?.requestDisallowInterceptTouchEvent(false)
                performClick()
                return true
            }
        }
        return super.onTouchEvent(event)
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }
}
