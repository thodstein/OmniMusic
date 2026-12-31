//! Host backend contract and an in-memory reference implementation.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use tokio::sync::Mutex;

use crate::error::{MpdError, MpdResult};
use crate::model::{MpdState, MpdTrack, PlaybackState};

/// Host operations invoked by the MPD server. All mutations return errors that are
/// translated into MPD `ACK` lines by the server.
#[async_trait]
pub trait MpdBackend: Send + Sync {
    /// Returns the current player / queue snapshot.
    async fn state(&self) -> MpdState;

    /// Starts playback, optionally at the given queue position.
    async fn play_index(&self, pos: Option<usize>) -> MpdResult<()>;

    /// Plays the song with the given id.
    async fn play_id(&self, id: u64) -> MpdResult<()>;

    /// Pauses (`Some(true)`), resumes (`Some(false)`) or toggles (`None`).
    async fn pause(&self, pause: Option<bool>) -> MpdResult<()>;

    /// Stops playback.
    async fn stop(&self) -> MpdResult<()>;

    /// Skips to the next song.
    async fn next(&self) -> MpdResult<()>;

    /// Goes back to the previous song.
    async fn previous(&self) -> MpdResult<()>;

    /// Seeks to `seconds` in the song at queue position `index`.
    async fn seek(&self, index: usize, seconds: f64) -> MpdResult<()>;

    /// Seeks to `seconds` in the song with id `id`.
    async fn seek_id(&self, id: u64, seconds: f64) -> MpdResult<()>;

    /// Sets absolute volume in the range 0..=100.
    async fn set_volume(&self, volume: u8) -> MpdResult<()>;

    /// Sets the four playback flags atomically.
    async fn set_flags(
        &self,
        repeat: bool,
        random: bool,
        single: bool,
        consume: bool,
    ) -> MpdResult<()>;

    /// Shuffles the queue, keeping the current song selected.
    async fn shuffle(&self) -> MpdResult<()>;

    /// Removes the song at queue position `pos`.
    async fn remove(&self, pos: usize) -> MpdResult<()>;

    /// Removes the song with id `id`.
    async fn remove_id(&self, id: u64) -> MpdResult<()>;

    /// Moves the song at `from` to final position `to`.
    async fn move_pos(&self, from: usize, to: usize) -> MpdResult<()>;

    /// Swaps the songs at positions `a` and `b`.
    async fn swap(&self, a: usize, b: usize) -> MpdResult<()>;

    /// Appends `uri` to the queue; returns the created track when known.
    async fn add(&self, uri: &str) -> MpdResult<Option<MpdTrack>>;

    /// Clears the queue.
    async fn clear(&self) -> MpdResult<()>;

    /// Triggers a library scan (`update`).
    async fn scan(&self) -> MpdResult<()>;

    /// Optional current bitrate in kbps; reported as `bitrate:` in `status` when set.
    fn bitrate_kbps(&self) -> Option<u32> {
        None
    }
}

struct Inner {
    state: MpdState,
    next_id: u64,
}

impl Inner {
    fn current_track_id(&self) -> Option<u64> {
        self.state
            .current_index
            .and_then(|index| self.state.queue.get(index))
            .map(|track| track.id)
    }

    fn restore_current_by_id(&mut self, id: u64) {
        if let Some(position) = self.state.queue.iter().position(|track| track.id == id) {
            self.state.current_index = Some(position);
        }
    }
}

/// Queue/state backend kept entirely in memory; used by tests and as a reference host.
pub struct InMemoryBackend {
    inner: Mutex<Inner>,
    bitrate_kbps: Option<u32>,
}

impl InMemoryBackend {
    /// Creates a backend seeded with `state`.
    pub fn new(state: MpdState) -> Self {
        let next_id = state
            .queue
            .iter()
            .map(|track| track.id)
            .max()
            .unwrap_or(0)
            .saturating_add(1)
            .max(1);
        Self {
            inner: Mutex::new(Inner { state, next_id }),
            bitrate_kbps: None,
        }
    }

    /// Creates an empty, stopped backend with default flags and volume 50.
    pub fn empty() -> Self {
        Self::new(MpdState::default())
    }

    /// Sets the bitrate reported by `status`.
    pub fn with_bitrate_kbps(mut self, kbps: u32) -> Self {
        self.bitrate_kbps = Some(kbps);
        self
    }

    /// Returns a snapshot of the current state.
    pub async fn snapshot(&self) -> MpdState {
        self.inner.lock().await.state.clone()
    }
}

impl Default for InMemoryBackend {
    fn default() -> Self {
        Self::empty()
    }
}

#[async_trait]
impl MpdBackend for InMemoryBackend {
    async fn state(&self) -> MpdState {
        self.inner.lock().await.state.clone()
    }

    async fn play_index(&self, pos: Option<usize>) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let state = &mut inner.state;
        match pos {
            None => {
                if state.queue.is_empty() {
                    return Err(MpdError::Argument("No song in queue".to_string()));
                }
                match state.current_index {
                    Some(index) if index < state.queue.len() => {}
                    _ => state.current_index = Some(0),
                }
                state.state = PlaybackState::Play;
                Ok(())
            }
            Some(index) => {
                if index >= state.queue.len() {
                    return Err(MpdError::Argument("Bad song index".to_string()));
                }
                state.current_index = Some(index);
                state.elapsed_s = 0.0;
                state.state = PlaybackState::Play;
                Ok(())
            }
        }
    }

    async fn play_id(&self, id: u64) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let position = inner
            .state
            .queue
            .iter()
            .position(|track| track.id == id)
            .ok_or_else(|| MpdError::NoSuchSong("No such song".to_string()))?;
        let state = &mut inner.state;
        state.current_index = Some(position);
        state.elapsed_s = 0.0;
        state.state = PlaybackState::Play;
        Ok(())
    }

    async fn pause(&self, pause: Option<bool>) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let state = &mut inner.state;
        match pause {
            Some(true) => {
                if state.state == PlaybackState::Play {
                    state.state = PlaybackState::Pause;
                }
            }
            Some(false) => {
                if state.state == PlaybackState::Pause {
                    state.state = PlaybackState::Play;
                }
            }
            None => {
                state.state = match state.state {
                    PlaybackState::Play => PlaybackState::Pause,
                    PlaybackState::Pause => PlaybackState::Play,
                    PlaybackState::Stop => PlaybackState::Stop,
                };
            }
        }
        Ok(())
    }

    async fn stop(&self) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let state = &mut inner.state;
        state.state = PlaybackState::Stop;
        state.elapsed_s = 0.0;
        Ok(())
    }

    async fn next(&self) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let state = &mut inner.state;
        let len = state.queue.len();
        if len == 0 {
            return Ok(());
        }
        let repeat = state.repeat;
        let next_pos = match state.current_index {
            Some(index) if index + 1 < len => Some(index + 1),
            Some(_) => {
                if repeat {
                    Some(0)
                } else {
                    None
                }
            }
            None => Some(0),
        };
        match next_pos {
            Some(position) => {
                state.current_index = Some(position);
                state.elapsed_s = 0.0;
                if state.state == PlaybackState::Stop {
                    state.state = PlaybackState::Play;
                }
            }
            None => {
                state.state = PlaybackState::Stop;
                state.elapsed_s = 0.0;
            }
        }
        Ok(())
    }

    async fn previous(&self) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let state = &mut inner.state;
        let len = state.queue.len();
        if len == 0 {
            return Ok(());
        }
        let repeat = state.repeat;
        let position = match state.current_index {
            Some(index) if index > 0 => index - 1,
            Some(_) if repeat => len - 1,
            Some(_) => 0,
            None => 0,
        };
        state.current_index = Some(position);
        state.elapsed_s = 0.0;
        if state.state == PlaybackState::Stop {
            state.state = PlaybackState::Play;
        }
        Ok(())
    }

    async fn seek(&self, index: usize, seconds: f64) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        apply_seek(&mut inner.state, index, seconds)
    }

    async fn seek_id(&self, id: u64, seconds: f64) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let position = inner
            .state
            .queue
            .iter()
            .position(|track| track.id == id)
            .ok_or_else(|| MpdError::NoSuchSong("No such song".to_string()))?;
        apply_seek(&mut inner.state, position, seconds)
    }

    async fn set_volume(&self, volume: u8) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        inner.state.volume = volume.min(100);
        Ok(())
    }

    async fn set_flags(
        &self,
        repeat: bool,
        random: bool,
        single: bool,
        consume: bool,
    ) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let state = &mut inner.state;
        state.repeat = repeat;
        state.random = random;
        state.single = single;
        state.consume = consume;
        Ok(())
    }

    async fn shuffle(&self) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let len = inner.state.queue.len();
        if len < 2 {
            return Ok(());
        }
        let current_id = inner.current_track_id();
        let original_ids: Vec<u64> = inner.state.queue.iter().map(|track| track.id).collect();
        let seed = shuffle_seed(inner.next_id, len);
        let mut rng = XorShift64::new(seed);
        for upper in (1..len).rev() {
            let bound = (upper + 1) as u64;
            let pick = rng.next_below(bound) as usize;
            inner.state.queue.swap(upper, pick);
        }
        let shuffled_ids: Vec<u64> = inner.state.queue.iter().map(|track| track.id).collect();
        if shuffled_ids == original_ids {
            inner.state.queue.swap(0, 1);
        }
        if let Some(id) = current_id {
            inner.restore_current_by_id(id);
        }
        Ok(())
    }

    async fn remove(&self, pos: usize) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        remove_at(&mut inner.state, pos)
    }

    async fn remove_id(&self, id: u64) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let position = inner
            .state
            .queue
            .iter()
            .position(|track| track.id == id)
            .ok_or_else(|| MpdError::NoSuchSong("No such song".to_string()))?;
        remove_at(&mut inner.state, position)
    }

    async fn move_pos(&self, from: usize, to: usize) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let len = inner.state.queue.len();
        if from >= len || to >= len {
            return Err(MpdError::Argument("Bad song index".to_string()));
        }
        let current_id = inner.current_track_id();
        let track = inner.state.queue.remove(from);
        inner.state.queue.insert(to, track);
        if let Some(id) = current_id {
            inner.restore_current_by_id(id);
        }
        Ok(())
    }

    async fn swap(&self, a: usize, b: usize) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let len = inner.state.queue.len();
        if a >= len || b >= len {
            return Err(MpdError::Argument("Bad song index".to_string()));
        }
        let current_id = inner.current_track_id();
        inner.state.queue.swap(a, b);
        if let Some(id) = current_id {
            inner.restore_current_by_id(id);
        }
        Ok(())
    }

    async fn add(&self, uri: &str) -> MpdResult<Option<MpdTrack>> {
        let mut inner = self.inner.lock().await;
        let id = inner.next_id;
        let next = inner.next_id.saturating_add(1);
        inner.next_id = if next == 0 { 1 } else { next };
        let track = MpdTrack::new(id, uri);
        inner.state.queue.push(track.clone());
        Ok(Some(track))
    }

    async fn clear(&self) -> MpdResult<()> {
        let mut inner = self.inner.lock().await;
        let state = &mut inner.state;
        state.queue.clear();
        state.current_index = None;
        state.elapsed_s = 0.0;
        state.state = PlaybackState::Stop;
        Ok(())
    }

    async fn scan(&self) -> MpdResult<()> {
        Ok(())
    }

    fn bitrate_kbps(&self) -> Option<u32> {
        self.bitrate_kbps
    }
}

fn apply_seek(state: &mut MpdState, index: usize, seconds: f64) -> MpdResult<()> {
    let duration = state
        .queue
        .get(index)
        .ok_or_else(|| MpdError::Argument("Bad song index".to_string()))?
        .duration_s
        .map(|value| value as f64);
    let requested = if seconds.is_finite() {
        seconds.max(0.0)
    } else {
        0.0
    };
    let elapsed = match duration {
        Some(limit) => requested.min(limit),
        None => requested,
    };
    state.current_index = Some(index);
    state.elapsed_s = elapsed;
    if state.state == PlaybackState::Stop {
        state.state = PlaybackState::Play;
    }
    Ok(())
}

fn remove_at(state: &mut MpdState, pos: usize) -> MpdResult<()> {
    let len = state.queue.len();
    if pos >= len {
        return Err(MpdError::Argument("Bad song index".to_string()));
    }
    state.queue.remove(pos);
    if state.queue.is_empty() {
        state.current_index = None;
        state.elapsed_s = 0.0;
        state.state = PlaybackState::Stop;
        return Ok(());
    }
    match state.current_index {
        Some(current) if pos < current => state.current_index = Some(current - 1),
        Some(current) if pos == current => {
            let last = state.queue.len() - 1;
            state.current_index = Some(current.min(last));
            state.elapsed_s = 0.0;
        }
        _ => {}
    }
    Ok(())
}

static SHUFFLE_SEQUENCE: AtomicU64 = AtomicU64::new(0);

fn shuffle_seed(next_id: u64, len: usize) -> u64 {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_nanos() as u64)
        .unwrap_or(0x9E37_79B9_7F4A_7C15);
    let sequence = SHUFFLE_SEQUENCE.fetch_add(1, Ordering::Relaxed);
    nanos
        ^ next_id.wrapping_mul(0x9E37_79B9_7F4A_7C15)
        ^ (len as u64).rotate_left(17)
        ^ sequence.wrapping_mul(0xBF58_476D_1CE4_E5B9)
}

struct XorShift64 {
    state: u64,
}

impl XorShift64 {
    fn new(seed: u64) -> Self {
        Self {
            state: if seed == 0 {
                0x9E37_79B9_7F4A_7C15
            } else {
                seed
            },
        }
    }

    fn next_u64(&mut self) -> u64 {
        let mut value = self.state;
        value ^= value << 13;
        value ^= value >> 7;
        value ^= value << 17;
        self.state = value;
        value
    }

    fn next_below(&mut self, bound: u64) -> u64 {
        if bound == 0 {
            0
        } else {
            self.next_u64() % bound
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn track(id: u64, file: &str, duration: Option<u64>) -> MpdTrack {
        MpdTrack {
            id,
            file: file.to_string(),
            title: Some(format!("Title {id}")),
            artist: Some("Artist".to_string()),
            album: Some("Album".to_string()),
            duration_s: duration,
            track: Some(id as u32),
        }
    }

    fn backend_with_three() -> InMemoryBackend {
        InMemoryBackend::new(MpdState {
            state: PlaybackState::Stop,
            volume: 50,
            repeat: false,
            random: false,
            single: false,
            consume: false,
            current_index: None,
            elapsed_s: 0.0,
            queue: vec![
                track(1, "a", Some(180)),
                track(2, "b", Some(200)),
                track(3, "c", None),
            ],
        })
    }

    #[tokio::test]
    async fn play_pause_stop_cycle() {
        let backend = backend_with_three();
        backend.play_index(Some(1)).await.expect("play");
        let state = backend.snapshot().await;
        assert_eq!(state.state, PlaybackState::Play);
        assert_eq!(state.current_index, Some(1));
        assert_eq!(state.elapsed_s, 0.0);

        backend.pause(Some(true)).await.expect("pause");
        assert_eq!(backend.snapshot().await.state, PlaybackState::Pause);
        backend.pause(None).await.expect("toggle");
        assert_eq!(backend.snapshot().await.state, PlaybackState::Play);
        backend.pause(None).await.expect("toggle back");
        assert_eq!(backend.snapshot().await.state, PlaybackState::Pause);
        backend.pause(Some(false)).await.expect("resume");
        assert_eq!(backend.snapshot().await.state, PlaybackState::Play);

        backend.stop().await.expect("stop");
        let state = backend.snapshot().await;
        assert_eq!(state.state, PlaybackState::Stop);
        assert_eq!(state.elapsed_s, 0.0);
    }

    #[tokio::test]
    async fn play_out_of_range_and_unknown_id_fail() {
        let backend = backend_with_three();
        assert!(matches!(
            backend.play_index(Some(10)).await,
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            backend.play_id(999).await,
            Err(MpdError::NoSuchSong(_))
        ));
    }

    #[tokio::test]
    async fn next_and_previous_walk_queue() {
        let backend = backend_with_three();
        backend.play_index(Some(0)).await.expect("play");
        backend.next().await.expect("next");
        assert_eq!(backend.snapshot().await.current_index, Some(1));
        backend.next().await.expect("next");
        assert_eq!(backend.snapshot().await.current_index, Some(2));
        backend.next().await.expect("next at end");
        let state = backend.snapshot().await;
        assert_eq!(state.state, PlaybackState::Stop);
        assert_eq!(state.current_index, Some(2));

        backend.play_index(Some(2)).await.expect("play");
        backend.previous().await.expect("previous");
        assert_eq!(backend.snapshot().await.current_index, Some(1));

        backend
            .set_flags(true, false, false, false)
            .await
            .expect("repeat");
        backend.play_index(Some(2)).await.expect("play");
        backend.next().await.expect("wrap");
        let state = backend.snapshot().await;
        assert_eq!(state.current_index, Some(0));
        assert_eq!(state.state, PlaybackState::Play);
    }

    #[tokio::test]
    async fn seek_and_seek_id_clamp_to_duration() {
        let backend = backend_with_three();
        backend.play_index(Some(0)).await.expect("play");
        backend.seek(0, 42.0).await.expect("seek");
        assert_eq!(backend.snapshot().await.elapsed_s, 42.0);
        backend.seek(0, 9999.0).await.expect("seek clamp");
        assert_eq!(backend.snapshot().await.elapsed_s, 180.0);
        backend.seek_id(3, 17.0).await.expect("seek id");
        let state = backend.snapshot().await;
        assert_eq!(state.current_index, Some(2));
        assert_eq!(state.elapsed_s, 17.0);
        assert!(matches!(
            backend.seek_id(999, 1.0).await,
            Err(MpdError::NoSuchSong(_))
        ));
        assert!(matches!(
            backend.seek(99, 1.0).await,
            Err(MpdError::Argument(_))
        ));
    }

    #[tokio::test]
    async fn volume_and_flags_mutate_state() {
        let backend = backend_with_three();
        backend.set_volume(75).await.expect("volume");
        assert_eq!(backend.snapshot().await.volume, 75);
        backend
            .set_flags(true, true, true, true)
            .await
            .expect("flags");
        let state = backend.snapshot().await;
        assert!(state.repeat && state.random && state.single && state.consume);
    }

    #[tokio::test]
    async fn add_remove_move_swap_and_clear() {
        let backend = backend_with_three();
        let added = backend.add("d").await.expect("add").expect("track");
        assert_eq!(added.id, 4);
        assert_eq!(added.file, "d");
        let state = backend.snapshot().await;
        assert_eq!(state.queue.len(), 4);
        assert_eq!(
            state.queue.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![1, 2, 3, 4]
        );

        backend.move_pos(0, 2).await.expect("move");
        let state = backend.snapshot().await;
        assert_eq!(
            state.queue.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![2, 3, 1, 4]
        );

        backend.swap(0, 3).await.expect("swap");
        let state = backend.snapshot().await;
        assert_eq!(
            state.queue.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![4, 3, 1, 2]
        );

        backend.remove(1).await.expect("remove");
        let state = backend.snapshot().await;
        assert_eq!(
            state.queue.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![4, 1, 2]
        );

        backend.remove_id(1).await.expect("remove id");
        let state = backend.snapshot().await;
        assert_eq!(
            state.queue.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![4, 2]
        );
        assert!(matches!(
            backend.remove_id(1).await,
            Err(MpdError::NoSuchSong(_))
        ));
        assert!(matches!(
            backend.remove(9).await,
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            backend.move_pos(0, 9).await,
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            backend.swap(9, 0).await,
            Err(MpdError::Argument(_))
        ));

        backend.clear().await.expect("clear");
        let state = backend.snapshot().await;
        assert!(state.queue.is_empty());
        assert_eq!(state.current_index, None);
        assert_eq!(state.state, PlaybackState::Stop);
    }

    #[tokio::test]
    async fn removing_current_track_keeps_selection_valid() {
        let backend = backend_with_three();
        backend.play_index(Some(1)).await.expect("play");
        backend.remove_id(2).await.expect("remove current");
        let state = backend.snapshot().await;
        assert_eq!(
            state.queue.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![1, 3]
        );
        assert_eq!(state.current_index, Some(1));
        assert_eq!(state.elapsed_s, 0.0);

        backend.remove(0).await.expect("remove earlier");
        let state = backend.snapshot().await;
        assert_eq!(state.current_index, Some(0));
        assert_eq!(state.queue.len(), 1);

        backend.remove(0).await.expect("remove last");
        let state = backend.snapshot().await;
        assert_eq!(state.current_index, None);
        assert_eq!(state.state, PlaybackState::Stop);
    }

    #[tokio::test]
    async fn shuffle_preserves_tracks_and_current_id() {
        let backend = backend_with_three();
        backend.play_index(Some(1)).await.expect("play");
        let before = backend.snapshot().await;
        backend.shuffle().await.expect("shuffle");
        let after = backend.snapshot().await;
        assert_eq!(after.queue.len(), before.queue.len());
        let mut before_ids: Vec<u64> = before.queue.iter().map(|t| t.id).collect();
        let mut after_ids: Vec<u64> = after.queue.iter().map(|t| t.id).collect();
        before_ids.sort_unstable();
        after_ids.sort_unstable();
        assert_eq!(before_ids, after_ids);
        let current = after.current_track().expect("current");
        assert_eq!(current.1.id, 2);
        let original_order: Vec<u64> = before.queue.iter().map(|t| t.id).collect();
        let new_order: Vec<u64> = after.queue.iter().map(|t| t.id).collect();
        assert_ne!(original_order, new_order);
    }

    #[tokio::test]
    async fn move_and_swap_keep_current_song_selected() {
        let backend = backend_with_three();
        backend.play_index(Some(0)).await.expect("play");
        backend.move_pos(0, 2).await.expect("move");
        let state = backend.snapshot().await;
        assert_eq!(state.current_track().expect("current").1.id, 1);
        assert_eq!(state.current_index, Some(2));
        backend.swap(0, 2).await.expect("swap");
        let state = backend.snapshot().await;
        assert_eq!(state.current_track().expect("current").1.id, 1);
        assert_eq!(state.current_index, Some(0));
    }

    #[tokio::test]
    async fn bitrate_is_optional() {
        let backend = backend_with_three();
        assert_eq!(backend.bitrate_kbps(), None);
        let backend = backend.with_bitrate_kbps(320);
        assert_eq!(backend.bitrate_kbps(), Some(320));
    }
}
