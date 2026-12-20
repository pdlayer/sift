use sift_engine::{Engine, EngineConfig};

const HELLO_WORLD_SHA1: [u8; 20] = [
    0x6a, 0xdf, 0xb1, 0x83, 0xa4, 0xa2, 0xc9, 0x4a, 0x2f, 0x92, 0xda, 0xb5, 0xad, 0xe7, 0x62, 0xa4,
    0x78, 0x89, 0xa5, 0xa1,
];

fn two_file_torrent() -> Vec<u8> {
    let mut bytes = Vec::new();
    bytes.extend_from_slice(b"d4:infod5:filesl");
    bytes.extend_from_slice(b"d6:lengthi5e4:pathl5:a.txtee");
    bytes.extend_from_slice(b"d6:lengthi5e4:pathl5:b.txtee");
    bytes.extend_from_slice(b"e");
    bytes.extend_from_slice(b"4:name4:test12:piece lengthi16384e6:pieces20:");
    bytes.extend_from_slice(&HELLO_WORLD_SHA1);
    bytes.extend_from_slice(b"ee");
    bytes
}

#[test]
fn selective_files_update_in_place() {
    let base = std::env::temp_dir().join(format!("sift-files-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&base);
    let engine = Engine::new(EngineConfig {
        download_dir: base.join("downloads").to_string_lossy().into_owned(),
        state_dir: base.join("state").to_string_lossy().into_owned(),
        listen_port: None,
        download_limit_kbps: None,
        upload_limit_kbps: None,
        disable_dht: true,
        disable_trackers: true,
        disable_lsd: true,
        enable_upnp: false,
    })
    .expect("engine starts");

    engine.add_torrent_file(two_file_torrent()).expect("adds torrent");
    let id = engine.snapshot()[0].id;
    let details = engine.details(id).expect("details");
    assert_eq!(details.name, "test");
    assert_eq!(details.files.len(), 2);
    assert!(details.files.iter().all(|f| f.included));

    engine.set_included_files(id, vec![1]).expect("updates files");
    let updated = engine.details(id).expect("details after update");
    assert!(!updated.files[0].included);
    assert!(updated.files[1].included);

    engine.set_included_files(id, vec![0, 1]).expect("selects all");
    let restored = engine.details(id).expect("details after restore");
    assert!(restored.files.iter().all(|f| f.included));

    drop(engine);
    let _ = std::fs::remove_dir_all(&base);
}
