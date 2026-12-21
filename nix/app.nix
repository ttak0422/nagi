{ pkgs, core, neovim, previewEnv }:
let
  nvim = "${neovim}/bin/nvim";
  icon = pkgs.runCommand "Nagi.icns" {
    nativeBuildInputs = [ pkgs.librsvg pkgs.icnsify ];
  } ''
    cat > icon.svg <<'SVG'
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
      <rect x="100" y="100" width="824" height="824" rx="184" fill="#F8F7F1"/>
      <svg x="232" y="232" width="560" height="560">
        ${builtins.readFile ../assets/nagi.svg}
      </svg>
    </svg>
    SVG
    rsvg-convert icon.svg -o icon.png
    icnsify -o "$out" icon.png
  '';
  info = pkgs.writeText "Info.plist" (pkgs.lib.generators.toPlist { escape = true; } {
    CFBundleIdentifier = "io.github.ttak0422.nagi";
    CFBundleName = "Nagi";
    CFBundleDisplayName = "Nagi";
    CFBundleExecutable = "nagi";
    CFBundleIconFile = "Nagi.icns";
    CFBundlePackageType = "APPL";
    CFBundleVersion = core.version;
    CFBundleShortVersionString = core.version;
    NSHighResolutionCapable = true;
    # Launch Services does not inherit the terminal's login environment.
    LSEnvironment = previewEnv // {
      NAGI_DEFAULT_NVIM = nvim;
      NAGI_LOGIN_SHELL = "1";
    };
  });
in
pkgs.runCommand "nagi-${core.version}" {
  nativeBuildInputs = [ pkgs.makeWrapper ];
  passthru.debug = core.debug;
  meta.mainProgram = "nagi";
} ''
  app="$out/Applications/Nagi.app/Contents"
  mkdir -p "$app/MacOS" "$app/Resources" "$out/bin"
  cp -R ${core}/lib/nagi/* "$app/MacOS/"
  cp ${info} "$app/Info.plist"
  cp ${icon} "$app/Resources/Nagi.icns"
  makeWrapper "$app/MacOS/nagi" "$out/bin/nagi" \
    --set NAGI_PELE_JS "${previewEnv.NAGI_PELE_JS}" \
    --set NAGI_MATHJAX_JS "${previewEnv.NAGI_MATHJAX_JS}" \
    --set-default NAGI_DEFAULT_NVIM "${nvim}"
''
