package com.alexgarin.sonalex.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.alexgarin.sonalex.R
import com.alexgarin.sonalex.core.AppInfo
import com.alexgarin.sonalex.core.Community
import com.alexgarin.sonalex.core.JellyfinClient
import com.alexgarin.sonalex.core.MusicService
import com.alexgarin.sonalex.core.Notifier
import com.alexgarin.sonalex.core.SessionStore
import com.alexgarin.sonalex.core.Sym
import com.alexgarin.sonalex.core.openUrl
import com.alexgarin.sonalex.ui.Accent
import com.alexgarin.sonalex.ui.AccentButton
import com.alexgarin.sonalex.ui.AppTextField
import com.alexgarin.sonalex.ui.GroupedSection
import com.alexgarin.sonalex.ui.Hairline
import com.alexgarin.sonalex.ui.Segmented
import com.alexgarin.sonalex.ui.Sheet
import com.alexgarin.sonalex.ui.Spinner
import com.alexgarin.sonalex.ui.TextAction
import com.alexgarin.sonalex.ui.Theme
import com.alexgarin.sonalex.ui.Type
import com.alexgarin.sonalex.ui.bold
import com.alexgarin.sonalex.ui.pressable
import com.alexgarin.sonalex.ui.semibold
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun LoginScreen() {
    var server by remember { mutableStateOf(SessionStore.lastServer) }
    var username by remember { mutableStateOf(SessionStore.lastUser) }
    var password by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var signingUp by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    val context = LocalContext.current
    val userFocus = remember { FocusRequester() }
    val passwordFocus = remember { FocusRequester() }

    fun signIn() {
        if (loading || server.isBlank() || username.isBlank()) return
        focus.clearFocus()
        keyboard?.hide()
        loading = true
        error = null
        scope.launch {
            try {
                val s = JellyfinClient.login(server, username, password)
                SessionStore.lastServer = s.server
                SessionStore.lastUser = username
                SessionStore.signIn(s)
            } catch (e: Exception) {
                error = e.message
            } finally {
                loading = false
            }
        }
    }

    Box(Modifier.fillMaxSize().background(Theme.colors.groupedBackground)) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).windowInsetsPadding(WindowInsets.safeDrawing).imePadding()
                .padding(horizontal = 24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Column(Modifier.widthIn(max = 500.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(28.dp)) {
                Spacer(Modifier.height(30.dp))
                Image(painterResource(R.drawable.logo), null, Modifier.size(112.dp)
                    .shadow(24.dp, RoundedCornerShape(26.dp), ambientColor = Accent.copy(alpha = 0.35f), spotColor = Accent.copy(alpha = 0.35f))
                    .clip(RoundedCornerShape(26.dp)))
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(AppInfo.NAME, style = Type.largeTitle)
                    Text("Sign in to your Jellyfin server\nto get all your music.", style = Type.body, color = Theme.colors.secondaryLabel,
                        textAlign = TextAlign.Center)
                }
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Theme.colors.secondaryGroupedBackground)) {
                    LoginField(Sym.server, server, { server = it }, "https://jellyfin.example.com", KeyboardType.Uri,
                        onNext = { userFocus.requestFocus() })
                    Hairline(start = 52.dp)
                    LoginField(Sym.person, username, { username = it }, "Username", KeyboardType.Text, Modifier.focusRequester(userFocus),
                        onNext = { passwordFocus.requestFocus() })
                    Hairline(start = 52.dp)
                    LoginField(Sym.lock, password, { password = it }, "Password", KeyboardType.Password, Modifier.focusRequester(passwordFocus),
                        password = true, imeAction = ImeAction.Go, onNext = { signIn() })
                }
                AnimatedVisibility(error != null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Sym.error, null, tint = Color(0xFFFF3B30), modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(error ?: "", style = Type.footnote, color = Color(0xFFFF3B30), textAlign = TextAlign.Center)
                    }
                }
                AccentButton("Sign In", Modifier.fillMaxWidth(), enabled = server.isNotBlank() && username.isNotBlank(), loading = loading,
                    height = 52.dp) { signIn() }
                AccentButton(if (Community.pendingSignUp == null) "Create an Account" else "Your Request Is Waiting…",
                    Modifier.fillMaxWidth().padding(top = 0.dp), filled = false) { signingUp = true }
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp),
                    modifier = Modifier.padding(top = 8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Sym.seal, null, tint = Accent, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Works with any Jellyfin server", style = Type.subheadline.semibold(), color = Accent)
                    }
                    Text("Sonalex plays the music of your own Jellyfin server: nothing is stored on ours. The free, optional Sonalex " +
                        "server adds Mix transitions and playback that moves between your devices.",
                        style = Type.footnote, color = Theme.colors.secondaryLabel, textAlign = TextAlign.Center)
                    Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                        LinkLabel("Project on GitHub", Sym.code) { openUrl(context, AppInfo.REPOSITORY) }
                        LinkLabel("Discover Jellyfin", Sym.server) { openUrl(context, AppInfo.JELLYFIN) }
                    }
                    Text("Privacy", style = Type.caption, color = Theme.colors.secondaryLabel,
                        modifier = Modifier.pressable { openUrl(context, AppInfo.PRIVACY) })
                }
                Spacer(Modifier.height(20.dp))
            }
        }
    }
    if (signingUp) {
        val pending = Community.pendingSignUp
        SignUpSheet(initialServer = pending?.server ?: server, resuming = pending) { signingUp = false }
    }
}

@Composable
private fun LinkLabel(text: String, icon: ImageVector, onClick: () -> Unit) {
    Row(Modifier.pressable(onClick = onClick), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = Accent, modifier = Modifier.size(16.dp))
        Spacer(Modifier.width(4.dp))
        Text(text, style = Type.footnote.semibold(), color = Accent)
    }
}

@Composable
private fun LoginField(
    icon: ImageVector, value: String, onChange: (String) -> Unit, placeholder: String, keyboard: KeyboardType,
    modifier: Modifier = Modifier, password: Boolean = false, imeAction: ImeAction = ImeAction.Next, onNext: () -> Unit,
) {
    Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = Accent, modifier = Modifier.width(24.dp).size(20.dp))
        Spacer(Modifier.width(14.dp))
        Box(Modifier.weight(1f)) {
            if (value.isEmpty()) Text(placeholder, style = Type.body, color = Theme.colors.tertiaryLabel, maxLines = 1)
            BasicTextField(
                value = value,
                onValueChange = onChange,
                singleLine = true,
                textStyle = Type.body.copy(color = Theme.colors.label),
                cursorBrush = SolidColor(Accent),
                visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
                    keyboardType = keyboard, imeAction = imeAction),
                keyboardActions = KeyboardActions(onNext = { onNext() }, onGo = { onNext() }, onDone = { onNext() }),
                modifier = modifier.fillMaxWidth(),
            )
        }
    }
}

// MARK: - Sign up

private enum class Step { SERVER, DETAILS, WAITING, REFUSED }

/**
 * "Create an account": asks the owner of a Sonalex server to join it. The account is made at once but
 * stays off until the owner accepts; then this screen signs in by itself.
 */
@Composable
fun SignUpSheet(initialServer: String, resuming: Community.SignUp?, onDismiss: () -> Unit) {
    var step by remember { mutableStateOf(if (resuming == null) Step.SERVER else Step.WAITING) }
    var server by remember { mutableStateOf(initialServer) }
    var info by remember { mutableStateOf<Community.ServerInfo?>(null) }
    var name by remember { mutableStateOf(resuming?.name ?: "") }
    var password by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf("") }
    var service by remember { mutableStateOf(MusicService.NONE) }
    var deezer by remember { mutableStateOf("") }
    var spotifyToken by remember { mutableStateOf("") }
    var signUp by remember { mutableStateOf(resuming) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    val services = info?.providers?.let { p ->
        MusicService.entries.filter { when (it) { MusicService.SPOTIFY -> p.spotify; MusicService.DEEZER -> p.deezer; MusicService.NONE -> true } }
    } ?: listOf(MusicService.NONE)
    val canSubmit = name.trim().length >= 2 && password.length >= 6 && password == confirm &&
        (service != MusicService.DEEZER || deezer.isNotBlank())

    fun checkServer() {
        val address = JellyfinClient.normalize(server)
        working = true
        error = null
        scope.launch {
            try {
                info = Community.serverInfo(address)
                server = address
                step = Step.DETAILS
            } catch (e: Exception) {
                error = e.message
            } finally {
                working = false
            }
        }
    }

    fun submit() {
        if (!canSubmit) {
            if (password != confirm) error = "The passwords don't match."
            return
        }
        working = true
        error = null
        scope.launch {
            try {
                val request = Community.requestAccount(server, name.trim(), password, service,
                    deezer = if (service == MusicService.DEEZER) deezer.trim() else null,
                    spotifyToken = if (service == MusicService.SPOTIFY) spotifyToken.trim() else null)
                Community.pendingSignUp = request
                signUp = request
                Notifier.wantPermission = true
                step = Step.WAITING
            } catch (e: Exception) {
                error = e.message
            } finally {
                working = false
            }
        }
    }

    // Asks the server every few seconds; signs in once accepted.
    LaunchedEffect(step, signUp?.id) {
        val request = signUp ?: return@LaunchedEffect
        if (step != Step.WAITING) return@LaunchedEffect
        while (true) {
            val status = runCatching { Community.status(request) }.getOrNull()
            if (status?.status == "approved") {
                Community.pendingSignUp = null
                Notifier.post("Welcome to the server!", "Your account is ready, ${status.name}.", "approved-${request.id}")
                while (password.isEmpty()) {
                    error = "You're accepted! Type your password above to sign in."
                    delay(500)
                }
                try {
                    val s = JellyfinClient.login(request.server, request.name, password)
                    SessionStore.lastServer = s.server
                    SessionStore.lastUser = request.name
                    SessionStore.signIn(s)
                    onDismiss()
                } catch (e: Exception) {
                    error = e.message
                }
                return@LaunchedEffect
            }
            if (status?.status == "denied") {
                Community.pendingSignUp = null
                step = Step.REFUSED
                return@LaunchedEffect
            }
            delay(4_000)
        }
    }

    Sheet(onDismiss = onDismiss, title = "Create an Account", leading = { TextAction("Close", onClick = onDismiss) }, fullHeight = true) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).imePadding().padding(bottom = 20.dp)) {
            when (step) {
                Step.SERVER -> GroupedSection("Server",
                    "The address of the Jellyfin server you want to join. Its owner must run the Sonalex server, and will be asked to accept you.") {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        AppTextField(server, { server = it }, "https://jellyfin.example.com", keyboard = KeyboardType.Uri, onDone = { checkServer() })
                        AccentButton("Continue", Modifier.fillMaxWidth(), enabled = server.isNotBlank(), loading = working) { checkServer() }
                    }
                }
                Step.DETAILS -> {
                    GroupedSection(info?.serverName?.let { "Join $it" } ?: "Your account",
                        "Your first name is your username, and what friends on this server see.") {
                        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            AppTextField(name, { name = it }, "First name")
                            AppTextField(password, { password = it }, "Password (6 characters or more)", password = true)
                            AppTextField(confirm, { confirm = it }, "Confirm password", password = true)
                        }
                    }
                    GroupedSection("Your music", when (service) {
                        MusicService.SPOTIFY -> "Paste a Spotify token to connect now (your liked songs and playlists sync into your library), or leave it empty and connect later from your profile. Without a token, search and downloads still work through the server's own Spotify."
                        MusicService.DEEZER -> "Your Deezer favorites and playlists come into your library. Your profile must be public: Deezer → Settings → Privacy. Copy its link from your profile page (Share)."
                        MusicService.NONE -> "Your library fills up with what you add yourself. You can connect a service later."
                    }) {
                        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Segmented(services.map { it.title }, services.indexOf(service).coerceAtLeast(0), Modifier.fillMaxWidth()) { service = services[it] }
                            if (service == MusicService.DEEZER) AppTextField(deezer, { deezer = it }, "Deezer profile link", keyboard = KeyboardType.Uri)
                            if (service == MusicService.SPOTIFY) AppTextField(spotifyToken, { spotifyToken = it }, "Spotify token (optional)", singleLine = false)
                        }
                    }
                    GroupedSection {
                        Column(Modifier.padding(16.dp)) {
                            AccentButton("Send Request", Modifier.fillMaxWidth(), enabled = canSubmit, loading = working) { submit() }
                        }
                    }
                }
                Step.WAITING -> GroupedSection {
                    Column(Modifier.fillMaxWidth().padding(vertical = 24.dp, horizontal = 16.dp), horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        Spinner(size = 34.dp)
                        Text("Request sent", style = Type.title3.semibold())
                        Text("${info?.owner ?: "The server's owner"} has been told. You'll be signed in as soon as you're accepted — keep the app open, or come back later.",
                            style = Type.subheadline, color = Theme.colors.secondaryLabel, textAlign = TextAlign.Center)
                        if (password.isEmpty() || error != null) {
                            AppTextField(password, { password = it }, "Your password (to sign in once accepted)", password = true)
                        }
                    }
                }
                Step.REFUSED -> GroupedSection {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("Your request wasn't accepted.", style = Type.body)
                        AccentButton("Start Over", Modifier.fillMaxWidth(), filled = false) {
                            Community.pendingSignUp = null
                            signUp = null
                            step = Step.SERVER
                        }
                    }
                }
            }
            error?.let {
                Text(it, style = Type.footnote, color = Color(0xFFFF3B30), modifier = Modifier.padding(horizontal = 32.dp, vertical = 12.dp))
            }
        }
    }
}
