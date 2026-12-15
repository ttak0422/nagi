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
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        RestoreSources = "${feedFor devLocks}";
        RestoreLockedMode = "true";
        packages = [
          sdk
          pkgs.neovim
          pkgs.stdenv.cc
        ];
      };
      packages.${system} = rec {
        default = nagi;
        nagi = pkgs.buildDotnetModule {
          pname = "nagi";
          meta.mainProgram = "nagi";
          nativeBuildInputs = [ pkgs.stdenv.cc ];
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
          dotnet-runtime = pkgs.dotnet-runtime_11;
          executables = [ "nagi" ];
        };
      };
    };
}
