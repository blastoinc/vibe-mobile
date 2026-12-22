package dev.blasto.vibe_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
