package org.happynotes.data

import org.happynotes.ffi.HttpResponseDto
import org.happynotes.ffi.NotesException
import org.happynotes.ffi.PlatformHttpFetcher
import org.happynotes.ffi.PlatformTrashProvider
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * Synchronous [PlatformHttpFetcher] backed by Android's [HttpURLConnection],
 * avoiding a duplicate TLS stack inside the native Rust `.so`.
 *
 * Always invoked off the main thread by [NotesViewModel].
 */
class AndroidHttpFetcher : PlatformHttpFetcher {
    override fun get(url: String, maxBytes: ULong): HttpResponseDto {
        val connection = (URL(url).openConnection() as? HttpURLConnection)
            ?: throw NotesException.Message("Unsupported URL scheme: $url")

        connection.instanceFollowRedirects = true
        connection.connectTimeout = 10_000
        connection.readTimeout = 15_000
        connection.requestMethod = "GET"
        connection.setRequestProperty("User-Agent", "HappyNotes-Android/0.1")

        try {
            val status = connection.responseCode
            val contentType = connection.contentType
            val finalUrl = connection.url?.toString()
            val stream = if (status in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream
            }

            val limit = maxBytes.coerceAtMost(Int.MAX_VALUE.toULong()).toInt()
            val out = ByteArrayOutputStream()
            if (stream != null) {
                stream.use { input ->
                    val buffer = ByteArray(8192)
                    var remaining = limit
                    while (remaining > 0) {
                        val read = input.read(buffer, 0, minOf(buffer.size, remaining))
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                        remaining -= read
                    }
                }
            }

            return HttpResponseDto(
                status = status.toUShort(),
                contentType = contentType,
                finalUrl = finalUrl,
                body = out.toByteArray()
            )
        } catch (t: Throwable) {
            if (t is NotesException) throw t
            throw NotesException.Message(t.message ?: "HTTP request failed")
        } finally {
            connection.disconnect()
        }
    }
}

/**
 * [PlatformTrashProvider] for Android. Moves trashed files into an app-scoped
 * `.trash` folder so deletes remain reversible inside app storage, falling back
 * to recursive deletion when moving across storage boundaries fails.
 */
class AndroidTrashProvider(private val trashRoot: File) : PlatformTrashProvider {
    override fun trashPath(path: String) {
        val target = File(path)
        if (!target.exists()) return
        trashRoot.mkdirs()
        val stampedName = "${System.currentTimeMillis()}_${target.name}"
        val destination = File(trashRoot, stampedName)
        if (!target.renameTo(destination)) {
            if (!target.deleteRecursively()) {
                throw NotesException.Message("Could not remove ${target.name}")
            }
        }
    }
}
