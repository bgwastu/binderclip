package net.wastu.binderclip

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.LaptopMac
import androidx.compose.material.icons.outlined.Search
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
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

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
internal fun DeviceDetailsBottomSheet(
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

@Composable
internal fun PairingConfirmDialog(info: PairingInfo, replacing: String?, onConfirm: () -> Unit, onDismiss: () -> Unit) {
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
internal fun TabList(pages: List<MacPage>, loading: Boolean, refresh: () -> Unit, open: (MacPage) -> Unit) {
    var query by remember { mutableStateOf("") }
    val filtered = remember(query, pages) {
        pages.filter { it.title.contains(query, true) || it.domain.contains(query, true) }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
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
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Surface(Modifier.size(40.dp), shape = MaterialTheme.shapes.medium,
                        color = MaterialTheme.colorScheme.secondaryContainer) {
                        Box(contentAlignment = Alignment.Center) {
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
internal fun ExcludedAppsSheet(mutedPackages: Set<String>, onToggle: (String, Boolean) -> Unit) {
    val context = LocalContext.current
    var query by remember { mutableStateOf("") }
    var apps by remember { mutableStateOf<List<LaunchableApp>?>(null) }
    LaunchedEffect(Unit) {
        val loaded = withContext(Dispatchers.IO) {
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

@Composable
internal fun LogsSheet(diagnosticEvents: List<DiagnosticEvent>) {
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
