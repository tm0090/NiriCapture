# Check required system dependencies before downloading private HEIC sources.
# Keep optional HDR/inference probes outside this list.
set(_niricapture_missing "")
set(_niricapture_arch_packages "")

macro(niricapture_missing_dependency name arch_packages)
  string(APPEND _niricapture_missing "\n  - ${name}")
  list(APPEND _niricapture_arch_packages ${arch_packages})
endmacro()

find_package(PkgConfig QUIET)
if(PkgConfig_FOUND)
  macro(niricapture_check_pkg prefix arch_packages)
    pkg_check_modules(${prefix} QUIET IMPORTED_TARGET ${ARGN})
    if(NOT ${prefix}_FOUND)
      niricapture_missing_dependency("${ARGN} (pkg-config)" "${arch_packages}")
    endif()
  endmacro()
  niricapture_check_pkg(OCR_UNICODE "icu" icu-i18n)
  niricapture_check_pkg(OCR_CRYPTO "openssl" libcrypto)
  niricapture_check_pkg(GIO "glib2" gio-2.0 gio-unix-2.0)
  niricapture_check_pkg(PULSE "libpulse" libpulse)
  niricapture_check_pkg(PIPEWIRE "libpipewire" libpipewire-0.3)
  niricapture_check_pkg(FFTW "fftw" fftw3)
  niricapture_check_pkg(SWRESAMPLE "ffmpeg" libswresample libavutil)
  if(NOT NIRICAPTURE_NIRI_ONLY)
    niricapture_check_pkg(HYPR_DEPS "hyprland" hyprland)
    niricapture_check_pkg(LUA "lua" lua)
    niricapture_check_pkg(FFMPEG_MUX "ffmpeg" libavformat libavcodec libavutil)
  endif()
else()
  niricapture_missing_dependency("pkg-config (required to check Hyprland and audio libraries)" "pkgconf")
endif()

find_package(Qt6 QUIET COMPONENTS Core Gui Widgets Svg DBus Network)
if(NOT Qt6_FOUND)
  foreach(_component Core Gui Widgets Svg DBus Network)
    if(NOT Qt6${_component}_FOUND)
      if(_component STREQUAL "Svg")
        niricapture_missing_dependency("Qt6${_component}" "qt6-svg")
      else()
        niricapture_missing_dependency("Qt6${_component}" "qt6-base")
      endif()
    endif()
  endforeach()
  if(Qt6_NOT_FOUND_MESSAGE)
    string(APPEND _niricapture_missing "\n    Qt6: ${Qt6_NOT_FOUND_MESSAGE}")
  endif()
endif()

find_package(LayerShellQt QUIET)
if(NOT LayerShellQt_FOUND)
  niricapture_missing_dependency("LayerShellQt" "layer-shell-qt")
endif()
find_package(nlohmann_json QUIET)
if(NOT nlohmann_json_FOUND)
  niricapture_missing_dependency("nlohmann_json" "nlohmann-json")
endif()
option(NIRICAPTURE_USE_SYSTEM_OPENCV "Link against a packager-provided OpenCV" OFF)
if(NIRICAPTURE_USE_SYSTEM_OPENCV)
  find_package(OpenCV QUIET COMPONENTS core imgproc)
  if(NOT OpenCV_FOUND)
    niricapture_missing_dependency("OpenCV core/imgproc (OpenCVConfig.cmake or opencv-config.cmake)" "opencv")
  endif()
endif()

if(_niricapture_missing)
  list(REMOVE_DUPLICATES _niricapture_arch_packages)
  list(JOIN _niricapture_arch_packages " " _niricapture_arch_command)
  message(FATAL_ERROR
    "NiriCapture: missing required build dependencies:${_niricapture_missing}\n\n"
    "Arch Linux:\n  sudo pacman -Syu --needed ${_niricapture_arch_command}\n\n"
    "Other distributions: install the matching development packages.\n"
    "For a custom prefix, set CMAKE_PREFIX_PATH or PKG_CONFIG_PATH;\n"
    "OpenCV_DIR must point to the directory containing OpenCVConfig.cmake.\n"
    "Hyprland headers must match the running compositor (hyprctl version).\n"
    "See README.md: Dependencies and Troubleshoot hyprpm build failures.\n"
    "When using hyprpm, run hyprpm update -v to display this report.")
endif()
