package cool.bitty.watch.voice

import android.content.Context
import android.media.AudioFormat
import android.media.AudioTrack
import android.util.Log
import cool.bitty.watch.Spoken
import cool.bitty.watch.await
import cool.bitty.watch.server.Credentials
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/**
 * Bitty's voice on the worker (apps/worker, through Bitty's server):
 * each part of a reply is made there, the next while this one plays, and
 * played here. A part the worker can't make, and the rest of the reply
 * after it, are said in the watch's own voice ([fallback]); [onFailed]
 * hears of it.
 */
class WorkerVoice(
    context: Context,
    private val http: OkHttpClient,
    private val home: suspend () -> Credentials.Home?,
    private val fallback: WatchVoice,
    private val onFailed: () -> Unit = {},
) {
    private val focus = Speech.Focus(context)

    /** Says each part as it arrives and returns when the last is said, once
     * `parts` is closed: false when nothing could say it. Cancelled, it stops.
     * `spoken` says in which voice, the watch's included if it takes over. */
    suspend fun say(parts: ReceiveChannel<String>, spoken: Spoken): Boolean {
        val where = home() ?: return fallback.say(parts, spoken)
        return coroutineScope {
            // one part made ahead while the one before it plays
            val made = Channel<Pair<String, Deferred<ByteArray?>>>(capacity = 1)
            launch {
                for (text in parts) made.send(text to async { make(where, text, spoken.workerVoice) })
                made.close()
            }
            var rest: Channel<String>? = null
            focus.holding {
                for ((text, audio) in made) {
                    val pcm = audio.await()
                    if (pcm == null || !play(pcm)) {
                        // not made, or not heard to its end: this part and
                        // those after it in the watch's voice. A track that
                        // broke isn't the worker's doing: only make() tells
                        // onFailed, which leaves the worker alone for a while
                        val left = Channel<String>(Channel.UNLIMITED).also { rest = it }
                        left.trySend(text)
                        launch {
                            for ((after, ahead) in made) {
                                ahead.cancel()
                                left.send(after)
                            }
                            left.close()
                        }
                        break
                    }
                }
            }
            rest?.let { fallback.say(it, spoken) } ?: true
        }
    }

    /**
     * Plays one part, and returns once it has all been heard: false when the
     * track broke, or stopped moving, before that. Each part has a
     * track of its own: one kept through the wait for the next part runs dry,
     * and Android then holds a short part back until the buffer fills again
     * (on a Galaxy Watch Ultra, sentences of a reply were never heard).
     */
    private suspend fun play(pcm: ByteArray): Boolean = withContext(Dispatchers.IO) {
        val track = AudioTrack.Builder()
            .setAudioAttributes(Speech.ATTRIBUTES)
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(RATE)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(RATE) // half a second
            .build()
        val frames = pcm.size / 2
        // Android starts a track only once its buffer has filled: the silence
        // after a part shorter than that fills it (stop() would start it too,
        // but then the track no longer says where it is)
        val sound = pcm.copyOf((frames + track.bufferSizeInFrames) * 2)
        try {
            track.play()
            var at = 0
            var head = 0
            var stalled = 0
            while (head < frames && stalled < STALLED_POLLS) {
                ensureActive()
                // never blocking: a write waiting on a track that stopped
                // moving would hold up a tap that hushes her, and the count here
                val wrote = track.write(sound, at, sound.size - at, AudioTrack.WRITE_NON_BLOCKING)
                if (wrote < 0) {
                    Log.w(TAG, "the part stopped playing: $wrote")
                    return@withContext false
                }
                at += wrote
                delay(POLL_MS)
                val now = track.playbackHeadPosition
                stalled = if (now == head) stalled + 1 else 0
                head = now
            }
            if (head < frames) Log.w(TAG, "the part stopped moving at $head of $frames")
            head >= frames
        } finally {
            track.pause()
            track.flush()
            track.release()
        }
    }

    /** The worker's voices (id, name, about) that speak `language` (Whisper's
     * code); a worker from before voices said their language has English only. */
    suspend fun voices(home: Credentials.Home, language: String = "en"): List<Triple<String, String, String>> {
        val request = Request.Builder()
            .url(home.url.resolve("v1/voice/voices")!!)
            .header("Authorization", "Bearer ${home.key}")
            .build()
        return http.newCall(request).await { response ->
            if (!response.isSuccessful) throw IOException("Bitty's server answered ${response.code}")
            Json.parseToJsonElement(response.body.string()).jsonArray.map { it.jsonObject }
                .filter { (it["language"]?.jsonPrimitive?.contentOrNull ?: "en") == language }
                .map { Triple(it["id"]!!.jsonPrimitive.content, it["name"]!!.jsonPrimitive.content, it["about"]!!.jsonPrimitive.content) }
        }
    }

    /** The part as 24 kHz PCM from the worker, or null when it can't be made. */
    private suspend fun make(home: Credentials.Home, text: String, voice: String?): ByteArray? {
        val body = buildJsonObject {
            put("text", text)
            voice?.let { put("voice", it) }
        }.toString()
        val request = Request.Builder()
            .url(home.url.resolve("v1/voice/say")!!)
            .header("Authorization", "Bearer ${home.key}")
            .post(body.toRequestBody(JSON))
            .build()
        // a worker busy with the night's transcripts answers late or never:
        // the watch's own voice says it instead, before the silence is awkward
        val call = http.newCall(request).apply { timeout().timeout(SAY_S, TimeUnit.SECONDS) }
        return try {
            call.await { response ->
                if (!response.isSuccessful) throw IOException("Bitty's server answered ${response.code}")
                if (response.header("X-Sample-Rate") != RATE.toString()) throw IOException("not $RATE Hz")
                response.body.bytes()
            }
        } catch (e: IOException) {
            Log.w(TAG, "the worker didn't say it", e)
            onFailed()
            null
        }
    }

    private companion object {
        const val TAG = "BittyWorkerVoice"
        const val RATE = 24_000

        /** how long one part may take to make */
        const val SAY_S = 8L

        /** how often the track is filled up and asked where it is: often
         * enough that its half second of buffer never runs dry */
        const val POLL_MS = 40L

        /** 3 s without the track moving, and it's let go: well over the time
         * an output that was asleep (Bluetooth earbuds) takes to start */
        const val STALLED_POLLS = 75
        val JSON = "application/json".toMediaType()
    }
}
