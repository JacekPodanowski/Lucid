package com.lucid.lucid

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

/**
 * Channel `lucid/backup`: Storage Access Framework helpers for backups.
 *
 *  - `pickFolder`: ACTION_OPEN_DOCUMENT_TREE, takes a persistable permission, returns `treeUri`.
 *  - `copyToFolder(treeUri, sourcePath, displayName, mimeType)`: streams a local file into the folder.
 *  - `pickFile`: ACTION_OPEN_DOCUMENT, copies the chosen file into the cache dir and returns `path`, `name`.
 *
 * Same answer shape as StorageChannel: `ok = true` + data, or `ok = false` + `error`.
 * Never throws into Dart; files are streamed (64 KB buffer), never held in memory.
 */
class BackupChannel(private val activity: Activity) {
    companion object {
        const val NAME = "lucid/backup"
        const val FOLDER_REQUEST = 7407
        const val FILE_REQUEST = 7408
    }

    private var pending: MethodChannel.Result? = null

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            handle(call, result)
        }
    }

    private fun fail(msg: String): Map<String, Any?> = mapOf("ok" to false, "error" to msg)

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickFolder" -> startPick(result, FOLDER_REQUEST)
            "pickFile" -> startPick(result, FILE_REQUEST)
            "copyToFolder" -> Thread {
                val out = try {
                    copyToFolder(
                        call.argument("treeUri"), call.argument("sourcePath"),
                        call.argument("displayName"), call.argument("mimeType"),
                    )
                } catch (e: Throwable) {
                    fail(e.message ?: e.javaClass.simpleName)
                }
                activity.runOnUiThread { result.success(out) }
            }.start()
            else -> result.notImplemented()
        }
    }

    private fun startPick(result: MethodChannel.Result, request: Int) {
        if (pending != null) {
            result.success(fail("busy"))
            return
        }
        try {
            val intent = if (request == FOLDER_REQUEST) {
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                    )
                }
            } else {
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                }
            }
            pending = result
            activity.startActivityForResult(intent, request)
        } catch (e: Throwable) {
            pending = null
            result.success(fail(e.message ?: "pick_failed"))
        }
    }

    /** Called from MainActivity.onActivityResult; returns true when handled. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != FOLDER_REQUEST && requestCode != FILE_REQUEST) return false
        val result = pending ?: return true
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(mapOf("ok" to true, "cancelled" to true))
            return true
        }
        if (requestCode == FOLDER_REQUEST) {
            val out = try {
                activity.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
                mapOf("ok" to true, "treeUri" to uri.toString())
            } catch (e: Throwable) {
                fail(e.message ?: "permission_failed")
            }
            result.success(out)
            return true
        }
        Thread {
            val out = try {
                copyPickedToCache(uri)
            } catch (e: Throwable) {
                fail(e.message ?: "copy_failed")
            }
            activity.runOnUiThread { result.success(out) }
        }.start()
        return true
    }

    private fun copyPickedToCache(src: Uri): Map<String, Any?> {
        var name = "backup_import"
        activity.contentResolver.query(src, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst() && !it.isNull(0)) name = it.getString(0) }
        val tmp = File(activity.cacheDir, "import_${System.currentTimeMillis()}_${name.replace('/', '_')}")
        activity.contentResolver.openInputStream(src)?.use { input ->
            tmp.outputStream().use { input.copyTo(it, 64 * 1024) }
        } ?: return fail("cannot_open")
        return mapOf("ok" to true, "path" to tmp.absolutePath, "name" to name)
    }

    private fun copyToFolder(
        treeUri: String?, sourcePath: String?, displayName: String?, mimeType: String?,
    ): Map<String, Any?> {
        if (treeUri.isNullOrEmpty() || sourcePath.isNullOrEmpty() || displayName.isNullOrEmpty()) {
            return fail("bad_args")
        }
        val src = File(sourcePath)
        if (!src.exists()) return fail("source_missing")
        val tree = Uri.parse(treeUri)
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val doc = DocumentsContract.createDocument(
            activity.contentResolver, parent, mimeType ?: "application/octet-stream", displayName,
        ) ?: return fail("create_failed")
        try {
            activity.contentResolver.openOutputStream(doc)?.use { out ->
                FileInputStream(src).use { it.copyTo(out, 64 * 1024) }
            } ?: throw IllegalStateException("no_output_stream")
        } catch (e: Throwable) {
            try { DocumentsContract.deleteDocument(activity.contentResolver, doc) } catch (_: Throwable) {}
            return fail(e.message ?: "write_failed")
        }
        return mapOf("ok" to true, "uri" to doc.toString())
    }
}
