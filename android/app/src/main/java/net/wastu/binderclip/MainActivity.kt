package net.wastu.binderclip

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.provider.Settings
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
import androidx.appcompat.app.AppCompatActivity
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Android
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.LaptopMac
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SystemUpdate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import net.wastu.binderclip.shizuku.ShizukuAccess

class MainActivity : AppCompatActivity() {
    private var permissionRevision by mutableIntStateOf(0)
    private var macTabReceiver by mutableStateOf<ResultReceiver?>(null)
    /** A pairing link from outside the app (browser, chat) waiting for the user to confirm. */
    private var pendingInvite by mutableStateOf<Pair<String, PairingInfo>?>(null)
    private val chooseFiles = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.size > TransferBatch.MAX_FILES) {
            Toast.makeText(this, R.string.share_error_too_many, Toast.LENGTH_SHORT).show()
            return@registerForActivityResult
        }
        if (uris.isNotEmpty()) startActivity(Intent(this, ShareReceiverActivity::class.java).apply {
            action = Intent.ACTION_SEND_MULTIPLE
            type = "*/*"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        })
    }
    private val qrScanner = registerForActivityResult(io.github.g00fy2.quickie.ScanCustomCode()) { result ->
        when (result) {
            is io.github.g00fy2.quickie.QRResult.QRSuccess -> {
                val uri = result.content.rawValue
                android.util.Log.i("BinderClip", "Pairing QR scanned successfully")
                if (!uri.isNullOrBlank()) {
                    pair(uri)
                }
            }
            is io.github.g00fy2.quickie.QRResult.QRUserCanceled -> {
                android.util.Log.d("BinderClip", "QR Scan cancelled by user")
            }
            is io.github.g00fy2.quickie.QRResult.QRMissingPermission -> {
                android.util.Log.w("BinderClip", "Camera permission missing for scanner")
                requestCamera.launch(Manifest.permission.CAMERA)
            }
            is io.github.g00fy2.quickie.QRResult.QRError -> {
                android.util.Log.e("BinderClip", "QR Scan error", result.exception)
                Toast.makeText(this, R.string.scan_error, Toast.LENGTH_SHORT).show()
            }
        }
    }
    private val requestCamera = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        permissionRevision += 1
        if (granted) scan()
    }
    private val requestNotifications =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { permissionRevision += 1 }
    private val requestBluetooth =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { permissionRevision += 1 }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        check(packageName == AppProfile.current.applicationId)
        DiagnosticLog.initialize(this)
        ShizukuAccess.initialize(this)
        startService(BinderClipService.ACTION_START)
        // Only on a fresh launch: a recreated activity would otherwise replay the same link.
        if (savedInstanceState == null) intent?.dataString?.let(::offerPairingLink)
        setContent {
            BinderClipTheme {
                val state by AppRuntime.state.collectAsState()
                val revision = permissionRevision
                val notificationsGranted =
                    Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                val bluetoothGranted = if (Build.VERSION.SDK_INT >= 31) {
                    checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED &&
                    checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED
                } else {
                    true
                }
                var showBluetoothGuide by remember { mutableStateOf(false) }
                DisposableEffect(Unit) {
                    startService(BinderClipService.ACTION_UI_VISIBLE, visible = true)
                    onDispose { startService(BinderClipService.ACTION_UI_VISIBLE, visible = false) }
                }
                BinderClipScreen(
                    state = state,
                    notificationsGranted = notificationsGranted,
                    bluetoothGranted = bluetoothGranted,
                    permissionRevision = revision,
                    onScan = ::scan,
                    onRequestNotifications = { if (Build.VERSION.SDK_INT >= 33) requestNotifications.launch(Manifest.permission.POST_NOTIFICATIONS) },
                    onSend = { startService(BinderClipService.ACTION_SEND_CURRENT) },
                    onOpenMacTab = ::openMacTab,
                    openingMacTab = macTabReceiver != null,
                    onSendFile = { chooseFiles.launch(arrayOf("*/*")) },
                    onCancelTransfer = { id ->
                        ContextCompat.startForegroundService(this, Intent(this, BinderClipService::class.java)
                            .setAction(BinderClipService.ACTION_CANCEL_TRANSFER)
                            .putExtra(BinderClipService.EXTRA_TRANSFER_ID, id))
                    },
                    onRetryTransfer = { id ->
                        ContextCompat.startForegroundService(this, Intent(this, BinderClipService::class.java)
                            .setAction(BinderClipService.ACTION_RETRY_TRANSFER)
                            .putExtra(BinderClipService.EXTRA_TRANSFER_ID, id))
                    },
                    onAutoApplyClipboard = { enabled -> startService(BinderClipService.ACTION_AUTO_APPLY_CLIPBOARD, enabled = enabled) },
                    onCopyShared = { startService(BinderClipService.ACTION_COPY_SHARED_TEXT) },
                    onCopy = { startService(BinderClipService.ACTION_COPY_PENDING) },
                    onCheckCapture = {
                        ShizukuAccess.refresh()
                        startService(BinderClipService.ACTION_REFRESH_CAPABILITIES)
                    },
                    onReconnect = { startService(BinderClipService.ACTION_SEARCH_RECONNECT) },
                    onToggleBtFallback = { enabled ->
                        startService(
                            BinderClipService.ACTION_SET_BT_FALLBACK,
                            enabled = enabled
                        )
                    },
                    onToggleAutostart = { enabled ->
                        startService(
                            BinderClipService.ACTION_SET_AUTOSTART,
                            enabled = enabled
                        )
                    },
                    onTogglePhoneFiles = { enabled ->
                        startService(BinderClipService.ACTION_SET_PHONE_FILES, enabled = enabled)
                        // Browsing needs "All files access"; take the user there right away.
                        if (enabled && !android.os.Environment.isExternalStorageManager()) openAllFilesAccess()
                    },
                    onAllowPhoneFiles = { openAllFilesAccess() },
                    onRequestBluetooth = {
                        if (Build.VERSION.SDK_INT >= 31) {
                            val perms = arrayOf(
                                Manifest.permission.BLUETOOTH_CONNECT,
                                Manifest.permission.BLUETOOTH_SCAN
                            )
                            val anyRationale = perms.any { shouldShowRequestPermissionRationale(it) }
                            if (anyRationale) {
                                showBluetoothGuide = true
                            } else if (bluetoothGranted) {
                                startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                            } else {
                                requestBluetooth.launch(perms)
                            }
                        } else {
                            startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        }
                    },
                    onRemove = { id -> startService(BinderClipService.ACTION_REMOVE_MEMBER, memberId = id) },
                    onUpdateDeviceName = { memberId, name ->
                        startService(
                            BinderClipService.ACTION_UPDATE_DEVICE_NAME,
                            memberId = memberId,
                            deviceName = name
                        )
                    },
                    onRefresh = { startService(BinderClipService.ACTION_SEARCH_RECONNECT) },
                )
                pendingInvite?.let { (uri, info) ->
                    val current = remember(info) { DeviceStore(this@MainActivity).peer }
                    PairingConfirmDialog(
                        info = info,
                        replacing = current?.takeIf { it.deviceId != info.deviceId }?.name,
                        onConfirm = { pendingInvite = null; pair(uri) },
                        onDismiss = { pendingInvite = null },
                    )
                }
                if (showBluetoothGuide) {
                    AlertDialog(
                        onDismissRequest = { showBluetoothGuide = false },
                        title = { Text(stringResource(R.string.bt_guide_dialog_title)) },
                        text = {
                            Text(stringResource(R.string.bt_guide_dialog_text))
                        },
                        confirmButton = {
                            Button(onClick = {
                                showBluetoothGuide = false
                                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                    data = Uri.fromParts("package", packageName, null)
                                }
                                startActivity(intent)
                            }) {
                                Text(stringResource(R.string.open_settings))
                            }
                        },
                        dismissButton = {
                            TextButton(onClick = { showBluetoothGuide = false }) {
                                Text(stringResource(R.string.cancel))
                            }
                        }
                    )
                }
            }
        }
    }

    /** The system page for this app's "All files access"; some devices only offer the general list. */
    private fun openAllFilesAccess() {
        val specific = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName"))
        try {
            startActivity(specific)
        } catch (_: android.content.ActivityNotFoundException) {
            runCatching { startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)) }
        }
    }

    override fun onResume() {
        super.onResume()
        permissionRevision += 1
        ShizukuAccess.refresh()
        startService(BinderClipService.ACTION_REFRESH_CAPABILITIES)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.dataString?.let(::offerPairingLink)
    }

    /** Deep links can be triggered by any web page, so they need explicit consent before they
     *  replace the current pairing. QR scans are already a deliberate user action. */
    private fun offerPairingLink(uri: String) {
        if (!uri.startsWith(AppProfile.current.pairingScheme + "://")) return
        val info = SyncProtocol.parsePairingUrl(uri)
        if (info == null) {
            Toast.makeText(this, R.string.pair_invalid_code, Toast.LENGTH_SHORT).show()
            return
        }
        pendingInvite = uri to info
    }

    private fun scan() {
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            qrScanner.launch(
                io.github.g00fy2.quickie.config.ScannerConfig.build {
                    setBarcodeFormats(listOf(io.github.g00fy2.quickie.config.BarcodeFormat.FORMAT_QR_CODE))
                    setShowTorchToggle(true)
                    setShowCloseButton(true)
                    setKeepScreenOn(true)
                }
            )
        } else {
            requestCamera.launch(Manifest.permission.CAMERA)
        }
    }

    private fun pair(uri: String) {
        android.util.Log.i("BinderClip", "Pairing invitation received")
        val macName = SyncProtocol.parsePairingUrl(uri)?.deviceName
        Toast.makeText(this, macName ?: getString(R.string.pair_connecting), Toast.LENGTH_SHORT).show()
        ContextCompat.startForegroundService(
            this,
            Intent(this, BinderClipService::class.java).setAction(BinderClipService.ACTION_PAIR)
                .putExtra(BinderClipService.EXTRA_URI, uri)
        )
    }

    override fun onPause() {
        macTabReceiver = null
        super.onPause()
    }

    private fun openMacTab() {
        if (macTabReceiver != null) return
        val receiver = object : ResultReceiver(Handler(Looper.getMainLooper())) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                if (macTabReceiver !== this) return
                macTabReceiver = null
                val url = resultData?.getString(BinderClipService.EXTRA_MAC_TAB_URL)
                if (resultCode != 0 || url == null || !WebLinks.isWebUrl(url)) {
                    val message = if (resultCode != 0) resultCode else R.string.mac_tab_unavailable
                    Toast.makeText(this@MainActivity, message, Toast.LENGTH_SHORT).show()
                    return
                }
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
                } catch (_: ActivityNotFoundException) {
                    Toast.makeText(this@MainActivity, R.string.mac_tab_no_browser, Toast.LENGTH_SHORT).show()
                }
            }
        }
        macTabReceiver = receiver
        ContextCompat.startForegroundService(this, Intent(this, BinderClipService::class.java)
            .setAction(BinderClipService.ACTION_OPEN_MAC_TAB)
            .putExtra(BinderClipService.EXTRA_MAC_TAB_RECEIVER, receiver))
    }

    private fun startService(
        action: String,
        visible: Boolean? = null,
        enabled: Boolean? = null,
        hidden: Boolean? = null,
        memberId: String? = null,
        deviceName: String? = null,
    ) {
        ContextCompat.startForegroundService(this, Intent(this, BinderClipService::class.java).setAction(action).also {
            if (visible != null) it.putExtra("visible", visible)
            if (enabled != null) it.putExtra("enabled", enabled)
            if (hidden != null) it.putExtra("hidden", hidden)
            if (memberId != null) it.putExtra(BinderClipService.EXTRA_MEMBER_ID, memberId)
            if (deviceName != null) it.putExtra(BinderClipService.EXTRA_DEVICE_NAME, deviceName)
        })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun BinderClipScreen(
    state: AppState,
    notificationsGranted: Boolean,
    bluetoothGranted: Boolean,
    permissionRevision: Int,
    onScan: () -> Unit,
    onRequestNotifications: () -> Unit,
    onSend: () -> Unit,
    onOpenMacTab: () -> Unit = {},
    openingMacTab: Boolean = false,
    onSendFile: () -> Unit,
    onCancelTransfer: (String) -> Unit,
    onRetryTransfer: (String) -> Unit = {},
    onAutoApplyClipboard: (Boolean) -> Unit = {},
    onCopy: () -> Unit,
    onCopyShared: () -> Unit = {},
    onReconnect: () -> Unit,
    onToggleBtFallback: (Boolean) -> Unit,
    onToggleAutostart: (Boolean) -> Unit = {},
    onTogglePhoneFiles: (Boolean) -> Unit = {},
    onAllowPhoneFiles: () -> Unit = {},
    onRequestBluetooth: () -> Unit,
    onRemove: (String) -> Unit,
    onUpdateDeviceName: (String?, String?) -> Unit,
    onRefresh: () -> Unit,
    onCheckCapture: () -> Unit = {},
) {
    val context = LocalContext.current
    var selectedDevice by remember { mutableStateOf<RememberedPeer?>(null) }
    var screen by rememberSaveable { mutableStateOf(Screen.Home) }
    var showSetup by rememberSaveable { mutableStateOf(false) }
    val screenState = rememberSaveableStateHolder()
    var showLogs by remember { mutableStateOf(false) }
    val diagnosticEvents by DiagnosticLog.events.collectAsState()
    permissionRevision.hashCode()

    val missingPermissions = buildList {
        if (!notificationsGranted) add(
            PermissionNeed(
                R.string.perm_notifications,
                R.string.perm_notifications_desc,
                Icons.Outlined.Notifications,
                onRequestNotifications
            )
        )
        if (!bluetoothGranted) add(
            PermissionNeed(
                R.string.perm_bluetooth,
                R.string.perm_bluetooth_desc,
                Icons.Outlined.Settings,
                onRequestBluetooth
            )
        )
    }

    LaunchedEffect(bluetoothGranted, state.btFallbackEnabled) {
        if (state.btFallbackEnabled && !bluetoothGranted) onToggleBtFallback(false)
    }
    var visibleTransfer by remember { mutableStateOf<TransferProgress?>(null) }
    var hiddenTransferId by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(state.transferRevision, hiddenTransferId) {
        if (state.transferProgress?.transferId != null && state.transferProgress.transferId == hiddenTransferId) {
            visibleTransfer = null
            return@LaunchedEffect
        }
        if (state.transferProgress?.isSuccess == true) {
            val remaining = 3000 - (android.os.SystemClock.elapsedRealtime() - state.transferUpdatedAtMs)
            visibleTransfer = state.transferProgress.takeIf { remaining > 0 }
            if (remaining > 0) delay(remaining)
            visibleTransfer = null
        } else visibleTransfer = state.transferProgress
    }
    val updater = remember { AppUpdater(context) }
    var availableUpdate by remember { mutableStateOf<AppRelease?>(null) }
    var isDownloadingUpdate by remember { mutableStateOf(false) }
    var downloadPercent by remember { mutableIntStateOf(0) }
    val updateScope = rememberCoroutineScope()
    val upToDateMessage = stringResource(R.string.update_up_to_date, BuildConfig.VERSION_NAME)
    val updateErrorMessage = stringResource(R.string.update_error)

    fun checkUpdates(manual: Boolean = false) {
        updateScope.launch {
            val release = updater.checkForUpdate(force = manual)
            if (release != null) {
                availableUpdate = release
            } else if (manual) {
                Toast.makeText(context, upToDateMessage, Toast.LENGTH_SHORT).show()
            }
        }
    }

    LaunchedEffect(Unit) {
        checkUpdates(manual = false)
    }

    BackHandler(enabled = showSetup || screen != Screen.Home) {
        if (showSetup) showSetup = false else screen = Screen.Home
    }
    if (showSetup) {
        SetupScreen(state, onBack = { showSetup = false }, onCheckAgain = onCheckCapture)
    } else {
        Scaffold(
            topBar = {
                TopAppBar(title = {
                    if (screen == Screen.Home) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Surface(
                                color = Ink,
                                contentColor = OnInk,
                                shape = MaterialTheme.shapes.small,
                                modifier = Modifier.size(34.dp),
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    Icon(painterResource(R.drawable.ic_binder_clip), null, Modifier.size(17.dp))
                                }
                            }
                            Text(AppProfile.current.displayName, style = MaterialTheme.typography.titleLarge)
                        }
                    } else {
                        Text(stringResource(screen.label), style = MaterialTheme.typography.titleLarge)
                    }
                })
            },
            bottomBar = {
                NavigationBar(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                    Screen.entries.forEach { destination ->
                        val icon = when (destination) {
                            Screen.Home -> Icons.Outlined.ContentPaste
                            Screen.Transfers -> Icons.Outlined.FolderOpen
                            Screen.Settings -> Icons.Outlined.Settings
                        }
                        NavigationBarItem(
                            selected = screen == destination,
                            onClick = { screen = destination },
                            icon = { Icon(icon, contentDescription = null) },
                            label = { Text(stringResource(destination.label)) },
                        )
                    }
                }
            },
        ) { insets ->
            Box(Modifier.fillMaxSize().padding(insets).consumeWindowInsets(insets)) {
                screenState.SaveableStateProvider(screen.name) {
                    when (screen) {
                        Screen.Home -> HomeScreen(
                            state = state,
                            visibleTransfer = visibleTransfer,
                            onDismissTransfer = { progress ->
                                if (progress.isBusy || progress.canCancel) hiddenTransferId = progress.transferId
                                visibleTransfer = null
                            },
                            onCancelTransfer = onCancelTransfer,
                            onScan = onScan,
                            onSend = onSend,
                            onOpenMacTab = onOpenMacTab,
                            openingMacTab = openingMacTab,
                            onSendFile = onSendFile,
                            onCopy = onCopy,
                            onCopyShared = onCopyShared,
                            onRefresh = onRefresh,
                            onReconnect = onReconnect,
                            onManage = { selectedDevice = it },
                            onOpenSetup = { showSetup = true },
                        )
                        Screen.Transfers -> TransfersScreen(state, onSendFile, onRetryTransfer, onCancelTransfer)
                        Screen.Settings -> SettingsScreen(
                            state = state,
                            bluetoothGranted = bluetoothGranted,
                            missingPermissions = missingPermissions,
                            onToggleBtFallback = onToggleBtFallback,
                            onToggleAutostart = onToggleAutostart,
                            onTogglePhoneFiles = onTogglePhoneFiles,
                            onAllowPhoneFiles = onAllowPhoneFiles,
                            onAutoApplyClipboard = onAutoApplyClipboard,
                            onRequestBluetooth = onRequestBluetooth,
                            onOpenSetup = { showSetup = true },
                            onScan = onScan,
                            onShowLogs = { showLogs = true },
                            onCheckUpdates = { checkUpdates(manual = true) },
                        )
                    }
                }
            }
        }
    }

    // ModalBottomSheet for paired device options (eliminates nested alert dialogs)
    selectedDevice?.let { target ->
        val sheetState = rememberBottomSheetState(initialValue = SheetValue.Hidden)
        ModalBottomSheet(
            onDismissRequest = { selectedDevice = null },
            sheetState = sheetState,
            shape = MaterialTheme.shapes.extraLarge,
            dragHandle = { BottomSheetDefaults.DragHandle() },
        ) {
            DeviceDetailsBottomSheet(
                device = target,
                state = state,
                onRename = { newName ->
                    onUpdateDeviceName(target.deviceId, newName)
                    selectedDevice = null
                },
                onUnpair = {
                    onRemove(target.deviceId)
                    selectedDevice = null
                },
            )
        }
    }

    if (showLogs) {
        var logQuery by remember { mutableStateOf("") }
        var selectedFilter by remember { mutableStateOf<DiagnosticLevel?>(null) }
        var confirmClearLogs by remember { mutableStateOf(false) }
        val filteredEvents = remember(diagnosticEvents, logQuery, selectedFilter) {
            diagnosticEvents.filter { event ->
                (selectedFilter == null || event.level == selectedFilter) &&
                        (logQuery.isBlank() || event.message.contains(logQuery, ignoreCase = true))
            }
        }
        val displayedEvents = remember(filteredEvents) { filteredEvents.takeLast(500).asReversed() }
        val logScroll = rememberScrollState()
        if (confirmClearLogs) {
            AlertDialog(
                onDismissRequest = { confirmClearLogs = false },
                title = { Text(stringResource(R.string.clear_logs_confirm_title)) },
                text = { Text(stringResource(R.string.clear_logs_confirm_message)) },
                confirmButton = {
                    TextButton(onClick = {
                        DiagnosticLog.clear()
                        confirmClearLogs = false
                    }) { Text(stringResource(R.string.clear)) }
                },
                dismissButton = {
                    TextButton(onClick = { confirmClearLogs = false }) { Text(stringResource(R.string.cancel)) }
                },
            )
        }
        AlertDialog(
            onDismissRequest = { showLogs = false },
            title = {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(stringResource(R.string.logs_title, filteredEvents.size))
                    IconButton(onClick = { confirmClearLogs = true }) {
                        Icon(
                            Icons.Outlined.DeleteOutline,
                            contentDescription = stringResource(R.string.clear),
                        )
                    }
                }
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    OutlinedTextField(
                        value = logQuery,
                        onValueChange = { logQuery = it },
                        modifier = Modifier.fillMaxWidth(),
                        placeholder = { Text(stringResource(R.string.logs_search_placeholder), style = MaterialTheme.typography.bodyMedium) },
                        leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = stringResource(R.string.search)) },
                        trailingIcon = {
                            if (logQuery.isNotEmpty()) {
                                IconButton(onClick = { logQuery = "" }) {
                                    Icon(Icons.Outlined.Close, contentDescription = stringResource(R.string.clear))
                                }
                            }
                        },
                        singleLine = true,
                    )
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        FilterChip(
                            selected = selectedFilter == null,
                            onClick = { selectedFilter = null },
                            label = { Text(stringResource(R.string.filter_all)) },
                        )
                        FilterChip(
                            selected = selectedFilter == DiagnosticLevel.Info,
                            onClick = {
                                selectedFilter =
                                    if (selectedFilter == DiagnosticLevel.Info) null else DiagnosticLevel.Info
                            },
                            label = { Text(stringResource(R.string.filter_info)) },
                        )
                        FilterChip(
                            selected = selectedFilter == DiagnosticLevel.Warning,
                            onClick = {
                                selectedFilter =
                                    if (selectedFilter == DiagnosticLevel.Warning) null else DiagnosticLevel.Warning
                            },
                            label = { Text(stringResource(R.string.filter_warning)) },
                        )
                        FilterChip(
                            selected = selectedFilter == DiagnosticLevel.Error,
                            onClick = {
                                selectedFilter =
                                    if (selectedFilter == DiagnosticLevel.Error) null else DiagnosticLevel.Error
                            },
                            label = { Text(stringResource(R.string.filter_error)) },
                        )
                    }
                    if (filteredEvents.isEmpty()) {
                        Box(
                            modifier = Modifier.fillMaxWidth().height(140.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                if (logQuery.isBlank()) stringResource(R.string.no_events_yet) else stringResource(R.string.no_matching_events),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    } else {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(360.dp)
                                .verticalScroll(logScroll),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            displayedEvents.forEach { event ->
                                Text(
                                    "${
                                        DateFormat.getTimeInstance(DateFormat.MEDIUM).format(Date(event.timestamp))
                                    } - ${event.message}",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = when (event.level) {
                                        DiagnosticLevel.Error -> MaterialTheme.colorScheme.error
                                        DiagnosticLevel.Warning -> MaterialTheme.colorScheme.onSurfaceVariant
                                        DiagnosticLevel.Info -> MaterialTheme.colorScheme.onSurface
                                    },
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { showLogs = false }) { Text(stringResource(R.string.close)) } },
        )
    }
    availableUpdate?.let { release ->
        AlertDialog(
            onDismissRequest = {
                if (!isDownloadingUpdate) availableUpdate = null
            },
            icon = {
                Icon(Icons.Outlined.SystemUpdate, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
            },
            title = {
                Text(stringResource(R.string.update_available))
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (isDownloadingUpdate) {
                        Text(stringResource(R.string.update_downloading, downloadPercent))
                        LinearProgressIndicator(
                            progress = { downloadPercent / 100f },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    } else {
                        Text(stringResource(R.string.update_message, release.versionName))
                        release.releaseNotes?.let { notes ->
                            Text(
                                notes,
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 6,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            },
            confirmButton = {
                if (!isDownloadingUpdate) {
                    TextButton(onClick = {
                        updateScope.launch {
                            if (!updater.canRequestPackageInstalls()) {
                                updater.requestInstallPermissionIntent()?.let { context.startActivity(it) }
                                return@launch
                            }
                            isDownloadingUpdate = true
                            val file = updater.downloadApk(release) { percent ->
                                downloadPercent = percent
                            }
                            isDownloadingUpdate = false
                            if (file != null && file.exists()) {
                                availableUpdate = null
                                updater.installApk(file)
                            } else {
                                Toast.makeText(context, updateErrorMessage, Toast.LENGTH_SHORT).show()
                            }
                        }
                    }) {
                        Text(stringResource(R.string.update_button))
                    }
                }
            },
            dismissButton = {
                if (!isDownloadingUpdate) {
                    TextButton(onClick = { availableUpdate = null }) {
                        Text(stringResource(R.string.update_later))
                    }
                }
            },
        )
    }
}

@Composable
private fun DeviceDetailsBottomSheet(
    device: RememberedPeer,
    state: AppState,
    onRename: (String) -> Unit,
    onUnpair: () -> Unit,
) {
    var renameInput by remember { mutableStateOf(device.name) }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // Device Title Header
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Surface(
                shape = RoundedCornerShape(8.dp),
                color = MaterialTheme.colorScheme.primaryContainer,
                modifier = Modifier.size(44.dp),
            ) {
                Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxSize()) {
                    Icon(
                        if (device.platform == "macOS") Icons.Outlined.LaptopMac else Icons.Outlined.Android,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onPrimaryContainer,
                        modifier = Modifier.size(24.dp),
                    )
                }
            }
            Column {
                Text(
                    device.name,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    if (device.connected) stringResource(R.string.status_connected) else stringResource(R.string.offline),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        HorizontalDivider()

        // Connection Details block
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                stringResource(R.string.device_details),
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.primary,
            )
            val transportLabel = if (device.connected) {
                when (state.transportType) {
                    TransportType.BLUETOOTH -> stringResource(R.string.status_connected_bluetooth)
                    TransportType.MESH -> stringResource(R.string.status_connected_mesh)
                    TransportType.LAN -> stringResource(R.string.status_connected_lan)
                    TransportType.NONE -> stringResource(R.string.status_connected)
                }
            } else stringResource(R.string.offline)
            Text(
                transportLabel,
                style = MaterialTheme.typography.bodyMedium,
            )
            val ipText = if (device.connected && state.transportType == TransportType.BLUETOOTH) {
                stringResource(R.string.transport_bt_label)
            } else {
                stringResource(R.string.ip_label, device.host.takeIf { it.isNotBlank() } ?: stringResource(R.string.ip_unavailable))
            }
            Text(
                ipText,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }

        HorizontalDivider()

        // Inline Rename
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(
                value = renameInput,
                onValueChange = { renameInput = it },
                label = { Text(stringResource(R.string.device_rename_title)) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            if (renameInput.isNotBlank() && renameInput.trim() != device.name) {
                Button(
                    onClick = { onRename(renameInput.trim()) },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(stringResource(R.string.save))
                }
            }
        }

        // Direct Unpair action
        OutlinedButton(
            onClick = onUnpair,
            colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 16.dp),
        ) {
            Icon(Icons.Outlined.DeleteOutline, contentDescription = null, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(8.dp))
            Text(stringResource(R.string.unpair_device))
        }
    }
}

internal data class PermissionNeed(
    @StringRes val title: Int,
    @StringRes val summary: Int,
    val icon: androidx.compose.ui.graphics.vector.ImageVector,
    val onClick: () -> Unit,
)

@Composable
private fun PairingConfirmDialog(info: PairingInfo, replacing: String?, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.pair_confirm_title, info.deviceName)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.pair_confirm_message))
                if (info.endpoints.isNotEmpty()) {
                    Text(info.endpoints.joinToString("\n"), style = MaterialTheme.typography.bodySmall)
                }
                replacing?.let { Text(stringResource(R.string.pair_confirm_replace, it), color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { Button(onClick = onConfirm) { Text(stringResource(R.string.pair_confirm_action)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } },
    )
}
