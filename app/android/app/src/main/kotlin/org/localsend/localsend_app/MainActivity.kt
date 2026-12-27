package org.localsend.localsend_app

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.concurrent.thread


private const val CHANNEL = "org.localsend.localsend_app/localsend"
private const val CLIPBOARD_EVENT_CHANNEL = "org.localsend.localsend_app/clipboard_events"
private const val REQUEST_CODE_PICK_DIRECTORY = 1
private const val REQUEST_CODE_PICK_DIRECTORY_PATH = 2
private const val REQUEST_CODE_PICK_FILE = 3
private const val REQUEST_CODE_LOCAL_NETWORK = 4

// Not available as a constant in compileSdk 36.
private const val PERMISSION_ACCESS_LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"
private const val API_LEVEL_ANDROID_17 = 37

class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var clipListenerRegistered = false
    private val clipChangedListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (isPeerConnected && isClipboardSyncEnabled && !suppressNextClipEvent) {
            mainHandler.post {
                clipboardEventSink?.success(mapOf("type" to "changed"))
            }
        }
        suppressNextClipEvent = false
    }

    /// share_handler drops share intents arriving via onNewIntent while the Dart side
    /// is not subscribed to its media stream yet, which happens when this singleTask
    /// activity is relaunched into an existing task while the app is still starting.
    /// Hold such intents back until Dart reports readiness ("shareIntentReady"), then
    /// replay them through the regular plugin path.
    private val pendingShareIntents = mutableListOf<Intent>()
    private var shareIntentReady = false

    override fun onNewIntent(intent: Intent) {
        if (!shareIntentReady && (intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE)) {
            pendingShareIntents.add(intent)
            return
        }
        super.onNewIntent(intent)
    }

    private fun onShareIntentReady() {
        shareIntentReady = true
        val pending = pendingShareIntents.toList()
        pendingShareIntents.clear()
        for (intent in pending) {
            super.onNewIntent(intent)
        }
    }

    // Overriding the static methods we need from the Java class, as described
    // in the documentation of `FlutterActivity.NewEngineIntentBuilder`
    companion object {
        private val mainHandler = Handler(Looper.getMainLooper())
        @Volatile
        private var clipboardEventSink: EventChannel.EventSink? = null
        @Volatile
        var isPeerConnected: Boolean = false
            private set
        @Volatile
        var isClipboardSyncEnabled: Boolean = true
            private set
        @Volatile
        private var suppressNextClipEvent: Boolean = false

        fun withNewEngine(): NewEngineIntentBuilder {
            return NewEngineIntentBuilder(MainActivity::class.java)
        }

        fun createDefaultIntent(launchContext: Context): Intent {
            return withNewEngine().build(launchContext)
        }

        fun isPngBytes(bytes: ByteArray): Boolean {
            return bytes.size >= 8 &&
                bytes[0] == 0x89.toByte() &&
                bytes[1] == 0x50.toByte() &&
                bytes[2] == 0x4E.toByte() &&
                bytes[3] == 0x47.toByte() &&
                bytes[4] == 0x0D.toByte() &&
                bytes[5] == 0x0A.toByte() &&
                bytes[6] == 0x1A.toByte() &&
                bytes[7] == 0x0A.toByte()
        }

        fun forwardQuickClipboardText(text: String): String {
            val sink = clipboardEventSink
            if (sink == null || !isPeerConnected) return "Connect to a device in LocalSend first"
            if (!isClipboardSyncEnabled) return "Clipboard sync is disabled"
            mainHandler.post {
                clipboardEventSink?.success(
                    mapOf(
                        "type" to "quick_send",
                        "text" to text,
                    ),
                )
            }
            return "Sending clipboard text to connected device"
        }

        fun readAndForwardPrimaryClipboard(context: Context, onDone: (String) -> Unit) {
            if (clipboardEventSink == null || !isPeerConnected) {
                onDone("Connect to a device in LocalSend first")
                return
            }
            if (!isClipboardSyncEnabled) {
                onDone("Clipboard sync is disabled")
                return
            }
            val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val desc = clipboard.primaryClipDescription
            val clip = clipboard.primaryClip
            if (clip == null || clip.itemCount == 0) {
                onDone("Clipboard is empty")
                return
            }

            val item = clip.getItemAt(0)
            val uri = item.uri
            if (uri != null) {
                val resolverType = try {
                    context.contentResolver.getType(uri)
                } catch (_: Exception) {
                    null
                }
                val isImage = (resolverType?.startsWith("image/") == true) || (desc?.hasMimeType("image/*") == true)
                if (isImage) {
                    thread {
                        var stagedOutFile: File? = null
                        try {
                            val rawBytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                            if (rawBytes == null || rawBytes.isEmpty()) {
                                onDone("Clipboard image is empty")
                                return@thread
                            }
                            val pngBytes = if (isPngBytes(rawBytes)) {
                                rawBytes
                            } else {
                                val bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size)
                                if (bitmap != null) {
                                    val bos = ByteArrayOutputStream()
                                    bitmap.compress(Bitmap.CompressFormat.PNG, 100, bos)
                                    bitmap.recycle()
                                    bos.toByteArray()
                                } else {
                                    rawBytes
                                }
                            }
                            if (clipboardEventSink == null || !isPeerConnected) {
                                onDone("Connect to a device in LocalSend first")
                                return@thread
                            }
                            if (!isClipboardSyncEnabled) {
                                onDone("Clipboard sync is disabled")
                                return@thread
                            }
                            val payload = if (pngBytes.size > 512 * 1024) {
                                val clipboardDir = File(context.cacheDir, "clipboard")
                                if (!clipboardDir.exists()) clipboardDir.mkdirs()
                                val outFile = File(clipboardDir, "clip_quick_${System.currentTimeMillis()}.png")
                                FileOutputStream(outFile).use { it.write(pngBytes) }
                                stagedOutFile = outFile
                                mapOf("type" to "quick_send", "imagePath" to outFile.absolutePath)
                            } else {
                                mapOf("type" to "quick_send", "imageBytes" to pngBytes)
                            }
                            mainHandler.post {
                                val sink = clipboardEventSink
                                if (sink != null && isPeerConnected && isClipboardSyncEnabled) {
                                    sink.success(payload)
                                    onDone("Sending image to connected device")
                                } else {
                                    stagedOutFile?.delete()
                                    onDone(
                                        if (!isClipboardSyncEnabled) {
                                            "Clipboard sync is disabled"
                                        } else {
                                            "Connect to a device in LocalSend first"
                                        }
                                    )
                                }
                            }
                        } catch (_: Exception) {
                            stagedOutFile?.delete()
                            onDone("Could not read clipboard image")
                        }
                    }
                    return
                }
            }

            val text = item.text?.toString()?.trim()
            if (text.isNullOrEmpty()) {
                onDone("No copied text or image found")
                return
            }
            onDone(forwardQuickClipboardText(text))
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CLIPBOARD_EVENT_CHANNEL
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                clipboardEventSink = events
                registerClipListener()
            }

            override fun onCancel(arguments: Any?) {
                clipboardEventSink = null
            }
        })

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickDirectory" -> {
                    pendingResult = result
                    openDirectoryPicker(onlyPath = false)
                }

                "pickFiles" -> {
                    pendingResult = result
                    openFilePicker()
                }

                "pickDirectoryPath" -> {
                    pendingResult = result
                    openDirectoryPicker(onlyPath = true)
                }

                "createDirectory" -> handleCreateDirectory(call, result)

                "getFileDescriptor" -> handleGetFileDescriptor(call, result)

                "createFile" -> handleCreateFile(call, result)

                "openFileForWriting" -> handleOpenFileForWriting(call, result)

                "scanFile" -> handleScanFile(call, result)

                "openContentUri" -> {
                    openUri(context, call.argument<String>("uri")!!)
                    result.success(null)
                }

                "openGallery" -> {
                    openGallery()
                    result.success(null)
                }

                "shareIntentReady" -> {
                    onShareIntentReady()
                    result.success(null)
                }

                "isAnimationsEnabled" -> {
                    result.success(isAnimationsEnabled())
                }

                "getDownloadsDirectory" -> {
                    result.success(getDownloadsDirectory())
                }

                "requestLocalNetworkPermission" -> {
                    if (hasLocalNetworkPermission()) {
                        result.success(true)
                    } else {
                        pendingPermissionResult = result
                        requestPermissions(arrayOf(PERMISSION_ACCESS_LOCAL_NETWORK), REQUEST_CODE_LOCAL_NETWORK)
                    }
                }

                "writeClipboardImage" -> {
                    handleWriteClipboardImage(call, result)
                }

                "readClipboardSnapshot" -> {
                    handleReadClipboardSnapshot(call, result)
                }

                "setPeerConnected" -> {
                    isPeerConnected = call.argument<Boolean>("connected") == true
                    isClipboardSyncEnabled = call.argument<Boolean>("clipboardSyncEnabled") ?: isClipboardSyncEnabled
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }

    /// Android 17+ gates local network access behind a runtime permission; older versions grant it implicitly.
    private fun hasLocalNetworkPermission(): Boolean {
        if (Build.VERSION.SDK_INT < API_LEVEL_ANDROID_17) {
            return true
        }
        return checkSelfPermission(PERMISSION_ACCESS_LOCAL_NETWORK) == PackageManager.PERMISSION_GRANTED
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_CODE_LOCAL_NETWORK) {
            pendingPermissionResult?.success(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
            pendingPermissionResult = null
        }
    }

    /// Absolute path of the shared "Download" directory (usually /storage/emulated/0/Download).
    @Suppress("DEPRECATION")
    private fun getDownloadsDirectory(): String {
        return Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).absolutePath
    }

    private fun isAnimationsEnabled() : Boolean {
        return Settings.Global.getFloat(this.getContentResolver(),
            Settings.Global.ANIMATOR_DURATION_SCALE, 1.0f) != 0.0f;
    }

    private fun handleScanFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank() || !File(path).isAbsolute) {
            result.error("INVALID_ARGUMENT", "Expected an absolute filesystem path", null)
            return
        }

        try {
            MediaScannerConnection.scanFile(applicationContext, arrayOf(path), null) { _, uri ->
                result.success(uri != null)
            }
        } catch (e: Exception) {
            result.error("SCAN_FAILED", e.message ?: "Failed to scan file", null)
        }
    }

    private fun handleGetFileDescriptor(call: MethodCall, result: MethodChannel.Result) {
        val uriString = call.argument<String>("uri")
        if (uriString == null) {
            result.error("INVALID_ARGUMENT", "Missing content URI", null)
            return
        }

        val uri = Uri.parse(uriString)
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
            result.error("INVALID_ARGUMENT", "Expected a content:// URI", null)
            return
        }

        try {
            val parcelFileDescriptor = contentResolver.openFileDescriptor(uri, "r")
            if (parcelFileDescriptor == null) {
                result.error("OPEN_FAILED", "The content provider did not return a file descriptor", null)
                return
            }

            // Ownership of the detached descriptor is transferred to the caller. It must be
            // closed by Rust (or whichever native consumer receives it) after use.
            parcelFileDescriptor.use {
                result.success(it.detachFd())
            }
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", e.message ?: "Permission denied for content URI", null)
        } catch (e: Exception) {
            result.error("OPEN_FAILED", e.message ?: "Failed to open content URI", null)
        }
    }

    /// Creates a new file inside a SAF directory and opens it for writing.
    ///
    /// Returns the URI of the created document (Android may rename the file on
    /// collisions) and an owned writable file descriptor. The descriptor must be
    /// closed by the native consumer it is passed to.
    private fun handleCreateFile(call: MethodCall, result: MethodChannel.Result) {
        val parentUriString = call.argument<String>("parentUri")
        val fileName = call.argument<String>("fileName")
        if (parentUriString == null || fileName == null) {
            result.error("INVALID_ARGUMENT", "Missing parentUri or fileName", null)
            return
        }

        try {
            val parentUri = Uri.parse(parentUriString)

            // A pure tree URI (content://…/tree/X) must be converted to its
            // document form before it can be used as a parent document.
            val segments = parentUri.pathSegments
            val parentDocumentUri = if (segments.size == 2 && segments[0] == "tree") {
                DocumentsContract.buildDocumentUriUsingTree(
                    parentUri,
                    DocumentsContract.getTreeDocumentId(parentUri)
                )
            } else {
                parentUri
            }

            // Providers append an extension when the MIME type does not match the one Android maps the
            // file's extension to (e.g. "test.conf" as text/plain becomes "test.conf.txt"), so derive it
            // from the same map. application/octet-stream keeps the name as-is for unknown extensions.
            val extension = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
            val mimeType = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                ?: "application/octet-stream"

            val documentUri =
                DocumentsContract.createDocument(contentResolver, parentDocumentUri, mimeType, fileName)
            if (documentUri == null) {
                result.error("CREATE_FAILED", "Could not create $fileName in $parentUriString", null)
                return
            }

            // "wt" is write + truncate: the document is new, unless the provider
            // handed out an existing one instead of creating a second document.
            val parcelFileDescriptor = contentResolver.openFileDescriptor(documentUri, "wt")
            if (parcelFileDescriptor == null) {
                result.error("OPEN_FAILED", "The content provider did not return a file descriptor", null)
                return
            }

            parcelFileDescriptor.use {
                result.success(
                    mapOf(
                        "uri" to documentUri.toString(),
                        "fd" to it.detachFd(),
                    )
                )
            }
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", e.message ?: "Permission denied for content URI", null)
        } catch (e: Exception) {
            result.error("CREATE_FAILED", e.message ?: "Failed to create file", null)
        }
    }

    /// Opens an existing document created by [handleCreateFile] for writing,
    /// discarding its current content.
    ///
    /// Used to write a file again after a failed attempt, so that it keeps its
    /// name instead of being created a second time under a numbered one.
    ///
    /// Returns an owned writable file descriptor. It stays open after this call
    /// and must be closed by the native consumer it is passed to.
    private fun handleOpenFileForWriting(call: MethodCall, result: MethodChannel.Result) {
        val uriString = call.argument<String>("uri")
        if (uriString == null) {
            result.error("INVALID_ARGUMENT", "Missing content URI", null)
            return
        }

        val uri = Uri.parse(uriString)
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
            result.error("INVALID_ARGUMENT", "Expected a content:// URI", null)
            return
        }

        try {
            // "wt" is write + truncate. A document provider may ignore the
            // truncation, so the writer additionally shortens the file itself.
            val parcelFileDescriptor = contentResolver.openFileDescriptor(uri, "wt")
            if (parcelFileDescriptor == null) {
                result.error("OPEN_FAILED", "The content provider did not return a file descriptor", null)
                return
            }

            parcelFileDescriptor.use {
                result.success(it.detachFd())
            }
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", e.message ?: "Permission denied for content URI", null)
        } catch (e: Exception) {
            result.error("OPEN_FAILED", e.message ?: "Failed to open content URI", null)
        }
    }

    private fun openDirectoryPicker(onlyPath: Boolean) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        startActivityForResult(
            intent,
            if (onlyPath) REQUEST_CODE_PICK_DIRECTORY_PATH else REQUEST_CODE_PICK_DIRECTORY
        )
    }

    private fun openFilePicker() {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            putExtra("multi-pick", true)
            type = "*/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        startActivityForResult(intent, REQUEST_CODE_PICK_FILE)
    }

    @SuppressLint("WrongConstant")
    @Override
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (resultCode == Activity.RESULT_CANCELED) {
            pendingResult?.error("CANCELED", "Canceled", null)
            pendingResult = null
            return
        }

        if (resultCode != Activity.RESULT_OK || data == null) {
            pendingResult?.error("Error $resultCode", "Failed to access directory or file", null)
            pendingResult = null
            return
        }

        when (requestCode) {
            REQUEST_CODE_PICK_DIRECTORY -> {
                val uri: Uri? = data.data
                val takeFlags: Int =
                    data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                if (uri != null) {
                    contentResolver.takePersistableUriPermission(uri, takeFlags)

                    val files = mutableListOf<FileInfo>()
                    listFiles(uri, files)
                    val resultData = PickDirectoryResult(uri.toString(), files)
                    pendingResult?.success(resultData.toMap())
                    pendingResult = null
                } else {
                    pendingResult?.error("Error", "Failed to access directory", null)
                    pendingResult = null
                }
            }

            REQUEST_CODE_PICK_DIRECTORY_PATH -> {
                val uri: Uri? = data.data
                val takeFlags: Int =
                    data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                if (uri != null) {
                    contentResolver.takePersistableUriPermission(uri, takeFlags)
                    pendingResult?.success(uri.toString())
                    pendingResult = null
                } else {
                    pendingResult?.error("Error", "Failed to access directory", null)
                    pendingResult = null
                }
            }

            REQUEST_CODE_PICK_FILE -> {
                val uriList: List<Uri> = when {
                    data.clipData != null -> {
                        val clipData = data.clipData
                        val uris = mutableListOf<Uri>()
                        for (i in 0 until clipData!!.itemCount) {
                            uris.add(clipData.getItemAt(i).uri)
                        }
                        uris
                    }

                    data.data != null -> listOf(data.data!!)
                    else -> {
                        pendingResult?.error("Error", "Failed to access file", null)
                        return
                    }
                }

                val takeFlags: Int =
                    data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)

                val resultList = mutableListOf<FileInfo>()
                for (uri in uriList) {
                    contentResolver.takePersistableUriPermission(uri, takeFlags)
                    val documentFile = FastDocumentFile.fromDocumentUri(this, uri)
                    if (documentFile == null) {
                        pendingResult?.error("Error", "Failed to access file", null)
                        return
                    }
                    resultList.add(
                        FileInfo(
                            name = documentFile.name,
                            size = documentFile.size,
                            uri = uri.toString(),
                            lastModified = documentFile.lastModified?.toRfc3339(),
                        )
                    )
                }

                pendingResult?.success(resultList.map { it.toMap() })
                pendingResult = null
            }
        }
    }

    private fun listFiles(uri: Uri, files: MutableList<FileInfo>) {
        val pickedDir: FastDocumentFile = FastDocumentFile.fromTreeUri(this, uri)

        for (file in pickedDir.listFiles()) {
            if (file.isDirectory) {
                // Recursive call
                listFiles(file.uri, files)
            } else if (file.isFile) {
                files.add(
                    FileInfo(
                        name = file.name,
                        size = file.size,
                        uri = file.uri.toString(),
                        lastModified = file.lastModified?.toRfc3339(),
                    ),
                )
            }
        }
    }

    @SuppressLint("WrongConstant")
    private fun handleCreateDirectory(call: MethodCall, result: MethodChannel.Result) {
        val documentUri = Uri.parse(call.argument<String>("documentUri")!!)
        val directoryName = call.argument<String>("directoryName")!!

        if (folderExists(documentUri, directoryName)) {
            result.success(null)
            return
        }

        DocumentsContract.createDocument(
            context.contentResolver, documentUri, DocumentsContract.Document.MIME_TYPE_DIR,
            directoryName
        )

        result.success(null)
    }

    private fun folderExists(documentUri: Uri, folderName: String): Boolean {
        var cursor: Cursor? = null
        try {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(documentUri, DocumentsContract.getDocumentId(documentUri))
            cursor = contentResolver.query(
                childrenUri,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE
                ),
                null,
                null,
                null,
            )

            if (cursor != null) {
                while (cursor.moveToNext()) {
                    val displayName = cursor.getString(0)
                    val mimeType = cursor.getString(1)

                    if (folderName == displayName && DocumentsContract.Document.MIME_TYPE_DIR == mimeType) {
                        return true
                    }
                }
            }
        } finally {
            cursor?.close()
        }
        return false
    }

    private fun registerClipListener() {
        if (clipListenerRegistered) return
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.addPrimaryClipChangedListener(clipChangedListener)
        clipListenerRegistered = true
    }

    override fun onDestroy() {
        if (clipListenerRegistered) {
            val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboard.removePrimaryClipChangedListener(clipChangedListener)
            clipListenerRegistered = false
        }
        super.onDestroy()
    }

    private fun handleReadClipboardSnapshot(call: MethodCall, result: MethodChannel.Result) {
        val sinceTimestamp = call.argument<Number>("sinceTimestamp")?.toLong()
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val desc = clipboard.primaryClipDescription
        val ts = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            desc?.timestamp ?: 0L
        } else {
            0L
        }

        if (sinceTimestamp != null && ts > 0L && ts == sinceTimestamp) {
            result.success(
                mapOf(
                    "unchanged" to true,
                    "timestamp" to ts,
                )
            )
            return
        }

        val clip = clipboard.primaryClip
        if (clip == null || clip.itemCount == 0) {
            result.success(
                mapOf(
                    "unchanged" to false,
                    "timestamp" to ts,
                )
            )
            return
        }

        val item = clip.getItemAt(0)
        val uri = item.uri
        if (uri != null) {
            val resolverType = try {
                contentResolver.getType(uri)
            } catch (_: Exception) {
                null
            }
            val isImage = (resolverType?.startsWith("image/") == true) || (desc?.hasMimeType("image/*") == true)
            if (isImage) {
                thread {
                    try {
                        val rawBytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                        if (rawBytes == null || rawBytes.isEmpty()) {
                            runOnUiThread {
                                result.error("CLIPBOARD_IMAGE_ERROR", "Clipboard image is empty", null)
                            }
                            return@thread
                        }
                        val pngBytes = if (isPngBytes(rawBytes)) {
                            rawBytes
                        } else {
                            val bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size)
                            if (bitmap != null) {
                                val bos = ByteArrayOutputStream()
                                bitmap.compress(Bitmap.CompressFormat.PNG, 100, bos)
                                bitmap.recycle()
                                bos.toByteArray()
                            } else {
                                rawBytes
                            }
                        }
                        val resultPayload = if (pngBytes.size > 512 * 1024) {
                            val clipboardDir = File(cacheDir, "clipboard")
                            if (!clipboardDir.exists()) {
                                clipboardDir.mkdirs()
                            }
                            val readFile = File(clipboardDir, "clip_read_${System.currentTimeMillis()}.png")
                            FileOutputStream(readFile).use { stream ->
                                stream.write(pngBytes)
                            }
                            mapOf(
                                "unchanged" to false,
                                "timestamp" to ts,
                                "imagePath" to readFile.absolutePath,
                            )
                        } else {
                            mapOf(
                                "unchanged" to false,
                                "timestamp" to ts,
                                "imageBytes" to pngBytes,
                            )
                        }
                        runOnUiThread {
                            result.success(resultPayload)
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            result.error("CLIPBOARD_IMAGE_ERROR", e.message ?: "Failed to read clipboard image", null)
                        }
                    }
                }
                return
            }
        }

        val text = item.text?.toString()
        result.success(
            mapOf(
                "unchanged" to false,
                "timestamp" to ts,
                "text" to text,
            )
        )
    }

    private fun handleWriteClipboardImage(call: MethodCall, result: MethodChannel.Result) {
        val inlineBytes = call.argument<ByteArray>("bytes")
        val filePath = call.argument<String>("filePath")
        if ((inlineBytes == null || inlineBytes.isEmpty()) && filePath.isNullOrEmpty()) {
            result.error("INVALID_ARGUMENT", "Missing image bytes or filePath", null)
            return
        }

        thread {
            val sourceFile = filePath?.let { File(it) }
            try {
                val bytes = inlineBytes ?: sourceFile?.takeIf { it.exists() }?.readBytes()
                if (bytes == null || bytes.isEmpty()) {
                    runOnUiThread {
                        result.error("INVALID_ARGUMENT", "Image data is empty", null)
                    }
                    return@thread
                }
                val clipboardDir = File(cacheDir, "clipboard")
                if (!clipboardDir.exists()) {
                    clipboardDir.mkdirs()
                }
                clipboardDir.listFiles()
                    ?.sortedByDescending { it.lastModified() }
                    ?.drop(4)
                    ?.forEach { it.delete() }

                val outFile = File(clipboardDir, "clip_${System.currentTimeMillis()}.png")
                if (isPngBytes(bytes)) {
                    FileOutputStream(outFile).use { stream ->
                        stream.write(bytes)
                    }
                } else {
                    val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                    if (bitmap != null) {
                        FileOutputStream(outFile).use { stream ->
                            bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
                        }
                        bitmap.recycle()
                    } else {
                        FileOutputStream(outFile).use { stream ->
                            stream.write(bytes)
                        }
                    }
                }

                val uri = FileProvider.getUriForFile(
                    applicationContext,
                    "${applicationContext.packageName}.clipboard.provider",
                    outFile
                )

                runOnUiThread {
                    try {
                        suppressNextClipEvent = true
                        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        val clip = ClipData.newUri(contentResolver, "Image", uri)
                        clipboard.setPrimaryClip(clip)
                        val writtenTs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            clipboard.primaryClipDescription?.timestamp ?: 0L
                        } else {
                            0L
                        }
                        result.success(writtenTs)
                    } catch (e: Exception) {
                        suppressNextClipEvent = false
                        result.error("CLIPBOARD_ERROR", e.message ?: "Failed to set clipboard image", null)
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("CLIPBOARD_ERROR", e.message ?: "Failed to prepare clipboard image", null)
                }
            } finally {
                sourceFile?.delete()
            }
        }
    }

    private fun openGallery() {
        val intent = Intent()
        intent.action = Intent.ACTION_VIEW
        intent.type = "image/*"
        startActivity(intent)
    }
}

data class PickDirectoryResult(
    val directoryUri: String,
    val files: List<FileInfo>,
) {
    fun toMap(): Map<String, Any> {
        return mapOf(
            "directoryUri" to directoryUri,
            "files" to files.map { it.toMap() }
        )
    }
}

data class FileInfo(
    val name: String,
    val size: Long,
    val uri: String,
    val lastModified: String?
) {
    fun toMap(): Map<String, Any?> {
        return mapOf(
            "name" to name,
            "size" to size,
            "uri" to uri,
            "lastModified" to lastModified
        )
    }
}

/// Formats milliseconds since epoch as an RFC 3339 string in UTC.
private fun Long.toRfc3339(): String {
    val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
    format.timeZone = TimeZone.getTimeZone("UTC")
    return format.format(Date(this))
}
