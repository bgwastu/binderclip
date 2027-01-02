package net.wastu.binderclip

import androidx.compose.material.icons.automirrored.filled.ArrowBack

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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SystemUpdate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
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
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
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
        if (savedInstanceState == null) {
            if (intent?.getBooleanExtra(ClipboardTileService.EXTRA_SEND_ON_OPEN, false) == true) {
                window.decorView.post { startService(BinderClipService.ACTION_SEND_CURRENT) }
            }
            intent?.dataString?.let(::offerPairingLink)
        }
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
                    onToggleCleanLinks = { enabled ->
                        startService(BinderClipService.ACTION_SET_CLEAN_LINKS, enabled = enabled)
                    },
                    onToggleStripImageMetadata = { enabled ->
                        startService(BinderClipService.ACTION_SET_STRIP_IMAGE_METADATA, enabled = enabled)
                    },
                    onToggleAutoClearSecrets = { enabled ->
                        startService(BinderClipService.ACTION_SET_AUTO_CLEAR_SECRETS, enabled = enabled)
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
        if (intent.getBooleanExtra(ClipboardTileService.EXTRA_SEND_ON_OPEN, false)) {
            window.decorView.post { startService(BinderClipService.ACTION_SEND_CURRENT) }
        }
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
    onToggleCleanLinks: (Boolean) -> Unit = {},
    onToggleStripImageMetadata: (Boolean) -> Unit = {},
    onToggleAutoClearSecrets: (Boolean) -> Unit = {},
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
                            onToggleCleanLinks = onToggleCleanLinks,
                            onToggleStripImageMetadata = onToggleStripImageMetadata,
                            onToggleAutoClearSecrets = onToggleAutoClearSecrets,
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
        SettingsSheet(onDismiss = { showLogs = false }) {
            LogsSheet(diagnosticEvents = diagnosticEvents)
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

internal data class PermissionNeed(
    @StringRes val title: Int,
    @StringRes val summary: Int,
    val icon: androidx.compose.ui.graphics.vector.ImageVector,
    val onClick: () -> Unit,
)
