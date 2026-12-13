fn main() {
    println!("cargo:rerun-if-changed=c_fast/hd_port.h");
    println!("cargo:rerun-if-changed=c_fast/bd_ecc.h");
    println!("cargo:rerun-if-changed=c_fast/trellis_17pp.h");
    println!("cargo:rerun-if-changed=c_fast/holodisc_fast.h");
    println!("cargo:rerun-if-changed=c_fast/bd_ecc.c");
    println!("cargo:rerun-if-changed=c_fast/trellis_17pp.c");
    println!("cargo:rerun-if-changed=c_fast/holodisc_fast.c");

    let mut build = cc::Build::new();
    build
        .include("c_fast")
        .file("c_fast/bd_ecc.c")
        .file("c_fast/trellis_17pp.c")
        .file("c_fast/holodisc_fast.c")
        .warnings(false);

    if build.get_compiler().is_like_msvc() {
        build.flag("/std:c11").flag("/O2");
    } else {
        build.flag("-std=c11").flag("-O3");
        // Strict -std=c11 hides POSIX pthread_rwlock_* in glibc headers.
        if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
            build.define("_GNU_SOURCE", None);
        }
    }

    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        // Strict C11 hides pthread_rwlock_t on glibc unless POSIX APIs are requested.
        build.define("_POSIX_C_SOURCE", "200809L");
    }
    build.compile("holodisc_fast");

    tauri_build::build()
}
