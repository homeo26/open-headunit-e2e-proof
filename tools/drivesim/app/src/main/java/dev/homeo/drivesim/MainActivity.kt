package dev.homeo.drivesim

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/** Shows the drive controls in the notification, where they stay reachable over Android Auto. */
class MainActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        fun button(label: String, onClick: () -> Unit) = Button(this).apply { text = label; setOnClickListener { onClick() } }
        fun service(action: String, kmh: Float? = null) = startForegroundService(
            Intent(action).setClass(this, DriveService::class.java).apply { kmh?.let { putExtra("speed_kmh", it) } })
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(48, 96, 48, 48)
            addView(TextView(this@MainActivity).apply {
                text = "1. Developer options > Select mock location app > DriveSim.\n" +
                    "2. Tap Show controls. The notification then has Drive 60 km/h, Stop and Quit.\n"
                textSize = 16f
            })
            addView(button("Open Developer options") { startActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)) })
            addView(button("Show controls") { service(DriveService.ACTION_SHOW) })
            addView(button("Drive 60 km/h now") { service(DriveService.ACTION_START, 60f) })
            addView(button("Stop") { service(DriveService.ACTION_STOP) })
        })
    }
}
