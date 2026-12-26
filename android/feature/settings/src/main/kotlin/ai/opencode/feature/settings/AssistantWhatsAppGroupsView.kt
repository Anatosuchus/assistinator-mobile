package ai.opencode.feature.settings

import ai.opencode.core.experiments.AssistantExperiment
import ai.opencode.core.sharing.shared
import ai.opencode.core.ui.AlertTextFields
import ai.opencode.core.ui.OpenCodeAlertDialog
import ai.opencode.core.ui.OpenCodeErrorText
import ai.opencode.core.ui.OpenCodeTextField
import ai.opencode.core.ui.OpenCodeTextFieldDefaults
import ai.opencode.core.ui.OpenCodeTheme
import ai.opencode.feature.voice.WhatsAppGroup
import ai.opencode.feature.voice.WhatsAppGroups
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.text.KeyboardOptions

/**
 * Settings › Assistant › WhatsApp Groups (Android only): a manual allowlist of group aliases
 * backed by WhatsApp invite links. Invite codes stay on this phone and are never logged.
 */
@Composable
internal fun AssistantWhatsAppGroupsView(store: SettingsStore) {
    val raw by remember { shared(AssistantExperiment.whatsAppGroups).flow }.collectAsState()
    val groups = remember(raw) { WhatsAppGroups.decode(raw) }
    // null = closed; "" = adding; otherwise the alias being edited.
    var editing by rememberSaveable { mutableStateOf<String?>(null) }
    var alias by rememberSaveable { mutableStateOf("") }
    var invite by rememberSaveable { mutableStateOf("") }
    var error by rememberSaveable { mutableStateOf<String?>(null) }

    fun open(group: WhatsAppGroup?) {
        editing = group?.alias ?: ""
        alias = group?.alias ?: ""
        invite = group?.let { WhatsAppGroups.displayLink(it.code) } ?: ""
        error = null
    }

    fun close() {
        editing = null
        error = null
    }

    SettingsPageScaffold(title = "WhatsApp Groups", store = store) {
        settingsSection(
            key = "groups",
            header = "Configured Groups",
            footer = footerText(
                "Add a group by pasting its WhatsApp invite link. The assistant only sends to these names, " +
                    "and the link opens the group chat directly; if an admin resets the link, edit it here.",
            ),
        ) {
            if (groups.isEmpty()) {
                SettingsRowFrame {
                    Text(
                        "No WhatsApp groups configured yet.",
                        style = SettingsText.title,
                        color = OpenCodeTheme.colors.secondaryText,
                    )
                }
            } else {
                groups.forEachIndexed { index, group ->
                    if (index > 0) SettingsDivider()
                    SettingsRowFrame(onClick = { open(group) }) {
                        SettingsRowText(group.alias, "WhatsApp group", Modifier.weight(1f))
                    }
                }
            }
        }
        settingsSection(key = "add") {
            SettingsRow("Add WhatsApp Group", symbol = null) { open(null) }
        }
    }

    val editingAlias = editing
    if (editingAlias != null) {
        val existing = editingAlias.isNotEmpty()
        OpenCodeAlertDialog(
            onDismissRequest = ::close,
            title = { Text(if (existing) "Edit WhatsApp Group" else "Add WhatsApp Group") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    OpenCodeTextField(
                        value = alias,
                        onValueChange = {
                            alias = it
                            error = null
                        },
                        label = "Group name",
                        trailingIcon = AlertTextFields.clearButton(alias) {
                            alias = ""
                            error = null
                        },
                        singleLine = true,
                    )
                    OpenCodeTextField(
                        value = invite,
                        onValueChange = {
                            invite = it
                            error = null
                        },
                        label = "Invite link",
                        trailingIcon = AlertTextFields.clearButton(invite) {
                            invite = ""
                            error = null
                        },
                        singleLine = true,
                        textStyle = OpenCodeTextFieldDefaults.textStyle.copy(textDirection = TextDirection.Ltr),
                        keyboardOptions = KeyboardOptions(
                            capitalization = KeyboardCapitalization.None,
                            autoCorrectEnabled = false,
                        ),
                    )
                    error?.let { OpenCodeErrorText(it) }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val problem = WhatsAppGroups.add(alias, invite, replacing = editingAlias.ifEmpty { null })
                    if (problem == null) close() else error = problem
                }) { Text("Save") }
            },
            dismissButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (existing) {
                        TextButton(onClick = {
                            WhatsAppGroups.remove(editingAlias)
                            close()
                        }) { Text("Remove") }
                    }
                    TextButton(onClick = ::close) { Text("Cancel") }
                }
            },
        )
    }
}
