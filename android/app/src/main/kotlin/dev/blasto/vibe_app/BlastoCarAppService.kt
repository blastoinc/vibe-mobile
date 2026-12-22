package dev.blasto.vibe_app

import android.content.Intent
import androidx.car.app.CarAppService
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.model.Action
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.car.app.validation.HostValidator
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

internal object CarLink {
    var channel: MethodChannel? = null
    var data: Map<*, *>? = null
    var screen: VoiceScreen? = null
    fun update(value: Map<*, *>?) {
        data = value
        screen?.refresh()
    }
}

class BlastoCarAppService : CarAppService() {
    override fun createHostValidator(): HostValidator = HostValidator.Builder(this)
        .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample).build()

    override fun onCreateSession(): Session = object : Session() {
        override fun onCreateScreen(intent: Intent): Screen = VoiceScreen(carContext)
    }
}

internal class VoiceScreen(context: CarContext) : Screen(context), DefaultLifecycleObserver {
    private var response: String? = null
    init {
        lifecycle.addObserver(this)
        CarLink.screen = this
        CarLink.channel?.invokeMethod("getTemplates", null, callback {
            if (it is Map<*, *>) CarLink.update(it)
        })
    }

    override fun onDestroy(owner: LifecycleOwner) {
        if (CarLink.screen === this) CarLink.screen = null
    }

    fun refresh() {
        response = null
        invalidate()
    }

    private fun callback(done: (Any?) -> Unit) = object : MethodChannel.Result {
        override fun success(result: Any?) = done(result)
        override fun error(code: String, message: String?, details: Any?) = done(null)
        override fun notImplemented() = done(null)
    }

    override fun onGetTemplate(): Template {
        val data = CarLink.data
        val spanish = (data?.get("locale") ?: Locale.getDefault().language) == "es"
        val offline = if (spanish) "Abra Blasto Vibe al estacionar" else "Open Blasto Vibe when parked"
        val rows = ItemList.Builder()
        fun action(id: String, label: String) {
            rows.addItem(Row.Builder().setTitle(label).setOnClickListener {
                CarLink.channel?.invokeMethod("voiceCommand",
                    mapOf("source" to "androidAuto", "command" to id), callback {
                        if (CarLink.screen === this && data === CarLink.data) {
                            response = it as? String ?: offline
                            invalidate()
                        }
                    })
            }.build())
        }
        if (data == null) rows.addItem(Row.Builder().setTitle(offline).build())
        else {
            action("listen", data["listen"].toString())
            for (item in data["items"] as List<*>) {
                val row = item as Map<*, *>
                action(row["id"].toString(), row["title"].toString())
            }
        }
        return ListTemplate.Builder().setTitle(response ?: "Blasto Vibe")
            .setHeaderAction(Action.APP_ICON).setSingleList(rows.build()).build()
    }
}
