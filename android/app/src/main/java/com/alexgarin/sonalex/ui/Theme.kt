package com.alexgarin.sonalex.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/** The iOS app's accent (Color.appAccent). */
val Accent = Color(0xFF7C5CFF)

/** iOS system colors (UIKit's semantic colors), light and dark. */
@Immutable
data class AppColors(
    val isDark: Boolean,
    val background: Color,
    val secondaryBackground: Color,
    val groupedBackground: Color,
    val secondaryGroupedBackground: Color,
    val label: Color,
    val secondaryLabel: Color,
    val tertiaryLabel: Color,
    val separator: Color,
    val gray5: Color,
    val gray2: Color,
    /** secondarySystemFill: the grey of Play / Shuffle buttons, search fields… */
    val fill: Color,
    /** Bars (tab bar, navigation bar) once content scrolls under them. */
    val bar: Color,
    /** Sheets and floating panels. */
    val elevated: Color,
)

val LightColors = AppColors(
    isDark = false,
    background = Color.White,
    secondaryBackground = Color(0xFFF2F2F7),
    groupedBackground = Color(0xFFF2F2F7),
    secondaryGroupedBackground = Color.White,
    label = Color.Black,
    secondaryLabel = Color(0x993C3C43),
    tertiaryLabel = Color(0x4D3C3C43),
    separator = Color(0x4A3C3C43),
    gray5 = Color(0xFFE5E5EA),
    gray2 = Color(0xFFAEAEB2),
    fill = Color(0x29787880),
    bar = Color(0xF2F9F9F9),
    elevated = Color.White,
)

val DarkColors = AppColors(
    isDark = true,
    background = Color.Black,
    secondaryBackground = Color(0xFF1C1C1E),
    groupedBackground = Color.Black,
    secondaryGroupedBackground = Color(0xFF1C1C1E),
    label = Color.White,
    secondaryLabel = Color(0x99EBEBF5),
    tertiaryLabel = Color(0x4DEBEBF5),
    separator = Color(0x99545458),
    gray5 = Color(0xFF2C2C2E),
    gray2 = Color(0xFF636366),
    fill = Color(0x52787880),
    bar = Color(0xF0161618),
    elevated = Color(0xFF1C1C1E),
)

val LocalAppColors = staticCompositionLocalOf { LightColors }

object Theme {
    val colors: AppColors
        @Composable @ReadOnlyComposable get() = LocalAppColors.current
}

/** iOS Dynamic Type, default size ("Large"). */
object Type {
    val largeTitle = TextStyle(fontSize = 34.sp, lineHeight = 41.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.4).sp)
    val title = TextStyle(fontSize = 28.sp, lineHeight = 34.sp, letterSpacing = (-0.3).sp)
    val title2 = TextStyle(fontSize = 22.sp, lineHeight = 28.sp, letterSpacing = (-0.2).sp)
    val title3 = TextStyle(fontSize = 20.sp, lineHeight = 25.sp, letterSpacing = (-0.2).sp)
    val headline = TextStyle(fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.2).sp)
    val body = TextStyle(fontSize = 17.sp, lineHeight = 22.sp, letterSpacing = (-0.2).sp)
    val callout = TextStyle(fontSize = 16.sp, lineHeight = 21.sp, letterSpacing = (-0.15).sp)
    val subheadline = TextStyle(fontSize = 15.sp, lineHeight = 20.sp, letterSpacing = (-0.1).sp)
    val footnote = TextStyle(fontSize = 13.sp, lineHeight = 18.sp)
    val caption = TextStyle(fontSize = 12.sp, lineHeight = 16.sp)
    val caption2 = TextStyle(fontSize = 11.sp, lineHeight = 13.sp)
}

fun TextStyle.bold() = copy(fontWeight = FontWeight.Bold)
fun TextStyle.semibold() = copy(fontWeight = FontWeight.SemiBold)
fun TextStyle.medium() = copy(fontWeight = FontWeight.Medium)
fun TextStyle.heavy() = copy(fontWeight = FontWeight.ExtraBold)

@Composable
fun SonalexTheme(dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val colors = if (dark) DarkColors else LightColors
    val scheme = if (dark) {
        darkColorScheme(primary = Accent, secondary = Accent, background = colors.background, surface = colors.elevated,
            onSurface = colors.label, onBackground = colors.label, surfaceVariant = colors.secondaryBackground,
            surfaceContainerLow = colors.elevated, surfaceContainer = colors.elevated, surfaceContainerHigh = colors.secondaryBackground,
            outline = colors.separator, outlineVariant = colors.separator)
    } else {
        lightColorScheme(primary = Accent, secondary = Accent, background = colors.background, surface = colors.elevated,
            onSurface = colors.label, onBackground = colors.label, surfaceVariant = colors.secondaryBackground,
            surfaceContainerLow = colors.elevated, surfaceContainer = colors.elevated, surfaceContainerHigh = colors.secondaryBackground,
            outline = colors.separator, outlineVariant = colors.separator)
    }
    MaterialTheme(colorScheme = scheme) {
        CompositionLocalProvider(LocalAppColors provides colors, LocalContentColor provides colors.label) {
            content()
        }
    }
}
