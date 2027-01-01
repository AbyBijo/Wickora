package com.abybijo.wickora

import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // App-private storage for saved articles and settings.
                    "getFilesDir" -> result.success(filesDir.absolutePath)

                    // Open a URL (e.g. the article on Wikipedia) in the browser.
                    "openUrl" -> {
                        val url = call.argument<String>("url")
                        if (url.isNullOrBlank()) {
                            result.error("BAD_ARGUMENT", "openUrl needs a url", null)
                        } else {
                            try {
                                startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("OPEN_FAILED", e.message, null)
                            }
                        }
                    }

                    // Share plain text (e.g. an article link) via the system chooser.
                    "shareText" -> {
                        val text = call.argument<String>("text")
                        if (text.isNullOrBlank()) {
                            result.error("BAD_ARGUMENT", "shareText needs text", null)
                        } else {
                            try {
                                val send = Intent(Intent.ACTION_SEND).apply {
                                    type = "text/plain"
                                    putExtra(Intent.EXTRA_TEXT, text)
                                    call.argument<String>("subject")?.let {
                                        putExtra(Intent.EXTRA_SUBJECT, it)
                                    }
                                }
                                startActivity(Intent.createChooser(send, "Share"))
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("SHARE_FAILED", e.message, null)
                            }
                        }
                    }

                                        // Download the article as a clean PDF to Downloads/Wickora.
                    "savePdf" -> {
                        val title = call.argument<String>("title").orEmpty()
                        val description = call.argument<String>("description").orEmpty()
                        val sourceUrl = call.argument<String>("sourceUrl").orEmpty()
                        val imageUrl = call.argument<String>("imageUrl").orEmpty()
                        @Suppress("UNCHECKED_CAST")
                        val sections =
                            call.argument<List<Map<String, Any?>>>("sections")
                                ?: emptyList()
                        Thread {
                            try {
                                val name = PdfExporter.export(
                                    this, title, description, sourceUrl,
                                    imageUrl, sections,
                                )
                                runOnUiThread { result.success(name) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("PDF_FAILED", e.message, null)
                                }
                            }
                        }.start()
                    }

                    else -> result.notImplemented()
                }
            }
    }

    companion object {
        private const val CHANNEL = "wickora/platform"
    }
}
