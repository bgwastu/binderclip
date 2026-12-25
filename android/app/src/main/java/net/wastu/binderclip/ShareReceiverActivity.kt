package net.wastu.binderclip

import android.app.Application
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.OnBackPressedCallback
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearWavyProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.UUID
import kotlin.coroutines.coroutineContext

class ShareReceiverActivity : ComponentActivity() {
    private val importer by viewModels<ShareImport>()

    private fun updateBatch(id: String, retry: Boolean) {
        if (!retry) importer.cancel()
        ContextCompat.startForegroundService(this, Intent(this, BinderClipService::class.java)
            .setAction(BinderClipService.ACTION_FILE_BATCH).putExtra("batch", id).putExtra("retry", retry))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setDimAmount(0.32f)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (importer.state.value.message != R.string.share_preparing) finish()
            }
        })
        val batchId = savedInstanceState?.getString("batchId") ?: UUID.randomUUID().toString()
        importer.start(intent, batchId) {
            ContextCompat.startForegroundService(applicationContext, Intent(applicationContext, BinderClipService::class.java)
                .setAction(BinderClipService.ACTION_SEND_SHARED))
        }
        setContent {
            BinderClipTheme {
                val state by importer.state.collectAsState()
                val progress by FileTransferStore.progress.collectAsState()
                val revision by FileTransferStore.shareChanges.collectAsState()
                val preparing = state.message == R.string.share_preparing
                val entries by androidx.compose.runtime.produceState(initialValue = emptyList<ShareFile>(), revision, state) {
                    val peer = state.peerId ?: return@produceState
                    if (state.files) value = withContext(Dispatchers.IO) {
                        FileTransferStore.forContext(applicationContext).shareFiles(peer, batchId)
                    }
                }
                val sent = entries.count { it.state == ShareFileState.SENT }
                val retry = entries.any { it.state == ShareFileState.REJECTED }
                val pending = entries.any { it.state == ShareFileState.QUEUED }
                val complete = !preparing && entries.isNotEmpty() && sent == entries.size
                androidx.compose.runtime.LaunchedEffect(state, complete) {
                    if (complete || state.textId != null) {
                        android.widget.Toast.makeText(applicationContext, if (complete) getString(R.string.transfer_sent, getString(R.string.transfer_kind_file)) else getString(state.message), android.widget.Toast.LENGTH_SHORT).show()
                        finish()
                    }
                }
                val mac = remember { DeviceStore(applicationContext).peer?.name ?: "BinderClip" }
                val active = progress?.takeIf { p -> p.isBusy && entries.any { it.id == p.transferId } && pending }
                SettingsSheet(onDismiss = { if (!preparing) finish() }, dismissible = !preparing) {
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Icon(Icons.Rounded.LaptopMac, null, tint = MaterialTheme.colorScheme.primary)
                            Text(mac, Modifier.weight(1f), style = MaterialTheme.typography.titleLarge, maxLines = 1)
                            if (entries.isNotEmpty()) Text("$sent / " + entries.size)
                        }
                        Text(when {
                            active != null -> active.message(applicationContext)
                            entries.isNotEmpty() && !pending && !complete -> stringResource(R.string.transfer_failed)
                            else -> stringResource(state.message)
                        })
                        if (preparing) LinearWavyProgressIndicator(Modifier.fillMaxWidth())
                        if (entries.isNotEmpty()) {
                            androidx.compose.material3.LinearProgressIndicator(
                                progress = { (sent + (active?.percent ?: 0) / 100f) / entries.size },
                                modifier = Modifier.fillMaxWidth())
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                            if (preparing || pending) TextButton(onClick = { updateBatch(batchId, false); finish() }) {
                                Text(stringResource(R.string.cancel))
                            } else if (retry) TextButton(onClick = { updateBatch(batchId, true) }) {
                                Text(stringResource(R.string.retry_batch))
                            }
                            if (!preparing) TextButton(onClick = { finish() }) { Text(stringResource(R.string.close)) }
                        }
                    }
                }
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putString("batchId", importer.batchId)
        super.onSaveInstanceState(outState)
    }
}

internal class ShareImport(private val app: Application) : AndroidViewModel(app) {
    data class State(
        val message: Int = R.string.share_preparing,
        val peerId: String? = null,
        val files: Boolean = false,
        val textId: String? = null,
    )

    val state = MutableStateFlow(State())
    var batchId: String? = null
        private set

    private var task: kotlinx.coroutines.Job? = null
    fun cancel() { task?.cancel() }

    fun start(intent: Intent, id: String, startDelivery: () -> Unit) {
        if (batchId != null) return
        batchId = id
        task = viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                try {
                    import(intent, id, startDelivery)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    State(R.string.share_error_unsupported)
                }
            }
            if (result.files || result.textId != null) {
                try {
                    startDelivery()
                } catch (_: RuntimeException) {
                    state.value = result.copy(message = R.string.share_error_delivery)
                    return@launch
                }
            }
            state.value = result
        }
    }

    private suspend fun import(intent: Intent, id: String, startDelivery: () -> Unit): State {
        val devices = DeviceStore(app)
        val peerId = devices.peer?.deviceId?.takeIf(String::isNotBlank)
        val key = devices.groupKey
        if (key == null || peerId == null) return State(R.string.tile_not_paired)
        val multiple = intent.action == Intent.ACTION_SEND_MULTIPLE
        if (!multiple && intent.action != Intent.ACTION_SEND) return State(R.string.share_error_unsupported)

        val explicit = if (multiple) {
            val extras: List<*> = IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            extras.map { it as? Uri ?: error("Invalid share item") }
        } else listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))

        val clip = intent.clipData
        val items = clip?.let { data -> List(data.itemCount) { data.getItemAt(it) } }.orEmpty()
        val extraText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.takeIf(String::isNotBlank)
        val text = extraText ?: items.firstNotNullOfOrNull { it.text?.toString()?.takeIf(String::isNotBlank) }
        val clipUris = items.mapNotNull { it.uri }
        val streams = sharedStreams(explicit, clipUris, intent.type, hasExtraText = extraText != null)
        if (streams.isEmpty()) {
            if (text == null) return State(R.string.share_error_unsupported)
            if (!devices.enqueueShare(text, id)) return State(R.string.share_error_queue_full)
            return State(R.string.share_queued, peerId, textId = id)
        }
        if (streams.size > TransferBatch.MAX_FILES) return State(R.string.share_error_too_many)
        val transfers = FileTransferStore.forContext(app)
        val resolver = app.contentResolver
        val jobContext = coroutineContext
        fun checkPairing() {
            jobContext.ensureActive()
            if (devices.peer?.deviceId != peerId || devices.groupKey?.contentEquals(key) != true) throw PairingChanged()
        }
        try {
            transfers.beginShare(peerId, TransferBatch(id, 0, streams.size), ::checkPairing)
            var started = false
            for ((index, uri) in streams.withIndex()) {
                jobContext.ensureActive()
                val batch = TransferBatch(id, index, streams.size)
                var name: String? = null
                val failure = try {
                    if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority == null ||
                        uri.authority?.substringAfterLast('@')?.startsWith(app.packageName + ".") == true ||
                        app.checkUriPermission(uri, android.os.Process.myPid(), android.os.Process.myUid(),
                            Intent.FLAG_GRANT_READ_URI_PERMISSION) != android.content.pm.PackageManager.PERMISSION_GRANTED
                    ) throw FileNotFoundException()
                    val document = resolver.describe(uri, intent.type)
                    name = document.name
                    transfers.stageSharedFile(peerId, batch, document.name, document.mime, document.open,
                        checkActive = jobContext::ensureActive, validateCommit = ::checkPairing)
                    null
                } catch (e: PairingChanged) {
                    throw e
                } catch (e: CancellationException) {
                    throw e
                } catch (_: ShareFileTooLarge) {
                    ShareFileState.TOO_LARGE
                } catch (_: ShareQueueFull) {
                    ShareFileState.QUEUE_FULL
                } catch (_: FileNotFoundException) {
                    ShareFileState.UNREADABLE
                } catch (_: SecurityException) {
                    ShareFileState.UNREADABLE
                } catch (_: Exception) {
                    ShareFileState.STORAGE
                }
                if (failure == null && !started) {
                    started = runCatching { startDelivery() }.isSuccess
                }
                if (failure != null) {
                    // A full disk can prevent even a history update. The batch plan still records a missing item.
                    try {
                        transfers.recordImportFailure(peerId, batch, name, failure, ::checkPairing)
                    } catch (e: PairingChanged) {
                        throw e
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: java.io.IOException) {
                        DiagnosticLog.warning("Could not record a share import failure")
                    }
                }
            }
        } catch (_: PairingChanged) {
            return State(R.string.tile_not_paired)
        } finally {
            transfers.endShare(id)
        }
        return State(R.string.share_queued, peerId, files = true)
    }
}

/**
 * Browsers share a tab as text plus a page thumbnail in the clip data. That URI is only a preview
 * for the share sheet, so clip URIs count as files only when the intent is not a text share.
 */
internal fun <T> sharedStreams(explicit: List<T>, clipUris: List<T>, intentType: String?, hasExtraText: Boolean): List<T> {
    val previewOnly = hasExtraText && intentType?.startsWith("text/", ignoreCase = true) == true
    return explicit.ifEmpty { if (previewOnly) emptyList() else clipUris }.distinct()
}

private class PairingChanged : Exception()

private data class SharedDocument(val name: String, val mime: String, val open: () -> InputStream)

private fun ContentResolver.describe(uri: Uri, intentType: String?): SharedDocument {
    val name = runCatching {
        query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()?.takeIf(String::isNotBlank) ?: "file"
    val mime = sequenceOf(runCatching { getType(uri) }.getOrNull(), intentType)
        .mapNotNull { it?.substringBefore(';')?.trim()?.lowercase() }
        .firstOrNull { it.length <= 127 && it.matches(Regex("[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*")) }
        ?: "application/octet-stream"
    if (!isVirtualDocument(uri)) {
        return SharedDocument(name, mime) { openInputStream(uri) ?: throw FileNotFoundException() }
    }
    val export = getStreamTypes(uri, "*/*")?.let { types -> types.firstOrNull { it == mime } ?: types.firstOrNull() }
        ?: throw FileNotFoundException()
    val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(export)
    val exportName = if (extension == null || name.endsWith(".$extension", ignoreCase = true)) name else "$name.$extension"
    return SharedDocument(exportName, export) {
        val descriptor = openTypedAssetFileDescriptor(uri, export, null) ?: throw FileNotFoundException()
        try {
            descriptor.createInputStream()
        } catch (e: Exception) {
            descriptor.close()
            throw e
        }
    }
}

private fun ContentResolver.isVirtualDocument(uri: Uri): Boolean = runCatching {
    query(uri, arrayOf(DocumentsContract.Document.COLUMN_FLAGS), null, null, null)?.use {
        val column = it.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
        column >= 0 && it.moveToFirst() && it.getLong(column) and DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT.toLong() != 0L
    } == true
}.getOrDefault(false)
