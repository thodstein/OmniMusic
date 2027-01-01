//! Process-memory runtime configuration for optional authenticated sources
//! (Deezer full, Qobuz, Monochrome). Kept in a private module so the FRB facade
//! does not expose secret-bearing runtime structs to Dart.

use deezer_full::{DeezerAccountInfo, DeezerSession};
use sources::QobuzCredentials;

#[derive(Clone, Default)]
pub(crate) struct SourcesRuntime {
    pub(crate) deezer_arl: Option<String>,
    pub(crate) deezer_session: Option<DeezerSession>,
    pub(crate) deezer_account: Option<DeezerAccountInfo>,
    pub(crate) deezer_error: Option<String>,
    pub(crate) qobuz: Option<QobuzCredentials>,
    pub(crate) monochrome_session: Option<String>,
    pub(crate) monochrome_servers: Vec<String>,
}
