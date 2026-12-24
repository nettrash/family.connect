/*
 * SettingsScreen.kt
 * Family Connect (Android)
 *
 * Profile block (picture + name + birthday), family block (invite code + share sheet
 * + manage entry for owners), leave family (confirmed), logout
 * (confirmed) and delete account (confirmed, with the password). The
 * share action goes through a plain ACTION_SEND chooser — the invite
 * code is short text, every messenger can carry it.
 *
 * The photo picker is PickVisualMedia: the system picker, so the app
 * never asks for a storage permission and only ever sees the one image
 * the user chose. Everything after the pick — read, downscale, crop,
 * upload — belongs to the ViewModel (see AvatarSource for why the read
 * must not stay here).
 *
 * iOS counterpart: ios/FamilyConnect/UI/Settings/SettingsView.swift
 */

package me.nettrash.familyconnect.ui.settings

import android.content.ClipData
import android.content.Intent
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ExitToApp
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Cake
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.GroupAdd
import androidx.compose.material.icons.outlined.Groups
import androidx.compose.material.icons.outlined.Key
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.TravelExplore
import androidx.compose.material.icons.outlined.AddAPhoto
import androidx.compose.material.icons.outlined.ManageAccounts
import androidx.compose.material.icons.outlined.PersonRemove
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material.icons.filled.Key
import androidx.compose.material3.ListItem
import me.nettrash.familyconnect.ui.components.readableColumn
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.ui.familyadmin.BirthdayDialog
import me.nettrash.familyconnect.ui.familyadmin.SetPasswordDialog
import me.nettrash.familyconnect.util.TimeFormat
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.stringResource
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.toClipEntry
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import me.nettrash.familyconnect.BuildConfig
import me.nettrash.familyconnect.ui.components.AssistantConsentDialog
import me.nettrash.familyconnect.ui.components.lookupProvidersPhrase
import me.nettrash.familyconnect.ui.chat.AssistantLookups
import me.nettrash.familyconnect.ui.components.Avatar
import me.nettrash.familyconnect.ui.components.DestructiveTextButton
import me.nettrash.familyconnect.ui.components.ErrorCard
import me.nettrash.familyconnect.ui.components.PasswordField

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    onBack: () -> Unit,
    onManageFamily: () -> Unit,
    /** "New family…" — the way in to another family (docs/protocol.md, "Several families"). */
    onNewFamily: () -> Unit = {},
    /** "Join another family…". */
    onJoinFamily: () -> Unit = {},
    onOpenStatistics: () -> Unit,
    onLoggedOut: () -> Unit,
    viewModel: SettingsViewModel = hiltViewModel(),
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val shareTitle = stringResource(R.string.s_share_invite_code)
    val inviteLabel = stringResource(R.string.s_invite_code)
    // Resolved out here: snackbars fire from click handlers and coroutines,
    // which are not composable contexts.
    val copiedLabel = stringResource(R.string.s_copied)
    val passwordChangedLabel = stringResource(R.string.s_password_changed)
    val clipboard = LocalClipboard.current
    val uriHandler = LocalUriHandler.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val scrollBehavior = TopAppBarDefaults.pinnedScrollBehavior()
    var confirmLeave by remember { mutableStateOf(false) }
    var confirmLogout by remember { mutableStateOf(false) }
    var confirmDeleteAccount by remember { mutableStateOf(false) }
    var changingPassword by remember { mutableStateOf(false) }
    var editingBirthday by remember { mutableStateOf(false) }
    /// Held here rather than inside the dialog: the dialog is rebuilt on
    /// every keystroke of the other fields, and the current password must
    /// survive that.
    var currentPassword by remember { mutableStateOf("") }
    // The Uri goes straight to the ViewModel: reading a cloud-backed
    // photo can take seconds, and a read owned by this composable would
    // die — with its busy flag stuck on — the moment the user backs out.
    val pickPhoto = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia(),
    ) { uri -> uri?.let(viewModel::setAvatar) }

    LaunchedEffect(state.loggedOut) {
        if (state.loggedOut) onLoggedOut()
    }

    // A failed photo is transient and self-explanatory — a snackbar, not
    // the persistent ErrorCard the family actions use.
    LaunchedEffect(state.avatarError) {
        state.avatarError?.let {
            snackbarHostState.showSnackbar(it)
            viewModel.dismissAvatarError()
        }
    }
    // So is an answer to the assistant that did not save (#258, a11): its
    // rows sit far down the page, out of sight of the error card.
    LaunchedEffect(state.assistantError) {
        state.assistantError?.let {
            snackbarHostState.showSnackbar(it)
            viewModel.dismissAssistantError()
        }
    }

    Scaffold(
        modifier = Modifier.nestedScroll(scrollBehavior.nestedScrollConnection),
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.s_settings)) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.s_back))
                    }
                },
                scrollBehavior = scrollBehavior,
            )
        },
        snackbarHost = { SnackbarHost(snackbarHostState) },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                // A settings list stretched across a tablet put every
                // chevron 1,100dp from its label; the readable column
                // holds it to a phone's measure, centred.
                .readableColumn(),
        ) {
            // The exit animation still needs text to draw while the card
            // shrinks, so keep the last non-null message around.
            var lastError by remember { mutableStateOf("") }
            state.error?.let { lastError = it }
            AnimatedVisibility(
                visible = state.error != null,
                enter = expandVertically() + fadeIn(),
                exit = shrinkVertically() + fadeOut(),
            ) {
                ErrorCard(
                    message = lastError,
                    modifier = Modifier.padding(16.dp),
                    onRetry = viewModel::dismissError,
                )
            }

            // -- Profile ----------------------------------------------------
            ListItem(
                content = { Text(state.displayName ?: "") },
                supportingContent = {
                    Text(
                        text = "@${state.username ?: ""} · ${state.serverUrl ?: ""}",
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                leadingContent = {
                    // Keyed to the session user id so the avatar hue (and
                    // now the picture) matches this user everywhere else.
                    Avatar(
                        name = state.displayName ?: "?",
                        userId = state.userId ?: 0L,
                        size = 56,
                        avatarVersion = state.avatarVersion,
                    )
                },
                trailingContent = {
                    if (state.uploadingAvatar) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(20.dp),
                            strokeWidth = 2.dp,
                        )
                    }
                },
            )
            ListItem(
                content = {
                    Text(
                        stringResource(
                            if (state.avatarVersion > 0) R.string.s_change_photo else R.string.s_add_photo,
                        ),
                    )
                },
                leadingContent = {
                    Icon(
                        Icons.Outlined.AddAPhoto,
                        contentDescription = null,
                        modifier = Modifier.size(24.dp),
                    )
                },
                modifier = Modifier.clickable(enabled = !state.uploadingAvatar) {
                    pickPhoto.launch(
                        PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                    )
                },
            )
            // Mine to set, unlike the roster's — which is why it sits
            // with the picture rather than under Manage family. Day and
            // month only: there is no year to give and no age to show
            // (docs/protocol.md, "Birthdays").
            ListItem(
                content = { Text(stringResource(R.string.s_birthday)) },
                supportingContent = {
                    Text(
                        state.birthday
                            ?.let { TimeFormat.birthday(it.month, it.day) }
                            ?: stringResource(R.string.s_not_set),
                    )
                },
                leadingContent = {
                    Icon(
                        Icons.Outlined.Cake,
                        contentDescription = null,
                        modifier = Modifier.size(24.dp),
                    )
                },
                modifier = Modifier.clickable(enabled = !state.busy) { editingBirthday = true },
            )
            if (state.avatarVersion > 0) {
                ListItem(
                    content = {
                        Text(stringResource(R.string.s_remove_photo), color = MaterialTheme.colorScheme.error)
                    },
                    leadingContent = {
                        Icon(
                            Icons.Outlined.Delete,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.error,
                            modifier = Modifier.size(24.dp),
                        )
                    },
                    modifier = Modifier.clickable(enabled = !state.uploadingAvatar) {
                        viewModel.removeAvatar()
                    },
                )
            }
            HorizontalDivider(
                modifier = Modifier.padding(start = 16.dp),
                color = MaterialTheme.colorScheme.outlineVariant,
            )

            // -- Family -----------------------------------------------------
            state.familyName?.let { familyName ->
                Text(
                    text = stringResource(R.string.s_family),
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp),
                )
                ListItem(
                    content = { Text(familyName) },
                    leadingContent = {
                        Icon(
                            Icons.Outlined.Groups,
                            contentDescription = null,
                            modifier = Modifier.size(24.dp),
                        )
                    },
                )
                state.inviteCode?.let { code ->
                    // Resolved in composable scope, so a language change
                    // re-reads it (lint: LocalContextGetResourceValueCall).
                    val shareText = stringResource(R.string.s_share_invite_text, state.serverUrl.orEmpty(), code)
                    val shareCode = {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, shareText)
                        }
                        context.startActivity(Intent.createChooser(send, shareTitle))
                    }
                    ListItem(
                        overlineContent = { Text(stringResource(R.string.s_invite_code)) },
                        content = {
                            Text(
                                text = code,
                                fontFamily = FontFamily.Monospace,
                                letterSpacing = 1.sp,
                            )
                        },
                        supportingContent = { Text(stringResource(R.string.s_share_it_to_invite_family_members)) },
                        leadingContent = {
                            Icon(
                                Icons.Outlined.Key,
                                contentDescription = null,
                                modifier = Modifier.size(24.dp),
                            )
                        },
                        trailingContent = {
                            Row {
                                IconButton(onClick = {
                                    // setClipEntry is suspend, hence the scope.
                                    scope.launch {
                                        clipboard.setClipEntry(
                                            ClipData.newPlainText(inviteLabel, code)
                                                .toClipEntry(),
                                        )
                                        // Android 13+ confirms a copy itself;
                                        // ours as well said it twice (a25).
                                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                                            snackbarHostState.showSnackbar(copiedLabel)
                                        }
                                    }
                                }) {
                                    Icon(
                                        Icons.Outlined.ContentCopy,
                                        contentDescription = stringResource(R.string.s_copy_invite_code),
                                    )
                                }
                                IconButton(onClick = shareCode) {
                                    Icon(
                                        Icons.Outlined.Share,
                                        contentDescription = stringResource(R.string.s_share_invite_code),
                                    )
                                }
                            }
                        },
                        modifier = Modifier.clickable(onClick = shareCode),
                    )
                }
                // Everyone gets in: the roster is not owner-gated on the
                // server, only the invite code, policy, requests and
                // removal are — and the screen hides those for members.
                run {
                    ListItem(
                        content = {
                            Text(
                                stringResource(
                                    if (state.isOwner) R.string.s_manage_family else R.string.s_family_members,
                                ),
                            )
                        },
                        supportingContent = {
                            Text(
                                stringResource(
                                    if (state.isOwner) {
                                        R.string.s_join_requests_members_invite_code
                                    } else {
                                        R.string.s_see_who_is_in_the_family
                                    },
                                ),
                            )
                        },
                        leadingContent = {
                            Icon(
                                Icons.Outlined.ManageAccounts,
                                contentDescription = null,
                                modifier = Modifier.size(24.dp),
                            )
                        },
                        trailingContent = {
                            // No AutoMirrored ChevronRight exists in the icon
                            // set; KeyboardArrowRight is its mirrored twin.
                            Icon(
                                Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        },
                        modifier = Modifier.clickable(onClick = onManageFamily),
                    )
                }
                // Every member, not just the owner (protocol.md, "Family
                // statistics") — so it sits outside the owner-only block.
                ListItem(
                    content = { Text(stringResource(R.string.s_statistics)) },
                    leadingContent = {
                        Icon(
                            Icons.Outlined.BarChart,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    },
                    trailingContent = {
                        Icon(
                            Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    },
                    modifier = Modifier.clickable(onClick = onOpenStatistics),
                )
                ListItem(
                    content = {
                        Text(stringResource(R.string.s_leave_family), color = MaterialTheme.colorScheme.error)
                    },
                    leadingContent = {
                        Icon(
                            Icons.AutoMirrored.Outlined.ExitToApp,
                            contentDescription = null,
                            modifier = Modifier.size(24.dp),
                            tint = MaterialTheme.colorScheme.error,
                        )
                    },
                    modifier = Modifier.clickable {
                        viewModel.dismissDialogError()
                        confirmLeave = true
                    },
                )
                // The way in to another family, beside the way out of this
                // one — present even with ONE family, which is the only
                // place an account in one family sees several families at
                // all (docs/protocol.md, "Several families").
                if (state.canStartAnother) {
                    ListItem(
                        content = { Text(stringResource(R.string.s_new_family)) },
                        leadingContent = {
                            Icon(
                                Icons.Outlined.Add,
                                contentDescription = null,
                                modifier = Modifier.size(24.dp),
                            )
                        },
                        modifier = Modifier.clickable(onClick = onNewFamily),
                    )
                }
                if (state.canJoinAnother) {
                    ListItem(
                        content = { Text(stringResource(R.string.s_join_another_family)) },
                        leadingContent = {
                            Icon(
                                Icons.Outlined.GroupAdd,
                                contentDescription = null,
                                modifier = Modifier.size(24.dp),
                            )
                        },
                        modifier = Modifier.clickable(onClick = onJoinFamily),
                    )
                }
                HorizontalDivider(
                    modifier = Modifier.padding(start = 16.dp),
                    color = MaterialTheme.colorScheme.outlineVariant,
                )
            }

            // -- Privacy ----------------------------------------------------
            // The one setting that changes who the app talks to, so it
            // says so plainly rather than hiding behind a label.
            Text(
                text = stringResource(R.string.s_privacy),
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp),
            )
            ListItem(
                content = { Text(stringResource(R.string.s_link_previews)) },
                supportingContent = {
                    Text(
                        stringResource(R.string.s_link_previews_explanation),
                    )
                },
                trailingContent = {
                    Switch(
                        checked = state.linkPreviewsEnabled,
                        onCheckedChange = viewModel::setLinkPreviewsEnabled,
                    )
                },
                modifier = Modifier.clickable {
                    viewModel.setLinkPreviewsEnabled(!state.linkPreviewsEnabled)
                },
            )
            ListItem(
                content = { Text(stringResource(R.string.s_map_previews)) },
                supportingContent = {
                    Text(
                        stringResource(R.string.s_map_previews_explanation),
                    )
                },
                trailingContent = {
                    Switch(
                        checked = state.mapPreviewsEnabled,
                        onCheckedChange = viewModel::setMapPreviewsEnabled,
                    )
                },
                modifier = Modifier.clickable {
                    viewModel.setMapPreviewsEnabled(!state.mapPreviewsEnabled)
                },
            )
            // The assistant question: WHO the words go to, whether this
            // member has agreed, and the way back out of it
            // (docs/protocol.md, "Consenting to the assistant"). Absent
            // where this server named no processor — there is nothing to
            // have agreed to, and a row about it would be a setting for a
            // feature that does not exist here.
            state.assistantProcessor?.takeIf { it.isNotBlank() }?.let { processor ->
                if (state.assistantConsentAt != null) {
                    ListItem(
                        content = { Text(stringResource(R.string.s_agreed)) },
                        supportingContent = {
                            Text(
                                stringResource(
                                    R.string.s_consent_stopping_takes_effect_at_once,
                                    processor,
                                ),
                            )
                        },
                        leadingContent = {
                            Icon(Icons.Outlined.Shield, contentDescription = null)
                        },
                    )
                    ListItem(
                        content = {
                            Text(
                                text = stringResource(R.string.s_stop_sending_my_messages),
                                color = MaterialTheme.colorScheme.error,
                            )
                        },
                        modifier = Modifier.clickable(enabled = !state.busy) {
                            viewModel.setAssistantConsent(false)
                        },
                    )
                } else {
                    ListItem(
                        content = { Text(stringResource(R.string.s_review_and_agree)) },
                        supportingContent = {
                            Text(
                                stringResource(
                                    R.string.s_consent_until_you_agree_nothing_is_sent,
                                    processor,
                                ),
                            )
                        },
                        leadingContent = {
                            Icon(Icons.Outlined.Shield, contentDescription = null)
                        },
                        modifier = Modifier.clickable(enabled = !state.busy) {
                            viewModel.reviewAssistant()
                        },
                    )
                }
                // The SECOND question — whether the assistant may send a
                // short query it writes from this member's words to the
                // lookup providers (docs/protocol.md, "Consenting to the
                // assistant", amended 2026-10-03). Only where this server
                // has a source; never assumed from the answer above.
                val lookupProviders = AssistantLookups.providers(state.assistantLookups)
                when (state.lookupRow) {
                    AssistantLookups.SettingsRow.HIDDEN -> Unit
                    AssistantLookups.SettingsRow.ALLOW -> ListItem(
                        overlineContent = { Text(stringResource(R.string.s_looking_things_up)) },
                        content = { Text(stringResource(R.string.s_review_and_allow_lookups)) },
                        supportingContent = {
                            Text(
                                stringResource(
                                    R.string.s_lookups_until_you_allow,
                                    lookupProvidersPhrase(lookupProviders),
                                ),
                            )
                        },
                        leadingContent = {
                            Icon(Icons.Outlined.TravelExplore, contentDescription = null)
                        },
                        modifier = Modifier.clickable(enabled = !state.busy) {
                            viewModel.reviewAssistant()
                        },
                    )
                    AssistantLookups.SettingsRow.AGREED -> {
                        ListItem(
                            overlineContent = { Text(stringResource(R.string.s_looking_things_up)) },
                            content = { Text(stringResource(R.string.s_agreed)) },
                            supportingContent = {
                                Text(
                                    stringResource(
                                        R.string.s_lookups_stopping_takes_effect,
                                        lookupProvidersPhrase(lookupProviders),
                                    ),
                                )
                            },
                            leadingContent = {
                                Icon(Icons.Outlined.TravelExplore, contentDescription = null)
                            },
                        )
                        ListItem(
                            content = {
                                Text(
                                    text = stringResource(R.string.s_stop_lookups),
                                    color = MaterialTheme.colorScheme.error,
                                )
                            },
                            modifier = Modifier.clickable(enabled = !state.busy) {
                                viewModel.stopLookups()
                            },
                        )
                    }
                }
            }

            // Play's Data safety form takes the policy URL, but the policy
            // has to be reachable from inside the app too — the iOS side
            // carries the same two rows for guideline 5.1.1(i). These open
            // in the browser rather than a WebView on purpose: the policy
            // is a public page and a reader should be able to check the
            // address bar for themselves. The /play/ pages, not /appstore/:
            // they describe FCM and Google Maps, which is what this build
            // actually uses.
            ListItem(
                content = { Text(stringResource(R.string.s_privacy_policy)) },
                leadingContent = { Icon(Icons.Outlined.Shield, contentDescription = null) },
                modifier = Modifier.clickable {
                    uriHandler.openUri("https://nettrash.me/play/familyconnect/privacy.html")
                },
            )
            ListItem(
                content = { Text(stringResource(R.string.s_support)) },
                leadingContent = { Icon(Icons.AutoMirrored.Outlined.HelpOutline, contentDescription = null) },
                modifier = Modifier.clickable {
                    uriHandler.openUri("https://nettrash.me/play/familyconnect/support.html")
                },
            )
            HorizontalDivider(
                modifier = Modifier.padding(start = 16.dp),
                color = MaterialTheme.colorScheme.outlineVariant,
            )

            // -- Session ----------------------------------------------------
            Spacer(Modifier.height(8.dp))
            ListItem(
                content = { Text(stringResource(R.string.s_change_password)) },
                supportingContent = {
                    Text(stringResource(R.string.s_your_other_devices_will_be_signed_out_this_one_stays_signe))
                },
                leadingContent = { Icon(Icons.Filled.Key, contentDescription = null) },
                modifier = Modifier.clickable {
                    viewModel.dismissDialogError()
                    changingPassword = true
                },
            )
            HorizontalDivider(
                modifier = Modifier.padding(start = 16.dp),
                color = MaterialTheme.colorScheme.outlineVariant,
            )
            ListItem(
                content = {
                    Text(stringResource(R.string.s_log_out), color = MaterialTheme.colorScheme.error)
                },
                leadingContent = {
                    Icon(
                        Icons.AutoMirrored.Outlined.ExitToApp,
                        contentDescription = null,
                        modifier = Modifier.size(24.dp),
                        tint = MaterialTheme.colorScheme.error,
                    )
                },
                modifier = Modifier.clickable { confirmLogout = true },
            )
            HorizontalDivider(
                modifier = Modifier.padding(start = 16.dp),
                color = MaterialTheme.colorScheme.outlineVariant,
            )
            // Beside "Log out" on purpose: the in-app, self-service
            // deletion App Store guideline 5.1.1(v) asks for is only
            // self-service if somebody can find it (protocol.md,
            // "Deleting an account").
            ListItem(
                content = {
                    Text(
                        stringResource(R.string.s_delete_account),
                        color = MaterialTheme.colorScheme.error,
                    )
                },
                leadingContent = {
                    Icon(
                        Icons.Outlined.PersonRemove,
                        contentDescription = null,
                        modifier = Modifier.size(24.dp),
                        tint = MaterialTheme.colorScheme.error,
                    )
                },
                modifier = Modifier.clickable {
                    // No older failure in the dialog that opens.
                    viewModel.dismissDialogError()
                    confirmDeleteAccount = true
                },
            )

            Spacer(Modifier.height(24.dp))
            Text(
                // The app's own display name, not a second copy of it —
                // the launcher says "Family" and this said "Family Connect".
                text = "${stringResource(R.string.app_name)} " +
                    "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp),
            )
            Spacer(Modifier.height(24.dp))
        }
    }

    // The consent screen, reached from the row above (docs/protocol.md,
    // "Consenting to the assistant"). The same screen a blocked send
    // raises in the chat, drawn from the family's own switches so it
    // promises what will actually happen.
    if (state.reviewingAssistant) {
        state.assistantProcessor?.takeIf { it.isNotBlank() }?.let { processor ->
            AssistantConsentDialog(
                processor = processor,
                familyHistory = state.familyAiHistory,
                familyVision = state.familyAiVision,
                transcripts = state.assistantTranscribe,
                facts = state.assistantFacts,
                onAgree = { viewModel.setAssistantConsent(true) },
                onDismiss = viewModel::dismissAssistantReview,
                // Asked here too, from either row: "Review and agree" asks
                // both questions, "Review and Allow Lookups…" for a member
                // who already agreed asks only the second.
                lookupProviders = if (state.lookupRow == AssistantLookups.SettingsRow.ALLOW) {
                    AssistantLookups.providers(state.assistantLookups)
                } else {
                    emptyList()
                },
                onAgreeWithLookups = viewModel::agreeWithLookups,
                assistantAgreed = state.assistantConsentAt != null,
            )
        }
    }

    if (confirmLeave) {
        // The answer closes it (#209): it stays up while the request runs,
        // and a refusal is said inside it rather than at the top of the page.
        LaunchedEffect(state.leftFamily) {
            if (state.leftFamily) confirmLeave = false
        }
        // With several families the dialog names the one being left
        // (docs/protocol.md, "Several families"); with one it is today's
        // dialog, word for word.
        val severalFamilies = state.familyCount > 1
        AlertDialog(
            onDismissRequest = {
                if (!state.busy) {
                    confirmLeave = false
                    viewModel.dismissDialogError()
                }
            },
            title = {
                Text(
                    if (severalFamilies) {
                        stringResource(R.string.s_leave_named_family, state.familyName.orEmpty())
                    } else {
                        stringResource(R.string.s_leave_the_family)
                    },
                )
            },
            text = {
                // Three readers, three sentences. An owner is never
                // refused — they hand the family on — so the dialog says
                // who to, and an owner standing alone is told the family
                // goes with them (docs/protocol.md, `POST /families/leave`).
                // Bound to a local first: `state` is a delegated property,
                // so a smart cast off `state.nextOwnerName` is refused.
                // In several families every reader is told what goes and
                // what stays — except the last member, whose family goes
                // with them, which is a different consequence altogether.
                val successor = state.nextOwnerName
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        when {
                            severalFamilies && !(state.isOwner && successor == null) ->
                                stringResource(R.string.s_leave_one_of_families_explanation)
                            !state.isOwner -> stringResource(R.string.s_leave_family_explanation)
                            successor != null ->
                                stringResource(R.string.s_leave_family_explanation_owner, successor)
                            else -> stringResource(R.string.s_leave_family_explanation_last)
                        },
                    )
                    DialogError(state.dialogError)
                }
            },
            confirmButton = {
                DestructiveTextButton(
                    label = stringResource(R.string.s_leave),
                    enabled = !state.busy,
                    onClick = viewModel::leaveFamily,
                )
            },
            dismissButton = {
                TextButton(
                    onClick = {
                        confirmLeave = false
                        viewModel.dismissDialogError()
                    },
                    enabled = !state.busy,
                ) {
                    Text(stringResource(R.string.s_cancel))
                }
            },
        )
    }

    // Where the family went, shown before this screen goes away.
    state.handedOverTo?.let { newOwner ->
        AlertDialog(
            onDismissRequest = { viewModel.acknowledgeHandOver() },
            title = { Text(stringResource(R.string.s_ownership_passed_on)) },
            text = { Text(stringResource(R.string.s_ownership_passed_to, newOwner)) },
            confirmButton = {
                TextButton(onClick = { viewModel.acknowledgeHandOver() }) {
                    Text(stringResource(R.string.s_close))
                }
            },
        )
    }

    if (editingBirthday) {
        BirthdayDialog(
            title = stringResource(R.string.s_birthday),
            birthday = state.birthday,
            busy = state.busy,
            onDismiss = { editingBirthday = false },
            onSave = { month, day ->
                viewModel.setBirthday(month, day)
                editingBirthday = false
            },
            onRemove = {
                viewModel.clearBirthday()
                editingBirthday = false
            },
        )
    }

    // Changed: the dialog closes and the snackbar says so. Decided by the
    // state rather than a callback, so a rotation mid-request still closes it.
    LaunchedEffect(state.passwordChanged) {
        if (state.passwordChanged) {
            changingPassword = false
            currentPassword = ""
            viewModel.acknowledgePasswordChanged()
            snackbarHostState.showSnackbar(passwordChangedLabel)
        }
    }
    if (changingPassword) {
        // Open until the server answers (#209): a wrong current password is
        // said here, next to the field, instead of at the top of the page
        // after the dialog had already closed.
        SetPasswordDialog(
            title = stringResource(R.string.s_change_password),
            explanation = stringResource(R.string.s_your_other_devices_will_be_signed_out_this_one_stays_signe),
            confirmLabel = stringResource(R.string.s_save),
            busy = state.busy,
            currentPassword = currentPassword,
            onCurrentPasswordChange = {
                currentPassword = it
                viewModel.dismissDialogError()
            },
            serverProblem = state.dialogError,
            onDismiss = {
                changingPassword = false
                currentPassword = ""
                viewModel.dismissDialogError()
            },
            onConfirm = { password -> viewModel.changePassword(currentPassword, password) },
        )
    }

    if (confirmLogout) {
        AlertDialog(
            onDismissRequest = { confirmLogout = false },
            title = { Text(stringResource(R.string.s_log_out_2)) },
            text = { Text(stringResource(R.string.s_local_messages_are_removed_from_this_device)) },
            confirmButton = {
                DestructiveTextButton(
                    label = stringResource(R.string.s_log_out),
                    onClick = {
                        confirmLogout = false
                        viewModel.logout()
                    },
                )
            },
            dismissButton = {
                TextButton(onClick = { confirmLogout = false }) {
                    Text(stringResource(R.string.s_cancel))
                }
            },
        )
    }

    if (confirmDeleteAccount) {
        // The dialog stays up while the request is in flight — closing it
        // on tap would throw away a password the person may have to type
        // again. Success navigates away (loggedOut); a failure is said
        // inside it, with the password still typed (#209). It used to close
        // over the error card at the top of the page, out of view.
        DeleteAccountDialog(
            isOwner = state.isOwner,
            busy = state.busy,
            error = state.dialogError,
            onDismiss = {
                confirmDeleteAccount = false
                viewModel.dismissDialogError()
            },
            onConfirm = viewModel::deleteAccount,
        )
    }
}

/**
 * The confirmation for a deletion that cannot be undone.
 *
 * It says exactly what happens before it asks for anything — what is
 * destroyed, what SURVIVES and under whose name, and where the family
 * ends up if the person leaving owns it. The copy is the protocol's
 * ("Deleting an account") in the app's own words, because the one thing
 * a screen like this must not do is surprise somebody afterwards.
 *
 * The password is asked for here rather than trusted from the live
 * session, for the reason the protocol gives: an unattended unlocked
 * phone is exactly what this protects against.
 */
@Composable
private fun DeleteAccountDialog(
    isOwner: Boolean,
    busy: Boolean,
    /** Why the last try failed, said under the password (#209). */
    error: String?,
    onDismiss: () -> Unit,
    onConfirm: (String) -> Unit,
) {
    var password by remember { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(stringResource(R.string.s_delete_your_account)) },
        text = {
            // Scrollable: this is the longest copy in the app, and on a
            // short screen an AlertDialog that cannot scroll pushes its
            // own buttons out of reach — including Cancel.
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    stringResource(R.string.s_delete_account_explanation),
                    style = MaterialTheme.typography.bodyMedium,
                )
                // Only an owner's family can change hands, so only an
                // owner is told about it.
                if (isOwner) {
                    Text(
                        stringResource(R.string.s_delete_account_owner_note),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
                PasswordField(
                    value = password,
                    onValueChange = { password = it },
                    label = stringResource(R.string.s_password),
                    enabled = !busy,
                )
                DialogError(error)
            }
        },
        confirmButton = {
            DestructiveTextButton(
                label = stringResource(R.string.s_delete_account),
                enabled = !busy && password.isNotEmpty(),
                onClick = { onConfirm(password) },
            )
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) {
                Text(stringResource(R.string.s_cancel))
            }
        },
    )
}

/** A dialog's own failure, in the error colour under its fields (#209). */
@Composable
private fun DialogError(message: String?) {
    message ?: return
    Text(
        text = message,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.error,
    )
}
