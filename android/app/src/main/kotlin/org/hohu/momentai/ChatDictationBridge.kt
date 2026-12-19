package org.hohu.momentai

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Transient on-device keyboard input. Audio never enters the recording library. */
internal class ChatDictationBridge(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
    private val audioBusy: () -> Boolean,
    private val requestPermission: (MethodChannel.Result) -> Unit
) {
    private val channel = MethodChannel(messenger, "org.hohu.momentai/chat_dictation")
    private val main = Handler(Looper.getMainLooper())
    private var active: Utterance? = null

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun available() = Build.VERSION.SDK_INT >= 31 &&
        SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        when (call.method) {
            "available" -> result.success(available())
            "start" -> {
                if (id.isNullOrBlank()) return result.error("failed", null, null)
                if (Build.VERSION.SDK_INT < 31 || !available()) return result.error("unavailable", null, null)
                if (active != null || audioBusy()) return result.error("busy", null, null)
                if (!activity.hasWindowFocus()) return result.error("cancelled", null, null)
                if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    return requestPermission(result)
                }
                try {
                    val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
                    val utterance = Utterance(id, recognizer)
                    active = utterance
                    recognizer.setRecognitionListener(utterance)
                    recognizer.startListening(
                        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                            putExtra(RecognizerIntent.EXTRA_LANGUAGE, call.argument<String>("locale"))
                        }
                    )
                    result.success(null)
                } catch (_: RuntimeException) {
                    cancel()
                    result.error("unavailable", null, null)
                }
            }
            "finish" -> {
                val session = active
                if (session == null || session.id != id || session.pending != null) {
                    return result.error("cancelled", null, null)
                }
                session.pending = result
                if (session.done) {
                    session.deliver()
                } else {
                    try {
                        session.recognizer.stopListening()
                        main.postDelayed(session.timeout, 5000)
                    } catch (_: RuntimeException) {
                        session.complete(null, "failed")
                    }
                }
            }
            "cancel" -> {
                if (active?.id == id) cancel()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    fun cancel() {
        val session = active ?: return
        active = null
        main.removeCallbacks(session.timeout)
        if (!session.done) session.recognizer.destroy()
        session.pending?.error("cancelled", null, null)
    }

    fun detach() {
        cancel()
        channel.setMethodCallHandler(null)
    }

    private inner class Utterance(val id: String, val recognizer: SpeechRecognizer) : RecognitionListener {
        var pending: MethodChannel.Result? = null
        var done = false
        private var text: String? = null
        private var error: String? = null
        val timeout = Runnable { complete(null, "failed") }

        fun complete(value: String?, failure: String?) {
            if (active !== this || done) return
            done = true
            main.removeCallbacks(timeout)
            text = value
            error = failure
            recognizer.destroy()
            deliver()
        }

        fun deliver() {
            val result = pending ?: return
            pending = null
            active = null
            if (error == null) result.success(text) else result.error(error!!, null, null)
        }

        override fun onResults(results: Bundle?) {
            val best = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim()
            complete(best, if (best.isNullOrEmpty()) "empty" else null)
        }
        override fun onError(code: Int) = complete(
            null,
            when (code) {
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "permission"
                SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "empty"
                SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "busy"
                SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED, SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "unavailable"
                else -> "failed"
            }
        )
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onPartialResults(partialResults: Bundle?) {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }
}
