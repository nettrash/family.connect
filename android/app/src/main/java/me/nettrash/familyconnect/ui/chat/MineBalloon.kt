/*
 * MineBalloon.kt
 * Family Connect (Android)
 *
 * The reader's own balloon (#261, b24): the brand blue with white words, in
 * both themes and whatever the wallpaper's colours. It was primaryContainer —
 * a pale tint under dynamic colour, the one client where my words did not
 * stand out the way they do on the iPhone, the Mac and Windows
 * (docs/composer-and-wide-layout-2026-10-20.md: iOS is canonical). The pair
 * is Windows' own (`Palette.Surface`), and the web's (`--mine-fill`):
 * #0D47A1, the app's accent, in the light theme, 8.6 : 1 under white;
 * #1E5BC6 in the dark one, 6.2 : 1, where the deep shade would go muddy
 * against the window.
 *
 * Most of what a balloon holds already takes LocalContentColor, which is
 * white here. What draws in the ACCENT — a voice message's play disc and
 * bars, the seen tick, "N replies" — asks [balloonAccent] instead of
 * `colorScheme.primary`, which would be blue on blue. Quiet words — a time,
 * "edited", a file's size — ask [quietInk]: the 70 % the pale balloon could
 * afford is 4 : 1 on the dark scheme's blue, and less on a box drawn on it.
 *
 * iOS counterpart: ios/FamilyConnect/Views/MessageBubbleView.swift
 * (`bubbleContentColor`); Windows: win/src/FamilyConnect.App/Views/Palette.cs;
 * web: web/styles.css (`.bubble.is-mine`)
 */

package me.nettrash.familyconnect.ui.chat

import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance

/** The balloon in the light theme. */
internal val MineBalloonLight = Color(0xFF0D47A1)

/** The balloon in the dark theme. */
internal val MineBalloonDark = Color(0xFF1E5BC6)

/** Its words, in both. */
internal val OnMineBalloon = Color.White

/** An error on it: the theme's error red is under 2 : 1 on the blue. */
internal val MineBalloonError = Color(0xFFFFDAD6)

/** Set inside my own balloon (not a bare one: a few emoji, pictures alone). */
internal val LocalOnMineBalloon = staticCompositionLocalOf { false }

/** The balloon's colour in the theme in force. */
@Composable
@ReadOnlyComposable
internal fun mineBalloonColor(): Color =
    if (MaterialTheme.colorScheme.surface.luminance() < 0.5f) MineBalloonDark else MineBalloonLight

/** The accent where this is drawn: white on my balloon, the theme's primary anywhere else. */
@Composable
@ReadOnlyComposable
internal fun balloonAccent(): Color =
    if (LocalOnMineBalloon.current) OnMineBalloon else MaterialTheme.colorScheme.primary

/** What sits ON that accent (a play disc's glyph): the balloon's blue, or onPrimary. */
@Composable
@ReadOnlyComposable
internal fun onBalloonAccent(): Color =
    if (LocalOnMineBalloon.current) mineBalloonColor() else MaterialTheme.colorScheme.onPrimary

/** The error colour where this is drawn. */
@Composable
@ReadOnlyComposable
internal fun balloonError(): Color =
    if (LocalOnMineBalloon.current) MineBalloonError else MaterialTheme.colorScheme.error

/**
 * The least white quiet words take on my balloon: 4.5 : 1 on the dark
 * scheme's blue with a box of up to 12 % white under them (a quote, a file,
 * a poll's option). The web's own figure is 95 %.
 */
internal const val QUIET_ON_MINE = 0.94f

/** A poll option's ground on my balloon, and its bar over that: 12 % at most together. */
internal const val POLL_GROUND_ON_MINE = 0.05f
internal const val POLL_FILL_ON_MINE = 0.07f

/** Quiet words at [alpha] of [ink] — and at least [QUIET_ON_MINE] on my balloon. */
@Composable
@ReadOnlyComposable
internal fun quietInk(alpha: Float, ink: Color = LocalContentColor.current): Color =
    ink.copy(alpha = if (LocalOnMineBalloon.current) maxOf(alpha, QUIET_ON_MINE) else alpha)
