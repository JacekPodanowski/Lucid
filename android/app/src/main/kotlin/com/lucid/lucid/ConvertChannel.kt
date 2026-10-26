package com.lucid.lucid

import android.app.Activity
import android.content.ContentValues
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.os.Build
import android.provider.MediaStore
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile

/**
 * Channel `lucid/convert`: turns old 16-bit PCM WAV recordings into AAC-LC `.m4a`.
 *
 * Calls (all answer a map: `ok = true` plus data, or `ok = false` and `error`; nothing
 * throws into Dart; the work runs on a worker thread, never on the UI thread):
 *  - `stage(fileName, dstPath)`: copies the WAV from Music/Lucid to a temp file, streamed.
 *  - `encode(wavPath, m4aPath)`: reads the WAV in blocks (never whole), mixes to mono,
 *    encodes AAC-LC 48 kbps at the WAV's own sample rate into an MPEG-4 container.
 *    Returns `durationMs` of the written file. Error codes starting with `wav_` or `rate_`
 *    mean this file can never be converted, others (`encode_*`, `io`) may be retried.
 *  - `archiveOriginal(fileName)`: moves the WAV to Music/Lucid/_originals (never deletes).
 */
class ConvertChannel(private val activity: Activity, private val storage: StorageChannel) {
    companion object {
        const val NAME = "lucid/convert"
        const val ORIGINALS_RELATIVE = "Music/Lucid/_originals/"
        const val ORIGINALS_FOLDER = "_originals"
        const val BIT_RATE = 48_000
        const val TIMEOUT_US = 10_000L
        const val MAX_IDLE_LOOPS = 1500 // about 15 s without any progress from the codec
        val RATES = setOf(8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000)
    }

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            handle(call, result)
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        Thread {
            val out: Map<String, Any?>? = try {
                when (call.method) {
                    "stage" -> stage(call.argument("fileName"), call.argument("dstPath"))
                    "encode" -> encode(call.argument("wavPath"), call.argument("m4aPath"))
                    "archiveOriginal" -> archiveOriginal(call.argument("fileName"))
                    else -> null
                }
            } catch (e: Throwable) {
                fail(e.message ?: e.javaClass.simpleName)
            }
            activity.runOnUiThread {
                if (out == null) result.notImplemented() else result.success(out)
            }
        }.start()
    }

    private fun fail(msg: String): Map<String, Any?> = mapOf("ok" to false, "error" to msg)

    // ---- stage ------------------------------------------------------------------

    private fun stage(fileName: String?, dstPath: String?): Map<String, Any?> {
        if (fileName.isNullOrEmpty() || dstPath.isNullOrEmpty()) return fail("bad_args")
        val uri = storage.findUri(fileName) ?: return fail("file_missing")
        val dst = File(dstPath)
        try {
            val input = activity.contentResolver.openInputStream(uri) ?: return fail("file_missing")
            input.use { src -> FileOutputStream(dst).use { src.copyTo(it, 64 * 1024) } }
        } catch (e: java.io.FileNotFoundException) {
            dst.delete()
            return fail("file_missing")
        } catch (e: Throwable) {
            dst.delete()
            return fail(e.message ?: "stage_failed")
        }
        return mapOf("ok" to true)
    }

    // ---- WAV reading ---------------------------------------------------------------

    /** 16-bit PCM data of a WAV, read in small blocks and mixed down to mono. */
    private class WavPcm(
        private val raf: RandomAccessFile,
        val channels: Int,
        val rate: Int,
        private var remaining: Long,
    ) {
        private val frameBytes = channels * 2
        private val tmp = ByteArray(frameBytes * 4096)

        val totalFrames: Long = remaining / frameBytes

        /** Writes up to [maxBytes] of mono 16-bit little-endian PCM into [out]; 0 at the end. */
        fun readMono(out: ByteArray, maxBytes: Int): Int {
            val wantFrames = minOf(maxBytes / 2, 4096)
            val wantBytes = (minOf(wantFrames.toLong() * frameBytes, remaining) / frameBytes * frameBytes).toInt()
            if (wantBytes <= 0) return 0
            var got = 0
            while (got < wantBytes) {
                val n = raf.read(tmp, got, wantBytes - got)
                if (n < 0) break
                got += n
            }
            remaining = if (got < wantBytes) 0 else remaining - got
            val frames = got / frameBytes
            for (i in 0 until frames) {
                var acc = 0
                for (c in 0 until channels) {
                    val o = i * frameBytes + c * 2
                    acc += (tmp[o + 1].toInt() shl 8) or (tmp[o].toInt() and 0xFF)
                }
                val m = acc / channels
                out[i * 2] = (m and 0xFF).toByte()
                out[i * 2 + 1] = ((m shr 8) and 0xFF).toByte()
            }
            return frames * 2
        }

        fun close() {
            try {
                raf.close()
            } catch (_: Throwable) {
            }
        }
    }

    private fun le16(b: ByteArray, o: Int): Int = (b[o].toInt() and 0xFF) or ((b[o + 1].toInt() and 0xFF) shl 8)

    private fun le32(b: ByteArray, o: Int): Long =
        (le16(b, o).toLong()) or (le16(b, o + 2).toLong() shl 16)

    /**
     * Opens [f] and positions at the PCM data. Handles any chunk order (LIST etc.),
     * 44-byte and extended headers and WAVE_FORMAT_EXTENSIBLE with a PCM sub-format.
     * Returns an error code instead of a reader when the file cannot be used.
     */
    private fun openWav(f: File): Pair<WavPcm?, String?> {
        val raf = RandomAccessFile(f, "r")
        var keepOpen = false
        try {
            val total = raf.length()
            if (total < 12) return Pair(null, "wav_too_short")
            val head = ByteArray(12)
            raf.readFully(head)
            if (String(head, 0, 4, Charsets.US_ASCII) != "RIFF" || String(head, 8, 4, Charsets.US_ASCII) != "WAVE") {
                return Pair(null, "wav_not_riff")
            }
            var tag = -1
            var channels = 0
            var rate = 0
            var bits = 0
            var dataStart = -1L
            var dataLen = 0L
            var pos = 12L
            while (pos + 8 <= total) {
                raf.seek(pos)
                val h = ByteArray(8)
                raf.readFully(h)
                val id = String(h, 0, 4, Charsets.US_ASCII)
                val size = le32(h, 4)
                if (id == "fmt ") {
                    if (size < 16) return Pair(null, "wav_bad_fmt")
                    val n = minOf(size, 40L).toInt()
                    val fmt = ByteArray(n)
                    raf.readFully(fmt)
                    tag = le16(fmt, 0)
                    channels = le16(fmt, 2)
                    rate = le32(fmt, 4).toInt()
                    bits = le16(fmt, 14)
                    if (tag == 0xFFFE && n >= 26) tag = le16(fmt, 24)
                } else if (id == "data") {
                    dataStart = pos + 8
                    val remaining = total - dataStart
                    dataLen = if (size == 0L || size == 0xFFFFFFFFL || size > remaining) remaining else size
                    break
                }
                pos += 8 + size + (size and 1L)
            }
            if (tag < 0) return Pair(null, "wav_no_fmt")
            if (tag != 1 || bits != 16) return Pair(null, "wav_not_pcm16")
            if (channels < 1 || channels > 8) return Pair(null, "wav_bad_channels")
            if (rate !in RATES) return Pair(null, "rate_unsupported_$rate")
            if (dataStart < 0) return Pair(null, "wav_no_data")
            if (dataLen / (channels * 2) <= 0L) return Pair(null, "wav_empty")
            raf.seek(dataStart)
            keepOpen = true
            return Pair(WavPcm(raf, channels, rate, dataLen), null)
        } catch (e: java.io.EOFException) {
            return Pair(null, "wav_truncated")
        } finally {
            if (!keepOpen) {
                try {
                    raf.close()
                } catch (_: Throwable) {
                }
            }
        }
    }

    // ---- encode ----------------------------------------------------------------------

    private fun encode(wavPath: String?, m4aPath: String?): Map<String, Any?> {
        if (wavPath.isNullOrEmpty() || m4aPath.isNullOrEmpty()) return fail("bad_args")
        val src = File(wavPath)
        val dst = File(m4aPath)
        if (!src.exists()) return fail("wav_missing")
        dst.delete()

        val (pcm, openError) = openWav(src)
        if (pcm == null) return fail(openError ?: "wav_unreadable")

        var codec: MediaCodec? = null
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        var ok = false
        try {
            val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, pcm.rate, 1).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, BIT_RATE)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16 * 1024)
            }
            codec = try {
                MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC).also {
                    it.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                    it.start()
                }
            } catch (e: Throwable) {
                return fail("encode_codec_unavailable: ${e.message}")
            }
            muxer = MediaMuxer(dst.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val enc: MediaCodec = codec!!
            val mux: MediaMuxer = muxer!!

            val info = MediaCodec.BufferInfo()
            val block = ByteArray(8192)
            var framesFed = 0L
            var inputDone = false
            var outputDone = false
            var track = -1
            var idle = 0

            while (!outputDone) {
                var progressed = false

                if (!inputDone) {
                    val index = enc.dequeueInputBuffer(TIMEOUT_US)
                    if (index >= 0) {
                        val buf = enc.getInputBuffer(index) ?: return fail("encode_no_input_buffer")
                        buf.clear()
                        val n = pcm.readMono(block, minOf(block.size, buf.capacity()))
                        val ptsUs = framesFed * 1_000_000L / pcm.rate
                        if (n <= 0) {
                            enc.queueInputBuffer(index, 0, 0, ptsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            buf.put(block, 0, n)
                            enc.queueInputBuffer(index, 0, n, ptsUs, 0)
                            framesFed += n / 2
                        }
                        progressed = true
                    }
                }

                val out = enc.dequeueOutputBuffer(info, TIMEOUT_US)
                when {
                    out == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        if (muxerStarted) return fail("encode_format_changed_twice")
                        track = mux.addTrack(enc.outputFormat)
                        mux.start()
                        muxerStarted = true
                        progressed = true
                    }
                    out >= 0 -> {
                        val buf = enc.getOutputBuffer(out)
                        if ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) info.size = 0
                        if (buf != null && info.size > 0 && muxerStarted) {
                            buf.position(info.offset)
                            buf.limit(info.offset + info.size)
                            mux.writeSampleData(track, buf, info)
                        }
                        enc.releaseOutputBuffer(out, false)
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outputDone = true
                        progressed = true
                    }
                }

                if (progressed) idle = 0 else if (++idle > MAX_IDLE_LOOPS) return fail("encode_stalled")
            }

            if (!muxerStarted) return fail("encode_no_output")
            mux.stop()
            muxerStarted = false
            ok = true
        } catch (e: java.io.IOException) {
            return fail("io: ${e.message}")
        } catch (e: Throwable) {
            return fail("encode_error: ${e.message ?: e.javaClass.simpleName}")
        } finally {
            pcm.close()
            try {
                codec?.stop()
            } catch (_: Throwable) {
            }
            try {
                codec?.release()
            } catch (_: Throwable) {
            }
            try {
                if (muxerStarted) muxer?.stop()
            } catch (_: Throwable) {
            }
            try {
                muxer?.release()
            } catch (_: Throwable) {
            }
            if (!ok) dst.delete()
        }

        val durationMs = durationOf(dst) ?: (pcm.totalFrames * 1000L / pcm.rate)
        return mapOf("ok" to true, "durationMs" to durationMs, "size" to dst.length())
    }

    private fun durationOf(f: File): Long? {
        val r = MediaMetadataRetriever()
        return try {
            r.setDataSource(f.absolutePath)
            r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
        } catch (_: Throwable) {
            null
        } finally {
            try {
                r.release()
            } catch (_: Throwable) {
            }
        }
    }

    // ---- archive ---------------------------------------------------------------------

    /** Moves the stored WAV into Music/Lucid/_originals. A failure leaves the file where it is. */
    private fun archiveOriginal(fileName: String?): Map<String, Any?> {
        if (fileName.isNullOrEmpty()) return fail("bad_args")
        val uri = storage.findUri(fileName) ?: return fail("file_missing")
        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.RELATIVE_PATH, ORIGINALS_RELATIVE)
            }
            val n = activity.contentResolver.update(uri, values, null, null)
            return if (n > 0) mapOf("ok" to true) else fail("move_failed")
        }
        val from = File(storage.legacyDir(), fileName)
        val dir = File(storage.legacyDir(), ORIGINALS_FOLDER)
        if (!dir.exists() && !dir.mkdirs()) return fail("move_failed")
        val to = File(dir, fileName)
        if (to.exists()) return fail("original_exists")
        if (!from.renameTo(to)) return fail("move_failed")
        val values = ContentValues().apply { put(MediaStore.MediaColumns.DATA, to.absolutePath) }
        activity.contentResolver.update(uri, values, null, null)
        return mapOf("ok" to true)
    }
}
