package com.barnabas.absorb

import android.app.Activity
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer

/**
 * Storage Access Framework side of the "On this device" library: pick a folder
 * or files, list the audio in them, and read the bytes needed for chapters and
 * cover art. Files stay where they are; no storage permission is involved.
 */
class LocalMedia(private val activity: Activity) {
    companion object {
        private const val TAG = "LocalMedia"
        private const val PICK_FOLDER = 0x4C01
        private const val PICK_FILES = 0x4C02
        private val AUDIO = setOf("mp3", "m4a", "m4b", "mp4", "aac", "ogg", "oga", "opus", "flac", "wav",
            "mka", "webm", "3gp", "awb", "amr")
        private val COVERS = setOf("cover.jpg", "cover.png", "folder.jpg", "folder.png")
    }

    private var pending: MethodChannel.Result? = null
    private val main = Handler(Looper.getMainLooper())

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.absorb.local_media").setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickFolder" -> pick(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), PICK_FOLDER, result)
            "pickFiles" -> pick(
                Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    // Not audio/*: some phones label .m4b and .opus files as something
                    // else, which greys them out in the picker.
                    .setType("*/*")
                    .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true),
                PICK_FILES, result,
            )
            "scan" -> background(result) { scan(Uri.parse(call.argument<String>("treeUri")!!)) }
            "fileSize" -> background(result) {
                val uri = Uri.parse(call.argument<String>("uri")!!)
                activity.contentResolver.openFileDescriptor(uri, "r")!!.use { it.statSize }
            }
            "readRange" -> background(result) {
                readRange(
                    Uri.parse(call.argument<String>("uri")!!),
                    call.argument<Number>("offset")!!.toLong(),
                    call.argument<Number>("length")!!.toInt(),
                )
            }
            "copyToCache" -> background(result) {
                val uri = Uri.parse(call.argument<String>("uri")!!)
                val out = File(call.argument<String>("outPath")!!)
                activity.contentResolver.openInputStream(uri)!!.use { input ->
                    out.outputStream().use { input.copyTo(it) }
                }
                displayName(uri)
            }
            "writeText" -> background(result) {
                writeText(
                    Uri.parse(call.argument<String>("dirUri")!!),
                    call.argument<String>("folder")!!,
                    call.argument<String>("name")!!,
                    call.argument<String>("text")!!,
                )
            }
            "readTexts" -> background(result) {
                readTexts(
                    Uri.parse(call.argument<String>("dirUri")!!),
                    call.argument<String>("folder")!!,
                )
            }
            "saveCover" -> background(result) {
                saveCover(
                    Uri.parse(call.argument<String>("uri")!!),
                    call.argument<String>("image"),
                    File(call.argument<String>("outPath")!!),
                )
            }
            else -> result.notImplemented()
        }
    }

    private fun pick(intent: Intent, code: Int, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("BUSY", "A picker is already open", null)
            return
        }
        intent.addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
        )
        pending = result
        try {
            activity.startActivityForResult(intent, code)
        } catch (e: Exception) {
            pending = null
            result.error("PICKER", e.message, null)
        }
    }

    /** Returns true when the result belonged to one of the pickers above. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_FOLDER && requestCode != PICK_FILES) return false
        val result = pending ?: return true
        pending = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(null)
            return true
        }
        if (requestCode == PICK_FOLDER) {
            val tree = data.data
            if (tree != null) persist(tree)
            result.success(tree?.toString())
        } else {
            val clip = data.clipData
            val uris = if (clip != null) {
                (0 until clip.itemCount).map { clip.getItemAt(it).uri }
            } else {
                listOfNotNull(data.data)
            }
            uris.forEach(::persist)
            background(result) { uris.map { describe(it, displayName(it), "") } }
        }
        return true
    }

    private fun persist(uri: Uri) {
        // Write access lets transcripts be saved beside the audio.
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
            return
        } catch (e: SecurityException) {
            Log.w(TAG, "No write access to $uri: ${e.message}")
        }
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
        } catch (e: SecurityException) {
            Log.w(TAG, "Could not keep access to $uri: ${e.message}")
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        Thread {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                Log.e(TAG, "failed: ${e.message}", e)
                main.post { result.error("LOCAL_MEDIA", e.message, null) }
            }
        }.start()
    }

    private fun scan(tree: Uri): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        val root = DocumentsContract.getTreeDocumentId(tree)
        val rootName = displayName(DocumentsContract.buildDocumentUriUsingTree(tree, root))
        walk(tree, root, rootName, 0, out)
        return out
    }

    private fun walk(
        tree: Uri,
        documentId: String,
        path: String,
        depth: Int,
        out: MutableList<Map<String, Any?>>,
    ) {
        if (depth > 8) return
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, documentId)
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
        )
        val folders = mutableListOf<Pair<String, String>>()
        val audio = mutableListOf<Pair<Uri, String>>()
        var cover: String? = null
        activity.contentResolver.query(children, columns, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val id = c.getString(0)
                val name = c.getString(1) ?: continue
                if (name.startsWith(".")) continue
                val uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                if (c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) {
                    folders.add(id to name)
                } else if (name.substringAfterLast('.', "").lowercase() in AUDIO) {
                    audio.add(uri to name)
                } else if (name.lowercase() in COVERS) {
                    cover = uri.toString()
                }
            }
        }
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, documentId).toString()
        for ((uri, name) in audio) {
            out.add(describe(uri, name, path) + ("cover" to cover) + ("parent" to parent))
        }
        for ((id, name) in folders) walk(tree, id, "$path/$name", depth + 1, out)
    }

    private fun describe(uri: Uri, name: String, folder: String): Map<String, Any?> {
        val retriever = MediaMetadataRetriever()
        fun read(key: Int) = retriever.extractMetadata(key)?.trim()?.takeIf { it.isNotEmpty() }
        // "3" or "3/12"
        fun number(key: Int) = read(key)?.substringBefore('/')?.trim()?.toIntOrNull()
        val info = mutableMapOf<String, Any?>("uri" to uri.toString(), "name" to name, "folder" to folder)
        try {
            retriever.setDataSource(activity, uri)
            info["durationMs"] = read(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
            info["title"] = read(MediaMetadataRetriever.METADATA_KEY_TITLE)
            info["album"] = read(MediaMetadataRetriever.METADATA_KEY_ALBUM)
            info["artist"] = read(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST)
                ?: read(MediaMetadataRetriever.METADATA_KEY_ARTIST)
            info["composer"] = read(MediaMetadataRetriever.METADATA_KEY_COMPOSER)
                ?: read(MediaMetadataRetriever.METADATA_KEY_WRITER)
            info["track"] = number(MediaMetadataRetriever.METADATA_KEY_CD_TRACK_NUMBER)
            info["disc"] = number(MediaMetadataRetriever.METADATA_KEY_DISC_NUMBER)
        } catch (e: Exception) {
            Log.w(TAG, "Unreadable audio $name: ${e.message}")
        } finally {
            retriever.release()
        }
        return info
    }

    /** Name to (uri, isDirectory) for everything directly inside [dir]. */
    private fun childrenOf(dir: Uri): Map<String, Pair<Uri, Boolean>> {
        val out = mutableMapOf<String, Pair<Uri, Boolean>>()
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(
            dir, DocumentsContract.getDocumentId(dir)
        )
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
        )
        activity.contentResolver.query(children, columns, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val name = c.getString(1) ?: continue
                out[name] = DocumentsContract.buildDocumentUriUsingTree(dir, c.getString(0)) to
                    (c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR)
            }
        }
        return out
    }

    private fun writeText(dir: Uri, folder: String, name: String, text: String): Boolean {
        val resolver = activity.contentResolver
        val target = childrenOf(dir)[folder]?.takeIf { it.second }?.first
            ?: DocumentsContract.createDocument(
                resolver, dir, DocumentsContract.Document.MIME_TYPE_DIR, folder
            )
            ?: return false
        // A generic type, so the provider keeps the name exactly as given.
        val file = childrenOf(target)[name]?.first
            ?: DocumentsContract.createDocument(resolver, target, "application/octet-stream", name)
            ?: return false
        resolver.openOutputStream(file, "wt")?.use { it.write(text.toByteArray()) } ?: return false
        return true
    }

    private fun readTexts(dir: Uri, folder: String): Map<String, String> {
        val target = childrenOf(dir)[folder]?.takeIf { it.second }?.first ?: return emptyMap()
        val out = mutableMapOf<String, String>()
        for ((name, entry) in childrenOf(target)) {
            if (entry.second || !name.endsWith(".vtt")) continue
            activity.contentResolver.openInputStream(entry.first)?.use {
                out[name] = it.readBytes().toString(Charsets.UTF_8)
            }
        }
        return out
    }

    private fun displayName(uri: Uri): String {
        activity.contentResolver
            .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0)?.let { name -> return name } }
        return uri.lastPathSegment ?: "audio"
    }

    private fun readRange(uri: Uri, offset: Long, length: Int): ByteArray {
        require(length in 0..(8 * 1024 * 1024)) { "bad length $length" }
        activity.contentResolver.openFileDescriptor(uri, "r")!!.use { fd ->
            FileInputStream(fd.fileDescriptor).channel.use { channel ->
                channel.position(offset)
                val buffer = ByteBuffer.allocate(length)
                while (buffer.hasRemaining() && channel.read(buffer) >= 0) { }
                return buffer.array().copyOf(buffer.position())
            }
        }
    }

    private fun saveCover(audio: Uri, image: String?, out: File): Boolean {
        val retriever = MediaMetadataRetriever()
        val embedded = try {
            retriever.setDataSource(activity, audio)
            retriever.embeddedPicture
        } catch (e: Exception) {
            null
        } finally {
            retriever.release()
        }
        if (embedded == null && image == null) return false
        out.parentFile?.mkdirs()
        if (embedded != null) {
            out.writeBytes(embedded)
        } else {
            activity.contentResolver.openInputStream(Uri.parse(image))?.use { input ->
                out.outputStream().use { input.copyTo(it) }
            } ?: return false
        }
        return true
    }
}
