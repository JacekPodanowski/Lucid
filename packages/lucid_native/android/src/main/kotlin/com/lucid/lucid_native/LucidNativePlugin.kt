package com.lucid.lucid_native

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.concurrent.atomic.AtomicLong
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.bzip2.BZip2CompressorInputStream
import java.io.RandomAccessFile
import java.nio.ByteOrder

/**
 * Channel `lucid/transcription`. A plugin (not a channel in MainActivity) so it is also
 * registered in the WorkManager background engine that runs the quality transcription.
 *
 * Calls (all answer a map: `ok = true` plus data, or `ok = false` and `error`; nothing
 * throws into Dart; decoding runs on a worker thread, never on the UI thread):
 *  - `decodeToWav(fileName | uri, outPath)`: decodes a recording from Music/Lucid (AAC m4a,
 *    or any format the phone can decode) with MediaExtractor + MediaCodec, mixes to mono,
 *    resamples to 16 kHz and writes 16-bit PCM WAV, streamed. Returns `samples`, `durationMs`.
 *    `file_missing` means the file is not there; `decode_*` errors mean it cannot be decoded.
 *  - `powerStatus()`: `charging` (on a charger), `level` (percent), `temperatureC`.
 *  - `showProgress(title, text, done, total)`: the silent "Transkrypcja jakościowa"
 *    notification with a progress bar. `cancelProgress()` removes it.
 */
class LucidNativePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "lucid/transcription"
        const val RELATIVE = "Music/Lucid/"
        const val FOLDER = "Lucid"
        const val OUT_RATE = 16000
        const val TIMEOUT_US = 10_000L
        const val MAX_IDLE_LOOPS = 1500 // about 15 s without progress from the codec
        const val NOTIFY_CHANNEL = "lucid_quality_transcription"
        const val NOTIFY_ID = 7411
    }

    private var channel: MethodChannel? = null
    private var context: Context? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context
        if (ctx == null) {
            result.success(fail("no_context"))
            return
        }
        when (call.method) {
            "decodeToWav" -> Thread {
                val out = guarded {
                    decodeToWav(ctx, call.argument("fileName"), call.argument("uri"), call.argument("outPath"))
                }
                main.post { result.success(out) }
            }.start()
            "unpackTarBz2" -> Thread {
                val out = guarded {
                    unpackTarBz2(
                        call.argument<String>("archive") ?: error("no_archive"),
                        call.argument<String>("outDir") ?: error("no_out_dir"),
                        call.argument<List<String>>("suffixes") ?: emptyList(),
                    )
                }
                main.post { result.success(out) }
            }.start()
            "backupSave" -> Thread {
                val out = guarded {
                    backupSave(
                        ctx,
                        call.argument<String>("sourcePath") ?: error("no_source"),
                        call.argument<String>("displayName") ?: error("no_name"),
                    )
                }
                main.post { result.success(out) }
            }.start()
            "backupList" -> Thread {
                val out = guarded { backupList(ctx) }
                main.post { result.success(out) }
            }.start()
            "backupFetch" -> Thread {
                val out = guarded { backupFetch(ctx, call.argument<String>("uri") ?: error("no_uri")) }
                main.post { result.success(out) }
            }.start()
            "unpackProgress" -> result.success(mapOf(
                "ok" to true,
                "read" to unpackRead.get(),
                "total" to unpackTotal.get(),
            ))
            "powerStatus" -> result.success(guarded { powerStatus(ctx) })
            "showProgress" -> result.success(guarded {
                showProgress(
                    ctx,
                    call.argument<String>("title") ?: "",
                    call.argument<String>("text") ?: "",
                    call.argument<Int>("done") ?: 0,
                    call.argument<Int>("total") ?: 0,
                )
            })
            "cancelProgress" -> result.success(guarded {
                notifications(ctx).cancel(NOTIFY_ID)
                mapOf("ok" to true)
            })
            else -> result.notImplemented()
        }
    }

    private fun guarded(block: () -> Map<String, Any?>): Map<String, Any?> = try {
        block()
    } catch (e: Throwable) {
        fail(e.message ?: e.javaClass.simpleName)
    }

    private fun fail(msg: String): Map<String, Any?> = mapOf("ok" to false, "error" to msg)

    // ---- Backups in Documents/Lucid (no folder picker) --------------------------------
    //
    // Backup files live in the public folder Documents/Lucid, written through MediaStore, so
    // the app needs no permission and never asks where to save. MediaStore lists only the files
    // this install created; a backup from another install is chosen with the file picker.

    private val backupDir = "Documents/Lucid/"

    private fun filesCollection(): Uri =
        if (Build.VERSION.SDK_INT >= 29) MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        else MediaStore.Files.getContentUri("external")

    /** Copies [sourcePath] to Documents/Lucid/[displayName]; replaces a file of the same name. */
    private fun backupSave(ctx: Context, sourcePath: String, displayName: String): Map<String, Any?> {
        val src = File(sourcePath)
        if (!src.exists()) return fail("source_missing")
        if (Build.VERSION.SDK_INT < 29) {
            val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS), "Lucid")
            dir.mkdirs()
            src.copyTo(File(dir, displayName), overwrite = true)
            return mapOf("ok" to true)
        }
        val resolver = ctx.contentResolver
        var uri: Uri? = null
        resolver.query(
            filesCollection(), arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.RELATIVE_PATH}=? AND ${MediaStore.MediaColumns.DISPLAY_NAME}=?",
            arrayOf(backupDir, displayName), null,
        )?.use { if (it.moveToFirst()) uri = ContentUris.withAppendedId(filesCollection(), it.getLong(0)) }
        if (uri == null) {
            val values = android.content.ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/json")
                put(MediaStore.MediaColumns.RELATIVE_PATH, backupDir)
            }
            uri = resolver.insert(filesCollection(), values) ?: return fail("insert_failed")
        }
        resolver.openOutputStream(uri!!, "wt")?.use { out ->
            FileInputStream(src).use { it.copyTo(out, 64 * 1024) }
        } ?: return fail("no_output_stream")
        return mapOf("ok" to true)
    }

    /** The backups in Documents/Lucid this install can see, newest first. */
    private fun backupList(ctx: Context): Map<String, Any?> {
        val out = ArrayList<Map<String, Any?>>()
        if (Build.VERSION.SDK_INT < 29) {
            val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS), "Lucid")
            dir.listFiles { f -> f.isFile && f.name.startsWith("lucid-data") }?.forEach {
                out.add(mapOf("uri" to Uri.fromFile(it).toString(), "name" to it.name,
                    "size" to it.length(), "modified" to it.lastModified()))
            }
        } else {
            ctx.contentResolver.query(
                filesCollection(),
                arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME,
                    MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED),
                "${MediaStore.MediaColumns.RELATIVE_PATH}=? AND ${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ?",
                arrayOf(backupDir, "lucid-data%"), null,
            )?.use {
                while (it.moveToNext()) {
                    out.add(mapOf(
                        "uri" to ContentUris.withAppendedId(filesCollection(), it.getLong(0)).toString(),
                        "name" to it.getString(1), "size" to it.getLong(2), "modified" to it.getLong(3) * 1000,
                    ))
                }
            }
        }
        out.sortByDescending { (it["name"] as String) }
        return mapOf("ok" to true, "files" to out)
    }

    /** Copies a listed backup to the cache folder and returns its path. */
    private fun backupFetch(ctx: Context, uri: String): Map<String, Any?> {
        val u = Uri.parse(uri)
        val tmp = File(ctx.cacheDir, "backup_${System.currentTimeMillis()}.json")
        val input = if (u.scheme == "file") FileInputStream(File(u.path!!)) else ctx.contentResolver.openInputStream(u)
        (input ?: return fail("cannot_open")).use { i -> tmp.outputStream().use { i.copyTo(it, 64 * 1024) } }
        return mapOf("ok" to true, "path" to tmp.absolutePath)
    }

    // ---- Unpacking speech models ------------------------------------------------------

    private val unpackRead = AtomicLong(0)
    private val unpackTotal = AtomicLong(0)

    /** Counts the compressed bytes read, so Dart can show a progress bar. */
    private inner class CountingStream(input: java.io.InputStream) : java.io.FilterInputStream(input) {
        override fun read(): Int = super.read().also { if (it >= 0) unpackRead.incrementAndGet() }
        override fun read(b: ByteArray, off: Int, len: Int): Int =
            super.read(b, off, len).also { if (it > 0) unpackRead.addAndGet(it.toLong()) }
    }

    /**
     * Streams `<archive>.tar.bz2` and writes the regular files whose name ends with one
     * of [suffixes] flat into [outDir]. Nothing is held in memory but a 1 MB buffer.
     */
    private fun unpackTarBz2(archive: String, outDir: String, suffixes: List<String>): Map<String, Any?> {
        val src = File(archive)
        unpackRead.set(0)
        unpackTotal.set(src.length())
        File(outDir).mkdirs()
        val written = ArrayList<String>()
        TarArchiveInputStream(
            BZip2CompressorInputStream(
                BufferedInputStream(CountingStream(FileInputStream(src)), 1 shl 20),
            ),
        ).use { tar ->
            val buf = ByteArray(256 * 1024)
            while (true) {
                val entry = tar.nextTarEntry ?: break
                if (!entry.isFile) continue
                val base = File(entry.name).name
                if (suffixes.none { base.endsWith(it) }) continue
                BufferedOutputStream(FileOutputStream(File(outDir, base)), 256 * 1024).use { out ->
                    while (true) {
                        val n = tar.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                    }
                }
                written.add(base)
            }
        }
        unpackRead.set(unpackTotal.get())
        return mapOf("ok" to true, "files" to written)
    }

    // ---- Finding the file ------------------------------------------------------------

    private fun audioCollection(): Uri =
        if (Build.VERSION.SDK_INT >= 29) MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        else MediaStore.Audio.Media.EXTERNAL_CONTENT_URI

    /** Same lookup as the app's StorageChannel.findUri: display name in Music/Lucid. */
    private fun findUri(ctx: Context, fileName: String): Uri? {
        val projection = arrayOf(MediaStore.Audio.Media._ID)
        val selection: String
        val args: Array<String>
        if (Build.VERSION.SDK_INT >= 29) {
            selection = "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.RELATIVE_PATH} = ?"
            args = arrayOf(fileName, RELATIVE)
        } else {
            @Suppress("DEPRECATION")
            val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC), FOLDER)
            @Suppress("DEPRECATION")
            selection = "${MediaStore.MediaColumns.DATA} = ?"
            args = arrayOf(File(dir, fileName).absolutePath)
        }
        ctx.contentResolver.query(audioCollection(), projection, selection, args, null)?.use { c ->
            if (c.moveToFirst()) return ContentUris.withAppendedId(audioCollection(), c.getLong(0))
        }
        return null
    }

    // ---- Decoding --------------------------------------------------------------------

    /** Linear resampler to 16 kHz mono that keeps its position across buffers. */
    private class Resampler(inRate: Int) {
        private val step = inRate.toDouble() / OUT_RATE
        private var t = 0.0 // position of the next output sample, relative to the current buffer
        private var prev = 0f

        fun push(input: FloatArray, n: Int, emit: (Float) -> Unit) {
            if (n <= 0) return
            while (t < n - 1) {
                val i = Math.floor(t).toInt()
                val frac = (t - i).toFloat()
                val a = if (i < 0) prev else input[i]
                val b = input[i + 1]
                emit(a + (b - a) * frac)
                t += step
            }
            t -= n
            prev = input[n - 1]
        }
    }

    private fun decodeToWav(ctx: Context, fileName: String?, uriText: String?, outPath: String?): Map<String, Any?> {
        if (outPath.isNullOrEmpty() || (fileName.isNullOrEmpty() && uriText.isNullOrEmpty())) return fail("bad_args")
        val uri = if (!uriText.isNullOrEmpty()) Uri.parse(uriText) else findUri(ctx, fileName!!)
        if (uri == null) return fail("file_missing")

        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(ctx, uri, null)
        } catch (e: java.io.FileNotFoundException) {
            extractor.release()
            return fail("file_missing")
        } catch (e: Throwable) {
            extractor.release()
            return fail("decode_unreadable: ${e.message}")
        }

        var track = -1
        var format: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val f = extractor.getTrackFormat(i)
            if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                track = i
                format = f
                break
            }
        }
        if (track < 0 || format == null) {
            extractor.release()
            return fail("decode_no_audio_track")
        }
        extractor.selectTrack(track)
        val mime = format.getString(MediaFormat.KEY_MIME)!!

        val out = File(outPath)
        out.parentFile?.mkdirs()
        val tmp = File("$outPath.${System.nanoTime()}.part")
        var codec: MediaCodec? = null
        var written = 0L
        var ok = false
        try {
            codec = try {
                MediaCodec.createDecoderByType(mime).also {
                    it.configure(format, null, null, 0)
                    it.start()
                }
            } catch (e: Throwable) {
                return fail("decode_codec_unavailable: ${e.message}")
            }
            val dec: MediaCodec = codec!!
            val sink = BufferedOutputStream(FileOutputStream(tmp), 64 * 1024)
            try {
                sink.write(ByteArray(44)) // header, written at the end
                val info = MediaCodec.BufferInfo()
                var inputDone = false
                var outputDone = false
                var idle = 0
                var channels = format.getIntegerOr(MediaFormat.KEY_CHANNEL_COUNT, 1)
                var rate = format.getIntegerOr(MediaFormat.KEY_SAMPLE_RATE, OUT_RATE)
                var floatPcm = false
                var resampler = Resampler(rate)
                var mono = FloatArray(0)
                val outBytes = ByteArray(2)
                val emit: (Float) -> Unit = { v ->
                    val s = (v * 32767f).toInt().coerceIn(-32768, 32767)
                    outBytes[0] = (s and 0xFF).toByte()
                    outBytes[1] = ((s shr 8) and 0xFF).toByte()
                    sink.write(outBytes, 0, 2)
                    written++
                }

                while (!outputDone) {
                    var progressed = false
                    if (!inputDone) {
                        val index = dec.dequeueInputBuffer(TIMEOUT_US)
                        if (index >= 0) {
                            val buf = dec.getInputBuffer(index) ?: return fail("decode_no_input_buffer")
                            val n = extractor.readSampleData(buf, 0)
                            if (n < 0) {
                                dec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                dec.queueInputBuffer(index, 0, n, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                            progressed = true
                        }
                    }

                    val o = dec.dequeueOutputBuffer(info, TIMEOUT_US)
                    when {
                        o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val f = dec.outputFormat
                            channels = f.getIntegerOr(MediaFormat.KEY_CHANNEL_COUNT, channels).coerceAtLeast(1)
                            val newRate = f.getIntegerOr(MediaFormat.KEY_SAMPLE_RATE, rate)
                            if (newRate != rate) {
                                rate = newRate
                                resampler = Resampler(rate)
                            }
                            floatPcm = f.getIntegerOr(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT) ==
                                AudioFormat.ENCODING_PCM_FLOAT
                            progressed = true
                        }
                        o >= 0 -> {
                            val buf = dec.getOutputBuffer(o)
                            if (buf != null && info.size > 0) {
                                buf.position(info.offset)
                                buf.limit(info.offset + info.size)
                                val ordered = buf.order(ByteOrder.nativeOrder())
                                val frames: Int
                                if (floatPcm) {
                                    val fb = ordered.asFloatBuffer()
                                    frames = fb.remaining() / channels
                                    if (mono.size < frames) mono = FloatArray(frames)
                                    for (i in 0 until frames) {
                                        var acc = 0f
                                        for (c in 0 until channels) acc += fb.get()
                                        mono[i] = acc / channels
                                    }
                                } else {
                                    val sb = ordered.asShortBuffer()
                                    frames = sb.remaining() / channels
                                    if (mono.size < frames) mono = FloatArray(frames)
                                    for (i in 0 until frames) {
                                        var acc = 0
                                        for (c in 0 until channels) acc += sb.get().toInt()
                                        mono[i] = acc / channels / 32768f
                                    }
                                }
                                resampler.push(mono, frames, emit)
                            }
                            dec.releaseOutputBuffer(o, false)
                            if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) outputDone = true
                            progressed = true
                        }
                    }
                    if (progressed) idle = 0 else if (++idle > MAX_IDLE_LOOPS) return fail("decode_stalled")
                }
            } finally {
                sink.close()
            }
            if (written == 0L) return fail("decode_empty")
            writeWavHeader(tmp, written)
            out.delete()
            if (!tmp.renameTo(out)) return fail("io_rename_failed")
            ok = true
        } catch (e: java.io.IOException) {
            return fail("io: ${e.message}")
        } catch (e: Throwable) {
            return fail("decode_error: ${e.message ?: e.javaClass.simpleName}")
        } finally {
            try {
                codec?.stop()
            } catch (_: Throwable) {
            }
            try {
                codec?.release()
            } catch (_: Throwable) {
            }
            extractor.release()
            if (!ok) tmp.delete()
        }
        return mapOf("ok" to true, "samples" to written, "durationMs" to written * 1000L / OUT_RATE)
    }

    private fun MediaFormat.getIntegerOr(key: String, fallback: Int): Int =
        if (containsKey(key)) getInteger(key) else fallback

    private fun writeWavHeader(f: File, samples: Long) {
        val dataBytes = samples * 2
        val h = java.nio.ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        h.put("RIFF".toByteArray(Charsets.US_ASCII))
        h.putInt((36 + dataBytes).toInt())
        h.put("WAVE".toByteArray(Charsets.US_ASCII))
        h.put("fmt ".toByteArray(Charsets.US_ASCII))
        h.putInt(16)
        h.putShort(1) // PCM
        h.putShort(1) // mono
        h.putInt(OUT_RATE)
        h.putInt(OUT_RATE * 2)
        h.putShort(2)
        h.putShort(16)
        h.put("data".toByteArray(Charsets.US_ASCII))
        h.putInt(dataBytes.toInt())
        RandomAccessFile(f, "rw").use { raf ->
            raf.seek(0)
            raf.write(h.array())
        }
    }

    // ---- Battery ---------------------------------------------------------------------

    private fun powerStatus(ctx: Context): Map<String, Any?> {
        val intent: Intent = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?: return fail("no_battery_info")
        val plugged = intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        val temp = intent.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
        return mapOf(
            "ok" to true,
            "charging" to (plugged != 0),
            "level" to if (level >= 0 && scale > 0) level * 100 / scale else -1,
            "temperatureC" to if (temp == Int.MIN_VALUE) null else temp / 10.0,
        )
    }

    // ---- Progress notification -------------------------------------------------------

    private fun notifications(ctx: Context): NotificationManager =
        ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun showProgress(ctx: Context, title: String, text: String, done: Int, total: Int): Map<String, Any?> {
        val nm = notifications(ctx)
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(NOTIFY_CHANNEL) == null) {
            val ch = NotificationChannel(NOTIFY_CHANNEL, "Transkrypcja jakościowa", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Postęp jakościowej transkrypcji podczas ładowania"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            }
            nm.createNotificationChannel(ch)
        }
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(ctx, NOTIFY_CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(ctx).setPriority(Notification.PRIORITY_LOW).setSound(null).setVibrate(null)
        }
        var icon = ctx.resources.getIdentifier("white_icon", "drawable", ctx.packageName)
        if (icon == 0) icon = ctx.applicationInfo.icon
        builder.setSmallIcon(icon)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setProgress(total.coerceAtLeast(1), done.coerceIn(0, total.coerceAtLeast(1)), total <= 0)
        ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let { launch ->
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            builder.setContentIntent(PendingIntent.getActivity(ctx, NOTIFY_ID, launch, flags))
        }
        nm.notify(NOTIFY_ID, builder.build())
        return mapOf("ok" to true)
    }
}
