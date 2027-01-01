package com.abybijo.wickora

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private var pendingPermissionResult: MethodChannel.Result? = null

    private fun storageStatus(): String = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> "not_needed"
        checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED -> "granted"
        else -> "denied"
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == STORAGE_REQUEST) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(if (granted) "granted" else "denied")
            pendingPermissionResult = null
        }
    }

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
                        val imageWidth =
                            call.argument<Number>("imageWidth")?.toInt() ?: 800
                        @Suppress("UNCHECKED_CAST")
                        val sections =
                            call.argument<List<Map<String, Any?>>>("sections")
                                ?: emptyList()
                        Thread {
                            try {
                                val name = PdfExporter.export(
                                    this, title, description, sourceUrl,
                                    imageUrl, sections, imageWidth,
                                )
                                runOnUiThread { result.success(name) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("PDF_FAILED", e.message, null)
                                }
                            }
                        }.start()
                    }

                    // Settings > Downloads > Storage permission.
                    "storagePermissionStatus" -> result.success(storageStatus())

                    "requestStoragePermission" -> {
                        when {
                            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ->
                                result.success("not_needed")
                            storageStatus() == "granted" ->
                                result.success("granted")
                            else -> {
                                pendingPermissionResult = result
                                requestPermissions(
                                    arrayOf(
                                        Manifest.permission.WRITE_EXTERNAL_STORAGE,
                                    ),
                                    STORAGE_REQUEST,
                                )
                            }
                        }
                    }

                    // Settings > Downloads: never a silent button.
                    "openAppSettings" -> {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName"),
                                ),
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SETTINGS_FAILED", e.message, null)
                        }
                    }

                    "testDownloadFolder" -> {
                        Thread {
                            try {
                                val name = writeDownloadTestFile()
                                runOnUiThread { result.success(name) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("TEST_FAILED", e.message, null)
                                }
                            }
                        }.start()
                    }

                    else -> result.notImplemented()
                }
            }
    }

    /** Writes a small proof file into Downloads/Wickora. */
    private fun writeDownloadTestFile(): String {
        val name = "wickora-download-test.txt"
        val text = "Wickora can write to Downloads/Wickora.\n"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, "text/plain")
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    Environment.DIRECTORY_DOWNLOADS + "/Wickora",
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                values,
            ) ?: throw IllegalStateException("Could not create test file")
            resolver.openOutputStream(uri)?.use { it.write(text.toByteArray()) }
                ?: throw IllegalStateException("Could not write test file")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } else {
            val dir = File(
                getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS),
                "Wickora",
            )
            dir.mkdirs()
            File(dir, name).writeText(text)
        }
        return name
    }

    companion object {
        private const val CHANNEL = "wickora/platform"
        private const val STORAGE_REQUEST = 4101
    }
}
