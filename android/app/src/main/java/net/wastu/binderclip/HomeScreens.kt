package net.wastu.binderclip

import androidx.compose.material3.PlainTooltip
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.clickable
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.rounded.*
import androidx.compose.ui.geometry.*
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.KeyboardArrowDown

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Bluetooth
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Tab
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.SystemUpdate
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

internal enum class Screen(@param:StringRes val label: Int) {
    Home(R.string.binderclip_title), Settings(R.string.section_settings)
}

private val screenPadding = PaddingValues(horizontal = 24.dp, vertical = 16.dp)

@Composable
private fun DeviceIllustration(connected: Boolean) {
    val colors = MaterialTheme.colorScheme
    val tint by androidx.compose.animation.animateColorAsState(
        if (connected) colors.primary else colors.onSurfaceVariant, label = "connection")
    androidx.compose.foundation.Canvas(Modifier.size(204.dp, 146.dp)) {
        val stroke = androidx.compose.ui.graphics.drawscope.Stroke(3.dp.toPx())
        fun device(x: Int, y: Int, w: Int, h: Int, fill: Color) {
            val origin = Offset(x.dp.toPx(), y.dp.toPx())
            val size = Size(w.dp.toPx(), h.dp.toPx())
            val radius = CornerRadius(8.dp.toPx())
            drawRoundRect(fill, origin, size, radius)
            drawRoundRect(tint, origin, size, radius, style = stroke)
        }
        drawCircle(colors.secondaryContainer.copy(alpha = .42f), 71.dp.toPx())
        device(10, 38, 96, 64, colors.surface)
        drawLine(tint, Offset(4.dp.toPx(), 108.dp.toPx()), Offset(112.dp.toPx(), 108.dp.toPx()), 4.dp.toPx(), StrokeCap.Round)
        repeat(3) { drawCircle(tint.copy(alpha = if (connected) 1f else .35f), 2.5.dp.toPx(),
            Offset((118 + it * 12).dp.toPx(), 71.dp.toPx())) }
        device(154, 31, 42, 80, colors.surface)
        drawCircle(tint, 2.dp.toPx(), Offset(175.dp.toPx(), 39.dp.toPx()))
        if (connected) {
            drawLine(tint, Offset(46.dp.toPx(), 70.dp.toPx()), Offset(54.dp.toPx(), 78.dp.toPx()), 3.dp.toPx(), StrokeCap.Round)
            drawLine(tint, Offset(54.dp.toPx(), 78.dp.toPx()), Offset(70.dp.toPx(), 62.dp.toPx()), 3.dp.toPx(), StrokeCap.Round)
        }
    }
}

@Composable
internal fun HomeScreen(
    state: AppState,
    onScan: () -> Unit,
    onSend: () -> Unit,
    onLockMac: () -> Unit,
    onOpenMacTab: () -> Unit,
    openingMacTab: Boolean,
    onCopy: () -> Unit,
    onCopyShared: () -> Unit,
    onReconnect: () -> Unit,
) {
    val device = state.peer
    val connected = device?.connected == true
    val status = when {
        connected -> when (state.transportType) {
            TransportType.LAN -> R.string.status_connected_lan
            TransportType.MESH -> R.string.status_connected_mesh
            TransportType.BLUETOOTH -> R.string.status_connected_bluetooth
            TransportType.NONE -> R.string.status_connected
        }
        state.connectionPhase == ConnectionPhase.Connecting -> R.string.status_connecting
        state.connectionPhase == ConnectionPhase.Reconnecting -> R.string.status_reconnecting
        else -> R.string.offline
    }

    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        LazyColumn(
            modifier = Modifier.widthIn(max = 460.dp).fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            contentPadding = screenPadding,
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            item { DeviceIllustration(connected) }
            item {
                Text(device?.name ?: AppProfile.current.displayName, style = MaterialTheme.typography.headlineMedium,
                    textAlign = TextAlign.Center, modifier = Modifier.semantics { heading() })
            }
            item {
                if (connected) MacStatusRow(state, status)
                else Text(stringResource(if (device == null) R.string.welcome else status),
                    style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }.padding(bottom = 20.dp))
            }
            if (device == null) {
                item { Button(onClick = onScan, modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)) {
                    ActionLabel(Icons.Rounded.QrCodeScanner, R.string.scan_qr_to_pair)
                } }
            } else {
                if (connected) {
                    item { Button(onClick = onSend, modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)) {
                        ActionLabel(Icons.Rounded.ContentPaste, R.string.send_current_clipboard)
                    } }
                    if (state.macTabSupported) item {
                        FilledTonalButton(onClick = onOpenMacTab, enabled = !openingMacTab,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)) {
                            ActionLabel(Icons.Rounded.Tab,
                                if (openingMacTab) R.string.opening_mac_tab else R.string.browse_mac_tabs)
                        }
                    }
                } else item {
                    FilledTonalButton(onClick = onReconnect, enabled = state.connectionPhase != ConnectionPhase.Connecting,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)) {
                        ActionLabel(Icons.Rounded.Refresh, R.string.reconnect)
                    }
                }
                item {
                    val label = when (state.macLock) {
                        MacLockState.LOCKED -> R.string.mac_locked
                        MacLockState.LOCKING -> R.string.mac_locking
                        MacLockState.DENIED -> R.string.allow_lock_mac
                        MacLockState.UNKNOWN -> R.string.lock_unavailable
                        MacLockState.UNLOCKED -> R.string.lock_mac
                    }
                    FilledTonalButton(onClick = onLockMac, enabled = connected && state.macLock == MacLockState.UNLOCKED,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)) {
                        ActionLabel(Icons.Rounded.Lock, label)
                    }
                }
                if (state.pendingSharedText) item { CopyRow(R.string.shared_text_ready, 0, 1, onCopyShared) }
                if (state.pendingText || state.pendingImage) item {
                    CopyRow(if (state.pendingImage) R.string.image_ready_to_copy else R.string.text_ready_to_copy, 0, 1, onCopy)
                }
            }
        }
    }
}

@Composable
internal fun ActionLabel(icon: ImageVector, @StringRes label: Int) {
    Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp))
    Spacer(Modifier.width(8.dp))
    Text(stringResource(label))
}

@Composable
private fun CopyRow(@StringRes label: Int, index: Int, count: Int, onCopy: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    SegmentedListItem(
        shapes = ListItemDefaults.segmentedShapes(index, count),
        colors = ListItemDefaults.segmentedColors(containerColor = colors.primaryContainer, contentColor = colors.onPrimaryContainer),
        leadingContent = { Icon(Icons.Rounded.ContentPaste, null, tint = colors.onPrimaryContainer) },
        trailingContent = { FilledTonalButton(onClick = onCopy) { Text(stringResource(R.string.copy)) } },
        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
    ) { Text(stringResource(label)) }
}

@Composable
private fun MacStatusRow(state: AppState, @StringRes routeLabel: Int) {
    val mac = state.macStatus
    val route = when (state.transportType) {
        TransportType.BLUETOOTH -> Icons.Rounded.Bluetooth
        TransportType.MESH -> Icons.Rounded.Hub
        else -> Icons.Rounded.Lan
    }
    val network = when (mac?.network) {
        "wifi" -> Icons.Rounded.Wifi
        "wired" -> Icons.Rounded.SettingsEthernet
        "offline" -> Icons.Rounded.WifiOff
        "online" -> Icons.Rounded.Public
        else -> null
    }
    Row(Modifier.padding(bottom = 18.dp), verticalAlignment = Alignment.CenterVertically) {
        StatusSymbol(route, stringResource(routeLabel))
        if (network != null) {
            val label = stringResource(when (mac?.network) {
                "offline" -> R.string.offline
                "wired" -> R.string.wired
                "wifi" -> R.string.wifi
                else -> R.string.online
            })
            val value = if (mac?.network == "offline") label else mac?.ssid
            StatusSymbol(network, mac?.ssid ?: label, value, Modifier.weight(1f, fill = false))
        }
        if (mac != null && (mac.battery >= 0 || mac.charging)) {
            val icon = when {
                mac.charging -> Icons.Rounded.BatteryChargingFull
                mac.battery < 20 -> Icons.Rounded.BatteryAlert
                mac.battery < 50 -> Icons.Rounded.Battery2Bar
                mac.battery < 80 -> Icons.Rounded.Battery4Bar
                else -> Icons.Rounded.BatteryFull
            }
            StatusSymbol(icon, stringResource(if (mac.charging) R.string.charging else R.string.battery),
                mac.battery.takeIf { it >= 0 }?.let { java.text.NumberFormat.getPercentInstance().format(it / 100.0) })
        }
    }
}

@Composable
internal fun SettingsScreen(
    state: AppState,
    bluetoothGranted: Boolean,
    missingPermissions: List<PermissionNeed>,
    onHotspot: (Boolean) -> Unit,
    onToggleBtFallback: (Boolean) -> Unit,
    onToggleNotificationSync: (Boolean) -> Unit,
    onManageNotificationApps: () -> Unit,
    onToggleCleanLinks: (Boolean) -> Unit,
    onToggleStripImageMetadata: (Boolean) -> Unit,
    onToggleAutoClearSecrets: (Boolean) -> Unit,
    onToggleAutostart: (Boolean) -> Unit,
    onManage: (RememberedPeer) -> Unit,
    onRequestBluetooth: () -> Unit,
    onOpenSetup: () -> Unit,
    onShowLogs: () -> Unit,
    checkingUpdates: Boolean,
    onCheckUpdates: () -> Unit,
) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        LazyColumn(
            modifier = Modifier.widthIn(max = 640.dp).fillMaxWidth(),
            contentPadding = screenPadding,
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            item {
                state.peer?.let { peer ->
                    SegmentedListItem(onClick = { onManage(peer) }, shapes = ListItemDefaults.segmentedShapes(0, 1),
                        colors = groupedListColors(), leadingContent = { Icon(Icons.Rounded.LaptopMac, null) },
                        trailingContent = { Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null) }) { Text(peer.name) }
                }
            }
            item {
                SettingsGroup(R.string.section_clipboard) {
                    val modeSummary = when {
                        state.automaticClipboardEnabled -> R.string.capture_mode_root
                        state.shizukuCaptureActive -> R.string.capture_mode_shizuku
                        else -> R.string.capture_mode_manual
                    }
                    val manual = !state.automaticClipboardEnabled && !state.shizukuCaptureActive
                    val count = 4
                    SettingsAction(
                        icon = Icons.Rounded.ContentPaste,
                        label = R.string.capture_mode_title,
                        onClick = { if (manual) onOpenSetup() },
                        index = 0,
                        count = count,
                        summary = modeSummary,
                    )
                    PreferenceToggle(
                        title = R.string.setting_clean_links,
                        summary = R.string.setting_clean_links_desc,
                        icon = Icons.Rounded.CleaningServices,
                        checked = state.cleanLinksEnabled,
                        index = 1,
                        count = count,
                        onChanged = onToggleCleanLinks,
                    )
                    PreferenceToggle(
                        title = R.string.setting_strip_image_metadata,
                        summary = R.string.setting_strip_image_metadata_desc,
                        icon = Icons.Rounded.Image,
                        checked = state.stripImageMetadataEnabled,
                        index = 2,
                        count = count,
                        onChanged = onToggleStripImageMetadata,
                    )
                    PreferenceToggle(
                        title = R.string.setting_auto_clear_secrets,
                        summary = R.string.setting_auto_clear_secrets_desc,
                        icon = Icons.Rounded.Security,
                        checked = state.autoClearSecretsEnabled,
                        index = 3,
                        count = count,
                        onChanged = onToggleAutoClearSecrets,
                    )
                }
            }
            if (missingPermissions.isNotEmpty()) item {
                SettingsGroup(R.string.section_permissions) {
                    missingPermissions.forEachIndexed { index, need ->
                        SegmentedListItem(
                            shapes = ListItemDefaults.segmentedShapes(index, missingPermissions.size),
                            colors = groupedListColors(),
                            leadingContent = { Icon(need.icon, null) },
                            supportingContent = { Text(stringResource(need.summary)) },
                            trailingContent = {
                                TextButton(onClick = need.onClick) { Text(stringResource(R.string.allow)) }
                            },
                        ) { Text(stringResource(need.title)) }
                    }
                }
            }
            item {
                SettingsGroup(R.string.connections_title) {
                    val bluetoothOff = state.btFallbackEnabled && !state.bluetoothEnabled
                    val showHotspot = state.rootAvailable && state.peer != null
                    val count = 2 + (if (bluetoothOff) 1 else 0) + (if (showHotspot) 1 else 0)
                    PreferenceToggle(
                        title = R.string.bt_fallback_title,
                        summary = when {
                            !bluetoothGranted && state.btFallbackEnabled -> R.string.bt_fallback_desc_needs_permission
                            !state.btFallbackEnabled -> R.string.bt_fallback_desc_off
                            !state.bluetoothEnabled -> R.string.bt_fallback_desc_disabled
                            else -> R.string.bt_fallback_desc_on
                        },
                        icon = Icons.Rounded.Bluetooth,
                        checked = state.btFallbackEnabled,
                        enabled = true,
                        index = 0,
                        count = count,
                        onChanged = { if (it && !bluetoothGranted) onRequestBluetooth() else onToggleBtFallback(it) },
                    )
                    if (bluetoothOff) SettingsAction(Icons.Rounded.Bluetooth, R.string.turn_on, onRequestBluetooth, 1, count, R.string.bt_is_off_desc)
                    if (showHotspot) PreferenceToggle(
                        title = R.string.remote_hotspot,
                        summary = R.string.remote_hotspot_hint,
                        icon = Icons.Rounded.WifiTethering,
                        checked = state.allowRemoteHotspot,
                        index = count - 2,
                        count = count,
                        onChanged = onHotspot,
                    )
                    PreferenceToggle(
                        title = R.string.perm_autostart,
                        summary = R.string.perm_autostart_desc,
                        icon = Icons.Rounded.PowerSettingsNew,
                        checked = state.autostartEnabled,
                        index = count - 1,
                        count = count,
                        onChanged = onToggleAutostart,
                    )
                }
            }
            if (state.peer != null) item {
                SettingsGroup(R.string.section_notifications) {
                    val count = 2
                    PreferenceToggle(
                        title = R.string.notif_sync_title,
                        summary = when {
                            !state.notificationSyncEnabled -> R.string.notif_sync_desc_off
                            !state.notificationListenerGranted -> R.string.notif_sync_desc_permission
                            else -> R.string.notif_sync_desc_on
                        },
                        icon = Icons.Rounded.Notifications,
                        checked = state.notificationSyncEnabled,
                        index = 0,
                        count = count,
                        onChanged = onToggleNotificationSync,
                    )
                    SettingsAction(
                        icon = Icons.Rounded.NotificationsOff,
                        label = R.string.notif_excluded_apps,
                        onClick = onManageNotificationApps,
                        index = 1,
                        count = count,
                        summary = R.string.notif_excluded_apps_summary,
                    )
                }
            }
            item {
                var expanded by rememberSaveable { mutableStateOf(false) }
                SegmentedListItem(onClick = { expanded = !expanded }, shapes = ListItemDefaults.segmentedShapes(0, 1),
                    colors = groupedListColors(), leadingContent = { Icon(Icons.Rounded.Description, null) },
                    supportingContent = { Text(AppProfile.current.displayName + " " + BuildConfig.VERSION_NAME) },
                    trailingContent = { Icon(if (expanded) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown, null) }
                ) { Text(stringResource(R.string.about_app)) }
                if (expanded) {
                    SettingsAction(Icons.Rounded.SystemUpdate, R.string.update_check, onCheckUpdates, 0, 2, loading = checkingUpdates)
                    SettingsAction(Icons.Rounded.Description, R.string.show_logs, onShowLogs, 1, 2)
                }
            }
        }
    }
}

@Composable
internal fun SectionTitle(text: String) {
    Text(
        text,
        modifier = Modifier.padding(horizontal = 4.dp).semantics { heading() },
        style = MaterialTheme.typography.titleMedium,
        color = MaterialTheme.colorScheme.onSurface,
    )
}

@Composable
private fun SettingsGroup(@StringRes title: Int, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SectionTitle(stringResource(title))
        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) { content() }
    }
}

@Composable
private fun PreferenceToggle(
    @StringRes title: Int,
    @StringRes summary: Int,
    icon: ImageVector,
    checked: Boolean,
    index: Int,
    count: Int,
    enabled: Boolean = true,
    onChanged: (Boolean) -> Unit,
) = SegmentedListItem(
    shapes = ListItemDefaults.segmentedShapes(index, count),
    colors = groupedListColors(),
    modifier = Modifier.toggleable(checked, enabled = enabled, role = Role.Switch, onValueChange = onChanged),
    enabled = enabled,
    leadingContent = { Icon(icon, null) },
    supportingContent = { Text(stringResource(summary)) },
    trailingContent = { Switch(checked = checked, onCheckedChange = null, enabled = enabled) },
) { Text(stringResource(title)) }

@Composable
private fun SettingsAction(
    icon: ImageVector,
    @StringRes label: Int,
    onClick: () -> Unit,
    index: Int,
    count: Int,
    @StringRes summary: Int? = null,
    loading: Boolean = false,
) = SegmentedListItem(
    enabled = !loading,
    onClick = onClick,
    shapes = ListItemDefaults.segmentedShapes(index, count),
    colors = groupedListColors(),
    leadingContent = { Icon(icon, null) },
    trailingContent = {
        if (loading) androidx.compose.material3.CircularProgressIndicator(
            modifier = Modifier.size(22.dp), strokeWidth = 2.dp,
        ) else Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null)
    },
    supportingContent = summary?.let { { Text(stringResource(it)) } },
) { Text(stringResource(label)) }

@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun StatusSymbol(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    value: String? = null,
    modifier: Modifier = Modifier,
) {
    val state = androidx.compose.material3.rememberTooltipState()
    val scope = rememberCoroutineScope()
    androidx.compose.material3.TooltipBox(
        positionProvider = androidx.compose.material3.TooltipDefaults.rememberPlainTooltipPositionProvider(),
        modifier = modifier,
        tooltip = { PlainTooltip { Text(label) } },
        state = state,
    ) {
        Row(
            Modifier.widthIn(min = 48.dp).heightIn(min = 48.dp)
                .clickable { scope.launch { state.show() } }.padding(horizontal = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(icon, label.takeUnless { it == value }, Modifier.size(21.dp), tint = MaterialTheme.colorScheme.primary)
            if (value != null) {
                Text(value, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}
