// Krenaktron fork (2026-12-18): on Windows, links windows/rfp-server.res (the icon, the name and the version Windows shows).
// The .res is made from windows/rfp-server.rc by windows/make-res.sh and kept in git, so no resource compiler is needed here.
fn main() {
    println!("cargo:rerun-if-changed=windows/rfp-server.res");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        let res = std::path::Path::new(&std::env::var("CARGO_MANIFEST_DIR").unwrap()).join("windows/rfp-server.res");
        println!("cargo:rustc-link-arg-bins={}", res.display());
    }
}
