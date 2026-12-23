uniffi::setup_scaffolding!();

use std::collections::HashSet;
use std::net::{IpAddr, Ipv6Addr, SocketAddr};
use std::num::NonZeroU32;
use std::path::PathBuf;
use std::sync::Arc;

use librqbit::api::{ApiTorrentListOpts, TorrentDetailsResponse, TorrentIdOrHash};
use librqbit::dht::DhtPersistenceConfig;
use librqbit::http_api_types::PeerStatsFilter;
use librqbit::limits::LimitsConfig;
use librqbit::{
    AddTorrent, AddTorrentOptions, Api, DhtSessionConfig, ListenerOptions, Session, SessionOptions,
    SessionPersistenceConfig, TorrentStatsState,
};

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum EngineError {
    #[error("{message}")]
    Internal { message: String },
    #[error("BitTorrent v2 (BEP-52) only torrents are not supported yet")]
    UnsupportedV2Only,
}

impl EngineError {
    fn new(e: impl std::fmt::Display) -> Self {
        EngineError::Internal {
            message: format!("{e:#}"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TorrentState {
    Initializing,
    Live,
    Paused,
    Error,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TorrentSnapshot {
    pub id: u64,
    pub info_hash: String,
    pub name: String,
    pub output_folder: String,
    pub state: TorrentState,
    pub progress_bytes: u64,
    pub total_bytes: u64,
    pub uploaded_bytes: u64,
    pub download_speed: u64,
    pub upload_speed: u64,
    pub eta_seconds: Option<u64>,
    pub finished: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TorrentFile {
    pub index: u32,
    pub name: String,
    pub length: u64,
    pub progress_bytes: u64,
    pub included: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TorrentPeer {
    pub addr: String,
    pub ip: String,
    pub state: String,
    pub client_name: Option<String>,
    pub downloaded_bytes: u64,
    pub uploaded_bytes: u64,
    pub conn_kind: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TorrentDetails {
    pub id: u64,
    pub info_hash: String,
    pub name: String,
    pub output_folder: String,
    pub files: Vec<TorrentFile>,
    pub trackers: Vec<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct EngineConfig {
    pub download_dir: String,
    pub state_dir: String,
    pub listen_port: Option<u16>,
    pub download_limit_kbps: Option<u32>,
    pub upload_limit_kbps: Option<u32>,
    pub disable_dht: bool,
    pub disable_trackers: bool,
    pub disable_lsd: bool,
    pub enable_upnp: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct EngineDiagnostics {
    pub engine_version: String,
    pub download_dir: String,
    pub state_dir: String,
    pub listen_port: Option<u16>,
    pub dht_enabled: bool,
    pub dht_nodes: u32,
    pub trackers_enabled: bool,
    pub lsd_enabled: bool,
    pub download_limit_kbps: Option<u32>,
    pub upload_limit_kbps: Option<u32>,
    pub uptime_seconds: u64,
}

#[derive(uniffi::Object)]
pub struct Engine {
    api: Api,
    rt: tokio::runtime::Runtime,
    config: EngineConfig,
}

#[uniffi::export]
impl Engine {
    #[uniffi::constructor]
    pub fn new(config: EngineConfig) -> Result<Arc<Self>, EngineError> {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .thread_name("sift-engine")
            .build()
            .map_err(EngineError::new)?;

        let download_dir = PathBuf::from(&config.download_dir);
        let state_dir = PathBuf::from(&config.state_dir);
        std::fs::create_dir_all(&download_dir).map_err(EngineError::new)?;
        std::fs::create_dir_all(&state_dir).map_err(EngineError::new)?;

        let mut opts = SessionOptions::default();
        opts.fastresume = true;
        opts.persistence = Some(SessionPersistenceConfig::Json {
            folder: Some(state_dir.clone()),
        });
        if config.disable_dht {
            opts.dht = None;
        } else {
            opts.dht = Some(DhtSessionConfig {
                bootstrap_addrs: None,
                port: Some(0),
                persistence: Some(DhtPersistenceConfig {
                    dump_interval: None,
                    config_filename: Some(state_dir.join("dht.json")),
                }),
            });
        }
        opts.disable_trackers = config.disable_trackers;
        opts.disable_local_service_discovery = config.disable_lsd;
        opts.ratelimits = LimitsConfig {
            download_bps: config
                .download_limit_kbps
                .and_then(|kbps| NonZeroU32::new(kbps.saturating_mul(1024))),
            upload_bps: config
                .upload_limit_kbps
                .and_then(|kbps| NonZeroU32::new(kbps.saturating_mul(1024))),
        };
        if config.listen_port.is_some() || config.enable_upnp {
            let mut listen = ListenerOptions::default();
            listen.enable_upnp_port_forwarding = config.enable_upnp;
            if let Some(port) = config.listen_port {
                listen.listen_addr =
                    SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), port);
            }
            opts.listen = Some(listen);
        }
        opts.client_name_and_version = Some(format!("Sift {}", env!("CARGO_PKG_VERSION")));

        let session = rt
            .block_on(Session::new_with_opts(download_dir, opts))
            .map_err(EngineError::new)?;
        let api = Api::new(session, None);

        Ok(Arc::new(Self {
            api,
            rt,
            config,
        }))
    }

    pub fn snapshot(&self) -> Vec<TorrentSnapshot> {
        self.api
            .api_torrent_list_ext(ApiTorrentListOpts { with_stats: true })
            .torrents
            .into_iter()
            .map(snapshot_from_details)
            .collect()
    }

    pub fn add_magnet(&self, uri: String) -> Result<(), EngineError> {
        if is_v2_only_magnet(&uri) {
            return Err(EngineError::UnsupportedV2Only);
        }
        self.add(AddTorrent::from_url(uri), Some(default_add_options()))
    }

    pub fn add_magnet_id(&self, uri: String) -> Result<u64, EngineError> {
        if is_v2_only_magnet(&uri) {
            return Err(EngineError::UnsupportedV2Only);
        }
        // Start with no files selected so metadata resolves without pre-allocating
        // or downloading unwanted files before the user confirms the file selection.
        let mut opts = default_add_options();
        opts.only_files = Some(Vec::new());
        let resp = self
            .rt
            .block_on(async { self.api.api_add_torrent(AddTorrent::from_url(uri), Some(opts)).await })
            .map_err(EngineError::new)?;
        resp.id
            .map(|id| id as u64)
            .ok_or_else(|| EngineError::new("torrent added without id"))
    }

    pub fn add_torrent_file(&self, bytes: Vec<u8>) -> Result<(), EngineError> {
        if is_v2_only_torrent(&bytes) {
            return Err(EngineError::UnsupportedV2Only);
        }
        self.add(AddTorrent::from_bytes(bytes), Some(default_add_options()))
    }

    pub fn add_torrent_file_paused(&self, bytes: Vec<u8>) -> Result<u64, EngineError> {
        if is_v2_only_torrent(&bytes) {
            return Err(EngineError::UnsupportedV2Only);
        }
        let mut opts = default_add_options();
        opts.paused = true;
        opts.only_files = Some(Vec::new());
        let resp = self
            .rt
            .block_on(async { self.api.api_add_torrent(AddTorrent::from_bytes(bytes), Some(opts)).await })
            .map_err(EngineError::new)?;
        resp.id
            .map(|id| id as u64)
            .ok_or_else(|| EngineError::new("torrent added without id"))
    }

    pub fn pause(&self, id: u64) -> Result<(), EngineError> {
        self.rt
            .block_on(self.api.api_torrent_action_pause(id_index(id)?))
            .map(|_| ())
            .map_err(EngineError::new)
    }

    pub fn resume(&self, id: u64) -> Result<(), EngineError> {
        self.rt
            .block_on(self.api.api_torrent_action_start(id_index(id)?))
            .map(|_| ())
            .map_err(EngineError::new)
    }

    pub fn recheck(&self, id: u64) -> Result<u64, EngineError> {
        let idx = id_index(id)?;
        let handle = self.api.mgr_handle(idx.clone()).map_err(EngineError::new)?;
        let details = self.api.api_torrent_details(idx.clone()).map_err(EngineError::new)?;
        let was_paused = self
            .api
            .api_stats_v1(idx.clone())
            .map(|s| matches!(s.state, TorrentStatsState::Paused))
            .unwrap_or(false);

        let info_hash = details.info_hash.clone();
        let output_folder = details.output_folder.clone();
        let file_names: Vec<String> = details
            .files
            .as_ref()
            .map(|fs| fs.iter().map(|f| f.name.clone()).collect())
            .unwrap_or_default();
        let included_indices: Vec<usize> = details
            .files
            .as_ref()
            .map(|fs| {
                fs.iter()
                    .enumerate()
                    .filter(|(_, f)| f.included)
                    .map(|(i, _)| i)
                    .collect()
            })
            .unwrap_or_default();

        // Pull raw .torrent bytes from live metadata, falling back to persisted state file.
        let mut torrent_bytes = handle
            .metadata
            .load()
            .as_ref()
            .map(|m| m.torrent_bytes.to_vec())
            .unwrap_or_default();
        if torrent_bytes.is_empty() {
            let fallback = PathBuf::from(&self.config.state_dir).join(format!("{info_hash}.torrent"));
            torrent_bytes = std::fs::read(&fallback).map_err(|e| {
                EngineError::new(format!("Could not read torrent metadata for recheck: {e}"))
            })?;
        }
        if torrent_bytes.is_empty() {
            return Err(EngineError::new("Torrent metadata is not available yet"));
        }

        let included_set: HashSet<usize> = included_indices.iter().copied().collect();

        self.rt.block_on(async {
            // forget() clears cached fastresume .bitv without touching files on disk.
            self.api
                .api_torrent_action_forget(idx)
                .await
                .map_err(EngineError::new)?;

            let opts = AddTorrentOptions {
                overwrite: true,
                paused: was_paused,
                output_folder: Some(output_folder.clone()),
                only_files: Some(included_indices),
                ..Default::default()
            };
            let resp = self
                .api
                .api_add_torrent(AddTorrent::from_bytes(torrent_bytes), Some(opts))
                .await
                .map_err(EngineError::new)?;
            let new_id = resp
                .id
                .ok_or_else(|| EngineError::new("rechecked torrent added without id"))?;

            // Clean up any 0-byte excluded files created by init() once hashing finishes,
            // without blocking the engine queue on large torrents.
            let api = self.api.clone();
            self.rt.spawn(async move {
                for _ in 0..600 {
                    let list = api.api_torrent_list_ext(ApiTorrentListOpts { with_stats: true });
                    let initializing = list.torrents.iter().any(|t| {
                        t.id == Some(new_id)
                            && matches!(
                                t.stats.as_ref().map(|s| &s.state),
                                Some(TorrentStatsState::Initializing { .. })
                            )
                    });
                    if !initializing {
                        break;
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
                }
                remove_excluded_files(
                    std::path::Path::new(&output_folder),
                    &file_names,
                    &included_set,
                );
            });
            Ok(new_id as u64)
        })
    }

    pub fn delete(&self, id: u64, delete_files: bool) -> Result<(), EngineError> {
        let idx = id_index(id)?;
        let res = if delete_files {
            self.rt.block_on(self.api.api_torrent_action_delete(idx))
        } else {
            self.rt.block_on(self.api.api_torrent_action_forget(idx))
        };
        res.map(|_| ()).map_err(EngineError::new)
    }

    pub fn details(&self, id: u64) -> Result<TorrentDetails, EngineError> {
        let idx = id_index(id)?;
        let resp = self
            .api
            .api_torrent_details(idx.clone())
            .map_err(EngineError::new)?;
        let file_progress = self
            .api
            .api_stats_v1(idx.clone())
            .map(|s| s.file_progress)
            .unwrap_or_default();
        let mut trackers: Vec<String> = self
            .api
            .mgr_handle(idx)
            .map(|h| h.shared().trackers.iter().map(|u| u.to_string()).collect())
            .unwrap_or_default();
        trackers.sort();
        let files = resp
            .files
            .unwrap_or_default()
            .into_iter()
            .enumerate()
            .map(|(i, f)| TorrentFile {
                index: i as u32,
                name: f.name,
                length: f.length,
                progress_bytes: file_progress.get(i).copied().unwrap_or(0),
                included: f.included,
            })
            .collect();
        Ok(TorrentDetails {
            id,
            info_hash: resp.info_hash,
            name: resp.name.unwrap_or_else(|| "Untitled".to_string()),
            output_folder: resp.output_folder,
            files,
            trackers,
        })
    }

    pub fn peers(&self, id: u64) -> Vec<TorrentPeer> {
        let Ok(idx) = id_index(id) else {
            return Vec::new();
        };
        let Ok(snap) = self.api.api_peer_stats(idx, PeerStatsFilter::default()) else {
            return Vec::new();
        };
        let mut list: Vec<TorrentPeer> = snap
            .peers
            .into_iter()
            .map(|(addr, stats)| {
                let ip = addr
                    .parse::<SocketAddr>()
                    .map(|sa| sa.ip().to_string())
                    .unwrap_or_else(|_| {
                        addr.rsplit_once(':')
                            .map(|(h, _)| h.trim_matches(['[', ']']).to_string())
                            .unwrap_or_else(|| addr.clone())
                    });
                TorrentPeer {
                    addr,
                    ip,
                    state: stats.state.to_string(),
                    client_name: stats.client_name,
                    downloaded_bytes: stats.counters.fetched_bytes,
                    uploaded_bytes: stats.counters.uploaded_bytes,
                    conn_kind: stats.conn_kind.map(|k| format!("{k:?}")),
                }
            })
            .collect();
        list.sort_by(|a, b| {
            let a_live = a.state == "live";
            let b_live = b.state == "live";
            b_live
                .cmp(&a_live)
                .then_with(|| b.downloaded_bytes.cmp(&a.downloaded_bytes))
                .then_with(|| b.uploaded_bytes.cmp(&a.uploaded_bytes))
                .then_with(|| a.addr.cmp(&b.addr))
        });
        list.truncate(120);
        list
    }

    pub fn set_included_files(&self, id: u64, indices: Vec<u32>) -> Result<(), EngineError> {
        let set: HashSet<usize> = indices.into_iter().map(|i| i as usize).collect();
        let idx = id_index(id)?;
        self.rt
            .block_on(async {
                for _ in 0..100 {
                    let list = self
                        .api
                        .api_torrent_list_ext(ApiTorrentListOpts { with_stats: true });
                    let initializing = list.torrents.iter().any(|t| {
                        t.id == Some(id as usize)
                            && matches!(
                                t.stats.as_ref().map(|s| &s.state),
                                Some(TorrentStatsState::Initializing { .. })
                            )
                    });
                    if !initializing {
                        break;
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(50)).await;
                }
                let details = self.api.api_torrent_details(idx.clone()).ok();
                let res = self
                    .api
                    .api_torrent_action_update_only_files(idx, &set)
                    .await;
                // librqbit creates all files on disk during init() and update_only_files()
                // does not remove excluded ones, so unlink unchecked files ourselves.
                if res.is_ok() {
                    if let Some(d) = details {
                        if let Some(files) = d.files {
                            let names: Vec<String> = files.into_iter().map(|f| f.name).collect();
                            remove_excluded_files(std::path::Path::new(&d.output_folder), &names, &set);
                        }
                    }
                }
                res.map(|_| ())
            })
            .map_err(EngineError::new)
    }

    pub fn engine_version(&self) -> String {
        format!(
            "sift-engine {} (rqbit {})",
            env!("CARGO_PKG_VERSION"),
            librqbit::version()
        )
    }

    pub fn diagnostics(&self) -> EngineDiagnostics {
        let stats = self.api.api_session_stats();
        let dht_nodes = if self.config.disable_dht {
            0
        } else {
            self.api
                .api_dht_stats()
                .map(|s| (s.routing_table_size + s.routing_table_size_v6) as u32)
                .unwrap_or(0)
        };
        EngineDiagnostics {
            engine_version: self.engine_version(),
            download_dir: self.config.download_dir.clone(),
            state_dir: self.config.state_dir.clone(),
            listen_port: self.api.session().listen_addr().map(|a| a.port()),
            dht_enabled: !self.config.disable_dht,
            dht_nodes,
            trackers_enabled: !self.config.disable_trackers,
            lsd_enabled: !self.config.disable_lsd,
            download_limit_kbps: self.config.download_limit_kbps,
            upload_limit_kbps: self.config.upload_limit_kbps,
            uptime_seconds: stats.uptime_seconds,
        }
    }
}

impl Engine {
    fn add(&self, add: AddTorrent<'_>, opts: Option<AddTorrentOptions>) -> Result<(), EngineError> {
        self.rt
            .block_on(async { self.api.api_add_torrent(add, opts).await })
            .map(|_| ())
            .map_err(EngineError::new)
    }
}

fn remove_excluded_files(
    output_folder: &std::path::Path,
    file_names: &[String],
    included: &HashSet<usize>,
) {
    use std::path::{Component, Path};

    for (idx, name) in file_names.iter().enumerate() {
        if included.contains(&idx) {
            continue;
        }
        let rel = Path::new(name);
        if rel.is_absolute()
            || !rel.components().all(|c| matches!(c, Component::Normal(_)))
        {
            continue;
        }
        let full = output_folder.join(rel);
        if std::fs::symlink_metadata(&full)
            .map(|m| m.is_file() || m.file_type().is_symlink())
            .unwrap_or(false)
        {
            let _ = std::fs::remove_file(&full);
        }
        // Remove empty parent subdirectories left inside output_folder.
        let mut dir = full.parent();
        while let Some(current) = dir {
            if current == output_folder || !current.starts_with(output_folder) {
                break;
            }
            if std::fs::remove_dir(current).is_err() {
                break;
            }
            dir = current.parent();
        }
    }
}

fn default_add_options() -> AddTorrentOptions {
    AddTorrentOptions {
        overwrite: true,
        ..Default::default()
    }
}

fn magnet_has_xt(lower: &str, kind: &str) -> bool {
    lower.contains(&format!("urn:{kind}:")) || lower.contains(&format!("urn%3a{kind}%3a"))
}

fn is_v2_only_magnet(uri: &str) -> bool {
    let lower = uri.trim().to_ascii_lowercase();
    lower.starts_with("magnet:") && magnet_has_xt(&lower, "btmh") && !magnet_has_xt(&lower, "btih")
}

fn bencode_end(bytes: &[u8], start: usize) -> Option<usize> {
    match *bytes.get(start)? {
        b'i' => {
            let rel = bytes[start + 1..].iter().position(|&c| c == b'e')?;
            Some(start + 1 + rel + 1)
        }
        b'l' | b'd' => {
            let mut pos = start + 1;
            while *bytes.get(pos)? != b'e' {
                pos = bencode_end(bytes, pos)?;
            }
            Some(pos + 1)
        }
        b'0'..=b'9' => {
            let colon = bytes[start..].iter().position(|&c| c == b':')? + start;
            let len: usize = std::str::from_utf8(&bytes[start..colon]).ok()?.parse().ok()?;
            Some(colon + 1 + len)
        }
        _ => None,
    }
}

fn bencode_dict_entries(bytes: &[u8], start: usize) -> Option<Vec<(&[u8], usize, usize)>> {
    if *bytes.get(start)? != b'd' {
        return None;
    }
    let mut pos = start + 1;
    let mut entries = Vec::new();
    while *bytes.get(pos)? != b'e' {
        let key_start = pos;
        let key_end = bencode_end(bytes, key_start)?;
        if !matches!(bytes.get(key_start), Some(b'0'..=b'9')) {
            return None;
        }
        let colon = bytes[key_start..key_end].iter().position(|&c| c == b':')? + key_start;
        let key_len: usize = std::str::from_utf8(&bytes[key_start..colon]).ok()?.parse().ok()?;
        let key = bytes.get(colon + 1..colon + 1 + key_len)?;
        let value_start = key_end;
        let value_end = bencode_end(bytes, value_start)?;
        entries.push((key, value_start, value_end));
        pos = value_end;
    }
    Some(entries)
}

fn is_v2_only_torrent(bytes: &[u8]) -> bool {
    let Some(top) = bencode_dict_entries(bytes, 0) else {
        return false;
    };
    let Some((_, info_start, _)) = top.into_iter().find(|(k, _, _)| *k == b"info") else {
        return false;
    };
    let Some(info) = bencode_dict_entries(bytes, info_start) else {
        return false;
    };
    let has = |name: &[u8]| info.iter().any(|(k, _, _)| *k == name);
    let meta_version = info
        .iter()
        .find(|(k, _, _)| *k == b"meta version")
        .and_then(|(_, start, end)| std::str::from_utf8(&bytes[*start..*end]).ok())
        .and_then(|raw| raw.strip_prefix('i')?.strip_suffix('e')?.parse::<i64>().ok());
    meta_version == Some(2) && !has(b"pieces") && has(b"file tree")
}

fn id_index(id: u64) -> Result<TorrentIdOrHash, EngineError> {
    Ok(TorrentIdOrHash::Id(id as usize))
}

fn snapshot_from_details(d: TorrentDetailsResponse) -> TorrentSnapshot {
    let stats = d.stats.as_ref();

    let state = match stats.map(|s| &s.state) {
        Some(TorrentStatsState::Live) => TorrentState::Live,
        Some(TorrentStatsState::Paused) => TorrentState::Paused,
        Some(TorrentStatsState::Error) => TorrentState::Error,
        Some(TorrentStatsState::Initializing { .. }) | None => TorrentState::Initializing,
    };

    let progress_bytes = stats.map(|s| s.progress_bytes).unwrap_or(0);
    let total_bytes = stats.map(|s| s.total_bytes).unwrap_or(0);
    let uploaded_bytes = stats.map(|s| s.uploaded_bytes).unwrap_or(0);

    let (download_speed, upload_speed, eta_seconds) = match stats.and_then(|s| s.live.as_ref()) {
        Some(live) => {
            let dl = (live.download_speed.mbps.max(0.0) * 1024.0 * 1024.0) as u64;
            let ul = (live.upload_speed.mbps.max(0.0) * 1024.0 * 1024.0) as u64;
            let remaining = total_bytes.saturating_sub(progress_bytes);
            let eta = if dl > 0 && remaining > 0 {
                Some(remaining / dl)
            } else {
                None
            };
            (dl, ul, eta)
        }
        None => (0, 0, None),
    };

    TorrentSnapshot {
        id: d.id.unwrap_or(0) as u64,
        info_hash: d.info_hash,
        name: d.name.unwrap_or_else(|| "Untitled".to_string()),
        output_folder: d.output_folder,
        state,
        progress_bytes,
        total_bytes,
        uploaded_bytes,
        download_speed,
        upload_speed,
        eta_seconds,
        finished: stats.map(|s| s.finished).unwrap_or(false),
        error: stats.and_then(|s| s.error.clone()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_v2_only_magnet() {
        assert!(is_v2_only_magnet("magnet:?xt=urn:btmh:1220abcd&dn=test"));
        assert!(!is_v2_only_magnet("magnet:?xt=urn:btih:abcd&xt=urn:btmh:1220abcd"));
        assert!(!is_v2_only_magnet("magnet:?xt=urn:btih:abcd"));
    }

    #[test]
    fn detects_v2_only_torrent() {
        let v2 = b"d4:infod9:file treede12:meta versioni2e4:name1:aee";
        assert!(is_v2_only_torrent(v2));

        let v1 = b"d4:infod6:lengthi1e4:name1:a12:piece lengthi16384e6:pieces20:01234567890123456789ee";
        assert!(!is_v2_only_torrent(v1));

        let hybrid = b"d4:infod9:file treede12:meta versioni2e4:name1:a6:pieces20:01234567890123456789ee";
        assert!(!is_v2_only_torrent(hybrid));

        assert!(!is_v2_only_torrent(b"not bencode"));
    }

    #[test]
    fn removes_only_excluded_files_and_empty_dirs() {
        let base = std::env::temp_dir().join(format!("sift-test-excl-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("keep_dir")).unwrap();
        std::fs::create_dir_all(base.join("drop_dir/nested")).unwrap();
        let keep = base.join("keep_dir/movie.mkv");
        let drop_file = base.join("drop_dir/nested/sample.mkv");
        std::fs::write(&keep, b"keep").unwrap();
        std::fs::write(&drop_file, b"drop").unwrap();

        let names = vec![
            "keep_dir/movie.mkv".to_string(),
            "drop_dir/nested/sample.mkv".to_string(),
            "../outside.txt".to_string(),
        ];
        let included: HashSet<usize> = [0].into_iter().collect();
        remove_excluded_files(&base, &names, &included);

        assert!(keep.exists());
        assert!(!drop_file.exists());
        assert!(!base.join("drop_dir/nested").exists());
        assert!(!base.join("drop_dir").exists());
        assert!(base.exists());
        let _ = std::fs::remove_dir_all(&base);
    }
}
