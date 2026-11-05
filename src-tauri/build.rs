fn main() {
    build_vigem_client();

    // 测试目标默认无 manifest，加载器会为其绑定 comctl32 v5.82，而 tao/wry
    // 窗口链导入的 TaskDialogIndirect 仅存在于 v6.0 —— 测试 exe 会启动即
    // 0xC0000139。为所有测试目标嵌入 Common-Controls v6 依赖（不影响应用）。
    let manifest = std::path::Path::new("test-manifest.xml");
    if manifest.exists() {
        let absolute =
            std::fs::canonicalize(manifest).expect("test-manifest.xml should be canonicalizable");
        println!(
            "cargo:rustc-link-arg-tests=/MANIFESTINPUT:{}",
            absolute.display()
        );
        println!("cargo:rustc-link-arg-tests=/MANIFEST:EMBED");
        println!("cargo:rerun-if-changed=test-manifest.xml");
    }

    let windows = tauri_build::WindowsAttributes::new().app_manifest(
        r#"
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <dependency>
    <dependentAssembly>
      <assemblyIdentity
        type="win32"
        name="Microsoft.Windows.Common-Controls"
        version="6.0.0.0"
        processorArchitecture="*"
        publicKeyToken="6595b64144ccf1df"
        language="*"
      />
    </dependentAssembly>
  </dependency>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security>
      <requestedPrivileges>
        <requestedExecutionLevel level="requireAdministrator" uiAccess="false" />
      </requestedPrivileges>
    </security>
  </trustInfo>
</assembly>
"#,
    );
    tauri_build::try_build(tauri_build::Attributes::new().windows_attributes(windows))
        .expect("failed to run tauri build script")
}

fn build_vigem_client() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }

    let root = "vendor/vigem-client";
    let mut build = cc::Build::new();
    build
        .cpp(true)
        .file(format!("{root}/src/ViGEmClient.cpp"))
        .include(format!("{root}/include"))
        .include(format!("{root}/src"))
        .define("UNICODE", None)
        .define("_UNICODE", None)
        .flag_if_supported("/std:c++17")
        .flag_if_supported("/EHsc")
        .flag_if_supported("-std=c++17")
        .warnings(false)
        .compile("vigemclient");

    println!("cargo:rustc-link-lib=setupapi");
    println!("cargo:rerun-if-changed={root}/src/ViGEmClient.cpp");
    println!("cargo:rerun-if-changed={root}/src/Internal.h");
    println!("cargo:rerun-if-changed={root}/src/UniUtil.h");
    println!("cargo:rerun-if-changed={root}/include/ViGEm/Client.h");
    println!("cargo:rerun-if-changed={root}/include/ViGEm/Common.h");
    println!("cargo:rerun-if-changed={root}/include/ViGEm/km/BusShared.h");
}
