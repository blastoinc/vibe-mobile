package dev.blasto.vibe_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.os.Build
import java.util.TimeZone
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var voice: CarVoiceBridgeHelper? = null

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        voice?.close()
        voice = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == 7132) voice?.permissionResult()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        voice = CarVoiceBridgeHelper(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.blasto.vibe_app/timezone")
            .setMethodCallHandler { call, result ->
                if (call.method != "iana") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                result.success(TimeZone.getDefault().id)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.blasto.vibe_app/accounts")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "read" -> result.success(BlastoAccountsStore.read(this))
                    "write" -> {
                        val json = call.arguments as? String
                        if (json == null) {
                            result.error("bad_args", "Expected JSON", null)
                        } else {
                            BlastoAccountsStore.write(this, json)
                            result.success(null)
                        }
                    }
                    "peers" -> {
                        val peers = BlastoAccountsStore.peers(this)
                        val merged = BlastoAccountsStore.merge(BlastoAccountsStore.read(this), peers)
                        if (merged.isNotBlank()) BlastoAccountsStore.write(this, merged)
                        result.success(peers)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.blasto.vibe_app/badges")
            .setMethodCallHandler { call, result ->
                if (call.method != "setBadgeCount") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val count = call.arguments as Int
                val manager = getSystemService(NotificationManager::class.java)
                if (count == 0) {
                    manager.cancel(42)
                } else if (Build.VERSION.SDK_INT >= 26 && manager.areNotificationsEnabled()) {
                    val channel = NotificationChannel("unread", "Unread", NotificationManager.IMPORTANCE_LOW)
                    manager.createNotificationChannel(channel)
                    val open = PendingIntent.getActivity(this, 0,
                        packageManager.getLaunchIntentForPackage(packageName), PendingIntent.FLAG_IMMUTABLE)
                    manager.notify(42, Notification.Builder(this, channel.id)
                        .setSmallIcon(R.mipmap.ic_launcher).setNumber(count)
                        .setContentTitle("Blasto Vibe").setContentText("$count unread")
                        .setContentIntent(open).setOnlyAlertOnce(true).build())
                }
                result.success(null)
            }
    }
}
