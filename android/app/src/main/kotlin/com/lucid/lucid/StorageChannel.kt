package com.lucid.lucid

import android.app.Activity
import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

/**
 * Channel `lucid/storage`: keeps recordings in the public folder Music/Lucid.
 *
 * Every call answers with a map: success has `ok = true` plus data, failure has
 * `ok = false` and `error` (a short code or message). Nothing throws into Dart.
 * File I/O runs on a worker thread, results are posted back on the UI thread.
 */
class StorageChannel(private val activity: Activity) {
    companion object {
        const val NAME = "lucid/storage"
        const val FOLDER = "Lucid"
        const val RELATIVE = "Music/Lucid/"
        const val PICK_REQUEST = 7406
    }

    private var pendingPick: MethodChannel.Result? = null

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            handle(call, result)
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickAndLink" -> startPick(result)
            "openExternal" -> guarded(result) { openExternal(call.argument<String>("fileName")) }
            "share" -> guarded(result) { share(call.argument<String>("fileName")) }
            "shareMany" -> guarded(result) { shareMany(call.argument<List<String>>("fileNames")) }
            else -> Thread {
                val out = try {
                    when (call.method) {
                        "publish" -> publish(call.argument("tempPath"), call.argument("displayName"))
                        "resolve" -> resolveCall(call.argument("fileName"))
                        "delete" -> delete(call.argument("fileName"))
                        "list" -> list()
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
    }

    private fun guarded(result: MethodChannel.Result, block: () -> Map<String, Any?>) {
        val out = try {
            block()
        } catch (e: Throwable) {
            fail(e.message ?: e.javaClass.simpleName)
        }
        result.success(out)
    }

    private fun fail(msg: String): Map<String, Any?> = mapOf("ok" to false, "error" to msg)

    // ---- MediaStore helpers -------------------------------------------------

    internal fun audioCollection(): Uri =
        if (Build.VERSION.SDK_INT >= 29) MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        else MediaStore.Audio.Media.EXTERNAL_CONTENT_URI

    internal fun legacyDir(): File {
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC), FOLDER)
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    /** Finds the content URI of a file in Music/Lucid by display name, or null. */
    internal fun findUri(fileName: String): Uri? {
        val projection = arrayOf(MediaStore.Audio.Media._ID)
        val selection: String
        val args: Array<String>
        if (Build.VERSION.SDK_INT >= 29) {
            selection = "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.RELATIVE_PATH} = ?"
            args = arrayOf(fileName, RELATIVE)
        } else {
            selection = "${MediaStore.MediaColumns.DATA} = ?"
            args = arrayOf(File(legacyDir(), fileName).absolutePath)
        }
        activity.contentResolver.query(audioCollection(), projection, selection, args, null)?.use { c ->
            if (c.moveToFirst()) {
                return ContentUris.withAppendedId(audioCollection(), c.getLong(0))
            }
        }
        return null
    }

    private fun sizeOf(uri: Uri): Long {
        activity.contentResolver.openFileDescriptor(uri, "r")?.use { return it.statSize }
        return -1
    }

    // ---- calls ----------------------------------------------------------------

    private fun publish(tempPath: String?, displayName: String?): Map<String, Any?> {
        if (tempPath.isNullOrEmpty() || displayName.isNullOrEmpty()) return fail("bad_args")
        val src = File(tempPath)
        if (!src.exists() || src.length() == 0L) return fail("source_missing")

        if (Build.VERSION.SDK_INT >= 29) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                put(MediaStore.MediaColumns.MIME_TYPE, "audio/mp4")
                put(MediaStore.MediaColumns.RELATIVE_PATH, RELATIVE)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = activity.contentResolver.insert(audioCollection(), values) ?: return fail("insert_failed")
            try {
                activity.contentResolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(src).use { it.copyTo(out, 64 * 1024) }
                } ?: throw IllegalStateException("no_output_stream")
                val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                activity.contentResolver.update(uri, done, null, null)
            } catch (e: Throwable) {
                activity.contentResolver.delete(uri, null, null)
                return fail(e.message ?: "write_failed")
            }
            // The system may rename on conflict; read the real name back.
            var finalName = displayName
            activity.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) finalName = it.getString(0) }
            return mapOf("ok" to true, "uri" to uri.toString(), "fileName" to finalName, "size" to sizeOf(uri))
        }

        // API < 29: write straight into Music/Lucid and tell MediaStore.
        val dest = File(legacyDir(), displayName)
        src.copyTo(dest, overwrite = false)
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DATA, dest.absolutePath)
            put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
            put(MediaStore.MediaColumns.MIME_TYPE, "audio/mp4")
        }
        val uri = activity.contentResolver.insert(audioCollection(), values)
        return mapOf("ok" to true, "uri" to (uri?.toString() ?: Uri.fromFile(dest).toString()),
            "fileName" to displayName, "size" to dest.length())
    }

    private fun resolveCall(fileName: String?): Map<String, Any?> {
        if (fileName.isNullOrEmpty()) return fail("bad_args")
        val uri = findUri(fileName) ?: return mapOf("ok" to true, "uri" to null)
        return mapOf("ok" to true, "uri" to uri.toString(), "size" to sizeOf(uri))
    }

    private fun delete(fileName: String?): Map<String, Any?> {
        if (fileName.isNullOrEmpty()) return fail("bad_args")
        val uri = findUri(fileName) ?: return mapOf("ok" to true, "deleted" to false)
        val n = activity.contentResolver.delete(uri, null, null)
        return mapOf("ok" to true, "deleted" to (n > 0))
    }

    private fun list(): Map<String, Any?> {
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
        )
        val selection: String
        val args: Array<String>
        if (Build.VERSION.SDK_INT >= 29) {
            selection = "${MediaStore.MediaColumns.RELATIVE_PATH} = ?"
            args = arrayOf(RELATIVE)
        } else {
            selection = "${MediaStore.MediaColumns.DATA} LIKE ?"
            args = arrayOf(legacyDir().absolutePath + "/%")
        }
        val files = ArrayList<Map<String, Any?>>()
        activity.contentResolver.query(audioCollection(), projection, selection, args, null)?.use { c ->
            while (c.moveToNext()) {
                files.add(mapOf(
                    "fileName" to c.getString(1),
                    "size" to c.getLong(2),
                    "uri" to ContentUris.withAppendedId(audioCollection(), c.getLong(0)).toString(),
                ))
            }
        }
        return mapOf("ok" to true, "files" to files)
    }

    private fun openExternal(fileName: String?): Map<String, Any?> {
        if (fileName.isNullOrEmpty()) return fail("bad_args")
        val uri = findUri(fileName) ?: return fail("file_missing")
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "audio/*")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        activity.startActivity(Intent.createChooser(intent, null))
        return mapOf("ok" to true)
    }

    private fun share(fileName: String?): Map<String, Any?> {
        if (fileName.isNullOrEmpty()) return fail("bad_args")
        val uri = findUri(fileName) ?: return fail("file_missing")
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "audio/mp4"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        activity.startActivity(Intent.createChooser(intent, null))
        return mapOf("ok" to true)
    }

    /** NOTE Sonnet 12 (T-57): one chooser for many files; content:// URIs only, nothing is copied or read. */
    private fun shareMany(fileNames: List<String>?): Map<String, Any?> {
        if (fileNames.isNullOrEmpty()) return fail("bad_args")
        val uris = ArrayList<Uri>()
        for (n in fileNames) findUri(n)?.let { uris.add(it) }
        if (uris.isEmpty()) return fail("file_missing")
        val intent = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
            type = "audio/*"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        activity.startActivity(Intent.createChooser(intent, null))
        return mapOf("ok" to true, "count" to uris.size)
    }

    // ---- pick a file and copy it into Music/Lucid -------------------------------

    private fun startPick(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.success(fail("busy"))
            return
        }
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "audio/*"
            }
            pendingPick = result
            activity.startActivityForResult(intent, PICK_REQUEST)
        } catch (e: Throwable) {
            pendingPick = null
            result.success(fail(e.message ?: "pick_failed"))
        }
    }

    /** Called from MainActivity.onActivityResult; returns true when handled. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST) return false
        val result = pendingPick ?: return true
        pendingPick = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(mapOf("ok" to true, "cancelled" to true))
            return true
        }
        Thread {
            val out = try {
                copyPicked(uri)
            } catch (e: Throwable) {
                fail(e.message ?: "copy_failed")
            }
            activity.runOnUiThread { result.success(out) }
        }.start()
        return true
    }

    private fun copyPicked(src: Uri): Map<String, Any?> {
        var name = "import_${System.currentTimeMillis()}.m4a"
        activity.contentResolver.query(src, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst() && !it.isNull(0)) name = it.getString(0) }
        // Stage in cache, then reuse publish() so naming and verification are shared.
        val tmp = File(activity.cacheDir, "pick_${System.currentTimeMillis()}")
        try {
            activity.contentResolver.openInputStream(src)?.use { input ->
                tmp.outputStream().use { input.copyTo(it, 64 * 1024) }
            } ?: return fail("cannot_open")
            return publish(tmp.absolutePath, uniqueName(name))
        } finally {
            tmp.delete()
        }
    }

    private fun uniqueName(name: String): String {
        if (findUri(name) == null) return name
        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var i = 2
        while (findUri("${base}_$i$ext") != null) i++
        return "${base}_$i$ext"
    }
}
