package com.nexuspad.nexuspad_app

import kotlin.test.Test
import kotlin.test.assertContentEquals

class AndroidMotionSamplerTest {
    private val vector = floatArrayOf(1f, 2f, 3f)

    @Test
    fun convertsNaturalAxesIntoCurrentScreenAxes() {
        assertContentEquals(
            floatArrayOf(1f, 2f, 3f),
            AndroidMotionSampler.transformToScreen(vector, AndroidMotionSampler.ROTATION_0),
        )
        assertContentEquals(
            floatArrayOf(2f, -1f, 3f),
            AndroidMotionSampler.transformToScreen(vector, AndroidMotionSampler.ROTATION_90),
        )
        assertContentEquals(
            floatArrayOf(-1f, -2f, 3f),
            AndroidMotionSampler.transformToScreen(vector, AndroidMotionSampler.ROTATION_180),
        )
        assertContentEquals(
            floatArrayOf(-2f, 1f, 3f),
            AndroidMotionSampler.transformToScreen(vector, AndroidMotionSampler.ROTATION_270),
        )
    }
}
