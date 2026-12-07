@file:OptIn(ExperimentalFoundationApi::class, ExperimentalMaterial3Api::class)

package com.alexgarin.sonalex.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.ToastCenter
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/** Room taken at the bottom by the tab bar, the mini player and the navigation bar. */
val LocalBottomInset = compositionLocalOf { 0.dp }

// MARK: - Press feedback

/** iOS PressableStyle: scales down a little while pressed. Long press = action menu. */
fun Modifier.pressable(
    scale: Float = 0.96f,
    enabled: Boolean = true,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit,
): Modifier = composed {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val s by animateFloatAsState(if (pressed) scale else 1f, spring(dampingRatio = 0.6f, stiffness = 900f), label = "press")
    val haptics = LocalHapticFeedback.current
    this
        .graphicsLayer { scaleX = s; scaleY = s; alpha = if (pressed) 0.85f else 1f }
        .combinedClickable(
            interactionSource = interaction, indication = null, enabled = enabled,
            onLongClick = onLongClick?.let { action -> { haptics.performHapticFeedback(HapticFeedbackType.LongPress); action() } },
            onClick = onClick,
        )
}

/** A list row: grey highlight while pressed (UITableView style). */
fun Modifier.rowClickable(enabled: Boolean = true, onLongClick: (() -> Unit)? = null, onClick: () -> Unit): Modifier = composed {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val haptics = LocalHapticFeedback.current
    val highlight = Theme.colors.fill
    this
        .background(if (pressed) highlight else Color.Transparent)
        .combinedClickable(
            interactionSource = interaction, indication = null, enabled = enabled,
            onLongClick = onLongClick?.let { action -> { haptics.performHapticFeedback(HapticFeedbackType.LongPress); action() } },
            onClick = onClick,
        )
}

// MARK: - Spinner (UIActivityIndicatorView)

@Composable
fun Spinner(modifier: Modifier = Modifier, size: Dp = 20.dp, color: Color = Theme.colors.secondaryLabel) {
    val transition = rememberInfiniteTransition(label = "spinner")
    val step by transition.animateFloat(0f, 8f, infiniteRepeatable(tween(800, easing = LinearEasing)), label = "step")
    Canvas(modifier.size(size)) {
        val c = Offset(this.size.width / 2, this.size.height / 2)
        val r = this.size.minDimension / 2
        val head = step.toInt()
        for (i in 0 until 8) {
            val angle = (i * 45.0 - 90) * PI / 180
            val age = (head - i + 8) % 8
            val alpha = 1f - age / 8f * 0.85f
            val start = Offset(c.x + cos(angle).toFloat() * r * 0.45f, c.y + sin(angle).toFloat() * r * 0.45f)
            val end = Offset(c.x + cos(angle).toFloat() * r * 0.95f, c.y + sin(angle).toFloat() * r * 0.95f)
            drawLine(color.copy(alpha = color.alpha * alpha), start, end, strokeWidth = r * 0.22f, cap = StrokeCap.Round)
        }
    }
}

@Composable
fun LoadingView(modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().height(300.dp), contentAlignment = Alignment.Center) { Spinner(size = 30.dp) }
}

// MARK: - Content unavailable

@Composable
fun EmptyState(
    title: String,
    icon: ImageVector,
    message: String? = null,
    modifier: Modifier = Modifier,
    actions: @Composable ColumnScope.() -> Unit = {},
) {
    Column(modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 40.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(icon, null, Modifier.size(52.dp), tint = Theme.colors.secondaryLabel)
        Spacer(Modifier.height(14.dp))
        Text(title, style = Type.title2.bold(), textAlign = TextAlign.Center)
        if (message != null) {
            Spacer(Modifier.height(6.dp))
            Text(message, style = Type.body, color = Theme.colors.secondaryLabel, textAlign = TextAlign.Center)
        }
        Spacer(Modifier.height(14.dp))
        actions()
    }
}

@Composable
fun AccentButton(text: String, modifier: Modifier = Modifier, icon: ImageVector? = null, filled: Boolean = true,
                 enabled: Boolean = true, loading: Boolean = false, height: Dp = 48.dp, onClick: () -> Unit) {
    Row(
        modifier
            .height(height)
            .clip(RoundedCornerShape(14.dp))
            .background(if (filled) Accent else Accent.copy(alpha = 0.12f))
            .graphicsLayer { alpha = if (enabled) 1f else 0.5f }
            .pressable(scale = 0.98f, enabled = enabled && !loading, onClick = onClick)
            .padding(horizontal = 18.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val content = if (filled) Color.White else Accent
        if (loading) Spinner(size = 20.dp, color = content) else {
            if (icon != null) { Icon(icon, null, tint = content, modifier = Modifier.size(20.dp)); Spacer(Modifier.width(8.dp)) }
            Text(text, style = Type.headline, color = content)
        }
    }
}

// MARK: - Page scaffolds

private val BarHeight = 44.dp

@Composable
private fun statusBarTop(): Dp = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()

/**
 * A tab's root page: large title that scrolls away, and a bar that fades in with the small title
 * (UINavigationBar with prefersLargeTitles). Pull to refresh when `onRefresh` is set.
 */
@Composable
fun RootPage(
    title: String,
    state: LazyListState = rememberLazyListState(),
    back: Boolean = false,
    trailing: @Composable RowScope.() -> Unit = {},
    onRefresh: (suspend () -> Unit)? = null,
    content: LazyListScope.() -> Unit,
) {
    val top = statusBarTop()
    val density = LocalDensity.current
    val scrolled by remember { derivedStateOf { state.firstVisibleItemIndex > 0 || state.firstVisibleItemScrollOffset > with(density) { 38.dp.roundToPx() } } }
    val scrollToTop = AppRouter.scrollToTop
    val seenScrollToTop = androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableIntStateOf(scrollToTop) }
    LaunchedEffect(scrollToTop) {
        // Only a new tap on the active tab (not the count left over from before).
        if (scrollToTop != seenScrollToTop.intValue) {
            seenScrollToTop.intValue = scrollToTop
            if (!back) state.animateScrollToItem(0)
        }
    }
    Box(Modifier.fillMaxSize().background(Theme.colors.background)) {
        Refreshable(onRefresh) {
            LazyColumn(
                state = state,
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(top = top + BarHeight, bottom = LocalBottomInset.current + 16.dp),
            ) {
                item(key = "__largeTitle") {
                    Text(title, style = Type.largeTitle, modifier = Modifier.padding(start = 20.dp, end = 20.dp, top = 0.dp, bottom = 6.dp))
                }
                content()
            }
        }
        TopBar(title = title, showTitle = scrolled, solid = scrolled, back = back, trailing = trailing)
    }
}

/**
 * A pushed page: back chevron, inline title once the header scrolled away, trailing actions.
 * `transparentBar`: the content goes under the bar (artist photos), white icons until scrolled.
 */
@Composable
fun DetailPage(
    title: String,
    state: LazyListState = rememberLazyListState(),
    titleAfterPx: Int? = null,
    transparentBar: Boolean = false,
    trailing: @Composable RowScope.() -> Unit = {},
    onRefresh: (suspend () -> Unit)? = null,
    background: Color = Theme.colors.background,
    content: LazyListScope.() -> Unit,
) {
    val top = statusBarTop()
    val density = LocalDensity.current
    val threshold = titleAfterPx ?: with(density) { 300.dp.roundToPx() }
    val scrolled by remember(threshold) { derivedStateOf { state.firstVisibleItemIndex > 0 || state.firstVisibleItemScrollOffset > threshold } }
    val anyScroll by remember { derivedStateOf { state.firstVisibleItemIndex > 0 || state.firstVisibleItemScrollOffset > 4 } }
    Box(Modifier.fillMaxSize().background(background)) {
        Refreshable(onRefresh) {
            LazyColumn(
                state = state,
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(top = if (transparentBar) 0.dp else top + BarHeight, bottom = LocalBottomInset.current + 16.dp),
                content = content,
            )
        }
        TopBar(title = title, showTitle = scrolled, solid = if (transparentBar) scrolled else anyScroll, back = true,
            onImage = transparentBar && !scrolled, trailing = trailing)
    }
}

@Composable
private fun Refreshable(onRefresh: (suspend () -> Unit)?, content: @Composable BoxScope.() -> Unit) {
    if (onRefresh == null) {
        Box(Modifier.fillMaxSize(), content = content)
        return
    }
    var refreshing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    PullToRefreshBox(
        isRefreshing = refreshing,
        onRefresh = {
            refreshing = true
            scope.launch {
                try { onRefresh() } finally { refreshing = false }
            }
        },
        modifier = Modifier.fillMaxSize(),
        content = content,
    )
}

/** UINavigationBar: back chevron, centered inline title, trailing buttons. */
@Composable
fun TopBar(
    title: String,
    showTitle: Boolean,
    solid: Boolean,
    back: Boolean,
    onImage: Boolean = false,
    trailing: @Composable RowScope.() -> Unit = {},
) {
    val top = statusBarTop()
    val barAlpha by animateFloatAsState(if (solid) 1f else 0f, tween(200), label = "bar")
    val titleAlpha by animateFloatAsState(if (showTitle) 1f else 0f, tween(200), label = "title")
    val tint = if (onImage) Color.White else Accent
    Box(
        Modifier
            .fillMaxWidth()
            .background(Theme.colors.bar.copy(alpha = Theme.colors.bar.alpha * barAlpha))
            .padding(top = top)
            .height(BarHeight),
    ) {
        if (barAlpha > 0.01f) {
            Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(0.5.dp).background(Theme.colors.separator.copy(alpha = barAlpha * 0.7f)))
        }
        Text(
            title,
            style = Type.headline,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.align(Alignment.Center).padding(horizontal = 96.dp).graphicsLayer { alpha = titleAlpha },
        )
        if (back) {
            Box(
                Modifier
                    .align(Alignment.CenterStart)
                    .padding(start = 6.dp)
                    .size(40.dp)
                    .then(if (onImage) Modifier.clip(CircleShape).background(Color.Black.copy(alpha = 0.28f)) else Modifier)
                    .pressable(scale = 0.88f) { AppRouter.pop() },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Sym.back, "Back", tint = tint, modifier = Modifier.size(22.dp))
            }
        }
        CompositionLocalProvider(LocalBarTint provides tint) {
            Row(
                Modifier.align(Alignment.CenterEnd).padding(end = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
                content = trailing,
            )
        }
    }
}

val LocalBarTint = compositionLocalOf { Accent }

/** A toolbar icon button (accent, or white over a photo). */
@Composable
fun BarButton(icon: ImageVector, description: String?, tint: Color = LocalBarTint.current, onClick: () -> Unit) {
    Box(Modifier.size(40.dp).pressable(scale = 0.88f, onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, description, tint = tint, modifier = Modifier.size(24.dp))
    }
}

// MARK: - Sections

/** Section title with optional "›" link. */
@Composable
fun SectionHeader(title: String, destination: Route? = null, modifier: Modifier = Modifier) {
    val content = @Composable {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, style = Type.title2.bold(), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (destination != null) {
                Spacer(Modifier.width(2.dp))
                Icon(Sym.chevronRight, null, tint = Theme.colors.secondaryLabel, modifier = Modifier.size(26.dp))
            }
        }
    }
    Box(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp)
            .then(if (destination != null) Modifier.pressable(scale = 0.98f) { AppRouter.open(destination) } else Modifier),
    ) { content() }
}

/** Section title followed by a horizontally paging row (snaps like iOS's viewAligned). */
@Composable
fun Shelf(title: String, destination: Route? = null, spacing: Dp = 14.dp, content: LazyListScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionHeader(title, destination)
        HorizontalShelf(spacing = spacing, content = content)
    }
}

@Composable
fun HorizontalShelf(spacing: Dp = 14.dp, verticalAlignment: Alignment.Vertical = Alignment.Top, content: LazyListScope.() -> Unit) {
    val state = rememberLazyListState()
    LazyRow(
        state = state,
        flingBehavior = rememberSnapFlingBehavior(state),
        contentPadding = PaddingValues(horizontal = 20.dp),
        horizontalArrangement = Arrangement.spacedBy(spacing),
        verticalAlignment = verticalAlignment,
        content = content,
    )
}

@Composable
fun Hairline(modifier: Modifier = Modifier, start: Dp = 0.dp) {
    Box(modifier.padding(start = start).fillMaxWidth().height(0.5.dp).background(Theme.colors.separator))
}

// MARK: - Search field (UISearchBar)

@Composable
fun SearchField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    onSubmit: () -> Unit = {},
) {
    Row(
        modifier
            .fillMaxWidth()
            .height(38.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(Theme.colors.fill)
            .padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Sym.search, null, tint = Theme.colors.secondaryLabel, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(6.dp))
        Box(Modifier.weight(1f)) {
            if (value.isEmpty()) Text(placeholder, style = Type.body, color = Theme.colors.secondaryLabel, maxLines = 1)
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                singleLine = true,
                textStyle = Type.body.copy(color = Theme.colors.label),
                cursorBrush = SolidColor(Accent),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { onSubmit() }),
                modifier = Modifier.fillMaxWidth(),
            )
        }
        if (value.isNotEmpty()) {
            Box(Modifier.size(28.dp).pressable { onValueChange("") }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(17.dp).clip(CircleShape).background(Theme.colors.secondaryLabel), contentAlignment = Alignment.Center) {
                    Icon(Sym.close, "Clear", tint = Theme.colors.background, modifier = Modifier.size(12.dp))
                }
            }
        }
    }
}

// MARK: - Avatar

private val AvatarPalette = listOf(
    Color(0.49f, 0.36f, 1f), Color(1f, 0.36f, 0.62f), Color(0.24f, 0.81f, 0.56f), Color(1f, 0.71f, 0.28f),
    Color(0.3f, 0.76f, 1f), Color(0.69f, 0.47f, 1f), Color(1f, 0.48f, 0.35f), Color(0.36f, 0.88f, 0.82f),
)

fun avatarColor(name: String): Color = AvatarPalette[name.sumOf { it.code } % AvatarPalette.size]

/** A user's initial on their color (always the same color for the same name). */
@Composable
fun Avatar(name: String, size: Dp = 44.dp, modifier: Modifier = Modifier) {
    val color = avatarColor(name)
    Box(
        modifier.size(size).clip(CircleShape).background(Brush.verticalGradient(listOf(color, color.copy(alpha = 0.7f)))),
        contentAlignment = Alignment.Center,
    ) {
        Text(name.take(1).uppercase(), color = Color.White, fontSize = (size.value * 0.42f).sp, fontWeight = FontWeight.Bold)
    }
}

// MARK: - Toast (Apple-style HUD)

@Composable
fun ToastOverlay() {
    val toast = ToastCenter.toast
    val haptics = LocalHapticFeedback.current
    LaunchedEffect(toast?.id) { if (toast != null) haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove) }
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        AnimatedVisibility(
            visible = toast != null,
            enter = fadeIn(tween(200)) + scaleIn(initialScale = 0.85f),
            exit = fadeOut(tween(250)) + scaleOut(targetScale = 0.9f),
        ) {
            val shown = remember { mutableStateOf(toast) }
            if (toast != null) shown.value = toast
            val t = shown.value ?: return@AnimatedVisibility
            Column(
                Modifier
                    .widthIn(min = 160.dp, max = 240.dp)
                    .shadow(20.dp, RoundedCornerShape(22.dp), ambientColor = Color.Black.copy(alpha = 0.15f), spotColor = Color.Black.copy(alpha = 0.15f))
                    .clip(RoundedCornerShape(22.dp))
                    .background(Theme.colors.bar)
                    .padding(22.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(t.icon, null, Modifier.size(44.dp), tint = Theme.colors.label.copy(alpha = 0.85f))
                Spacer(Modifier.height(12.dp))
                Text(t.message, style = Type.subheadline.semibold(), textAlign = TextAlign.Center)
            }
        }
    }
}

// MARK: - Sheets & dialogs

/** A sheet with an iOS navigation header (Cancel · Title · OK). */
@Composable
fun Sheet(
    onDismiss: () -> Unit,
    title: String? = null,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
    fullHeight: Boolean = false,
    content: @Composable ColumnScope.() -> Unit,
) {
    // Opened at its content's height (or full screen), never half-shown behind the system bars.
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = state,
        containerColor = Theme.colors.elevated,
        contentColor = Theme.colors.label,
        shape = RoundedCornerShape(topStart = 12.dp, topEnd = 12.dp),
        dragHandle = {
            Box(Modifier.padding(top = 6.dp, bottom = 2.dp).size(36.dp, 5.dp).clip(CircleShape).background(Theme.colors.gray2.copy(alpha = 0.6f)))
        },
    ) {
        if (title != null || leading != null || trailing != null) {
            Box(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 8.dp)) {
                Box(Modifier.align(Alignment.CenterStart)) { leading?.invoke() }
                if (title != null) {
                    Text(title, style = Type.headline, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.align(Alignment.Center).padding(horizontal = 80.dp))
                }
                Box(Modifier.align(Alignment.CenterEnd)) { trailing?.invoke() }
            }
        }
        Column(Modifier.fillMaxWidth().then(if (fullHeight) Modifier.fillMaxSize() else Modifier)) { content() }
        Spacer(Modifier.height(WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()))
    }
}

/** An accent text button (sheet headers, dialogs). */
@Composable
fun TextAction(text: String, bold: Boolean = false, enabled: Boolean = true, color: Color = Accent, onClick: () -> Unit) {
    Text(
        text,
        style = if (bold) Type.headline else Type.body,
        color = color.copy(alpha = if (enabled) 1f else 0.4f),
        modifier = Modifier.padding(horizontal = 8.dp, vertical = 8.dp).pressable(scale = 0.94f, enabled = enabled, onClick = onClick),
    )
}

/** UIAlertController with a text field (rename, new playlist…). */
@Composable
fun TextInputDialog(
    title: String,
    initial: String = "",
    placeholder: String = "",
    message: String? = null,
    confirm: String = "Save",
    onDismiss: () -> Unit,
    onConfirm: (String) -> Unit,
) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Theme.colors.elevated,
        title = { Text(title, style = Type.headline) },
        text = {
            Column {
                if (message != null) {
                    Text(message, style = Type.footnote, color = Theme.colors.secondaryLabel)
                    Spacer(Modifier.height(10.dp))
                }
                AppTextField(text, { text = it }, placeholder, onDone = { onConfirm(text); onDismiss() })
            }
        },
        confirmButton = { TextButton(onClick = { onConfirm(text); onDismiss() }) { Text(confirm, color = Accent, fontWeight = FontWeight.SemiBold) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel", color = Accent) } },
    )
}

/** Confirmation for a destructive action (UIAlertController .actionSheet). */
@Composable
fun ConfirmDialog(title: String, action: String, message: String? = null, destructive: Boolean = true,
                  onDismiss: () -> Unit, onConfirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Theme.colors.elevated,
        title = { Text(title, style = Type.headline) },
        text = message?.let { { Text(it, style = Type.subheadline, color = Theme.colors.secondaryLabel) } },
        confirmButton = {
            TextButton(onClick = { onConfirm(); onDismiss() }) {
                Text(action, color = if (destructive) Color(0xFFFF3B30) else Accent, fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel", color = Accent) } },
    )
}

@Composable
fun AppTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    password: Boolean = false,
    keyboard: KeyboardType = KeyboardType.Text,
    singleLine: Boolean = true,
    onDone: () -> Unit = {},
) {
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        placeholder = { Text(placeholder, color = Theme.colors.tertiaryLabel) },
        singleLine = singleLine,
        visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions(keyboardType = if (password) KeyboardType.Password else keyboard, imeAction = ImeAction.Done,
            autoCorrectEnabled = false),
        keyboardActions = KeyboardActions(onDone = { onDone() }),
        shape = RoundedCornerShape(10.dp),
        colors = OutlinedTextFieldDefaults.colors(
            focusedBorderColor = Accent, unfocusedBorderColor = Theme.colors.separator, cursorColor = Accent,
            focusedContainerColor = Theme.colors.fill.copy(alpha = 0.3f), unfocusedContainerColor = Theme.colors.fill.copy(alpha = 0.3f),
        ),
        textStyle = Type.body,
        modifier = modifier.fillMaxWidth(),
    )
}

/** Grouped list section (Form / insetGrouped List). */
@Composable
fun GroupedSection(
    header: String? = null,
    footer: String? = null,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        if (header != null) {
            Text(header.uppercase(), style = Type.footnote, color = Theme.colors.secondaryLabel,
                modifier = Modifier.padding(start = 16.dp, bottom = 6.dp, top = 18.dp))
        } else {
            Spacer(Modifier.height(18.dp))
        }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Theme.colors.secondaryGroupedBackground), content = content)
        if (footer != null) {
            Text(footer, style = Type.footnote, color = Theme.colors.secondaryLabel, modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 6.dp))
        }
    }
}

/** A row inside a GroupedSection. */
@Composable
fun GroupedRow(
    title: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    value: String? = null,
    color: Color = Theme.colors.label,
    showDivider: Boolean = true,
    trailing: (@Composable () -> Unit)? = null,
    onClick: (() -> Unit)? = null,
) {
    Column(modifier.fillMaxWidth().then(if (onClick != null) Modifier.rowClickable(onClick = onClick) else Modifier)) {
        Row(Modifier.fillMaxWidth().height(48.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            if (icon != null) {
                Icon(icon, null, tint = if (color == Theme.colors.label) Accent else color, modifier = Modifier.size(22.dp))
                Spacer(Modifier.width(14.dp))
            }
            Text(title, style = Type.body, color = color, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (value != null) Text(value, style = Type.body, color = Theme.colors.secondaryLabel, maxLines = 1)
            trailing?.invoke()
        }
        if (showDivider) Hairline(start = if (icon != null) 52.dp else 16.dp)
    }
}

/** "Done" text style used in headers (iOS bold confirm). */
val DoneStyle: TextStyle get() = Type.headline
