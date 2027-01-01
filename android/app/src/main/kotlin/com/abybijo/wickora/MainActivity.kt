package com.abybijo.wickora

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.app.Activity
import android.provider.DocumentsContract
import android.provider.Settings
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingFolderResult: MethodChannel.Result? = null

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

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == FOLDER_REQUEST) {
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                pendingFolderResult?.success(null)
            } else {
                try {
                    contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                    )
                } catch (_: Exception) {
                }
                val docId = DocumentsContract.getTreeDocumentId(uri)
                val name = docId.substringAfterLast(':').substringAfterLast('/')
                    .ifBlank { "Chosen folder" }
                pendingFolderResult?.success(
                    mapOf("uri" to uri.toString(), "name" to name),
                )
            }
            pendingFolderResult = null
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
                        val fileName = call.argument<String>("fileName").orEmpty()
                        val downloadDirUri =
                            call.argument<String>("downloadDirUri").orEmpty()
                        @Suppress("UNCHECKED_CAST")
                        val sections =
                            call.argument<List<Map<String, Any?>>>("sections")
                                ?: emptyList()
                        Thread {
                            try {
                                val name = PdfExporter.export(
                                    this, title, description, sourceUrl,
                                    imageUrl, sections, imageWidth,
                                    fileName, downloadDirUri,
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

                    // Settings > Downloads: choose a folder via SAF.
                    "pickDownloadDirectory" -> {
                        pendingFolderResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                            addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                            )
                        }
                        startActivityForResult(intent, FOLDER_REQUEST)
                    }


                    else -> result.notImplemented()
                }
            }
    }

    companion object {
        private const val CHANNEL = "wickora/platform"
        private const val STORAGE_REQUEST = 4101
        private const val FOLDER_REQUEST = 4102
    }
}
