package ai.opencode.feature.settings.update

import ai.opencode.core.R as CoreR
import ai.opencode.core.ui.OpenCodeAlertDialog
import ai.opencode.core.ui.OpenCodeTextStyles
import ai.opencode.core.ui.OpenCodeTheme
import ai.opencode.feature.settings.R
import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties

/** The in-app update prompt: manifest details, download progress, permission help, or manual check result. */
@Composable
fun UpdateDialog(
    state: UpdateUiState,
    onLater: () -> Unit,
    onUpdate: () -> Unit,
    onInstall: () -> Unit,
) {
    if (!state.visible) return
    val context = LocalContext.current
    val manifest = state.manifest
    val title = if (manifest != null) {
        stringResource(R.string.settings_update_available)
    } else {
        stringResource(R.string.settings_update_check_title)
    }
    OpenCodeAlertDialog(
        onDismissRequest = onLater,
        properties = DialogProperties(),
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (manifest != null) {
                    Text(
                        stringResource(
                            R.string.settings_update_version,
                            manifest.versionName.ifBlank { manifest.versionCode.toString() },
                            manifest.versionCode,
                        ),
                        style = OpenCodeTextStyles.subheadline,
                        color = OpenCodeTheme.colors.secondaryText,
                    )
                    if (manifest.sizeBytes > 0) {
                        Text(
                            Formatter.formatShortFileSize(context, manifest.sizeBytes),
                            style = OpenCodeTextStyles.footnote,
                            color = OpenCodeTheme.colors.secondaryText,
                        )
                    }
                    if (manifest.notes.isNotBlank()) {
                        Text(manifest.notes, style = OpenCodeTextStyles.body)
                    }
                    if (state.downloading) {
                        LinearProgressIndicator(
                            progress = { state.progress ?: 0f },
                            modifier = androidx.compose.ui.Modifier.fillMaxWidth(),
                        )
                        Text(
                            stringResource(R.string.settings_update_downloading),
                            style = OpenCodeTextStyles.footnote,
                            color = OpenCodeTheme.colors.secondaryText,
                        )
                    } else if (state.ready) {
                        Text(
                            stringResource(
                                if (state.needsInstallPermission) R.string.settings_update_permission
                                else R.string.settings_update_downloaded,
                            ),
                            style = OpenCodeTextStyles.footnote,
                            color = OpenCodeTheme.colors.secondaryText,
                        )
                    }
                }
                if (!state.downloading) {
                    when (val notice = state.notice) {
                        UpdateNotice.UpToDate -> Text(
                            stringResource(R.string.settings_update_up_to_date),
                            style = OpenCodeTextStyles.body,
                        )
                        is UpdateNotice.Failed -> Text(
                            stringResource(
                                when (notice.step) {
                                    UpdateFailure.Check -> R.string.settings_update_check_failed
                                    UpdateFailure.Download -> R.string.settings_update_download_failed
                                    UpdateFailure.Install -> R.string.settings_update_install_failed
                                },
                            ),
                            style = OpenCodeTextStyles.body,
                        )
                        null -> Unit
                    }
                }
            }
        },
        confirmButton = {
            when {
                manifest == null -> TextButton(onClick = onLater) {
                    Text(stringResource(CoreR.string.common_ok))
                }
                state.downloading -> TextButton(onClick = {}, enabled = false) {
                    Text(stringResource(R.string.settings_update_downloading))
                }
                state.ready -> TextButton(onClick = onInstall) {
                    Text(stringResource(R.string.settings_update_install))
                }
                else -> TextButton(onClick = onUpdate) {
                    Text(stringResource(R.string.settings_update_update))
                }
            }
        },
        dismissButton = if (state.downloading) {
            null
        } else {
            {
                TextButton(onClick = onLater) {
                    Text(stringResource(R.string.settings_update_later))
                }
            }
        },
    )
}
