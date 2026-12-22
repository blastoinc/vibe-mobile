package dev.blasto.vibe_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class CarVoiceBridgeHelper(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "dev.blasto.vibe_app/car_voice")
    private val audio = activity.getSystemService(AudioManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var result: MethodChannel.Result? = null
    private var permission: (() -> Unit)? = null
    private var ready: Boolean? = null
    private var pending: (() -> Unit)? = null
    private var sequence = 0
    private val timeout = Runnable { finish(null) }
    private val attributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANT)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private val focusListener = AudioManager.OnAudioFocusChangeListener {
        if (it < 0) finish(null)
    }
    private val focus = if (Build.VERSION.SDK_INT >= 26)
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(attributes).setOnAudioFocusChangeListener(focusListener).build()
        else null
    private val tts = TextToSpeech(activity.applicationContext) { status ->
        main.post {
            ready = status == TextToSpeech.SUCCESS
            pending?.invoke()
            pending = null
        }
    }

    init {
        CarLink.channel = channel
        channel.setMethodCallHandler { call, reply ->
            when (call.method) {
                "templates" -> {
                    CarLink.update(call.arguments as? Map<*, *>)
                    reply.success("Android Auto")
                }
                "disconnect" -> {
                    finish(null)
                    CarLink.update(null)
                    reply.success(null)
                }
                "listen", "speak" -> {
                    if (result != null) {
                        reply.error("busy", null, null)
                        return@setMethodCallHandler
                    }
                    result = reply
                    val id = (++sequence).toString()
                    val lang = if (call.argument<String>("locale") == "es") "es-ES" else "en-US"
                    val listen = call.method == "listen"
                    val text = call.argument<String>("text").orEmpty()
                    main.postDelayed(timeout, 35000)
                    val start: () -> Unit = {
                        if (ready == null) pending = { speak(text, lang, listen, id) }
                        else speak(text, lang, listen, id)
                    }
                    if (listen && !allowed()) {
                        permission = start
                        activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 7132)
                    } else start()
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun allowed() = activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
        PackageManager.PERMISSION_GRANTED

    fun permissionResult() {
        val start = permission ?: return
        permission = null
        if (allowed()) start() else finish(null)
    }

    @Suppress("DEPRECATION")
    private fun speak(text: String, lang: String, listen: Boolean, id: String) {
        if (ready != true || tts.setLanguage(Locale.forLanguageTag(lang)) < 0) return finish(null)
        val granted = if (Build.VERSION.SDK_INT >= 26) audio.requestAudioFocus(focus!!)
            else audio.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        if (granted != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return finish(null)
        tts.setAudioAttributes(attributes)
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String) {}
            override fun onDone(utteranceId: String) {
                main.post {
                    if (utteranceId == sequence.toString() && result != null) {
                        if (listen) recognize(lang) else finish("ok")
                    }
                }
            }
            @Deprecated("Required by UtteranceProgressListener")
            override fun onError(utteranceId: String) {
                main.post { if (utteranceId == sequence.toString()) finish(null) }
            }
        })
        if (tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) == TextToSpeech.ERROR) finish(null)
    }

    private fun recognize(lang: String) {
        if (!SpeechRecognizer.isRecognitionAvailable(activity)) return finish(null)
        val mic = SpeechRecognizer.createSpeechRecognizer(activity)
        recognizer = mic
        mic.setRecognitionListener(object : RecognitionListener {
            override fun onResults(data: Bundle) {
                if (recognizer === mic) finish(data.getStringArrayList(
                    SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull())
            }
            override fun onError(error: Int) { if (recognizer === mic) finish(null) }
            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rms: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onPartialResults(results: Bundle?) {}
            override fun onEvent(type: Int, params: Bundle?) {}
        })
        mic.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM))
    }

    @Suppress("DEPRECATION")
    private fun finish(value: String?) {
        val reply = result ?: return
        result = null
        permission = null
        pending = null
        main.removeCallbacks(timeout)
        recognizer?.destroy()
        recognizer = null
        tts.stop()
        if (Build.VERSION.SDK_INT >= 26) audio.abandonAudioFocusRequest(focus!!)
        else audio.abandonAudioFocus(focusListener)
        reply.success(value)
    }

    fun close() {
        finish(null)
        tts.shutdown()
        channel.setMethodCallHandler(null)
        if (CarLink.channel === channel) {
            CarLink.channel = null
            CarLink.update(null)
        }
    }
}
