use sift_engine::{Engine, EngineConfig, EngineError};

#[test]
fn engine_starts_and_lists() {
    let base = std::env::temp_dir().join(format!("sift-smoke-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&base);
    let downloads = base.join("downloads");
    let state = base.join("state");

    let engine = Engine::new(EngineConfig {
        download_dir: downloads.to_string_lossy().into_owned(),
        state_dir: state.to_string_lossy().into_owned(),
        listen_port: None,
        download_limit_kbps: None,
        upload_limit_kbps: None,
        disable_dht: true,
        disable_trackers: false,
        disable_lsd: true,
        enable_upnp: false,
    })
    .expect("engine starts");

    assert!(!engine.engine_version().is_empty());
    assert!(engine.snapshot().is_empty());
    let diag = engine.diagnostics();
    assert_eq!(diag.dht_enabled, false);
    assert_eq!(diag.trackers_enabled, true);

    let magnet = engine.add_magnet("magnet:?xt=urn:btmh:1220abcd".to_string());
    assert!(matches!(magnet, Err(EngineError::UnsupportedV2Only)));

    let torrent = engine.add_torrent_file(b"d4:infod9:file treede12:meta versioni2e4:name1:aee".to_vec());
    assert!(matches!(torrent, Err(EngineError::UnsupportedV2Only)));

    drop(engine);
    let _ = std::fs::remove_dir_all(&base);
}
