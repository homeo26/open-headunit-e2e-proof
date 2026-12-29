package dev.homeo.drivesim

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationManager
import android.location.provider.ProviderProperties
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.google.android.gms.location.LocationServices
import kotlin.math.cos
import kotlin.math.sin

/**
 * Feeds the phone a simulated drive through the mock location providers, so Android Auto can be
 * tested for its driving restrictions at a desk. Start and stop it with adb only:
 *
 *   am start-foreground-service -n dev.homeo.drivesim/.DriveService -a dev.homeo.drivesim.START --ef speed_kmh 60
 *   am start-foreground-service -n dev.homeo.drivesim/.DriveService -a dev.homeo.drivesim.STOP
 *
 * The app must be the mock location app: appops set dev.homeo.drivesim android:mock_location allow,
 * or Developer options > Select mock location app. The app screen and the notification buttons
 * (Drive 60 km/h, Stop, Quit) do the same without adb.
 */
class DriveService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private val locationManager by lazy { getSystemService(LocationManager::class.java) }
    private val fused by lazy { LocationServices.getFusedLocationProviderClient(this) }
    private val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)

    private var speedMps = 0.0
    private var bearingDeg = 90.0
    private var lat = 0.0
    private var lon = 0.0
    private var running = false
    private var problem: String? = null

    private val tick = object : Runnable {
        override fun run() {
            if (!running) return
            val step = speedMps // metres per one-second tick
            val rad = Math.toRadians(bearingDeg)
            lat += step * cos(rad) / 111_320.0
            lon += step * sin(rad) / (111_320.0 * cos(Math.toRadians(lat)))
            publish()
            handler.postDelayed(this, 1000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        goForeground()
        when (intent?.action) {
            ACTION_START -> start(intent)
            ACTION_STOP -> stop()
            ACTION_QUIT -> { stop(); stopSelf() }
        }
        return START_NOT_STICKY
    }

    private fun start(intent: Intent) {
        speedMps = intent.getFloatExtra("speed_kmh", 60f) / 3.6
        bearingDeg = intent.getFloatExtra("bearing", 90f).toDouble()
        lat = intent.getFloatExtra("lat", 31.9539f).toDouble() // Amman by default
        lon = intent.getFloatExtra("lon", 35.9106f).toDouble()
        try {
            providers.forEach(::enableTestProvider)
        } catch (e: SecurityException) {
            Log.w(TAG, "Not the mock location app", e)
            problem = "Pick DriveSim under Developer options > Select mock location app"
            goForeground()
            return
        }
        problem = null
        fused.setMockMode(true)
            .addOnFailureListener { Log.w(TAG, "Fused mock mode refused", it) }
        Log.i(TAG, "START speed=${speedMps * 3.6} km/h bearing=$bearingDeg at $lat,$lon")
        if (!running) { running = true; handler.post(tick) }
        goForeground()
    }

    private fun stop(refresh: Boolean = true) {
        running = false
        handler.removeCallbacks(tick)
        providers.forEach { runCatching { locationManager.removeTestProvider(it) } }
        fused.setMockMode(false)
        Log.i(TAG, "STOP")
        if (refresh) goForeground()
    }

    private fun enableTestProvider(name: String) {
        runCatching { locationManager.removeTestProvider(name) }
        if (Build.VERSION.SDK_INT >= 31) {
            locationManager.addTestProvider(name, ProviderProperties.Builder()
                .setHasSpeedSupport(true).setHasBearingSupport(true).setHasAltitudeSupport(true)
                .setAccuracy(ProviderProperties.ACCURACY_FINE).build())
        } else {
            @Suppress("DEPRECATION")
            locationManager.addTestProvider(name, false, false, false, false, true, true, true,
                ProviderProperties.POWER_USAGE_LOW, ProviderProperties.ACCURACY_FINE)
        }
        locationManager.setTestProviderEnabled(name, true)
    }

    private fun location(provider: String) = Location(provider).apply {
        latitude = lat; longitude = lon; altitude = 800.0
        speed = speedMps.toFloat(); bearing = bearingDeg.toFloat()
        accuracy = 4f; speedAccuracyMetersPerSecond = 0.5f; bearingAccuracyDegrees = 2f
        verticalAccuracyMeters = 6f
        time = System.currentTimeMillis(); elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos()
    }

    private fun publish() {
        providers.forEach { name ->
            runCatching { locationManager.setTestProviderLocation(name, location(name)) }
                .onFailure { Log.w(TAG, "setTestProviderLocation($name) failed", it) }
        }
        fused.setMockLocation(location("fused"))
            .addOnFailureListener { Log.w(TAG, "Fused mock location refused", it) }
        Log.i(TAG, "FIX %.6f,%.6f speed=%.1f km/h".format(lat, lon, speedMps * 3.6))
    }

    private fun goForeground() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("drive", "DriveSim", NotificationManager.IMPORTANCE_LOW))
        fun action(label: String, intent: Intent, code: Int) = Notification.Action.Builder(null, label,
            PendingIntent.getForegroundService(this, code, intent.setClass(this, DriveService::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)).build()
        val n = Notification.Builder(this, "drive")
            .setContentTitle(problem ?: if (running) "DriveSim: driving at %.0f km/h".format(speedMps * 3.6) else "DriveSim: stopped")
            .setSmallIcon(android.R.drawable.ic_menu_mylocation).setOngoing(true)
            .addAction(action("Drive 60 km/h", Intent(ACTION_START).putExtra("speed_kmh", 60f), 1))
            .addAction(action("Stop", Intent(ACTION_STOP), 2))
            .addAction(action("Quit", Intent(ACTION_QUIT), 3))
            .build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(1, n)
    }

    override fun onDestroy() { stop(refresh = false); super.onDestroy() }

    companion object {
        const val TAG = "DriveSim"
        const val ACTION_START = "dev.homeo.drivesim.START"
        const val ACTION_STOP = "dev.homeo.drivesim.STOP"
        const val ACTION_QUIT = "dev.homeo.drivesim.QUIT"
        const val ACTION_SHOW = "dev.homeo.drivesim.SHOW"
    }
}
