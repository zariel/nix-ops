{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  fontconfig,
  libxkbcommon,
  wayland,
  libGL,
  vulkan-loader,
  libx11,
  libxcursor,
  libxi,
  libxrandr,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "rex-rune";
  version = "0.24.0";

  src = fetchurl {
    url = "https://github.com/shuv1337/rex-rune/releases/download/v${finalAttrs.version}/rex-rune-${finalAttrs.version}-x86_64-linux-gnu.tar.gz";
    hash = "sha256-nc+fo/cw3mSMlZCC0kkkb+p4ygGQ0HxwHmEMGKIYOew=";
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];

  # The client loads the display and rendering libraries with dlopen.
  runtimeDependencies = [
    (lib.getLib fontconfig)
    libxkbcommon
    wayland
    libGL
    vulkan-loader
    libx11
    libxcursor
    libxi
    libxrandr
  ];

  installPhase = ''
    runHook preInstall

    install -Dm755 bin/rex-rune "$out/bin/rex-rune"
    install -Dm644 resources/dev.shuv.rex-rune.desktop -t "$out/share/applications"
    mkdir -p "$out/share/icons"
    cp -r resources/icons "$out/share/icons/hicolor"
    install -Dm644 LICENSE -t "$out/share/doc/rex-rune"
    cp -r licenses "$out/share/doc/rex-rune/"

    runHook postInstall
  '';

  meta = {
    description = "Unofficial desktop client for Superlogical Rex servers";
    homepage = "https://github.com/shuv1337/rex-rune";
    license = lib.licenses.mit;
    mainProgram = "rex-rune";
    platforms = [ "x86_64-linux" ];
  };
})
