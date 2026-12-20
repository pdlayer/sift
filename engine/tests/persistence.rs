use sift_engine::{Engine, EngineConfig};

const HELLO_SHA1: [u8; 20] = [
    0xaa, 0xf4, 0xc6, 0x1d, 0xdc, 0xc5, 0xe8, 0xa2, 0xda, 0xbe, 0xde, 0x0f, 0x3b, 0x48, 0x2c, 0xd9,
    0xae, 0xa9, 0x43, 0x4d,
];

fn hello_torrent() -> Vec<u8> {
    let mut bytes = Vec::new();
    bytes.extend_from_slice(b"d4:infod6:lengthi5e4:name9:hello.txt12:piece lengthi16384e6:pieces20:");
    bytes.extend_from_slice(&HELLO_SHA1);
    bytes.extend_from_slice(b"ee");
    bytes
}

#[test]
fn torrent_survives_restart() {
    let base = std::env::temp_dir().join(format!("sift-persist-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&base);
    let downloads = base.join("downloads");
    let state = base.join("state");

    let config = || EngineConfig {
        download_dir: downloads.to_string_lossy().into_owned(),
        state_dir: state.to_string_lossy().into_owned(),
        listen_port: None,
        download_limit_kbps: None,
        upload_limit_kbps: None,
        disable_dht: true,
        disable_trackers: false,
        disable_lsd: true,
        enable_upnp: false,
    };

    {
        let engine = Engine::new(config()).expect("engine starts");
        engine.add_torrent_file(hello_torrent()).expect("adds torrent");
        let snapshots = engine.snapshot();
        assert_eq!(snapshots.len(), 1);
        assert_eq!(snapshots[0].name, "hello.txt");
    }

    assert!(state.join("session.json").exists(), "session.json written");

    {
        let engine = Engine::new(config()).expect("engine restarts");
        let snapshots = engine.snapshot();
        assert_eq!(snapshots.len(), 1);
        assert_eq!(snapshots[0].name, "hello.txt");
        let details = engine.details(snapshots[0].id).expect("details load");
        assert_eq!(details.files.len(), 1);
        assert_eq!(details.files[0].name, "hello.txt");
        assert_eq!(details.files[0].length, 5);
    }

    let _ = std::fs::remove_dir_all(&base);
}

#[test]
fn settings_reach_the_engine() {
    let base = std::env::temp_dir().join(format!("sift-settings-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&base);
    let config = EngineConfig {
        download_dir: base.join("downloads").to_string_lossy().into_owned(),
        state_dir: base.join("state").to_string_lossy().into_owned(),
        listen_port: Some(0),
        download_limit_kbps: Some(2048),
        upload_limit_kbps: Some(256),
        disable_dht: true,
        disable_trackers: true,
        disable_lsd: false,
        enable_upnp: false,
    };
    let engine = Engine::new(config).expect("engine starts with custom settings");
    let diag = engine.diagnostics();
    assert!(diag.listen_port.unwrap_or(0) > 0);
    assert_eq!(diag.download_limit_kbps, Some(2048));
    assert_eq!(diag.upload_limit_kbps, Some(256));
    assert!(!diag.dht_enabled);
    assert!(!diag.trackers_enabled);
    assert!(diag.lsd_enabled);
    drop(engine);
    let _ = std::fs::remove_dir_all(&base);
}
