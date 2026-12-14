package org.happynotes.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import org.happynotes.ffi.AppearanceSettingsDto
import org.happynotes.ffi.ThemeModeDto

fun parseHexColorOrNull(hex: String?): Color? {
    val cleaned = hex?.trim()?.removePrefix("#") ?: return null
    val rgb = when (cleaned.length) {
        6 -> cleaned
        8 -> cleaned.substring(2)
        else -> return null
    }
    val value = rgb.toLongOrNull(16) ?: return null
    return Color((0xFF000000L or value).toInt())
}

@Composable
fun HappyNotesTheme(
    appearance: AppearanceSettingsDto?,
    content: @Composable () -> Unit
) {
    val isDark = when (appearance?.theme) {
        ThemeModeDto.DARK -> true
        ThemeModeDto.LIGHT -> false
        else -> isSystemInDarkTheme()
    }

    val accent = parseHexColorOrNull(appearance?.primaryColor) ?: Color(0xFF4275D6)

    val colorScheme = if (isDark) {
        darkColorScheme(
            primary = accent,
            onPrimary = Color.White,
            secondary = accent.copy(alpha = 0.85f),
            background = Color(0xFF141518),
            surface = Color(0xFF1C1E22),
            surfaceVariant = Color(0xFF262930),
            onBackground = Color(0xFFECEEF2),
            onSurface = Color(0xFFECEEF2),
            onSurfaceVariant = Color(0xFFA7AEBC),
            outline = Color(0xFF393E48)
        )
    } else {
        lightColorScheme(
            primary = accent,
            onPrimary = Color.White,
            secondary = accent.copy(alpha = 0.85f),
            background = Color(0xFFF8F9FB),
            surface = Color(0xFFFFFFFF),
            surfaceVariant = Color(0xFFEEF1F6),
            onBackground = Color(0xFF15181E),
            onSurface = Color(0xFF15181E),
            onSurfaceVariant = Color(0xFF5D6575),
            outline = Color(0xFFD7DCE5)
        )
    }

    MaterialTheme(
        colorScheme = colorScheme,
        content = content
    )
}
