package org.happynotes.data

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.happynotes.ffi.NotesException
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * Streams a pasted image or video link to a temporary file, with desktop's
 * limits: a size cap, a 30 s read timeout, no cookies, and one retry with a
 * `Referer` when the server refuses a plain request (HTTP 401/403).
 *
 * Call from [kotlinx.coroutines.Dispatchers.IO]; cancelling the coroutine stops
 * the download.
 */
object WebMediaDownloader {
    data class Download(
        val file: File,
        val finalUrl: String,
        val contentType: String,
        val contentDisposition: String
    )

    private const val USER_AGENT =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private class HttpStatusException(val status: Int) : Exception(statusMessage(status))

    /** [onProgress] gets the fraction done, or `null` while the size is unknown. */
    suspend fun download(
        url: String,
        referer: String,
        isVideo: Boolean,
        maxBytes: Long,
        tempDir: File,
        onProgress: (Float?) -> Unit
    ): Download = try {
        attempt(url, null, isVideo, maxBytes, tempDir, onProgress)
    } catch (e: HttpStatusException) {
        val canRetry = (e.status == 401 || e.status == 403) &&
            (referer.startsWith("https://") || referer.startsWith("http://"))
        if (!canRetry) throw NotesException.Message(e.message ?: statusMessage(e.status))
        try {
            attempt(url, referer, isVideo, maxBytes, tempDir, onProgress)
        } catch (retry: HttpStatusException) {
            throw NotesException.Message(retry.message ?: statusMessage(retry.status))
        }
    }

    private suspend fun attempt(
        url: String,
        referer: String?,
        isVideo: Boolean,
        maxBytes: Long,
        tempDir: File,
        onProgress: (Float?) -> Unit
    ): Download {
        if (!url.startsWith("https://") && !url.startsWith("http://")) {
            throw NotesException.Message("Only HTTP and HTTPS media URLs can be downloaded.")
        }
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.instanceFollowRedirects = true
        connection.useCaches = false
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.setRequestProperty("User-Agent", USER_AGENT)
        connection.setRequestProperty(
            "Accept",
            if (isVideo) {
                "video/mp4,video/webm,video/quicktime,video/*;q=0.9,*/*;q=0.5"
            } else {
                "image/avif,image/webp,image/png,image/jpeg,image/gif,image/svg+xml,image/*;q=0.9,video/*;q=0.5,*/*;q=0.3"
            }
        )
        if (referer != null) connection.setRequestProperty("Referer", referer)

        tempDir.mkdirs()
        val file = File.createTempFile("happynotes-webmedia-", ".tmp", tempDir)
        var keep = false
        try {
            val status = connection.responseCode
            if (status !in 200..299) throw HttpStatusException(status)
            val total = connection.contentLengthLong
            if (total > maxBytes) throw NotesException.Message("Media file is too large to download.")

            var written = 0L
            var lastPercent = -1
            onProgress(if (total > 0) 0f else null)
            connection.inputStream.use { input ->
                FileOutputStream(file).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val read = input.read(buffer)
                        if (read < 0) break
                        written += read
                        if (written > maxBytes) {
                            throw NotesException.Message("Media file is too large to download.")
                        }
                        output.write(buffer, 0, read)
                        if (total > 0) {
                            val percent = (written * 100 / total).toInt()
                            if (percent != lastPercent) {
                                lastPercent = percent
                                onProgress(written.toFloat() / total)
                            }
                        }
                    }
                }
            }
            keep = true
            return Download(
                file = file,
                finalUrl = connection.url?.toString() ?: url,
                contentType = connection.contentType.orEmpty(),
                contentDisposition = connection.getHeaderField("Content-Disposition").orEmpty()
            )
        } catch (e: HttpStatusException) {
            throw e
        } catch (e: NotesException) {
            throw e
        } catch (e: java.net.SocketTimeoutException) {
            throw NotesException.Message("Download timed out while waiting for the remote server.")
        } catch (e: java.io.IOException) {
            throw NotesException.Message(e.message ?: "Could not download media from the remote server.")
        } finally {
            connection.disconnect()
            if (!keep) file.delete()
        }
    }

    private fun statusMessage(status: Int): String = when (status) {
        401, 403 -> "The remote server blocked downloading this media (HTTP $status)."
        404, 410 -> "The media file could not be found on the remote server (HTTP $status)."
        else -> "Remote server returned an error (HTTP $status)."
    }
}
