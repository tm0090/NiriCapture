{
  lib,
  callPackage,
  fetchurl,
  runCommand,
  wayland,
  wayland-protocols,
  pipewire,
  fftw,
  cmake,
  curl,
  glib,
  hyprland,
  hyprlandPlugins,
  kdePackages,
  lua,
  libpulseaudio,
  libheif,
  ffmpeg,
  nlohmann_json,
  openssl,
  icu,
  opencv,
  pkg-config,
  python3,
  src,
  # DTLN echo cancellation builds TensorFlow Lite 2.14 from source and fetches
  # its model weights. Set to false to skip both; AEC then reports unavailable
  # and recording uses the raw microphone. OCR adds no inference engine or model.
  withAec ? false,
}:
let
  hdrCodec = callPackage ./hdr-codec.nix { };
  aecRuntime = callPackage ./aec-runtime.nix { };
  aecModels = runCommand "niricapture-dtln-models" { } ''
    mkdir -p "$out"
    cp ${fetchurl { url = "https://raw.githubusercontent.com/breizhn/DTLN-aec/9d24e128b4f409db18227b8babb343016625921f/pretrained_models/dtln_aec_256_1.tflite"; sha256 = "4a3a588b69fd79d837bc068b579a26faa92cac39dddbb00001d2dc1c3d869d60"; }} "$out/dtln_aec_256_1.tflite"
    cp ${fetchurl { url = "https://raw.githubusercontent.com/breizhn/DTLN-aec/9d24e128b4f409db18227b8babb343016625921f/pretrained_models/dtln_aec_256_2.tflite"; sha256 = "fa2590243aad1bf893c5be45b20709e8c50feec65e3604d1d52bae6eeddc23d3"; }} "$out/dtln_aec_256_2.tflite"
    cp ${fetchurl { url = "https://raw.githubusercontent.com/breizhn/DTLN-aec/9d24e128b4f409db18227b8babb343016625921f/pretrained_models/dtln_aec_512_1.tflite"; sha256 = "569f7c3cfac96b1e093229c3ca10b5d892f5b1906105b644e457f8245b4f7383"; }} "$out/dtln_aec_512_1.tflite"
    cp ${fetchurl { url = "https://raw.githubusercontent.com/breizhn/DTLN-aec/9d24e128b4f409db18227b8babb343016625921f/pretrained_models/dtln_aec_512_2.tflite"; sha256 = "fb423d867ab25d5f4716bd369c7126b6c84926175c019b832e71bf21de0e9907"; }} "$out/dtln_aec_512_2.tflite"
  '';
in hyprlandPlugins.mkHyprlandPlugin {
  pluginName = "niricapture";
  version = "0.7.0";
  inherit src;

  nativeBuildInputs = [
    cmake
    wayland
    pkg-config
    python3
    kdePackages.wrapQtAppsHook
  ];

  buildInputs = [
    wayland
    wayland-protocols
    pipewire
    fftw
    ffmpeg
    glib
    kdePackages.layer-shell-qt
    kdePackages.qtbase
    kdePackages.qtsvg
    lua
    libpulseaudio
    hdrCodec
    nlohmann_json
    openssl
    icu
    opencv
  ];

  cmakeFlags = [
    "-DBUILD_TESTING=OFF"
    "-DNIRICAPTURE_USE_SYSTEM_OPENCV=ON"
    "-DNIRICAPTURE_USE_SYSTEM_ULTRAHDR=ON"
  ]
  ++ lib.optionals withAec [
    "-DNIRICAPTURE_AEC_MODEL_DIR=${aecModels}"
    "-DNIRICAPTURE_TFLITE_LIBRARY=${aecRuntime}/lib/libtensorflowlite_c.so"
  ]
  ++ [
    "-DNIRICAPTURE_DEFAULT_HELPER_PATH=${builtins.placeholder "out"}/bin/niricapture-ui"
    "-DNIRICAPTURE_TRUSTED_BIN_DIRS=${lib.makeBinPath [ hyprland ffmpeg curl ]}"
  ];

  # CMake installs niricapture-shot and niricapture-ocr into $out/bin alongside the Qt helper.
  postInstall = ''
    test -x "$out/bin/niricapture-shot"
    test -x "$out/bin/niricapture-ocr"
  '';
  doCheck = false;
  preCheck = ''
    # Nix defaults HOME to an unwritable /homeless-shelter. Tests need a
    # private writable home for their clipboard executable fixture.
    export HOME="$TMPDIR/niricapture-test-home"
    mkdir -m 700 -p "$HOME"
    export QT_QPA_PLATFORM=offscreen
    export NIRICAPTURE_TEST_HOME="$PWD"
  '';

  meta = {
    homepage = "https://github.com/gfhdhytghd/NiriCapture";
    description = "Hyprland-only screenshot and recording tool";
    license = lib.licenses.gpl3Only;
    inherit (hyprland.meta) platforms;
    mainProgram = "niricapture-ui";
  };
}
