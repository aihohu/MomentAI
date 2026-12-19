package org.hohu.momentai

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaPlayer
import android.os.StatFs
import android.system.Os
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.UUID
import org.json.JSONObject

internal class AudioImportException(val kind: String) : Exception(kind)

internal class AudioFileImport(private val context: Context, private val root: File = SessionStore.root(context)) {
    // An Activity being destroyed may still have an import unwinding on its
    // queue. Only remove abandoned jobs from previous processes at first use.
    private val workspace = newWorkspace(root)
    companion object {
        private var initialized = false

        @Synchronized private fun newWorkspace(root: File): File {
            val base = File(root, ".AudioImport")
            if (!initialized) {
                base.deleteRecursively()
                initialized = true
            }
            return File(base, UUID.randomUUID().toString())
        }
    }
    private data class Pending(val token: String, val file: File, val name: String, val hash: String, val durationUs: Long)
    private var pending: Pending? = null
    private var player: MediaPlayer? = null

    @Volatile var cancelled = false

    @Volatile var progress = 0.0
        private set

    fun begin() {
        cancelled = false
        progress = 0.0
    }

    private fun checkRunning() {
        if (cancelled) throw AudioImportException("audioCancelled")
    }
    private fun checkSpace(bytes: Long) {
        if (StatFs(root.path).availableBytes - SessionStore.MINIMUM_FREE_BYTES < bytes) {
            throw AudioImportException("audioSpace")
        }
    }
    fun discard() {
        player?.release()
        player = null
        pending = null
        workspace.deleteRecursively()
    }
    fun prepare(input: InputStream, name: String, expectedBytes: Long): Map<String, Any> {
        discard()
        val ext = name.substringAfterLast('.', "").lowercase()
        if (ext !in setOf("mp3", "m4a", "wav")) throw AudioImportException("audioUnsupported")
        checkSpace(expectedBytes.coerceAtLeast(0))
        check(workspace.mkdirs())
        try {
            val file = File(workspace, "original.$ext")
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(256 * 1024)
            var copied = 0L
            FileOutputStream(file).use { out ->
                while (true) {
                    checkRunning()
                    val n = input.read(buffer)
                    if (n < 0) break
                    checkSpace(n.toLong())
                    out.write(buffer, 0, n)
                    digest.update(buffer, 0, n)
                    copied += n
                    if (expectedBytes > 0) progress = (copied.toDouble() / expectedBytes).coerceAtMost(1.0)
                }
                out.fd.sync()
            }
            require(copied > 0 && (expectedBytes <= 0 || expectedBytes == copied))
            val duration = withAudioTrack(file) { _, format -> format.getLong(MediaFormat.KEY_DURATION) }
            require(duration > 0)
            checkSpace(duration / 1000 * 32)
            val hash = digest.digest().joinToString("") { "%02x".format(it) }
            val duplicate = root.listFiles()?.any {
                it.name.startsWith("session_") && File(it, "source/$hash.$ext").isFile
            } == true
            val token = UUID.randomUUID().toString()
            checkRunning()
            pending = Pending(token, file, name, hash, duration)
            return mapOf("token" to token, "name" to name, "bytes" to copied, "durationMs" to duration / 1000, "duplicate" to duplicate)
        } catch (failure: Exception) {
            discard()
            throw failure
        }
    }

    private fun job(token: String) = pending?.takeIf { it.token == token } ?: throw AudioImportException("audioExpired")

    fun audition(token: String, playing: Boolean, positionMs: Int?): Map<String, Any> {
        val file = job(token).file
        val audio = player ?: MediaPlayer().also {
            player = it
            it.setDataSource(file.path)
            it.prepare()
        }
        if (positionMs != null) audio.seekTo(positionMs)
        if (playing) {
            audio.start()
        } else if (audio.isPlaying) {
            audio.pause()
        }
        return previewState()
    }
    fun previewState(): Map<String, Any> = mapOf("playing" to (player?.isPlaying ?: false), "positionMs" to (player?.currentPosition ?: 0))

    fun commit(token: String, title: String): Map<String, Any?> {
        val job = job(token)
        if (!RecordingTitle.valid(title.trim())) throw AudioImportException("audioInvalidTitle")
        player?.release()
        player = null
        val id = "session_audio_" + UUID.randomUUID()
        val stage = File(workspace, id)
        val destination = File(root, id)
        try {
            checkSpace(job.durationUs / 1000 * 32)
            val schema = context.resources.openRawResource(R.raw.session_schema).bufferedReader().use { it.readText() }
            val summary = SessionStore(stage, schema, title).use { store ->
                val sink = PcmImportSink { bytes ->
                    checkRunning()
                    checkSpace(bytes.size.toLong())
                    store.commitPcm(bytes)
                }
                withAudioTrack(job.file) { extractor, format ->
                    decodeTrack(extractor, format, sink) {
                        checkRunning()
                        progress = (extractor.sampleTime.coerceAtLeast(0).toDouble() / job.durationUs).coerceIn(progress, 1.0)
                    }
                }
                sink.finish()
                val samples = store.highWater()
                require(samples > 0)
                val path = "source/" + job.hash + "." + job.file.extension
                check(File(stage, "source").mkdir())
                Os.rename(job.file.path, File(stage, path).path)
                val meta = JSONObject(
                    mapOf(
                        "type" to "audio-import",
                        "originalName" to job.name,
                        "sourcePath" to path,
                        "sha256" to job.hash,
                        "importedAt" to SessionStore.now(),
                        "durationSamples" to samples
                    )
                )
                FileOutputStream(File(stage, "audio_import.json")).use {
                    it.write(meta.toString().toByteArray())
                    it.fd.sync()
                }
                store.setStatus("completed", stopped = true)
                store.summary()
            }
            checkRunning()
            check(!destination.exists())
            Os.rename(stage.path, destination.path)
            SessionStore.syncDirectory(root)
            return summary + ("directory" to destination.path)
        } finally {
            discard()
        }
    }

    private fun <T> withAudioTrack(file: File, block: (MediaExtractor, MediaFormat) -> T): T {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            val formats = (0 until extractor.trackCount).map(extractor::getTrackFormat)
            val index = formats.indexOfFirst {
                it.getString(MediaFormat.KEY_MIME) in setOf("audio/raw", "audio/mpeg", "audio/mp4a-latm")
            }
            if (index < 0 || formats.any { it.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true }) {
                throw AudioImportException("audioUnsupported")
            }
            extractor.selectTrack(index)
            return block(extractor, formats[index])
        } finally {
            extractor.release()
        }
    }

    private fun decodeTrack(extractor: MediaExtractor, format: MediaFormat, sink: PcmImportSink, tick: () -> Unit) {
        val mime = format.getString(MediaFormat.KEY_MIME)!!
        if (mime == "audio/raw") {
            sink.configure(format)
            val buffer = ByteBuffer.allocateDirect(1024 * 1024)
            while (true) {
                tick()
                buffer.clear()
                val count = extractor.readSampleData(buffer, 0)
                if (count < 0) break
                buffer.position(0).limit(count)
                sink.write(buffer)
                extractor.advance()
            }
            return
        }
        val codec = MediaCodec.createDecoderByType(mime)
        try {
            codec.configure(format, null, null, 0)
            codec.start()
            var inputDone = false
            val info = MediaCodec.BufferInfo()
            while (true) {
                tick()
                if (!inputDone) {
                    val index = codec.dequeueInputBuffer(10_000)
                    if (index >= 0) {
                        val input = codec.getInputBuffer(index)!!
                        input.clear()
                        val count = extractor.readSampleData(input, 0)
                        inputDone = count < 0
                        codec.queueInputBuffer(
                            index,
                            0,
                            count.coerceAtLeast(0),
                            extractor.sampleTime.coerceAtLeast(0),
                            if (inputDone) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
                        )
                        if (!inputDone) extractor.advance()
                    }
                }
                val output = codec.dequeueOutputBuffer(info, 10_000)
                if (output == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) sink.configure(codec.outputFormat)
                if (output >= 0) {
                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                        val data = codec.getOutputBuffer(output)!!
                        data.position(info.offset).limit(info.offset + info.size)
                        sink.write(data)
                    }
                    codec.releaseOutputBuffer(output, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
            }
        } finally {
            codec.release()
        }
    }
}

/** Integrates each source frame over the 16 kHz output clock. Integer phase
 * is continuous across codec buffers, including 44.1 kHz and the final tail. */
internal class PcmImportSink(private val emit: (ByteArray) -> Unit) {
    private var rate = 0
    private var channels = 0
    private var encoding = AudioFormat.ENCODING_PCM_16BIT
    private var phase = 0
    private var sum = 0.0
    private val output = ByteBuffer.allocate(16000 * 2 * 5).order(ByteOrder.LITTLE_ENDIAN)
    fun configure(format: MediaFormat) {
        val nextRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        require(nextRate in 1000..768000 && (rate == 0 || nextRate == rate))
        rate = nextRate
        channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        require(channels in 1..32)
        encoding =
            if (format.containsKey(
                    MediaFormat.KEY_PCM_ENCODING
                )
            ) {
                format.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }
        require(encoding in setOf(AudioFormat.ENCODING_PCM_16BIT, AudioFormat.ENCODING_PCM_FLOAT, AudioFormat.ENCODING_PCM_8BIT))
    }
    fun write(data: ByteBuffer) {
        require(rate > 0)
        data.order(ByteOrder.LITTLE_ENDIAN)
        val bytes = when (encoding) {
            AudioFormat.ENCODING_PCM_8BIT -> 1
            AudioFormat.ENCODING_PCM_FLOAT -> 4
            else -> 2
        }
        require(data.remaining() % (bytes * channels) == 0)
        while (data.hasRemaining()) {
            var mono = 0.0
            repeat(channels) {
                mono += when (encoding) {
                    AudioFormat.ENCODING_PCM_FLOAT -> data.float.coerceIn(-1f, 1f) * 32767.0
                    AudioFormat.ENCODING_PCM_8BIT -> (((data.get().toInt() and 255) - 128) * 256).toDouble()
                    else -> data.short.toDouble()
                }
            }
            mono /= channels
            var remaining = 16000
            while (remaining > 0) {
                val take = minOf(remaining, rate - phase)
                sum += take * mono
                phase += take
                remaining -= take
                if (phase == rate) emitFrame()
            }
        }
    }
    private fun emitFrame() {
        output.putShort((sum / phase).toInt().coerceIn(-32768, 32767).toShort())
        phase = 0
        sum = 0.0
        if (!output.hasRemaining()) flush()
    }
    private fun flush() {
        if (output.position() > 0) emit(output.array().copyOf(output.position()))
        output.clear()
    }
    fun finish() {
        if (phase > 0) emitFrame()
        flush()
    }
}
