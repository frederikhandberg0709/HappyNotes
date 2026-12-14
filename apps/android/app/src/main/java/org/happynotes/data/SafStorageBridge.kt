package org.happynotes.data

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.io.FileOutputStream

/**
 * Bridges Android's Storage Access Framework (SAF) and app-scoped storage to
 * `notes-core`'s plain-path filesystem layer.
 *
 * - Persists granted SAF tree permissions in `SharedPreferences` keyed by local
 *   Space mirror path.
 * - Imports SAF trees into `filesDir/spaces/<name>` so `notes-core` performs
 *   atomic writes, search, and symlink-jailed relative path resolution natively.
 * - Stages single picked SAF media/document URIs into temporary files for
 *   `NotesController.importLocalMedia` or `CanvasSession.relinkCard`.
 */
class SafStorageBridge(private val context: Context) {
    private val prefs = context.getSharedPreferences("happynotes_saf_spaces", Context.MODE_PRIVATE)

    val spacesRootDir: File
        get() = File(context.filesDir, "spaces").apply { mkdirs() }

    val dataDir: File
        get() = File(context.filesDir, "happynotes-data").apply { mkdirs() }

    val trashDir: File
        get() = File(context.filesDir, ".trash").apply { mkdirs() }

    /** Persists read/write SAF permission for [treeUri] and imports its contents into a local Space. */
    fun importSafTreeAsSpace(treeUri: Uri): Pair<String, File> {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        runCatching {
            context.contentResolver.takePersistableUriPermission(treeUri, flags)
        }

        val docTree = DocumentFile.fromTreeUri(context, treeUri)
            ?: error("Selected folder could not be accessed.")
        val rawName = docTree.name?.trim().orEmpty().ifEmpty { "Imported Space" }
        val safeName = rawName.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifEmpty { "Imported Space" }

        var targetDir = File(spacesRootDir, safeName)
        var suffix = 2
        while (targetDir.exists()) {
            targetDir = File(spacesRootDir, "$safeName $suffix")
            suffix++
        }
        targetDir.mkdirs()

        copyDocumentTreeToDirectory(docTree, targetDir)
        prefs.edit().putString(targetDir.absolutePath, treeUri.toString()).apply()
        return safeName to targetDir
    }

    /** Returns the linked SAF tree URI for a Space path, if it was imported via SAF. */
    fun linkedTreeUri(spacePath: String): Uri? =
        prefs.getString(spacePath, null)?.let(Uri::parse)

    /** Copies a picked `content://` URI into a local cache file with its original filename. */
    fun stageContentUriToTempFile(uri: Uri): File {
        val displayName = queryDisplayName(uri) ?: "imported_${System.currentTimeMillis()}"
        val sanitized = displayName.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val stageDir = File(context.cacheDir, "saf_imports").apply { mkdirs() }
        val dest = File(stageDir, "${System.currentTimeMillis()}_$sanitized")
        context.contentResolver.openInputStream(uri)?.use { input ->
            FileOutputStream(dest).use { output ->
                input.copyTo(output)
            }
        } ?: error("Could not open selected file.")
        return dest
    }

    private fun copyDocumentTreeToDirectory(source: DocumentFile, destination: File) {
        for (child in source.listFiles()) {
            val name = child.name ?: continue
            if (name.startsWith(".") && name != ".happynotes") continue
            val outFile = File(destination, name)
            if (child.isDirectory) {
                outFile.mkdirs()
                copyDocumentTreeToDirectory(child, outFile)
            } else if (child.isFile) {
                runCatching {
                    context.contentResolver.openInputStream(child.uri)?.use { input ->
                        FileOutputStream(outFile).use { output ->
                            input.copyTo(output)
                        }
                    }
                }
            }
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) return cursor.getString(idx)
                }
            }
        return uri.lastPathSegment
    }
}
