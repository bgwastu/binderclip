package net.wastu.binderclip

import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester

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
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.clickable
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.LaptopMac
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SystemUpdate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.launch
import net.wastu.binderclip.shizuku.ShizukuAccess

class MainActivity : AppCompatActivity() {
    private var permissionRevision by mutableIntStateOf(0)
    internal var tabs by mutableStateOf(emptyList<MacPage>())
    private var macTabReceiver by mutableStateOf<ResultReceiver?>(null)
    /** A pairing link from outside the app (browser, chat) waiting for the user to confirm. */
    private var pendingInvite by mutableStateOf<Pair<String, PairingInfo>?>(null)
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
    private val requestWifiName =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            permissionRevision += 1
            startService(BinderClipService.ACTION_UI_VISIBLE, visible = true)
        }
    private val requestBluetooth =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
            permissionRevision += 1
            if (grants.isNotEmpty() && grants.values.all { it }) {
                startService(BinderClipService.ACTION_SET_BT_FALLBACK, enabled = true)
            }
        }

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
                if (tabs.isNotEmpty()) {
                    SettingsSheet(onDismiss = { tabs = emptyList(); macTabReceiver = null }) {
                        TabList(tabs, macTabReceiver != null, ::openMacTab) { page ->
                            tabs = emptyList()
                            macTabReceiver = null
                            openPage(page.url)
                        }
                    }
                }
                val revision = permissionRevision
                LaunchedEffect(state.peer?.connected, state.phoneOnWifi, revision) {
                    if (state.peer?.connected != true || !state.phoneOnWifi ||
                        !lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED)) return@LaunchedEffect
                    val prefs = getPreferences(MODE_PRIVATE)
                    if (prefs.getBoolean("wifiPermissionRequested", false)) return@LaunchedEffect
                    prefs.edit().putBoolean("wifiPermissionRequested", true).apply()
                    if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                        requestWifiName.launch(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION))
                    }
                }
                val notificationsGranted =
                    Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                val bluetoothGranted = if (Build.VERSION.SDK_INT >= 31) {
                    checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED &&
                    checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED
                } else {
                    true
                }
                var showBluetoothGuide by remember { mutableStateOf(false) }
                BinderClipScreen(
                    state = state,
                    notificationsGranted = notificationsGranted,
                    bluetoothGranted = bluetoothGranted,
                    permissionRevision = revision,
                    onScan = ::scan,
                    onRequestNotifications = { if (Build.VERSION.SDK_INT >= 33) requestNotifications.launch(Manifest.permission.POST_NOTIFICATIONS) },
                    onSend = { startService(BinderClipService.ACTION_SEND_CURRENT) },
                    onLockMac = { startService(BinderClipService.ACTION_LOCK_MAC) },
                    onOpenMacTab = ::openMacTab,
                    openingMacTab = macTabReceiver != null,
                    onCopyShared = { startService(BinderClipService.ACTION_COPY_SHARED_TEXT) },
                    onCopy = { startService(BinderClipService.ACTION_COPY_PENDING) },
                    onCheckCapture = {
                        ShizukuAccess.refresh()
                        startService(BinderClipService.ACTION_REFRESH_CAPABILITIES)
                    },
                    onReconnect = { startService(BinderClipService.ACTION_SEARCH_RECONNECT) },
                    onHotspot = { startService(BinderClipService.ACTION_REMOTE_HOTSPOT, enabled = it) },
                    onToggleBtFallback = { enabled ->
                        startService(
                            BinderClipService.ACTION_SET_BT_FALLBACK,
                            enabled = enabled
                        )
                    },
                    onToggleNotificationSync = { enabled ->
                        startService(BinderClipService.ACTION_SET_NOTIFICATION_SYNC, enabled = enabled)
                    },
                    onSetNotificationMute = { pkg, muted ->
                        ContextCompat.startForegroundService(
                            this,
                            Intent(this, BinderClipService::class.java)
                                .setAction(BinderClipService.ACTION_SET_NOTIFICATION_MUTE)
                                .putExtra(BinderClipService.EXTRA_PACKAGE_NAME, pkg)
                                .putExtra(BinderClipService.EXTRA_MUTED, muted),
                        )
                    },
                    onOpenNotificationListenerSettings = {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                        if (intent.resolveActivity(packageManager) != null) startActivity(intent)
                        else startActivity(Intent(Settings.ACTION_SETTINGS))
                    },
                    onOpenAppInfo = {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                        })
                    },
                    onToggleAutostart = { enabled ->
                        startService(
                            BinderClipService.ACTION_SET_AUTOSTART,
                            enabled = enabled
                        )
                    },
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
                state.ringId?.let { id ->
                    AlertDialog(
                        onDismissRequest = {},
                        icon = { Icon(Icons.Outlined.Notifications, null) },
                        title = { Text(stringResource(R.string.phone_ringing)) },
                        confirmButton = {
                            Button(
                                modifier = Modifier.fillMaxWidth().heightIn(min = 60.dp),
                                onClick = {
                                    startService(Intent(this@MainActivity, BinderClipService::class.java)
                                        .setAction(BinderClipService.ACTION_STOP_RING).setIdentifier(id))
                                },
                            ) { Text(stringResource(R.string.stop_ring)) }
                        },
                    )
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        startService(BinderClipService.ACTION_UI_VISIBLE, visible = true)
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
        tabs = emptyList()
        startService(BinderClipService.ACTION_UI_VISIBLE, visible = false)
        super.onPause()
    }

    private fun openPage(url: String) {
        if (!WebLinks.isWebUrl(url)) return
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
        } catch (_: ActivityNotFoundException) {
            Toast.makeText(this, R.string.mac_tab_no_browser, Toast.LENGTH_SHORT).show()
        }
    }

    private fun openMacTab() {
        if (macTabReceiver != null) return
        val receiver = object : ResultReceiver(Handler(Looper.getMainLooper())) {
            override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
                if (macTabReceiver !== this) return
                macTabReceiver = null
                val url = resultData?.getString(BinderClipService.EXTRA_MAC_TAB_URL)
                if (resultCode == 0 && url?.startsWith("[") == true) {
                    val rows = org.json.JSONArray(url)
                    tabs = List(rows.length()) { index ->
                        val row = rows.getJSONObject(index)
                        MacPage(row.getString("url"), row.getString("title"), row.getString("browser"))
                    }
                    return
                }
                if (resultCode != 0 || url == null || !WebLinks.isWebUrl(url)) {
                    val message = if (resultCode != 0) resultCode else R.string.mac_tab_unavailable
                    Toast.makeText(this@MainActivity, message, Toast.LENGTH_SHORT).show()
                    return
                }
                openPage(url)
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
    onLockMac: () -> Unit = {},
    onOpenMacTab: () -> Unit = {},
    openingMacTab: Boolean = false,
    onCopy: () -> Unit,
    onCopyShared: () -> Unit = {},
    onReconnect: () -> Unit,
    onHotspot: (Boolean) -> Unit,
    onToggleBtFallback: (Boolean) -> Unit,
    onToggleNotificationSync: (Boolean) -> Unit = {},
    onSetNotificationMute: (String, Boolean) -> Unit = { _, _ -> },
    onOpenNotificationListenerSettings: () -> Unit = {},
    onOpenAppInfo: () -> Unit = {},
    onToggleAutostart: (Boolean) -> Unit = {},
    onRequestBluetooth: () -> Unit,
    onRemove: (String) -> Unit,
    onUpdateDeviceName: (String?, String?) -> Unit,
    onCheckCapture: () -> Unit = {},
) {
    val context = LocalContext.current
    var selectedDevice by remember { mutableStateOf<RememberedPeer?>(null) }
    var screen by rememberSaveable { mutableStateOf(Screen.Home) }
    var showSetup by rememberSaveable { mutableStateOf(false) }
    val screenState = rememberSaveableStateHolder()
    var showLogs by remember { mutableStateOf(false) }
    var showNotifGuide by remember { mutableStateOf(false) }
    var showNotifApps by remember { mutableStateOf(false) }
    val diagnosticEvents = if (showLogs) DiagnosticLog.events.collectAsState().value else emptyList()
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
        if (state.peer != null && !Settings.canDrawOverlays(context)) add(
            PermissionNeed(
                R.string.ring_overlay, R.string.ring_overlay_desc, Icons.Outlined.Notifications,
            ) {
                val intent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.fromParts("package", context.packageName, null))
                if (intent.resolveActivity(context.packageManager) != null) context.startActivity(intent)
                else context.startActivity(Intent(Settings.ACTION_SETTINGS))
            }
        )
        if (state.btFallbackEnabled && !bluetoothGranted) add(
            PermissionNeed(
                R.string.perm_bluetooth,
                R.string.perm_bluetooth_desc,
                Icons.Outlined.Settings,
                onRequestBluetooth
            )
        )
        if (state.peer != null && state.notificationSyncEnabled && !state.notificationListenerGranted) add(
            PermissionNeed(
                R.string.perm_notification_access,
                R.string.perm_notification_access_desc,
                Icons.Outlined.Notifications,
                { showNotifGuide = true }
            )
        )
    }


    val updater = remember { AppUpdater(context) }
    var availableUpdate by remember { mutableStateOf<AppRelease?>(null) }
    var isDownloadingUpdate by remember { mutableStateOf(false) }
    var downloadPercent by remember { mutableIntStateOf(0) }
    val updateScope = rememberCoroutineScope()
    val upToDateMessage = stringResource(R.string.update_up_to_date, BuildConfig.VERSION_NAME)
    val updateErrorMessage = stringResource(R.string.update_error)

    var checkingUpdates by remember { mutableStateOf(false) }

    fun checkUpdates(manual: Boolean = false) {
        if (checkingUpdates) return
        checkingUpdates = true
        updateScope.launch {
            try {
                val release = updater.checkForUpdate(force = manual)
                if (release != null) availableUpdate = release
                else if (manual) Toast.makeText(context, upToDateMessage, Toast.LENGTH_SHORT).show()
            } catch (_: java.io.IOException) {
                if (manual) Toast.makeText(context, updateErrorMessage, Toast.LENGTH_SHORT).show()
            } finally {
                checkingUpdates = false
            }
        }
    }

    LaunchedEffect(Unit) {
        checkUpdates(manual = false)
    }

    LaunchedEffect(state.peer == null) { if (state.peer == null) { screen = Screen.Home; showSetup = false } }
    BackHandler(enabled = showSetup || screen != Screen.Home) {
        if (showSetup) showSetup = false else screen = Screen.Home
    }
    if (showSetup) {
        SetupScreen(state, onBack = { showSetup = false }, onCheckAgain = onCheckCapture)
    } else {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(stringResource(screen.label)) },
                    navigationIcon = {
                        if (screen != Screen.Home) IconButton(onClick = { screen = Screen.Home }) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                        }
                    },
                    actions = {
                        if (screen == Screen.Home && state.peer != null) IconButton(onClick = { screen = Screen.Settings }) {
                            Icon(Icons.Outlined.Settings, stringResource(R.string.section_settings))
                        }
                    },
                )
            },
        ) { insets ->
            Box(Modifier.fillMaxSize().padding(insets).consumeWindowInsets(insets)) {
                screenState.SaveableStateProvider(screen.name) {
                    when (screen) {
                        Screen.Home -> HomeScreen(
                            state = state,
                            onScan = onScan,
                            onSend = onSend,
                            onLockMac = onLockMac,
                            onOpenMacTab = onOpenMacTab,
                            openingMacTab = openingMacTab,
                            onCopy = onCopy,
                            onCopyShared = onCopyShared,

                            onReconnect = onReconnect,

                        )
                        Screen.Settings -> SettingsScreen(
                            state = state,
                            bluetoothGranted = bluetoothGranted,
                            missingPermissions = missingPermissions,
                            onHotspot = onHotspot,
                            onToggleBtFallback = onToggleBtFallback,
                            onToggleNotificationSync = { enabled ->
                                if (enabled && !state.notificationListenerGranted) {
                                    onToggleNotificationSync(true)
                                    showNotifGuide = true
                                } else {
                                    onToggleNotificationSync(enabled)
                                }
                            },
                            onManageNotificationApps = { showNotifApps = true },
                            onToggleAutostart = onToggleAutostart,
                            onManage = { selectedDevice = it },
                            onRequestBluetooth = onRequestBluetooth,
                            onOpenSetup = { showSetup = true },
                            onShowLogs = { showLogs = true },
                            checkingUpdates = checkingUpdates,
                            onCheckUpdates = { checkUpdates(manual = true) },
                        )
                    }
                }
            }
        }
    }

    selectedDevice?.let { target ->
        SettingsSheet(onDismiss = { selectedDevice = null }) {
            DeviceDetailsBottomSheet(
                device = state.peer?.takeIf { it.deviceId == target.deviceId } ?: target,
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

    if (showNotifGuide) {
        AlertDialog(
            onDismissRequest = { showNotifGuide = false },
            icon = { Icon(Icons.Outlined.Notifications, null) },
            title = { Text(stringResource(R.string.notif_access_guide_title)) },
            text = { Text(stringResource(R.string.notif_access_guide_message)) },
            confirmButton = {
                TextButton(onClick = {
                    showNotifGuide = false
                    onOpenNotificationListenerSettings()
                }) { Text(stringResource(R.string.open_notification_access)) }
            },
            dismissButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    TextButton(onClick = {
                        showNotifGuide = false
                        onOpenAppInfo()
                    }) { Text(stringResource(R.string.open_app_info)) }
                    TextButton(onClick = { showNotifGuide = false }) {
                        Text(stringResource(R.string.cancel))
                    }
                }
            },
        )
    }
    if (showNotifApps) {
        SettingsSheet(onDismiss = { showNotifApps = false }) {
            ExcludedAppsSheet(
                mutedPackages = state.notificationMutedPackages,
                onToggle = onSetNotificationMute,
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
        val timeFormat = remember { DateFormat.getTimeInstance(DateFormat.MEDIUM) }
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
        SettingsSheet(onDismiss = { showLogs = false }) {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween) {
                    SectionTitle(stringResource(R.string.logs_title, filteredEvents.size))
                    IconButton(enabled = diagnosticEvents.isNotEmpty(), onClick = { confirmClearLogs = true }) {
                        Icon(Icons.Outlined.DeleteOutline, stringResource(R.string.clear))
                    }
                }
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
                    shape = MaterialTheme.shapes.large,
                )
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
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
                    LazyColumn(
                        modifier = Modifier.fillMaxWidth().heightIn(max = 420.dp),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        items(displayedEvents.size) { index ->
                            val event = displayedEvents[index]
                            Surface(
                                color = MaterialTheme.colorScheme.surfaceContainer,
                                shape = RoundedCornerShape(
                                    topStart = if (index == 0) 24.dp else 4.dp,
                                    topEnd = if (index == 0) 24.dp else 4.dp,
                                    bottomStart = if (index == displayedEvents.lastIndex) 24.dp else 4.dp,
                                    bottomEnd = if (index == displayedEvents.lastIndex) 24.dp else 4.dp,
                                ),
                            ) {
                                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) {
                                    Text(timeFormat.format(Date(event.timestamp)), style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    Text(event.message, style = MaterialTheme.typography.bodyMedium,
                                        color = if (event.level == DiagnosticLevel.Error) MaterialTheme.colorScheme.error
                                            else MaterialTheme.colorScheme.onSurface)
                                }
                            }
                        }
                    }
                }
            }
        }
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SettingsSheet(onDismiss: () -> Unit, dismissible: Boolean = true, content: @Composable () -> Unit) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetGesturesEnabled = dismissible,
        sheetState = rememberBottomSheetState(initialValue = SheetValue.Hidden, enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded)),
        containerColor = MaterialTheme.colorScheme.surface,
        dragHandle = { BottomSheetDefaults.DragHandle() },
    ) {
        Box(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 24.dp)) { content() }
    }
}

@Composable
private fun DeviceDetailsBottomSheet(
    device: RememberedPeer,
    state: AppState,
    onRename: (String) -> Unit,
    onUnpair: () -> Unit,
) {
    var editingName by remember(device.deviceId) { mutableStateOf(false) }
    if (editingName) {
        var name by remember { mutableStateOf(device.name) }
        val focus = remember { FocusRequester() }
        AlertDialog(
            onDismissRequest = { editingName = false },
            title = { Text(stringResource(R.string.device_rename_title)) },
            text = {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                    shape = MaterialTheme.shapes.large,
                    modifier = Modifier.fillMaxWidth().focusRequester(focus),
                )
                LaunchedEffect(Unit) { focus.requestFocus() }
            },
            confirmButton = {
                TextButton(
                    enabled = name.isNotBlank() && name.trim() != device.name,
                    onClick = { onRename(name.trim()) },
                ) { Text(stringResource(R.string.save)) }
            },
            dismissButton = {
                TextButton(onClick = { editingName = false }) { Text(stringResource(R.string.cancel)) }
            },
        )
    }
    var confirmUnpair by remember(device.deviceId) { mutableStateOf(false) }
    if (confirmUnpair) {
        AlertDialog(
            onDismissRequest = { confirmUnpair = false },
            title = { Text(stringResource(R.string.unpair_device)) },
            text = { Text(device.name) },
            confirmButton = {
                TextButton(onClick = onUnpair) {
                    Text(stringResource(R.string.unpair_device), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmUnpair = false }) { Text(stringResource(R.string.cancel)) }
            },
        )
    }
    val route = if (!device.connected) R.string.offline else when (state.transportType) {
        TransportType.BLUETOOTH -> R.string.status_connected_bluetooth
        TransportType.MESH -> R.string.status_connected_mesh
        TransportType.LAN -> R.string.status_connected_lan
        TransportType.NONE -> R.string.status_connected
    }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        SectionTitle(stringResource(R.string.device_details))
        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
            SegmentedListItem(
                shapes = ListItemDefaults.segmentedShapes(0, 2),
                colors = groupedListColors(),
                leadingContent = { Icon(Icons.Outlined.LaptopMac, null) },
                trailingContent = {
                    IconButton(onClick = { editingName = true }) {
                        Icon(Icons.Outlined.Edit, stringResource(R.string.device_rename_title))
                    }
                },
                supportingContent = {
                    Column {
                        Text(stringResource(route))
                        if (device.host.isNotBlank() && state.transportType != TransportType.BLUETOOTH) {
                            Text(stringResource(R.string.ip_label, device.host))
                        }
                    }
                },
            ) { Text(device.name) }
            SegmentedListItem(
                onClick = { confirmUnpair = true },
                shapes = ListItemDefaults.segmentedShapes(1, 2),
                colors = groupedListColors(),
                leadingContent = { Icon(Icons.Outlined.DeleteOutline, null, tint = MaterialTheme.colorScheme.error) },
            ) { Text(stringResource(R.string.unpair_device), color = MaterialTheme.colorScheme.error) }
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

internal data class MacPage(val url: String, val title: String, val browser: String) {
    val domain = Uri.parse(url).host.orEmpty().removePrefix("www.")
}

@Composable
private fun TabList(pages: List<MacPage>, loading: Boolean, refresh: () -> Unit, open: (MacPage) -> Unit) {
    var query by remember { mutableStateOf("") }
    val filtered = remember(query, pages) {
        pages.filter { it.title.contains(query, true) || it.domain.contains(query, true) }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            Text(stringResource(R.string.open_mac_tab),
                Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
            TextButton(enabled = !loading, onClick = refresh) { Text(stringResource(R.string.refresh_tabs)) }
        }
        if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (pages.size > 6) OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth(), singleLine = true,
            placeholder = { Text(stringResource(R.string.search)) })
        val multipleBrowsers = remember(pages) { pages.any { it.browser != pages.first().browser } }
        LazyColumn(Modifier.heightIn(max = 520.dp)) {
            items(filtered.size) { index ->
                val page = filtered[index]
                if (multipleBrowsers && filtered.getOrNull(index - 1)?.browser != page.browser) {
                    Text(page.browser, style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(top = 12.dp))
                }
                Row(Modifier.fillMaxWidth().clickable { open(page) }.padding(vertical = 12.dp),
                    verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    androidx.compose.material3.Surface(Modifier.size(40.dp), shape = MaterialTheme.shapes.medium,
                        color = MaterialTheme.colorScheme.secondaryContainer) {
                        Box(contentAlignment = androidx.compose.ui.Alignment.Center) {
                            Text(page.domain.take(1).uppercase(), style = MaterialTheme.typography.titleMedium)
                        }
                    }
                    Column {
                        Text(page.title.ifBlank { page.domain }, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            style = MaterialTheme.typography.titleSmall)
                        Text(page.domain, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        }
    }
}

private data class LaunchableApp(val packageName: String, val label: String)

@Composable
private fun ExcludedAppsSheet(mutedPackages: Set<String>, onToggle: (String, Boolean) -> Unit) {
    val context = LocalContext.current
    var query by remember { mutableStateOf("") }
    var apps by remember { mutableStateOf<List<LaunchableApp>?>(null) }
    LaunchedEffect(Unit) {
        val loaded = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val pm = context.packageManager
            val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            pm.queryIntentActivities(intent, 0)
                .mapNotNull { info ->
                    val pkg = info.activityInfo?.packageName ?: return@mapNotNull null
                    if (pkg == context.packageName) return@mapNotNull null
                    val label = runCatching { info.loadLabel(pm).toString() }.getOrDefault(pkg)
                    LaunchableApp(pkg, label)
                }
                .distinctBy { it.packageName }
                .sortedBy { it.label.lowercase() }
        }
        apps = loaded
    }
    val filtered = remember(apps, query) {
        apps.orEmpty().filter {
            query.isBlank() || it.label.contains(query, ignoreCase = true) || it.packageName.contains(query, ignoreCase = true)
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SectionTitle(stringResource(R.string.notif_excluded_apps))
        Text(stringResource(R.string.notif_excluded_apps_desc),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            modifier = Modifier.fillMaxWidth(),
            placeholder = { Text(stringResource(R.string.search)) },
            leadingIcon = { Icon(Icons.Outlined.Search, null) },
            singleLine = true,
            shape = MaterialTheme.shapes.large,
        )
        if (apps == null) {
            Box(Modifier.fillMaxWidth().height(120.dp), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp)
            }
        } else {
            LazyColumn(Modifier.heightIn(max = 420.dp)) {
                items(filtered.size) { index ->
                    val app = filtered[index]
                    val excluded = app.packageName in mutedPackages
                    Row(
                        Modifier.fillMaxWidth().clickable { onToggle(app.packageName, !excluded) }.padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Checkbox(checked = excluded, onCheckedChange = { onToggle(app.packageName, it) })
                        Column(Modifier.weight(1f)) {
                            Text(app.label, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                            Text(app.packageName, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }
    }
}
