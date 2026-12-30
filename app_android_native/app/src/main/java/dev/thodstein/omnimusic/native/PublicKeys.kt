package dev.thodstein.omnimusic.native

/**
 * Public application credentials embedded in `config/public_keys.json`.
 *
 * These are public client identifiers (F-Droid reproducible-build practice), not user secrets:
 * user tokens, passwords, session keys and overrides stay in [SecureSecretStore]. Rust falls
 * back to the same values whenever a caller passes an empty key/secret.
 */
internal object PublicKeys {
    const val LASTFM_API_KEY = "b78b45822bf96da886e41623cd85a280"
    const val LASTFM_API_SECRET = "2194dc94997f0d60e65266c8fb832095"
    const val ACOUSTID_APPLICATION_KEY = "ytsV9dEEIa"
    const val INNERTUBE_PUBLIC_WEB_KEY = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8" // audit:allow-public-key

    fun effectiveLastfmKey(stored: String?): String = stored?.trim().orEmpty().ifBlank { LASTFM_API_KEY }

    fun effectiveLastfmSecret(stored: String?): String = stored?.trim().orEmpty().ifBlank { LASTFM_API_SECRET }

    fun effectiveAcoustidKey(stored: String?): String = stored?.trim().orEmpty().ifBlank { ACOUSTID_APPLICATION_KEY }

    /** Returns the value to store in [SecureSecretStore] (only user overrides are persisted). */
    fun storedOverride(
        entered: String?,
        builtIn: String,
    ): String? {
        val trimmed = entered?.trim().orEmpty()
        return trimmed.takeIf { it.isNotEmpty() && it != builtIn }
    }
}
