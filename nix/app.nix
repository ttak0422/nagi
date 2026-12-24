{ pkgs, core, neovim, previewEnv }:
let
  nvim = "${neovim}/bin/nvim";
  # Launch Services starts outside the terminal. Let zsh read its login files
  # before Nagi resolves XDG_CONFIG_HOME and the Neovim executable.
  launch = pkgs.writeShellScript "nagi-launch" ''
    shell="''${SHELL:-/bin/zsh}"
    if [[ "''${shell##*/}" == zsh ]]; then
      [[ "$shell" == /* && -x "$shell" ]] || shell=/bin/zsh
      export SHELL="$shell"
      # Launch Services starts in /. Resolve relative ZDOTDIR and profile
      # paths from home, as in a fresh terminal login.
      if [[ "$PWD" == / && -d "$HOME" ]]; then
        cd -- "$HOME"
      fi
      exec "$shell" -lc 'exec "$0" "$@"' "$@"
    fi
    exec "$@"
  '';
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
    CFBundleExecutable = "nagi-launch";
    CFBundleIconFile = "Nagi.icns";
    CFBundlePackageType = "APPL";
    CFBundleVersion = core.version;
    CFBundleShortVersionString = core.version;
    NSHighResolutionCapable = true;
    LSEnvironment = previewEnv // { NAGI_DEFAULT_NVIM = nvim; };
  });
in
pkgs.runCommand "nagi-${core.version}" {
  nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
  passthru.debug = core.debug;
  meta.mainProgram = "nagi";
} ''
  app="$out/Applications/Nagi.app/Contents"
  mkdir -p "$app/MacOS" "$app/Resources" "$out/bin"
  cp -R ${core}/lib/nagi/* "$app/MacOS/"
  cp ${info} "$app/Info.plist"
  cp ${icon} "$app/Resources/Nagi.icns"

  makeBinaryWrapper ${launch} "$app/MacOS/nagi-launch" --add-flag "$app/MacOS/nagi"
  makeBinaryWrapper "$app/MacOS/nagi" "$out/bin/nagi" \
    --set NAGI_PELE_JS "${previewEnv.NAGI_PELE_JS}" \
    --set NAGI_MATHJAX_JS "${previewEnv.NAGI_MATHJAX_JS}" \
    --set-default NAGI_DEFAULT_NVIM "${nvim}"
''
