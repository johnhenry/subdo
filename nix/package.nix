{ lib, stdenvNoCC, bash, python3 }:

stdenvNoCC.mkDerivation {
  pname = "subdo";
  version = "0.1.0"; # VERSION in bin/subdo

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [ ../bin ../install.sh ];
  };

  buildInputs = [ bash python3 ];
  dontBuild = true;

  # install.sh also runs every command's --help and fails if one does not answer.
  installPhase = ''
    runHook preInstall
    patchShebangs --host bin install.sh
    PREFIX=$out ./install.sh
    runHook postInstall
  '';

  meta = {
    description = "Run a command as another user with that user's login environment";
    homepage = "https://github.com/johnhenry/subdo";
    platforms = lib.platforms.linux;
    mainProgram = "subdo";
  };
}
