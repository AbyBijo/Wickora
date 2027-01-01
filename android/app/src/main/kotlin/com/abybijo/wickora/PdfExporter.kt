package com.abybijo.wickora

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.os.Build
import android.os.Environment
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * Renders a full article to a clean A4 PDF: title, lead image at
 * reading quality, every section expanded, source line at the end.
 * No watermark, no branding beyond the source attribution that the
 * CC BY-SA licence requires.
 */
object PdfExporter {

    private const val PAGE_W = 595 // A4 at 72dpi
    private const val PAGE_H = 842
    private const val MARGIN = 48f
    private val CONTENT_W = PAGE_W - MARGIN * 2

    fun export(
        context: Context,
        title: String,
        description: String,
        sourceUrl: String,
        imageUrl: String,
        sections: List<Map<String, Any?>>,
        imageWidth: Int = 800,
        fileName: String = "",
        downloadDirUri: String = "",
    ): String {
        val doc = PdfDocument()
        val writer = Writer(doc)

        val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create(Typeface.SERIF, Typeface.BOLD)
            textSize = 28f
            color = Color.rgb(18, 18, 18)
        }
        val descPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.ITALIC)
            textSize = 13f
            color = Color.rgb(95, 95, 95)
        }
        val headingPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create(Typeface.SERIF, Typeface.BOLD)
            textSize = 17f
            color = Color.rgb(18, 18, 18)
        }
        val subPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create(Typeface.SERIF, Typeface.BOLD)
            textSize = 14.5f
            color = Color.rgb(18, 18, 18)
        }
        val bodyPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.SANS_SERIF
            textSize = 11.5f
            color = Color.rgb(30, 30, 30)
        }
        val captionPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.ITALIC)
            textSize = 10f
            color = Color.rgb(105, 105, 105)
        }
        val sourcePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.SANS_SERIF
            textSize = 9.5f
            color = Color.rgb(120, 120, 120)
        }

        writer.text(title, titlePaint, 33f, spaceAfter = 6f)
        if (description.isNotBlank()) {
            writer.text(description, descPaint, 18f, spaceAfter = 14f)
        }

        if (imageUrl.isNotBlank()) {
            downloadBitmap(sized(imageUrl, imageWidth))?.let { bmp ->
                val h = (CONTENT_W * bmp.height / bmp.width).coerceAtMost(340f)
                writer.image(bmp, h, spaceAfter = 16f)
            }
        }

        for (section in sections) {
            val heading = (section["heading"] as? String).orEmpty()
            val level = (section["level"] as? Number)?.toInt() ?: 2
            if (heading.isNotBlank()) {
                writer.space(if (level <= 2) 16f else 10f)
                writer.text(
                    heading,
                    if (level <= 2) headingPaint else subPaint,
                    if (level <= 2) 22f else 19f,
                    spaceAfter = 8f,
                )
            }
            val paragraphs = (section["paragraphs"] as? List<*>) ?: emptyList<Any>()
            for (para in paragraphs) {
                val text = (para as? String)?.trim().orEmpty()
                if (text.isNotEmpty()) {
                    writer.text(text, bodyPaint, 16.5f, spaceAfter = 9f)
                }
            }
            // Every section image, decent quality, caption underneath.
            val images = (section["images"] as? List<*>) ?: emptyList<Any>()
            for (entry in images) {
                @Suppress("UNCHECKED_CAST")
                val image = entry as? Map<String, Any?> ?: continue
                val url = (image["url"] as? String).orEmpty()
                if (url.isBlank()) continue
                val caption = (image["caption"] as? String).orEmpty()
                val bmp = downloadBitmap(sized(url, imageWidth)) ?: continue
                val h = (CONTENT_W * bmp.height / bmp.width).coerceAtMost(380f)
                writer.space(6f)
                writer.image(bmp, h, spaceAfter = if (caption.isBlank()) 14f else 6f)
                if (caption.isNotBlank()) {
                    writer.text(caption, captionPaint, 13.5f, spaceAfter = 14f)
                }
            }
        }

        writer.space(18f)
        writer.text(
            "Source: $sourceUrl — Wikipedia, CC BY-SA. Saved with Wickora.",
            sourcePaint,
            13f,
            spaceAfter = 0f,
        )
        writer.finish()

        val name = fileName.ifBlank {
            title.replace(Regex("[\\\\/:*?\"<>|]"), " ").trim()
                .ifBlank { "Wickora article" } + ".pdf"
        }
        save(context, doc, name, downloadDirUri)
        return name
        doc.close()
    }

    /** Ask Wikimedia for the width the reader chose in Settings. */
    private fun sized(url: String, width: Int): String =
        url.replaceFirst(Regex("/\\d+px-"), "/${width}px-")

    private fun downloadBitmap(url: String): Bitmap? = try {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.setRequestProperty(
            "User-Agent",
            "Wickora/1.6.15 (Android; contact: abybijo1978@gmail.com)",
        )
        conn.connectTimeout = 15000
        conn.readTimeout = 30000
        conn.inputStream.use { BitmapFactory.decodeStream(it) }
    } catch (e: Exception) {
        null
    }

    private fun save(
        context: Context,
        doc: PdfDocument,
        fileName: String,
        downloadDirUri: String = "",
    ) {
        // User-chosen folder via SAF wins over Downloads/Wickora.
        if (downloadDirUri.isNotBlank()) {
            val treeUri = Uri.parse(downloadDirUri)
            val parent = DocumentsContract.buildDocumentUriUsingTree(
                treeUri,
                DocumentsContract.getTreeDocumentId(treeUri),
            )
            val created = DocumentsContract.createDocument(
                context.contentResolver,
                parent,
                "application/pdf",
                fileName.removeSuffix(".pdf"),
            ) ?: throw IllegalStateException("Could not create PDF in chosen folder")
            context.contentResolver.openOutputStream(created)?.use {
                doc.writeTo(it)
            } ?: throw IllegalStateException("Could not open PDF for writing")
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                put(MediaStore.Downloads.MIME_TYPE, "application/pdf")
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    Environment.DIRECTORY_DOWNLOADS + "/Wickora",
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Could not create PDF in Downloads")
            resolver.openOutputStream(uri)?.use { doc.writeTo(it) }
                ?: throw IllegalStateException("Could not open PDF for writing")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } else {
            val dir = File(
                context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS),
                "Wickora",
            )
            dir.mkdirs()
            FileOutputStream(File(dir, fileName)).use { doc.writeTo(it) }
        }
    }

    /** Simple paginating writer: wraps text, breaks pages as needed. */
    private class Writer(private val doc: PdfDocument) {
        private var page: PdfDocument.Page? = null
        private var y = MARGIN
        private var pageNo = 0

        private fun ensure(space: Float) {
            if (page == null || y + space > PAGE_H - MARGIN) {
                page?.let { doc.finishPage(it) }
                pageNo++
                val info = PdfDocument.PageInfo.Builder(PAGE_W, PAGE_H, pageNo).create()
                page = doc.startPage(info)
                y = MARGIN
            }
        }

        fun space(amount: Float) {
            ensure(amount + 20f)
            y += amount
        }

        fun text(text: String, paint: Paint, lineHeight: Float, spaceAfter: Float) {
            var rest = text.replace(Regex("\\s+"), " ").trim()
            while (rest.isNotEmpty()) {
                ensure(lineHeight)
                val count = paint.breakText(rest, true, CONTENT_W, null)
                if (count <= 0) break
                var line = rest.substring(0, count)
                if (count < rest.length) {
                    val lastSpace = line.lastIndexOf(' ')
                    if (lastSpace > count / 2) line = line.substring(0, lastSpace)
                }
                page!!.canvas.drawText(line.trim(), MARGIN, y + paint.textSize, paint)
                y += lineHeight
                rest = rest.substring(line.length).trim()
            }
            y += spaceAfter
        }

        fun image(bitmap: Bitmap, height: Float, spaceAfter: Float) {
            ensure(height)
            val dest = RectF(MARGIN, y, MARGIN + CONTENT_W, y + height)
            page!!.canvas.drawBitmap(bitmap, null, dest, Paint(Paint.FILTER_BITMAP_FLAG))
            y += height + spaceAfter
        }

        fun finish() {
            page?.let { doc.finishPage(it) }
            page = null
        }
    }
}
