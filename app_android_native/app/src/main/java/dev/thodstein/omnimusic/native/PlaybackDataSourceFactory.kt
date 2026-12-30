package dev.thodstein.omnimusic.native

import android.content.Context
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import okhttp3.OkHttpClient
import java.net.InetSocketAddress
import java.net.Proxy
import java.util.concurrent.TimeUnit

/**
 * ExoPlayer data source factory that:
 *
 * - supports `file://` and `content://` through [DefaultDataSource];
 * - routes HTTP(S) through the in-app sing-box loopback mixed proxy (`127.0.0.1:<port>`) when
 *   it is running and directly otherwise, reading the VPN status at `createDataSource()` time so
 *   toggling VPN affects the next media item without restarting the service;
 * - applies per-item stream headers (for example the InnerTube User-Agent bound to signed
 *   googlevideo URLs) via [ResolvingDataSource], with the default User-Agent only as a fallback.
 */
@OptIn(UnstableApi::class)
internal class PlaybackDataSourceFactory(
    private val context: Context,
    private val routeProvider: () -> PlaybackRoute,
    private val headerRegistry: StreamHeaderRegistry,
    private val defaultUserAgent: String,
) : DataSource.Factory {
    override fun createDataSource(): DataSource {
        val route = routeProvider()
        val httpFactory = OkHttpDataSource.Factory(buildClient(route.httpProxy))
        val defaultFactory = DefaultDataSource.Factory(context.applicationContext, httpFactory)
        val resolvingFactory =
            ResolvingDataSource.Factory(defaultFactory) { dataSpec ->
                val headers =
                    PlaybackRequestBuilder.mergeHeaders(
                        itemHeaders = headerRegistry.headersFor(dataSpec.uri.toString()),
                        existingHeaders = dataSpec.httpRequestHeaders,
                        defaultUserAgent = defaultUserAgent,
                    )
                if (headers.isEmpty()) dataSpec else dataSpec.withRequestHeaders(headers)
            }
        return resolvingFactory.createDataSource()
    }

    private fun buildClient(proxy: PlaybackProxy?): OkHttpClient {
        val builder =
            OkHttpClient
                .Builder()
                .connectTimeout(CONNECT_TIMEOUT_MS.toLong(), TimeUnit.MILLISECONDS)
                .readTimeout(READ_TIMEOUT_MS.toLong(), TimeUnit.MILLISECONDS)
                .followRedirects(true)
                .followSslRedirects(true)
        if (proxy != null) {
            builder.proxy(Proxy(Proxy.Type.HTTP, InetSocketAddress(proxy.host, proxy.port)))
        } else {
            builder.proxy(Proxy.NO_PROXY)
        }
        return builder.build()
    }

    companion object {
        const val CONNECT_TIMEOUT_MS = 15_000
        const val READ_TIMEOUT_MS = 30_000
    }
}
