package dev.homeo.parkedplayer

import android.app.Activity
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.View

/**
 * Stand-in for a parked video app. It "plays" a moving test pattern with a running clock while it is
 * resumed, so a screenshot shows whether it is playing, and it logs every pause and resume, so the
 * log shows when Android Auto blocks it.
 */
class PlayerActivity : Activity() {
    private lateinit var screen: PatternView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        screen = PatternView(this)
        setContentView(screen)
        Log.i(TAG, "CREATE display=${display?.displayId}")
    }

    override fun onResume() {
        super.onResume()
        screen.playing = true
        Log.i(TAG, "RESUME playing display=${display?.displayId}")
    }

    override fun onPause() {
        screen.playing = false
        Log.i(TAG, "PAUSE stopped display=${display?.displayId}")
        super.onPause()
    }

    private class PatternView(context: Context) : View(context) {
        var playing = false
            set(value) { field = value; if (value) start = SystemClock.elapsedRealtime() - shownMs; invalidate() }
        private var start = SystemClock.elapsedRealtime()
        private var shownMs = 0L
        private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = 96f }
        private val small = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = 40f }
        private val bar = Paint().apply { color = Color.rgb(255, 64, 64) }
        private val colors = intArrayOf(Color.WHITE, Color.YELLOW, Color.CYAN, Color.GREEN,
            Color.MAGENTA, Color.RED, Color.BLUE, Color.DKGRAY)

        override fun onDraw(canvas: Canvas) {
            if (playing) shownMs = SystemClock.elapsedRealtime() - start
            val w = width.toFloat(); val h = height.toFloat()
            val stripe = w / colors.size
            colors.forEachIndexed { i, c -> bar.color = c; canvas.drawRect(i * stripe, 0f, (i + 1) * stripe, h * 0.6f, bar) }
            bar.color = Color.BLACK; canvas.drawRect(0f, h * 0.6f, w, h, bar)
            val x = (shownMs % 4000) / 4000f * w
            bar.color = Color.rgb(255, 64, 64); canvas.drawRect(x - 30, 0f, x + 30, h * 0.6f, bar)
            canvas.drawText("%.1f s".format(shownMs / 1000f), 40f, h * 0.6f + 120f, text)
            canvas.drawText(if (playing) "PLAYING" else "PAUSED", 40f, h * 0.6f + 180f, small)
            if (playing) postInvalidateOnAnimation()
        }
    }

    companion object { const val TAG = "ParkedPlayer" }
}
