use std::{fs, process::Command};

#[test]
fn distill_can_stage_beside_the_output_if_the_temp_directory_is_missing() {
    let dir = tempfile::tempdir().unwrap();
    let missing = dir.path().join("missing");
    fs::write(dir.path().join("dump"), r#"{"word":"tea"}"#).unwrap();
    let result = Command::new(env!("CARGO_BIN_EXE_dictio-builder"))
        .current_dir(dir.path())
        .env("TMPDIR", &missing)
        .env("TMP", &missing)
        .env("TEMP", &missing)
        .args(["distill", "dump", "words"])
        .status()
        .unwrap();
    assert!(result.success());
    assert_eq!(
        fs::read_to_string(dir.path().join("words")).unwrap(),
        "{\"word\":\"tea\"}\n"
    );
}
