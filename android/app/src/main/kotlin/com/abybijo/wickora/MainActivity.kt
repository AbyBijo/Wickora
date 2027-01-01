package com.abybijo.wickora

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.app.Activity
import android.provider.DocumentsContract
import android.provider.Settings
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.io.File
import java.util.Calendar
import java.util.Locale
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingFolderResult: MethodChannel.Result? = null
    private var pendingNotificationResult: MethodChannel.Result? = null
    private var pendingExportResult: MethodChannel.Result? = null
    private var pendingImportResult: MethodChannel.Result? = null
    private var pendingExportContent: String = ""
    private var channel: MethodChannel? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingSpeech: Triple<List<String>, String, Double>? = null
    private var ttsTotal = 0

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
        if (requestCode == NOTIFICATION_REQUEST) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingNotificationResult?.success(
                if (granted) "granted" else "denied",
            )
            pendingNotificationResult = null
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

        if (requestCode == EXPORT_REQUEST) {
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                pendingExportResult?.success(null)
            } else {
                try {
                    contentResolver.openOutputStream(uri, "wt")?.use {
                        it.write(pendingExportContent.toByteArray(Charsets.UTF_8))
                    }
                    pendingExportResult?.success(
                        uri.lastPathSegment ?: "wickora-backup.json",
                    )
                } catch (e: Exception) {
                    pendingExportResult?.error("EXPORT_FAILED", e.message, null)
                }
            }
            pendingExportResult = null
            pendingExportContent = ""
        }
        if (requestCode == IMPORT_REQUEST) {
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                pendingImportResult?.success(null)
            } else {
                try {
                    val text = contentResolver.openInputStream(uri)?.use {
                        it.readBytes().toString(Charsets.UTF_8)
                    }
                    pendingImportResult?.success(text)
                } catch (e: Exception) {
                    pendingImportResult?.error("IMPORT_FAILED", e.message, null)
                }
            }
            pendingImportResult = null
        }
    }

    private fun dailyPendingIntent(
        title: String,
        body: String,
    ): PendingIntent {
        val intent = Intent(this, DailyArticleReceiver::class.java).apply {
            putExtra("title", title)
            putExtra("body", body)
        }
        return PendingIntent.getBroadcast(
            this,
            4201,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun speakSentences(
        sentences: List<String>,
        lang: String,
        speed: Double,
    ) {
        val engine = tts ?: return
        try {
            engine.language = Locale.forLanguageTag(lang)
        } catch (_: Exception) {
        }
        ttsTotal = sentences.size
        engine.setSpeechRate(speed.toFloat().coerceIn(0.5f, 2.0f))
        engine.stop()
        sentences.forEachIndexed { index, sentence ->
            engine.speak(
                sentence,
                if (index == 0) {
                    TextToSpeech.QUEUE_FLUSH
                } else {
                    TextToSpeech.QUEUE_ADD
                },
                null,
                index.toString(),
            )
        }
    }

    private fun ensureTts() {
        if (tts != null) return
        tts = TextToSpeech(this) { status ->
            ttsReady = status == TextToSpeech.SUCCESS
            if (ttsReady) {
                tts?.setOnUtteranceProgressListener(
                    object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {
                            val index = utteranceId?.toIntOrNull() ?: return
                            runOnUiThread {
                                channel?.invokeMethod("ttsProgress", index)
                            }
                        }

                        override fun onDone(utteranceId: String?) {
                            val index = utteranceId?.toIntOrNull() ?: return
                            if (index >= ttsTotal - 1) {
                                runOnUiThread {
                                    channel?.invokeMethod("ttsDone", null)
                                }
                            }
                        }

                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) {
                            runOnUiThread {
                                channel?.invokeMethod("ttsDone", null)
                            }
                        }
                    },
                )
                pendingSpeech?.let { (sentences, lang, speed) ->
                    speakSentences(sentences, lang, speed)
                }
                pendingSpeech = null
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel?.setMethodCallHandler { call, result ->
                when (call.method) {
                    // App-private storage for saved articles and settings.
                    "getFilesDir" -> result.success(filesDir.absolutePath)

                    // Current network kind for image preloading.
                    "networkType" -> {
                        val cm = getSystemService(ConnectivityManager::class.java)
                        val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
                        result.success(
                            when {
                                caps == null -> "none"
                                caps.hasTransport(
                                    NetworkCapabilities.TRANSPORT_WIFI,
                                ) -> "wifi"
                                caps.hasTransport(
                                    NetworkCapabilities.TRANSPORT_CELLULAR,
                                ) -> "mobile"
                                else -> "other"
                            },
                        )
                    }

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


                    "requestNotificationPermission" -> {
                        when {
                            Build.VERSION.SDK_INT < 33 ->
                                result.success("granted")
                            checkSelfPermission(
                                Manifest.permission.POST_NOTIFICATIONS,
                            ) == PackageManager.PERMISSION_GRANTED ->
                                result.success("granted")
                            else -> {
                                pendingNotificationResult = result
                                requestPermissions(
                                    arrayOf(
                                        Manifest.permission.POST_NOTIFICATIONS,
                                    ),
                                    NOTIFICATION_REQUEST,
                                )
                            }
                        }
                    }

                    "scheduleDailyNotification" -> {
                        val hour = call.argument<Number>("hour")?.toInt() ?: 8
                        val minute =
                            call.argument<Number>("minute")?.toInt() ?: 0
                        val title = call.argument<String>("title")
                            ?: "Today on Wikipedia"
                        val body = call.argument<String>("body")
                            ?: "Open Wickora for today's featured article."
                        val calendar = Calendar.getInstance().apply {
                            set(Calendar.HOUR_OF_DAY, hour)
                            set(Calendar.MINUTE, minute)
                            set(Calendar.SECOND, 0)
                            if (timeInMillis <= System.currentTimeMillis()) {
                                add(Calendar.DAY_OF_YEAR, 1)
                            }
                        }
                        val alarm = getSystemService(Context.ALARM_SERVICE)
                            as AlarmManager
                        alarm.setInexactRepeating(
                            AlarmManager.RTC_WAKEUP,
                            calendar.timeInMillis,
                            AlarmManager.INTERVAL_DAY,
                            dailyPendingIntent(title, body),
                        )
                        result.success(true)
                    }

                    "cancelDailyNotification" -> {
                        val alarm = getSystemService(Context.ALARM_SERVICE)
                            as AlarmManager
                        alarm.cancel(dailyPendingIntent("", ""))
                        result.success(true)
                    }

                    "exportTextFile" -> {
                        pendingExportResult = result
                        pendingExportContent =
                            call.argument<String>("content").orEmpty()
                        val intent = Intent(
                            Intent.ACTION_CREATE_DOCUMENT,
                        ).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/json"
                            putExtra(
                                Intent.EXTRA_TITLE,
                                call.argument<String>("fileName")
                                    ?: "wickora-backup.json",
                            )
                        }
                        startActivityForResult(intent, EXPORT_REQUEST)
                    }

                    "importTextFile" -> {
                        pendingImportResult = result
                        val intent = Intent(
                            Intent.ACTION_OPEN_DOCUMENT,
                        ).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        startActivityForResult(intent, IMPORT_REQUEST)
                    }

                    "ttsSpeak" -> {
                        @Suppress("UNCHECKED_CAST")
                        val sentences =
                            call.argument<List<String>>("sentences")
                                ?: emptyList()
                        val lang = call.argument<String>("lang") ?: "en"
                        val speed =
                            call.argument<Number>("speed")?.toDouble() ?: 1.0
                        ensureTts()
                        if (ttsReady) {
                            speakSentences(sentences, lang, speed)
                        } else {
                            pendingSpeech = Triple(sentences, lang, speed)
                        }
                        result.success(true)
                    }

                    "ttsStop" -> {
                        tts?.stop()
                        pendingSpeech = null
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "wickora/platform"
        private const val STORAGE_REQUEST = 4101
        private const val FOLDER_REQUEST = 4102
        private const val NOTIFICATION_REQUEST = 4103
        private const val EXPORT_REQUEST = 4104
        private const val IMPORT_REQUEST = 4105
    }
}
