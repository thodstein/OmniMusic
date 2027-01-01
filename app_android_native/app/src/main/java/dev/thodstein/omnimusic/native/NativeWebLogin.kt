package dev.thodstein.omnimusic.native

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import dev.thodstein.omnimusic.nativeclient.R
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.Locale
import kotlin.coroutines.resume

/** Streaming services that support an in-app WebView sign-in flow. */
internal enum class WebLoginTarget {
    DEEZER,
    QOBUZ,
    SPOTIFY,
    YOUTUBE,
}

private const val WEB_LOGIN_POLL_MS = 900L

/** Start URL and hint string resource for each login target. */
internal fun webLoginStartUrl(target: WebLoginTarget): String =
    when (target) {
        WebLoginTarget.DEEZER -> "https://www.deezer.com/login"
        WebLoginTarget.QOBUZ -> "https://play.qobuz.com/login"
        WebLoginTarget.SPOTIFY ->
            "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F"
        WebLoginTarget.YOUTUBE ->
            "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true" +
                "&continue=https%3A%2F%2Fmusic.youtube.com%2F"
    }

private fun webLoginTitleRes(target: WebLoginTarget): Int =
    when (target) {
        WebLoginTarget.DEEZER -> R.string.web_login_title_deezer
        WebLoginTarget.QOBUZ -> R.string.web_login_title_qobuz
        WebLoginTarget.SPOTIFY -> R.string.web_login_title_spotify
        WebLoginTarget.YOUTUBE -> R.string.web_login_title_youtube
    }

private fun webLoginHintRes(target: WebLoginTarget): Int =
    when (target) {
        WebLoginTarget.DEEZER -> R.string.web_login_hint_deezer
        WebLoginTarget.QOBUZ -> R.string.web_login_hint_qobuz
        WebLoginTarget.SPOTIFY -> R.string.web_login_hint_spotify
        WebLoginTarget.YOUTUBE -> R.string.web_login_hint_youtube
    }

private val WEB_LOGIN_ALLOWED_DOMAINS: Map<WebLoginTarget, List<String>> =
    mapOf(
        WebLoginTarget.DEEZER to
            listOf(
                "deezer.com",
                "google.com",
                "googleusercontent.com",
                "gstatic.com",
                "facebook.com",
                "appleid.apple.com",
                "apple.com",
            ),
        WebLoginTarget.QOBUZ to
            listOf(
                "qobuz.com",
                "google.com",
                "googleusercontent.com",
                "gstatic.com",
                "facebook.com",
                "appleid.apple.com",
                "apple.com",
            ),
        WebLoginTarget.SPOTIFY to
            listOf(
                "spotify.com",
                "spotifycdn.com",
                "scdn.co",
                "google.com",
                "googleusercontent.com",
                "gstatic.com",
                "facebook.com",
                "appleid.apple.com",
                "apple.com",
            ),
        WebLoginTarget.YOUTUBE to
            listOf(
                "google.com",
                "googleusercontent.com",
                "gstatic.com",
                "youtube.com",
                "ytimg.com",
                "ggpht.com",
                "googlevideo.com",
                "g.co",
            ),
    )

/**
 * Navigation policy for the login WebView: only the service itself and its identity providers
 * (Google/Facebook/Apple) may be loaded. Everything else (`file://`, arbitrary hosts) is blocked.
 */
internal fun webLoginAllowedHost(
    target: WebLoginTarget,
    rawHost: String?,
): Boolean {
    val host =
        rawHost
            ?.trim()
            ?.lowercase(Locale.US)
            ?.trimEnd('.')
            .orEmpty()
    if (host.isEmpty()) return false
    val domains = WEB_LOGIN_ALLOWED_DOMAINS[target] ?: return false
    return domains.any { domain -> host == domain || host.endsWith(".$domain") }
}

/**
 * Clears all WebView cookies and flushes the cookie store so session cookies captured during
 * WebView sign-in never outlive [SecureSecretStore]. Safe to call from any thread; CookieManager
 * is touched on the main thread and failures are ignored.
 */
internal fun clearWebLoginCookies() {
    val clear =
        Runnable {
            runCatching {
                val manager = CookieManager.getInstance()
                manager.removeAllCookies(null)
                manager.flush()
            }
        }
    if (Looper.myLooper() == Looper.getMainLooper()) {
        clear.run()
    } else {
        runCatching { Handler(Looper.getMainLooper()).post(clear) }
    }
}

private class WebViewHolder {
    var view: WebView? = null
}

/** Full-screen dialog wrapper so the WebView login covers the whole app window. */
@Composable
internal fun WebLoginDialog(
    target: WebLoginTarget,
    core: OmniCore,
    onClose: () -> Unit,
    onMessage: (String) -> Unit,
) {
    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            modifier = Modifier.fillMaxSize(),
            color = MaterialTheme.colorScheme.background,
        ) {
            WebLoginScreen(
                target = target,
                core = core,
                onFinished = { message ->
                    onMessage(message)
                    onClose()
                },
                onCancel = onClose,
            )
        }
    }
}

private suspend fun evaluateJavascript(
    view: WebView,
    script: String,
): String? =
    suspendCancellableCoroutine { continuation ->
        view.evaluateJavascript(script) { value ->
            if (continuation.isActive) continuation.resume(value)
        }
    }

private const val QOBUZ_TOKEN_SCRIPT =
    "(function(){" +
        "try{" +
        "var keys=['user_auth_token','user_auth_token_local','user_auth_token_web'];var i,k,v;" +
        "for(i=0;i<keys.length;i++){" +
        "v=window.localStorage&&window.localStorage.getItem(keys[i]);if(v){return v;}" +
        "v=window.sessionStorage&&window.sessionStorage.getItem(keys[i]);if(v){return v;}" +
        "}" +
        "var m=(document.cookie||'').match(/(?:^|;\\s*)user_auth_token=([^;]+)/);" +
        "if(m){return decodeURIComponent(m[1]);}" +
        "if(window.localStorage){for(k in window.localStorage){" +
        "if(k&&k.toLowerCase().indexOf('auth_token')>=0){" +
        "v=window.localStorage.getItem(k);if(v){return v;}" +
        "}}}" +
        "}catch(e){} return '';" +
        "})()"

/**
 * Full-screen WebView sign-in. Only the service's own pages are loaded; a polling loop captures
 * the session credential (`arl` cookie, Qobuz `user_auth_token`, Spotify `sp_dc`/`sp_key`,
 * YouTube `SAPISID`/`__Secure-3PAPISID` cookie header), verifies it through the Rust core and
 * stores it in [SecureSecretStore]. Secrets are never logged.
 */
@SuppressLint("SetJavaScriptEnabled")
@Suppress("DEPRECATION")
@Composable
internal fun WebLoginScreen(
    target: WebLoginTarget,
    core: OmniCore,
    onFinished: (String) -> Unit,
    onCancel: () -> Unit,
) {
    val context = LocalContext.current
    val holder = remember { WebViewHolder() }
    val rejected = remember(target) { RejectedSecretGuard() }
    var pageLoading by remember { mutableStateOf(true) }
    var verifying by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var handled by remember { mutableStateOf(false) }

    fun goBack() {
        val view = holder.view
        if (view != null && view.canGoBack()) {
            view.goBack()
        } else {
            onCancel()
        }
    }

    BackHandler(enabled = true) { goBack() }

    LaunchedEffect(target) {
        while (!handled) {
            delay(WEB_LOGIN_POLL_MS)
            val view = holder.view ?: continue
            if (verifying) continue
            val cookieManager = CookieManager.getInstance()
            when (target) {
                WebLoginTarget.DEEZER -> {
                    val arl =
                        extractCookieValue(
                            cookieManager.getCookie("https://www.deezer.com"),
                            "arl",
                        )
                    if (arl != null) {
                        val signature = loginCandidateSignature("deezer", arl)
                        if (rejected.shouldAttempt(signature)) {
                            verifying = true
                            NativeSourceLogin.applyDeezerArl(context, core, arl).fold(
                                onSuccess = {
                                    clearWebLoginCookies()
                                    handled = true
                                    onFinished(context.getString(R.string.accounts_logged_in))
                                },
                                onFailure = { failure ->
                                    rejected.markRejected(signature)
                                    verifying = false
                                    errorText =
                                        context.getString(
                                            R.string.web_login_error_fmt,
                                            failure.message ?: "Deezer",
                                        )
                                },
                            )
                        }
                    }
                }
                WebLoginTarget.QOBUZ -> {
                    val probe = decodeJavascriptResult(evaluateJavascript(view, QOBUZ_TOKEN_SCRIPT))
                    val token = extractQobuzToken(probe)
                    if (token != null) {
                        val signature = loginCandidateSignature("qobuz", token)
                        if (rejected.shouldAttempt(signature)) {
                            verifying = true
                            NativeSourceLogin.applyQobuzToken(context, core, token).fold(
                                onSuccess = {
                                    clearWebLoginCookies()
                                    handled = true
                                    onFinished(context.getString(R.string.accounts_logged_in))
                                },
                                onFailure = { failure ->
                                    rejected.markRejected(signature)
                                    verifying = false
                                    errorText =
                                        context.getString(
                                            R.string.web_login_error_fmt,
                                            failure.message ?: "Qobuz",
                                        )
                                },
                            )
                        }
                    }
                }
                WebLoginTarget.SPOTIFY -> {
                    val cookies =
                        mergeCookieHeaders(
                            cookieManager.getCookie("https://accounts.spotify.com"),
                            cookieManager.getCookie("https://open.spotify.com"),
                        )
                    val spDc = extractCookieValue(cookies, "sp_dc")
                    if (spDc != null) {
                        val spKey = extractCookieValue(cookies, "sp_key").orEmpty()
                        val signature = loginCandidateSignature("spotify", spDc, spKey)
                        if (rejected.shouldAttempt(signature)) {
                            verifying = true
                            NativeAccountsStore.loginSpotify(context, core, spDc, spKey).fold(
                                onSuccess = {
                                    clearWebLoginCookies()
                                    handled = true
                                    onFinished(context.getString(R.string.accounts_logged_in))
                                },
                                onFailure = { failure ->
                                    rejected.markRejected(signature)
                                    verifying = false
                                    errorText =
                                        context.getString(
                                            R.string.web_login_error_fmt,
                                            failure.message ?: "Spotify",
                                        )
                                },
                            )
                        }
                    }
                }
                WebLoginTarget.YOUTUBE -> {
                    val cookie =
                        buildYoutubeCookieHeader(
                            youtubeCookie = cookieManager.getCookie("https://music.youtube.com"),
                            googleCookie = cookieManager.getCookie("https://accounts.google.com"),
                        )
                    if (cookie != null) {
                        val signature = loginCandidateSignature("youtube", cookie)
                        if (rejected.shouldAttempt(signature)) {
                            verifying = true
                            NativeAccountsStore.loginYoutube(context, core, cookie).fold(
                                onSuccess = {
                                    clearWebLoginCookies()
                                    handled = true
                                    onFinished(context.getString(R.string.accounts_logged_in))
                                },
                                onFailure = { failure ->
                                    rejected.markRejected(signature)
                                    verifying = false
                                    errorText =
                                        context.getString(
                                            R.string.web_login_error_fmt,
                                            failure.message ?: "YouTube",
                                        )
                                },
                            )
                        }
                    }
                }
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            TextButton(onClick = { goBack() }) {
                Text(stringResource(R.string.web_login_back), maxLines = 1)
            }
            Text(
                text = stringResource(webLoginTitleRes(target)),
                style = MaterialTheme.typography.titleMedium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            text = stringResource(webLoginHintRes(target)),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 16.dp),
        )
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (verifying) {
                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                Text(
                    text = stringResource(R.string.web_login_found),
                    style = MaterialTheme.typography.bodySmall,
                )
            } else if (pageLoading) {
                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                Text(
                    text = stringResource(R.string.web_login_loading),
                    style = MaterialTheme.typography.bodySmall,
                )
            } else {
                Text(
                    text = stringResource(R.string.web_login_waiting),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        errorText?.let { message ->
            Text(
                text = message,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp),
            )
        }
        Spacer(modifier = Modifier.size(4.dp))
        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { viewContext ->
                    WebView(viewContext).apply {
                        setBackgroundColor(android.graphics.Color.TRANSPARENT)
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.databaseEnabled = true
                        settings.allowFileAccess = false
                        settings.allowContentAccess = false
                        settings.javaScriptCanOpenWindowsAutomatically = false
                        settings.allowFileAccessFromFileURLs = false
                        settings.allowUniversalAccessFromFileURLs = false
                        CookieManager.getInstance().setAcceptCookie(true)
                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                        webViewClient =
                            object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(
                                    view: WebView,
                                    request: WebResourceRequest,
                                ): Boolean {
                                    if (isAllowedWebLoginUrl(request.url?.toString(), target)) return false
                                    errorText = viewContext.getString(R.string.web_login_blocked)
                                    return true
                                }

                                override fun onPageStarted(
                                    view: WebView?,
                                    url: String?,
                                    favicon: Bitmap?,
                                ) {
                                    pageLoading = true
                                }

                                override fun onPageFinished(
                                    view: WebView?,
                                    url: String?,
                                ) {
                                    pageLoading = false
                                }

                                override fun onReceivedError(
                                    view: WebView?,
                                    request: WebResourceRequest?,
                                    error: WebResourceError?,
                                ) {
                                    if (request?.isForMainFrame == true) {
                                        pageLoading = false
                                        errorText =
                                            viewContext.getString(
                                                R.string.web_login_error_fmt,
                                                error?.description?.toString().orEmpty(),
                                            )
                                    }
                                }

                                override fun onReceivedSslError(
                                    view: WebView?,
                                    handler: SslErrorHandler?,
                                    error: SslError?,
                                ) {
                                    // Never bypass TLS validation: cancel the request.
                                    handler?.cancel()
                                    pageLoading = false
                                    errorText =
                                        viewContext.getString(
                                            R.string.web_login_error_fmt,
                                            error?.url.orEmpty(),
                                        )
                                }
                            }
                        // Start from a clean jar so a previous session is never picked up again.
                        clearWebLoginCookies()
                        loadUrl(webLoginStartUrl(target))
                        holder.view = this
                    }
                },
                update = { view -> holder.view = view },
                onRelease = { view ->
                    holder.view = null
                    clearWebLoginCookies()
                    runCatching {
                        view.stopLoading()
                        view.destroy()
                    }
                },
            )
        }
    }
}
