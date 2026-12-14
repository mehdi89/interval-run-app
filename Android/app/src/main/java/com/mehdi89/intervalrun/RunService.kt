package com.mehdi89.intervalrun

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationManager
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.speech.tts.TextToSpeech
import androidx.core.location.LocationListenerCompat
import java.util.Locale
import kotlin.math.ceil

internal fun Context.preciseLocation() =
    checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

/** Only a user action in the visible activity can start this service. */
class RunService : Service(), LocationListenerCompat {
    private val session by lazy { Session.get(application) }
    private val main = Handler(Looper.getMainLooper())
    private val locations by lazy { getSystemService(LocationManager::class.java) }
    private val notifications by lazy { getSystemService(NotificationManager::class.java) }
    private val filter = DistanceFilter<Location> { a, b -> a.distanceTo(b).toDouble() }
    private val wakeLock by lazy {
        getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "IntervalRun:workout")
            .apply { setReferenceCounted(false) }
    }
    private var nextRenewal = 0L
    private var sensorStart = 0L
    private var recording = false
    private var withGps = false
    private var remaining = 0
    private var cues: Cues? = null
    private val observer: (Live?, Boolean) -> Unit = { live, saved ->
        if (live == null) {
            if (saved) cues?.complete(session.state.sound)
            session.observer = null
            stopRecording()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        } else {
            update(live)
        }
    }

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val live = session.state.live
        if (live == null) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, "Active workouts", NotificationManager.IMPORTANCE_LOW)
                .apply { setSound(null, null) }
        )
        withGps = live.gpsEnabled && preciseLocation()
        try {
            foreground(live)
        } catch (_: RuntimeException) {
            session.serviceLost()
            stopSelf(startId)
            return START_NOT_STICKY
        }
        session.observer = observer
        if (cues == null) cues = Cues(this)
        update(live, first = true)
        return START_NOT_STICKY
    }

    private fun foreground(live: Live) {
        val launch = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val tap = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(if (live.paused) "Run paused" else live.step.stage.title)
            .setContentText("Tap to open Interval Run")
            .setContentIntent(tap)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setWhen(System.currentTimeMillis() - (live.elapsed * 1000).toLong())
            .setUsesChronometer(!live.paused)
            .setShowWhen(!live.paused)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .apply {
                if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            }
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            val type = when {
                withGps -> ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
                Build.VERSION.SDK_INT >= 34 -> ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                else -> 0
            }
            startForeground(NOTIFICATION_ID, notification, type)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun update(live: Live, first: Boolean = false) {
        if (!first) {
            try {
                if (!preciseLocation()) withGps = false
                foreground(live)
            } catch (_: RuntimeException) {
                session.observer = null
                stopRecording()
                session.serviceLost()
                stopSelf()
                return
            }
        }
        if (live.paused) {
            stopRecording()
            cues?.pause()
        } else {
            if (!recording) {
                recording = true
                renewWakeLock()
                if (withGps) subscribe()
                main.post(clock)
            }
            remaining = live.step.seconds
            cues?.stage(live.step.stage, session.state.sound)
        }
    }

    @SuppressLint("MissingPermission")
    private fun subscribe() {
        sensorStart = SystemClock.elapsedRealtime()
        try {
            locations.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000L, 0f, this, Looper.getMainLooper())
        } catch (_: RuntimeException) {
            session.notice("GPS is unavailable. The timer continues. Use Next to leave a distance interval.")
        }
    }

    private fun renewWakeLock() {
        val now = SystemClock.elapsedRealtime()
        if (!wakeLock.isHeld || now >= nextRenewal) {
            wakeLock.acquire(60 * 60 * 1000L)
            nextRenewal = now + 30 * 60 * 1000L
        }
    }

    private val clock = object : Runnable {
        override fun run() {
            if (!recording) return
            renewWakeLock()
            session.tick()
            val live = session.state.live ?: return
            val left = ceil(live.step.seconds - live.stepSeconds).toInt()
            if (left in 1..3 && left != remaining && session.state.sound) cues?.countdown()
            remaining = left
            if (recording) main.postDelayed(this, 250L)
        }
    }

    override fun onLocationChanged(location: Location) {
        if (!recording || !withGps || !location.hasAccuracy()) return
        val time = location.elapsedRealtimeNanos / 1_000_000
        if (time < sensorStart) return
        val speed = location.speed.toDouble().takeIf {
            location.hasSpeed() && (!location.hasSpeedAccuracy() || location.speedAccuracyMetersPerSecond <= 1.5f)
        }
        val reading = filter.fix(
            location, time, SystemClock.elapsedRealtime(), location.accuracy.toDouble(), speed,
        ) ?: return
        session.tick(reading)
    }

    override fun onProviderDisabled(provider: String) {
        filter.reset()
        if (recording) session.loseSignal()
    }

    private fun stopRecording() {
        recording = false
        main.removeCallbacks(clock)
        runCatching { locations.removeUpdates(this) }
        filter.reset()
        if (wakeLock.isHeld) wakeLock.release()
    }

    override fun onDestroy() {
        stopRecording()
        if (session.observer === observer) {
            session.observer = null
            session.serviceLost()
        }
        cues?.release()
        super.onDestroy()
    }

    private companion object {
        const val CHANNEL = "workout"
        const val NOTIFICATION_ID = 1
    }
}

/** Speak fixed labels only with an installed, offline voice. Tones work without a TTS engine. */
private class Cues(context: Context) {
    private val main = Handler(Looper.getMainLooper())
    @Suppress("DEPRECATION")
    private val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
    private val tone = runCatching { ToneGenerator(AudioManager.STREAM_MUSIC, 75) }.getOrNull()
    private var speech: TextToSpeech? = null
    private var ready = false

    init {
        speech = runCatching {
            TextToSpeech(context.applicationContext) { status ->
                main.post {
                    val engine = speech ?: return@post
                    if (status == TextToSpeech.SUCCESS) runCatching {
                        val voice = engine.voices?.firstOrNull {
                            it.locale.language == Locale.ENGLISH.language && !it.isNetworkConnectionRequired &&
                                TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features.orEmpty()
                        }
                        ready = voice != null && engine.setVoice(voice) == TextToSpeech.SUCCESS
                    }
                }
            }
        }.getOrNull()
    }

    fun stage(stage: Stage, sound: Boolean) {
        vibrate(if (stage == Stage.HARD) 280 else 140)
        if (!sound) return
        val result = if (ready) speech?.speak(stage.title, TextToSpeech.QUEUE_FLUSH, null, "stage") else null
        if (result != TextToSpeech.SUCCESS) {
            tone?.startTone(if (stage == Stage.HARD) ToneGenerator.TONE_PROP_ACK else ToneGenerator.TONE_PROP_BEEP, 300)
        }
    }

    fun pause() {
        speech?.stop()
        vibrate(80)
    }

    fun countdown() {
        tone?.startTone(ToneGenerator.TONE_PROP_BEEP, 75)
    }

    fun complete(sound: Boolean) {
        vibrate(500)
        if (sound) tone?.startTone(ToneGenerator.TONE_PROP_BEEP2, 500)
    }

    private fun vibrate(duration: Long) {
        if (vibrator.hasVibrator()) vibrator.vibrate(VibrationEffect.createOneShot(duration, VibrationEffect.DEFAULT_AMPLITUDE))
    }

    fun release() {
        speech?.shutdown()
        speech = null
        main.postDelayed({ tone?.release() }, 650)
    }
}
