/*
 * FamilyFactsScreen.kt
 * Family Connect (Android)
 *
 * The family's own assistant on screen (docs/protocol.md, "The family's own
 * assistant", #168):
 *
 *  - THE FAMILY FACTS ROW on the Family screen, for every member, and the
 *    screen it opens: the list, Add for whoever may add, Remove on the facts
 *    a member may remove, and the owner's Remove all.
 *  - THE ADD DIALOG, from that screen and from a message's "Add to family
 *    facts" with the message's words in it.
 *  - THE OWNER'S INSTRUCTIONS, and a member's read-only view of them.
 *
 * Nothing is trained. The server keeps the facts, and with each question it
 * sends the five closest to that question as background — only while the
 * owner's "Use the family's facts" is on. Off, they are kept and none is
 * sent, which the screen says in one line above the list.
 *
 * iOS counterparts: FamilyFactsView.swift, AssistantInstructionsSection.swift
 */

package me.nettrash.familyconnect.ui.facts

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Lightbulb
import androidx.compose.material.icons.outlined.PauseCircle
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.foundation.text.KeyboardOptions
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.net.dto.AssistantFactDto
import me.nettrash.familyconnect.ui.components.AssistantConsentDialog
import me.nettrash.familyconnect.ui.components.DestructiveTextButton
import me.nettrash.familyconnect.ui.components.EmptyState
import me.nettrash.familyconnect.util.FamilyFacts
import me.nettrash.familyconnect.util.TimeFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

// -- The Family screen's row --------------------------------------------------

/**
 * "Family facts" on the Family screen, and the screen it opens. For every
 * member — anybody may read the list — and drawn by the caller only where
 * the server keeps facts (`assistant.facts`).
 */
@Composable
fun FamilyFactsSection(
    modifier: Modifier = Modifier,
    viewModel: FamilyFactsViewModel = hiltViewModel(),
) {
    var open by rememberSaveable { mutableStateOf(false) }
    ListItem(
        content = { Text(stringResource(R.string.s_family_facts)) },
        supportingContent = { Text(stringResource(R.string.s_family_facts_row)) },
        leadingContent = { Icon(Icons.Outlined.Lightbulb, contentDescription = null) },
        trailingContent = {
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null)
        },
        modifier = modifier
            .clickable(role = Role.Button) { open = true }
            .testTag("family-facts"),
    )
    if (open) {
        FamilyFactsDialog(viewModel = viewModel, onDismiss = { open = false })
    }
}

// -- The facts screen ---------------------------------------------------------

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FamilyFactsDialog(
    viewModel: FamilyFactsViewModel,
    onDismiss: () -> Unit,
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val rules by viewModel.rules.collectAsStateWithLifecycle()
    val names by viewModel.names.collectAsStateWithLifecycle()
    var adding by remember { mutableStateOf<FamilyFacts.Prefill?>(null) }
    var removing by remember { mutableStateOf<AssistantFactDto?>(null) }
    var confirmRemoveAll by remember { mutableStateOf(false) }

    // Read again every time the screen opens: facts take no frame.
    LaunchedEffect(Unit) { viewModel.load() }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(stringResource(R.string.s_family_facts)) },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.s_close))
                        }
                    },
                )
            },
            floatingActionButton = {
                if (rules.mayAdd) {
                    ExtendedFloatingActionButton(
                        onClick = { if (!state.busy) adding = FamilyFacts.Prefill("", wasCut = false) },
                        icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                        text = { Text(stringResource(R.string.s_add_a_fact)) },
                        modifier = Modifier.testTag("add-fact"),
                    )
                }
            },
        ) { padding ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(padding),
            ) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    // Room under the last row for the button over it.
                    contentPadding = PaddingValues(bottom = 96.dp),
                ) {
                    state.notice?.let { notice ->
                        item(key = "notice") {
                            NoticeLine(
                                text = notice,
                                icon = Icons.Outlined.ErrorOutline,
                                color = MaterialTheme.colorScheme.error,
                            )
                        }
                    }
                    // Kept but not sent: said above the list, where it is
                    // read before the facts rather than instead of them.
                    if (!rules.factsOn) {
                        item(key = "off") {
                            NoticeLine(
                                text = stringResource(
                                    if (rules.isOwner) R.string.s_facts_off_owner else R.string.s_facts_off_member,
                                ),
                                icon = Icons.Outlined.PauseCircle,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    // A failed read can be tried again from here (#209).
                    if (state.loadFailed && state.loaded) {
                        item(key = "retry") {
                            TextButton(
                                onClick = viewModel::retry,
                                enabled = !state.busy,
                                modifier = Modifier.padding(horizontal = 8.dp),
                            ) {
                                Text(stringResource(R.string.s_retry))
                            }
                        }
                    }
                    if (state.showsEmpty) {
                        item(key = "empty") {
                            EmptyState(
                                icon = Icons.Outlined.Lightbulb,
                                title = stringResource(R.string.s_no_facts_yet),
                                subtitle = stringResource(
                                    if (rules.mayAdd) R.string.s_facts_empty_adders else R.string.s_facts_empty_readers,
                                ),
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                    items(state.facts, key = { it.id }) { fact ->
                        FactRow(
                            fact = fact,
                            byline = byline(fact, rules.myUserId, names),
                            onRemove = if (rules.mayRemove(fact)) ({ removing = fact }) else null,
                            enabled = !state.busy,
                        )
                    }
                    if (state.facts.isNotEmpty()) {
                        item(key = "explanation") {
                            Text(
                                text = stringResource(R.string.s_facts_explanation),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                            )
                        }
                    }
                    if (rules.mayRemoveAll(state.facts.size)) {
                        item(key = "remove-all") {
                            Box(modifier = Modifier.padding(horizontal = 8.dp)) {
                                DestructiveTextButton(
                                    label = stringResource(R.string.s_remove_all_facts_ellipsis),
                                    onClick = { confirmRemoveAll = true },
                                    enabled = !state.busy,
                                )
                            }
                        }
                    }
                }
                if (state.busy || !state.loaded) {
                    CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
                }
            }
        }
    }

    adding?.let { prefill ->
        AddFactDialog(viewModel = viewModel, prefill = prefill, onDismiss = { adding = null })
    }

    removing?.let { fact ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text(stringResource(R.string.s_remove_fact_q)) },
            text = { Text(stringResource(R.string.s_remove_fact_explanation)) },
            confirmButton = {
                DestructiveTextButton(
                    label = stringResource(R.string.s_remove),
                    onClick = {
                        removing = null
                        viewModel.remove(fact)
                    },
                )
            },
            dismissButton = {
                TextButton(onClick = { removing = null }) { Text(stringResource(R.string.s_cancel)) }
            },
        )
    }

    if (confirmRemoveAll) {
        AlertDialog(
            onDismissRequest = { confirmRemoveAll = false },
            title = { Text(stringResource(R.string.s_remove_all_facts_q)) },
            text = { Text(stringResource(R.string.s_remove_all_facts_explanation)) },
            confirmButton = {
                DestructiveTextButton(
                    label = stringResource(R.string.s_remove_all_facts),
                    onClick = {
                        confirmRemoveAll = false
                        viewModel.removeAll()
                    },
                )
            },
            dismissButton = {
                TextButton(onClick = { confirmRemoveAll = false }) { Text(stringResource(R.string.s_cancel)) }
            },
        )
    }
}

/** One line of something said above the list: what failed, or that the facts are unused. */
@Composable
private fun NoticeLine(
    text: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    color: androidx.compose.ui.graphics.Color,
) {
    Row(
        verticalAlignment = Alignment.Top,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        Icon(icon, contentDescription = null, tint = color, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        Text(text = text, style = MaterialTheme.typography.bodyMedium, color = color)
    }
}

@Composable
private fun FactRow(
    fact: AssistantFactDto,
    byline: String,
    onRemove: (() -> Unit)?,
    enabled: Boolean,
) {
    ListItem(
        content = {
            SelectionContainer { Text(fact.text) }
        },
        supportingContent = { Text(byline) },
        trailingContent = onRemove?.let { remove ->
            {
                IconButton(onClick = remove, enabled = enabled) {
                    Icon(Icons.Outlined.Delete, contentDescription = stringResource(R.string.s_remove))
                }
            }
        },
    )
}

/** "Added by Anna · 12 Dec 2026". */
@Composable
private fun byline(fact: AssistantFactDto, myUserId: Long?, names: Map<Long, String>): String {
    val who = when (val by = FamilyFacts.addedBy(fact.addedBy, myUserId, names)) {
        FamilyFacts.AddedBy.You -> stringResource(R.string.s_added_by_you)
        is FamilyFacts.AddedBy.Named -> stringResource(R.string.s_added_by, by.name)
        FamilyFacts.AddedBy.FormerMember -> stringResource(R.string.s_added_by_former_member)
    }
    val day = fact.createdAt?.let(TimeFormat::parseTimestamp)?.let { millis ->
        Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault())
            .format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))
    }
    return if (day == null) who else "$who · $day"
}

// -- Adding one ---------------------------------------------------------------

/**
 * Write one fact and add it. Raised from the facts screen with an empty
 * field, and from a message's menu with the message's words in it. Asks for
 * the assistant consent first when this member has not given it: a fact is
 * their words, going to the model.
 */
@Composable
fun AddFactDialog(
    viewModel: FamilyFactsViewModel,
    prefill: FamilyFacts.Prefill,
    onDismiss: () -> Unit,
) {
    val adding by viewModel.adding.collectAsStateWithLifecycle()
    val consentAsk by viewModel.consentAsk.collectAsStateWithLifecycle()
    var text by rememberSaveable { mutableStateOf(prefill.text) }
    val focus = remember { FocusRequester() }
    val check = FamilyFacts.check(text, FamilyFacts.MAX_FACT_CHARS)

    val close by rememberUpdatedState(onDismiss)

    LaunchedEffect(viewModel) {
        // Nothing left over from the last Add — reset BEFORE listening, so a
        // finished one cannot close this dialog the moment it opens.
        viewModel.startAdding()
        viewModel.adding.collect { if (it.added) close() }
    }
    LaunchedEffect(focus) {
        // A dialog's window may not have attached the field yet; a missed
        // focus leaves the keyboard down, which is all it costs.
        val _ = runCatching { focus.requestFocus() }
    }

    AlertDialog(
        onDismissRequest = { if (!adding.saving) onDismiss() },
        title = { Text(stringResource(R.string.s_add_a_fact)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    placeholder = { Text(stringResource(R.string.s_fact_placeholder)) },
                    minLines = 3,
                    maxLines = 8,
                    enabled = !adding.saving,
                    isError = check is FamilyFacts.Check.TooLong || check == FamilyFacts.Check.ControlCharacter,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                    modifier = Modifier
                        .fillMaxWidth()
                        .focusRequester(focus)
                        .testTag("fact-field"),
                )
                CharacterCounter(text = text, limit = FamilyFacts.MAX_FACT_CHARS)
                if (prefill.wasCut) {
                    Caption(stringResource(R.string.s_fact_prefill_cut))
                }
                when (check) {
                    is FamilyFacts.Check.TooLong -> ErrorLine(stringResource(R.string.e_fact_too_long))
                    FamilyFacts.Check.ControlCharacter -> ErrorLine(stringResource(R.string.e_text_control_character))
                    FamilyFacts.Check.Empty, is FamilyFacts.Check.Fits -> Unit
                }
                adding.error?.let { ErrorLine(it) }
                Caption(stringResource(R.string.s_fact_who_reads))
            }
        },
        confirmButton = {
            TextButton(
                onClick = { viewModel.add(text) },
                enabled = !adding.saving && FamilyFacts.canAdd(text),
                modifier = Modifier.testTag("add-fact-confirm"),
            ) {
                Text(stringResource(R.string.s_add))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !adding.saving) {
                Text(stringResource(R.string.s_cancel))
            }
        },
    )

    // After the dialog, so it opens over it.
    consentAsk?.let { ask ->
        AssistantConsentDialog(
            processor = ask.processor,
            familyHistory = ask.familyHistory,
            familyVision = ask.familyVision,
            transcripts = ask.transcripts,
            facts = ask.facts,
            onAgree = viewModel::agreeToTheAssistant,
            onDismiss = viewModel::dismissConsent,
        )
    }
}

// -- The owner's instructions -------------------------------------------------

/**
 * The owner's instructions for the family's assistant: its tone, what it is
 * for here, what it should not do. They go with every question asked in the
 * family, and every member can read them.
 *
 * Saved when the field is left, or with Save — which is there because
 * Enter in a field of paragraphs makes a new line rather than finishing.
 * The text goes WHOLE: `""` clears it.
 */
@Composable
fun AssistantInstructionsEditor(
    /** The instructions as the server last answered them. */
    stored: String,
    /** A write — this one or another switch's — is in flight. */
    busy: Boolean,
    /** Send this text, already as the server will keep it. */
    onSave: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var draft by rememberSaveable { mutableStateOf(stored) }
    var focused by remember { mutableStateOf(false) }
    // The text most recently handed to onSave while that write is in flight,
    // so Save followed by the focus leaving does not send it twice.
    var sending by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(stored) {
        sending = null
        // The server's spelling, once nobody is typing in the field.
        if (!focused) draft = stored
    }
    LaunchedEffect(busy) {
        // A write that failed leaves `stored` alone; without this the same
        // text could never be retried.
        if (!busy) sending = null
    }

    fun commit() {
        if (!FamilyFacts.canSaveInstructions(draft, stored)) return
        val text = FamilyFacts.normalize(draft)
        if (text == sending) return
        sending = text
        onSave(text)
    }

    val check = FamilyFacts.check(draft, FamilyFacts.MAX_INSTRUCTIONS_CHARS)
    Column(modifier = modifier.fillMaxWidth()) {
        SectionTitle(stringResource(R.string.s_instructions_for_the_assistant))
        OutlinedTextField(
            value = draft,
            onValueChange = { draft = it },
            placeholder = { Text(stringResource(R.string.s_instructions_placeholder)) },
            minLines = 3,
            maxLines = 10,
            isError = check is FamilyFacts.Check.TooLong || check == FamilyFacts.Check.ControlCharacter,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .onFocusChanged {
                    if (focused && !it.isFocused) commit()
                    focused = it.isFocused
                }
                .testTag("instructions-field"),
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 8.dp),
        ) {
            CharacterCounter(text = draft, limit = FamilyFacts.MAX_INSTRUCTIONS_CHARS)
            Spacer(Modifier.weight(1f))
            if (FamilyFacts.canSaveInstructions(draft, stored)) {
                TextButton(
                    onClick = { commit() },
                    enabled = !busy,
                    modifier = Modifier.testTag("instructions-save"),
                ) {
                    Text(stringResource(R.string.s_save))
                }
            }
        }
        Column(
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp),
        ) {
            when (check) {
                is FamilyFacts.Check.TooLong -> ErrorLine(stringResource(R.string.e_instructions_too_long))
                FamilyFacts.Check.ControlCharacter -> ErrorLine(stringResource(R.string.e_text_control_character))
                FamilyFacts.Check.Empty, is FamilyFacts.Check.Fits -> Unit
            }
            Caption(stringResource(R.string.s_instructions_explanation))
        }
    }
}

/**
 * What a MEMBER sees of the owner's instructions: read-only, because they
 * shape every answer. Drawn by the caller only where the server sends them
 * and the owner wrote some.
 */
@Composable
fun MemberInstructions(text: String, modifier: Modifier = Modifier) {
    Column(modifier = modifier.fillMaxWidth()) {
        SectionTitle(stringResource(R.string.s_instructions_for_the_assistant))
        SelectionContainer {
            Text(
                text = text,
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
        }
        Box(modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp)) {
            Caption(stringResource(R.string.s_instructions_written_by_owner))
        }
    }
}

// -- Small pieces -------------------------------------------------------------

/**
 * "123 / 500" under a field, red once over — the server's count, so the
 * number turns red exactly where the server would refuse. Read aloud as a
 * sentence rather than as a fraction.
 */
@Composable
fun CharacterCounter(text: String, limit: Int, modifier: Modifier = Modifier) {
    val count = FamilyFacts.length(FamilyFacts.normalize(text))
    val spoken = stringResource(R.string.s_characters_of, count, limit)
    Text(
        text = "$count / $limit",
        style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
        color = if (count > limit) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = modifier
            .clearAndSetSemantics { contentDescription = spoken }
            .testTag("character-counter"),
    )
}

@Composable
internal fun SectionTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelLarge,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp),
    )
}

@Composable
private fun Caption(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun ErrorLine(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.error,
    )
}
