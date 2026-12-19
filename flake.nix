{
  inputs.nixpkgs.url = "nixpkgs";
  inputs.nuget-packageslock2nix = {
    url = "github:mdarocha/nuget-packageslock2nix";
    inputs.nixpkgs.follows = "nixpkgs";
  };
  outputs =
    { nixpkgs, nuget-packageslock2nix, ... }:
    let
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};
      sdk = pkgs.dotnet-sdk_11;
      pele = pkgs.runCommand "pele-1.13.0" {
        src = pkgs.fetchurl {
          url = "https://registry.npmjs.org/pele/-/pele-1.13.0.tgz";
          hash = "sha256-APh52Gxabs6JfvcOGP0iiplSu6M4oMsSk7NzkA10FL0=";
        };
      } ''
        mkdir -p "$out"
        tar -xzf "$src" package/dist/pele.global.js package/LICENSE
        cp package/dist/pele.global.js package/LICENSE "$out/"
      '';
      mathjax = pkgs.runCommand "mathjax-3.2.2" {
        src = pkgs.fetchurl {
          url = "https://registry.npmjs.org/mathjax/-/mathjax-3.2.2.tgz";
          hash = "sha256-G5wKHETfhk6RVpBVjnKtucxSAzYNrv04UITO07bGTAk=";
        };
      } ''
        mkdir -p "$out"
        tar -xzf "$src" package/es5/tex-svg.js package/LICENSE
        cp package/es5/tex-svg.js package/LICENSE "$out/"
      '';
      previewEnv = {
        NAGI_MATHJAX_JS = "${mathjax}/tex-svg.js";
        NAGI_PELE_JS = "${pele}/pele.global.js";
      };
      # The SDK supplies ILCompiler and ILLink from its library-packs.
      # Only the application's regular packages come from the NuGet feed.
      appLocks = [ ./src/Nagi/packages.lock.json ];
      devLocks = appLocks ++ [
        ./tests/Nagi.Tests/packages.lock.json
        ./tests/Nagi.IntegrationTests/packages.lock.json
        ./benchmarks/Nagi.Benchmarks/packages.lock.json
      ];
      # Use the verified source archives before Nixpkgs repacks them (NU1403).
      feedFor =
        lockfiles:
        let
          deps = nuget-packageslock2nix.lib { inherit system lockfiles; };
        in
        pkgs.linkFarm "nuget-feed" (
          map (dep: {
            name = dep.src.name;
            path = dep.src;
          }) deps
        );
      core = pkgs.buildDotnetModule {
        pname = "nagi";
        meta.mainProgram = "nagi";
        nativeBuildInputs = [ pkgs.stdenv.cc ];
        buildInputs = [ pkgs.darwin.ICU ];
        # Nixpkgs fallback packages have empty content hashes (NU1403).
        preConfigure = "unset NUGET_FALLBACK_PACKAGES";
        # Swift core stubs live in the toolchain, Foundation in the SDK.
        preInstall = ''
          export NIX_LDFLAGS="$NIX_LDFLAGS -L${pkgs.swiftPackages.stdlib.dev}/lib/swift/macosx -L${pkgs.apple-sdk.sdkroot}/usr/lib/swift"
        '';
        outputs = [ "out" "debug" ];
        postInstall = ''
          test ! -e "$out/lib/nagi/nagi.dll"
          moveToOutput lib/nagi/nagi.dSYM "$debug"
        '';
        selfContainedBuild = true;
        dotnetFlags = [
          "-p:PublishAot=true"
          "-p:SysRoot=${pkgs.apple-sdk.sdkroot}"
          "-p:UseLdClassicXCodeLinker=false"
        ];
        dotnetInstallFlags = [ "-p:UseNixClangTarget=true" ];
        makeWrapperArgs = [
          "--set-default"
          "NAGI_DEFAULT_NVIM"
          (pkgs.lib.getExe pkgs.neovim)
        ];
        version = "1";
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [
            ./Directory.Build.props
            ./Directory.Packages.props
            ./src/Nagi
          ];
        };
        runtimeId = "osx-arm64";
        projectFile = "src/Nagi/Nagi.csproj";
        dotnetRestoreFlags = [
          "--locked-mode"
          "--source"
          "${feedFor appLocks}"
        ];
        nugetDeps = [ ];
        dotnet-sdk = sdk;
        dotnet-runtime = null;
        executables = [ "nagi" ];
      };
      bundle = neovim: import ./nix/app.nix { inherit pkgs core neovim previewEnv; };
    in
    {
      darwinModules.default = import ./nix/darwin.nix { inherit bundle; defaultNeovim = pkgs.neovim; };
      devShells.${system}.default = pkgs.mkShell (previewEnv // {
        RestoreSources = "${feedFor devLocks}";
        RestoreLockedMode = "true";
        packages = [
          sdk
          pkgs.neovim
          pkgs.stdenv.cc
        ];
      });
      packages.${system} = rec {
        default = nagi;
        nagi = bundle pkgs.neovim;
      };
    };
}
