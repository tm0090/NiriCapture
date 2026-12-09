cmake_minimum_required(VERSION 3.19)
project(NiriCapture VERSION "0.7.0")

set(CMAKE_CXX_STANDARD 23)
add_compile_definitions(NIRICAPTURE_VERSION="${PROJECT_VERSION}")
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

option(BUILD_TESTING "Build the optional NiriCapture test suite" OFF)
option(NIRICAPTURE_NIRI_ONLY "Build only the Niri screenshot stack (no Hyprland plugin or shot helper)" ON)
include(CTest)
include(GNUInstallDirs)

set(NIRICAPTURE_DEFAULT_HELPER_PATH "" CACHE FILEPATH "Optional trusted default path to niricapture-ui")
set(NIRICAPTURE_TRUSTED_BIN_DIRS "" CACHE STRING "Colon-separated extra trusted program directories")

include(cmake/Dependencies.cmake)
include(cmake/OpenCV.cmake)

add_compile_definitions(WLR_USE_UNSTABLE)
if(NIRICAPTURE_DEFAULT_HELPER_PATH)
  add_compile_definitions(NIRICAPTURE_DEFAULT_HELPER_PATH="${NIRICAPTURE_DEFAULT_HELPER_PATH}")
endif()
if(NIRICAPTURE_TRUSTED_BIN_DIRS)
  add_compile_definitions(NIRICAPTURE_TRUSTED_BIN_DIRS="${NIRICAPTURE_TRUSTED_BIN_DIRS}")
endif()
add_compile_options(
  -g
  -Wall
  -Wextra
  -Wno-unused-parameter
  -Wno-unused-value
  -Wno-missing-field-initializers
  -Wno-narrowing
  -Wno-pointer-arith
  --no-gnu-unique
)

if(NOT NIRICAPTURE_NIRI_ONLY)
  add_executable(niricapture-shot src/shot/main.cpp)
  set_target_properties(niricapture-shot PROPERTIES AUTOMOC OFF)
  target_include_directories(niricapture-shot PRIVATE src)
  install(TARGETS niricapture-shot RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
endif()

include(cmake/Ocr.cmake)
# Native HDR presentation is independent of the SDR Qt raster backing store.
add_library(niricapture-hdr-backdrop STATIC src/ui/hdr_backdrop.cpp src/ui/hdr_gpu.cpp src/ui/hdr_shm.cpp
  src/ui/clipboard_utils.cpp src/shared/process_environment.cpp src/shared/trusted_path.cpp)
target_include_directories(niricapture-hdr-backdrop PUBLIC src)
find_package(Threads REQUIRED)
target_link_libraries(niricapture-hdr-backdrop PUBLIC Qt6::Gui Threads::Threads)
find_package(Qt6GuiPrivate QUIET)
pkg_check_modules(WAYLAND_CLIENT QUIET IMPORTED_TARGET wayland-client)
pkg_get_variable(WAYLAND_PROTOCOLS_DIR wayland-protocols pkgdatadir)
find_program(WAYLAND_SCANNER wayland-scanner)
if(WAYLAND_CLIENT_FOUND AND WAYLAND_SCANNER AND TARGET Qt6::GuiPrivate AND
   EXISTS "${WAYLAND_PROTOCOLS_DIR}/staging/color-management/color-management-v1.xml")
  foreach(protocol color-management viewporter linux-dmabuf presentation-time)
    if(protocol STREQUAL "color-management")
      set(protocol_xml "${WAYLAND_PROTOCOLS_DIR}/staging/color-management/color-management-v1.xml")
    elseif(protocol STREQUAL "linux-dmabuf")
      set(protocol_xml "${WAYLAND_PROTOCOLS_DIR}/stable/linux-dmabuf/linux-dmabuf-v1.xml")
    else()
      set(protocol_xml "${WAYLAND_PROTOCOLS_DIR}/stable/${protocol}/${protocol}.xml")
    endif()
    add_custom_command(OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-client.h" "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-protocol.c"
      COMMAND ${WAYLAND_SCANNER} client-header ${protocol_xml} "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-client.h"
      COMMAND ${WAYLAND_SCANNER} private-code ${protocol_xml} "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-protocol.c"
      DEPENDS ${protocol_xml} VERBATIM)
    target_sources(niricapture-hdr-backdrop PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-client.h" "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-protocol.c")
  endforeach()
  target_include_directories(niricapture-hdr-backdrop PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
  target_compile_definitions(niricapture-hdr-backdrop PRIVATE NIRICAPTURE_HDR_WAYLAND=1)
  target_link_libraries(niricapture-hdr-backdrop PRIVATE Qt6::GuiPrivate PkgConfig::WAYLAND_CLIENT)
  pkg_check_modules(HDR_GPU QUIET IMPORTED_TARGET gbm libdrm egl glesv2)
  if(HDR_GPU_FOUND)
    target_compile_definitions(niricapture-hdr-backdrop PRIVATE NIRICAPTURE_HDR_DMABUF=1)
    target_link_libraries(niricapture-hdr-backdrop PRIVATE PkgConfig::HDR_GPU)
  endif()
else()
  message(WARNING "Wayland HDR presentation unavailable; overlay uses an SDR fallback")
endif()

option(NIRICAPTURE_GAINMAP_HEIC "Build SDR-compatible HDR HEIC with ISO gain maps" ON)
add_library(niricapture-hdr STATIC src/ui/hdr_image.cpp)
target_include_directories(niricapture-hdr PUBLIC src)
target_link_libraries(niricapture-hdr PUBLIC Qt6::Gui)
if(NIRICAPTURE_GAINMAP_HEIC)
  include(cmake/UltraHDR.cmake)
  target_compile_definitions(niricapture-hdr PRIVATE NIRICAPTURE_HAVE_ULTRAHDR=1)
  target_link_libraries(niricapture-hdr PRIVATE ${NIRICAPTURE_ULTRAHDR_TARGET})
endif()
include_directories(${OpenCV_INCLUDE_DIRS})

set(HYPRLAND_SOURCE_DIR "" CACHE PATH "Optional Hyprland source checkout to use for plugin headers")
set(HYPRLAND_INCLUDE_DIRS ${HYPR_DEPS_INCLUDE_DIRS})

if(HYPRLAND_SOURCE_DIR)
  if(NOT EXISTS "${HYPRLAND_SOURCE_DIR}/src/plugins/PluginAPI.hpp")
    message(FATAL_ERROR "HYPRLAND_SOURCE_DIR must point at a Hyprland checkout")
  endif()

  set(HYPRLAND_LOCAL_HEADER_ROOT "${CMAKE_CURRENT_BINARY_DIR}/hyprland-local-headers")
  file(MAKE_DIRECTORY "${HYPRLAND_LOCAL_HEADER_ROOT}/hyprland")
  file(REMOVE "${HYPRLAND_LOCAL_HEADER_ROOT}/hyprland/src")
  file(REMOVE "${HYPRLAND_LOCAL_HEADER_ROOT}/hyprland/protocols")
  execute_process(COMMAND "${CMAKE_COMMAND}" -E create_symlink "${HYPRLAND_SOURCE_DIR}/src" "${HYPRLAND_LOCAL_HEADER_ROOT}/hyprland/src")
  execute_process(COMMAND "${CMAKE_COMMAND}" -E create_symlink "${HYPRLAND_SOURCE_DIR}/protocols" "${HYPRLAND_LOCAL_HEADER_ROOT}/hyprland/protocols")
  list(PREPEND HYPRLAND_INCLUDE_DIRS "${HYPRLAND_LOCAL_HEADER_ROOT}")
endif()

set(HYPRLAND_DERIVED_INCLUDE_DIRS)
foreach(HYPRLAND_INCLUDE_DIR IN LISTS HYPRLAND_INCLUDE_DIRS)
  list(APPEND HYPRLAND_DERIVED_INCLUDE_DIRS "${HYPRLAND_INCLUDE_DIR}")
  if(EXISTS "${HYPRLAND_INCLUDE_DIR}/hyprland")
    list(APPEND HYPRLAND_DERIVED_INCLUDE_DIRS "${HYPRLAND_INCLUDE_DIR}/hyprland")
  endif()
  if(EXISTS "${HYPRLAND_INCLUDE_DIR}/hyprland/src")
    list(APPEND HYPRLAND_DERIVED_INCLUDE_DIRS "${HYPRLAND_INCLUDE_DIR}/hyprland/src")
  endif()
  if(EXISTS "${HYPRLAND_INCLUDE_DIR}/hyprland/protocols")
    list(APPEND HYPRLAND_DERIVED_INCLUDE_DIRS "${HYPRLAND_INCLUDE_DIR}/hyprland/protocols")
  endif()
endforeach()
list(REMOVE_DUPLICATES HYPRLAND_DERIVED_INCLUDE_DIRS)

if(NOT NIRICAPTURE_NIRI_ONLY)
add_library(niricapture-plugin SHARED
  src/plugin/audio_session.cpp
  src/plugin/main.cpp
  src/plugin/session_lock.cpp
  src/plugin/notification.cpp
  src/plugin/artifact_capture.cpp
  src/plugin/window_stream.cpp
  src/plugin/window_stream_control.cpp
  src/plugin/window_stream_sender.cpp
  src/plugin/window_gpu_wire.cpp
  src/plugin/window_gpu_sender.cpp
  src/plugin/window_gpu_export.cpp
  src/plugin/recording.cpp
  src/plugin/timestamped_rgba.cpp
  src/plugin/recording_state.cpp
  src/plugin/session_launcher.cpp
  src/plugin/timing.cpp
  src/shared/config.cpp
  src/shared/process_environment.cpp
  src/shared/supervised_process.cpp
  src/shared/protocol.cpp
  src/shared/rgba_transform.cpp
  src/shared/trusted_path.cpp
)

target_include_directories(niricapture-plugin BEFORE PRIVATE src ${HYPRLAND_DERIVED_INCLUDE_DIRS} ${LUA_INCLUDE_DIRS})
target_link_directories(niricapture-plugin PRIVATE ${HYPR_DEPS_LIBRARY_DIRS} ${LUA_LIBRARY_DIRS})
target_link_libraries(niricapture-plugin PRIVATE ${HYPR_DEPS_LIBRARIES} ${LUA_LIBRARIES} nlohmann_json::nlohmann_json)
target_link_libraries(niricapture-plugin PRIVATE PkgConfig::FFMPEG_MUX)
target_link_options(niricapture-plugin PRIVATE -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack)
endif()

add_executable(niricapture-ui
  src/audio/helper.cpp
  src/audio/echo_source.cpp
  src/audio/aec_policy.cpp
  src/ui/main.cpp
  src/ui/session_lock_guard.cpp
  src/ui/clipboard_utils.cpp
  src/ui/capture_overlay.cpp
  src/ui/scroll_stitcher.cpp
  src/ui/annotation_editor.cpp
  src/ui/pinned_image.cpp
  src/ui/i18n.cpp
  src/ui/remembered_settings.cpp
  src/ui/overlay_paint.cpp
  src/ui/result_thumbnail.cpp
  src/ui/screenshot_notification.cpp
  src/ui/watermark.cpp
  src/shared/config.cpp
  src/shared/process_environment.cpp
  src/shared/protocol.cpp
  src/shared/trusted_path.cpp
)

target_include_directories(niricapture-ui PRIVATE src)
if(NIRICAPTURE_NIRI_ONLY)
  target_sources(niricapture-ui PRIVATE src/ui/scroll_capture.hpp src/ui/scroll_capture_niri.cpp)
else()
  target_sources(niricapture-ui PRIVATE src/ui/scroll_capture.cpp src/plugin/window_stream.cpp)
endif()
target_include_directories(niricapture-ui PRIVATE ${GIO_INCLUDE_DIRS})
target_link_directories(niricapture-ui PRIVATE ${GIO_LIBRARY_DIRS})
target_link_libraries(niricapture-ui PRIVATE ${OpenCV_LIBS} Qt6::Network Qt6::Core Qt6::Gui Qt6::Widgets Qt6::Svg Qt6::DBus LayerShellQt::Interface nlohmann_json::nlohmann_json)
target_link_libraries(niricapture-ui PRIVATE ${GIO_LIBRARIES} PkgConfig::PULSE PkgConfig::PIPEWIRE)
target_link_options(niricapture-ui PRIVATE -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack)
if(NIRICAPTURE_NIRI_ONLY)
  target_compile_definitions(niricapture-ui PRIVATE NIRICAPTURE_NIRI_ONLY=1)
endif()

# Optional inference stays outside the compositor and UI. No TensorFlow headers
# are needed here; the pinned CPU runtime is loaded through its stable C ABI.
add_library(niricapture-dtln STATIC src/audio/dtln.cpp src/audio/dtln_stream.cpp)
set_target_properties(niricapture-dtln PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(niricapture-dtln PUBLIC src)
target_link_libraries(niricapture-dtln PUBLIC PkgConfig::FFTW PkgConfig::SWRESAMPLE ${CMAKE_DL_LIBS})
add_library(spa-aec-dtln SHARED src/audio/dtln_spa.cpp)
target_link_libraries(spa-aec-dtln PRIVATE niricapture-dtln PkgConfig::PIPEWIRE)
add_executable(niricapture-aec src/audio/aec_worker.cpp src/audio/aec_policy.cpp)
pkg_get_variable(NIRICAPTURE_SPA_PLUGIN_DIR libspa-0.2 plugindir)
target_compile_definitions(niricapture-aec PRIVATE NIRICAPTURE_SPA_PLUGIN_DIR="${NIRICAPTURE_SPA_PLUGIN_DIR}")
target_link_libraries(niricapture-aec PRIVATE niricapture-dtln Qt6::Core Qt6::Network PkgConfig::PIPEWIRE)
qt_add_resources(niricapture-aec "aec-golden" PREFIX "/aec" BASE "resources/aec"
    FILES resources/aec/golden-256.qz resources/aec/golden-512.qz)
find_package(OpenVINO QUIET COMPONENTS Runtime)
if(OpenVINO_FOUND)
  add_library(niricapture-aec-openvino SHARED src/audio/dtln_openvino.cpp)
  target_include_directories(niricapture-aec-openvino PRIVATE src)
  target_link_libraries(niricapture-aec-openvino PRIVATE openvino::runtime)
  install(TARGETS niricapture-aec-openvino LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}/niricapture)
endif()
set(NIRICAPTURE_AEC_MODEL_DIR "" CACHE PATH "Immutable installed DTLN model directory (e.g. Nix store)")
set(NIRICAPTURE_TFLITE_LIBRARY "" CACHE FILEPATH "Installed TensorFlow Lite 2.14.0 C runtime")
foreach(aec_target niricapture-ui niricapture-aec)
  if(NIRICAPTURE_AEC_MODEL_DIR)
    target_compile_definitions(${aec_target} PRIVATE NIRICAPTURE_AEC_MODEL_DIR="${NIRICAPTURE_AEC_MODEL_DIR}")
  endif()
  if(NIRICAPTURE_TFLITE_LIBRARY)
    target_compile_definitions(${aec_target} PRIVATE NIRICAPTURE_TFLITE_LIBRARY="${NIRICAPTURE_TFLITE_LIBRARY}")
  endif()
endforeach()
install(TARGETS niricapture-aec RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(TARGETS spa-aec-dtln LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}/niricapture)
install(PROGRAMS scripts/build-aec-runtime.sh DESTINATION ${CMAKE_INSTALL_BINDIR} RENAME niricapture-build-aec-runtime)
install(FILES nix/aec-sources.json DESTINATION ${CMAKE_INSTALL_BINDIR} RENAME niricapture-aec-sources.json)
install(FILES scripts/prepare-aec-sources.cmake DESTINATION ${CMAKE_INSTALL_BINDIR} RENAME niricapture-prepare-aec-sources.cmake)
install(PROGRAMS scripts/install-aec.sh DESTINATION ${CMAKE_INSTALL_BINDIR} RENAME niricapture-install-aec)
install(FILES resources/aec/DTLN-LICENSE.txt DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/niricapture)

if(BUILD_TESTING)
  # Explicit opt-in nested fixture; the live harness never selects host IPC.
  add_executable(niricapture-fullscreen-window-fixture tests/fullscreen_window_fixture.cpp)
  target_link_libraries(niricapture-fullscreen-window-fixture PRIVATE Qt6::Widgets)
  add_executable(niricapture-real-background-status-test tests/real_background_status_test.cpp)
  target_include_directories(niricapture-real-background-status-test PRIVATE src)
  add_test(NAME real-background-status COMMAND niricapture-real-background-status-test)
  add_executable(niricapture-capture-render-test tests/capture_render_test.cpp)
  target_include_directories(niricapture-capture-render-test PRIVATE src)
  add_test(NAME capture-render COMMAND niricapture-capture-render-test)
  add_executable(niricapture-config-reload-test tests/config_reload_test.cpp)
  target_include_directories(niricapture-config-reload-test PRIVATE src)
  add_test(NAME config-reload COMMAND niricapture-config-reload-test)
  add_executable(niricapture-offscreen-render-scope-test tests/offscreen_render_scope_test.cpp)
  target_include_directories(niricapture-offscreen-render-scope-test PRIVATE src ${HYPR_DEPS_INCLUDE_DIRS})
  target_link_directories(niricapture-offscreen-render-scope-test PRIVATE ${HYPR_DEPS_LIBRARY_DIRS})
  target_link_libraries(niricapture-offscreen-render-scope-test PRIVATE hyprutils)
  add_test(NAME offscreen-render-scope COMMAND niricapture-offscreen-render-scope-test)
  add_executable(niricapture-session-lock-test tests/session_lock_test.cpp)
  target_include_directories(niricapture-session-lock-test PRIVATE src)
  add_test(NAME session-lock COMMAND niricapture-session-lock-test)
  add_library(niricapture-fake-tflite SHARED tests/aec_fake_tflite.cpp)
  add_executable(niricapture-aec-spa-test tests/aec_spa_test.cpp)
  target_link_libraries(niricapture-aec-spa-test PRIVATE PkgConfig::PIPEWIRE ${CMAKE_DL_LIBS})
  add_test(NAME aec-overload COMMAND niricapture-aec-spa-test $<TARGET_FILE:spa-aec-dtln> $<TARGET_FILE:niricapture-fake-tflite>)
  set_tests_properties(aec-overload PROPERTIES TIMEOUT 10)
  add_executable(niricapture-aec-delay-test tests/aec_delay_test.cpp)
  target_link_libraries(niricapture-aec-delay-test PRIVATE niricapture-dtln)
  add_test(NAME aec-delay COMMAND niricapture-aec-delay-test)
  add_executable(niricapture-aec-policy-test tests/aec_policy_test.cpp src/audio/aec_policy.cpp src/ui/remembered_settings.cpp src/shared/config.cpp)
  target_include_directories(niricapture-aec-policy-test PRIVATE src)
  target_link_libraries(niricapture-aec-policy-test PRIVATE Qt6::Core)
  add_test(NAME aec-policy COMMAND niricapture-aec-policy-test)
  find_package(Qt6 REQUIRED COMPONENTS Test)
  add_executable(niricapture-session-lock-guard-test tests/session_lock_guard_test.cpp src/ui/session_lock_guard.cpp)
  target_include_directories(niricapture-session-lock-guard-test PRIVATE src)
  target_link_libraries(niricapture-session-lock-guard-test PRIVATE Qt6::Widgets LayerShellQt::Interface)
  add_test(NAME session-lock-guard COMMAND niricapture-session-lock-guard-test)
  set_tests_properties(session-lock-guard PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QPA_PLATFORMTHEME=;QT_LINUX_ACCESSIBILITY_ALWAYS_ON=0;DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/niricapture-tests-no-bus" TIMEOUT 10)
  add_executable(niricapture-annotation-editor-test tests/annotation_editor_test.cpp src/ui/annotation_editor.cpp)
  target_include_directories(niricapture-annotation-editor-test PRIVATE src)
  target_link_libraries(niricapture-annotation-editor-test PRIVATE Qt6::Widgets Qt6::Test Qt6::Svg)
  add_test(NAME annotation-editor COMMAND niricapture-annotation-editor-test)
  set_tests_properties(annotation-editor PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 20)
  # Explicit offline benchmark, not a timing-sensitive CTest assertion.
  add_executable(niricapture-hdr-editor-benchmark tests/hdr_editor_benchmark.cpp src/ui/annotation_editor.cpp)
  target_include_directories(niricapture-hdr-editor-benchmark PRIVATE src)
  target_link_libraries(niricapture-hdr-editor-benchmark PRIVATE Qt6::Widgets Qt6::Test Qt6::Svg)
  add_executable(niricapture-hdr-export-fingerprint tests/hdr_export_fingerprint.cpp src/ui/annotation_editor.cpp)
  target_include_directories(niricapture-hdr-export-fingerprint PRIVATE src)
  target_link_libraries(niricapture-hdr-export-fingerprint PRIVATE Qt6::Widgets Qt6::Test Qt6::Svg)
  add_executable(niricapture-i18n-test tests/i18n_test.cpp src/ui/i18n.cpp)
  target_include_directories(niricapture-i18n-test PRIVATE src)
  target_link_libraries(niricapture-i18n-test PRIVATE Qt6::Core)
  add_test(NAME i18n COMMAND niricapture-i18n-test)
  add_executable(niricapture-pinned-image-test tests/pinned_image_test.cpp src/ui/pinned_image.cpp src/ui/clipboard_utils.cpp src/shared/process_environment.cpp src/shared/trusted_path.cpp)
  target_include_directories(niricapture-pinned-image-test PRIVATE src)
  target_link_libraries(niricapture-pinned-image-test PRIVATE Qt6::Widgets LayerShellQt::Interface)
  add_test(NAME pinned-image COMMAND niricapture-pinned-image-test)
  set_tests_properties(pinned-image PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 20)
  get_target_property(NIRICAPTURE_UI_TEST_SOURCES niricapture-ui SOURCES)
  list(REMOVE_ITEM NIRICAPTURE_UI_TEST_SOURCES src/ui/main.cpp)
  add_executable(niricapture-sound-ui-test tests/sound_ui_test.cpp ${NIRICAPTURE_UI_TEST_SOURCES})
  # Isolate UI tests from an installed AEC worker and network/model downloads.
  set_target_properties(niricapture-sound-ui-test PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/test-ui")
  target_include_directories(niricapture-sound-ui-test PRIVATE src ${GIO_INCLUDE_DIRS})
  target_link_libraries(niricapture-sound-ui-test PRIVATE ${OpenCV_LIBS} Qt6::Test Qt6::Widgets Qt6::Svg Qt6::DBus Qt6::Network LayerShellQt::Interface nlohmann_json::nlohmann_json ${GIO_LIBRARIES} PkgConfig::PULSE PkgConfig::PIPEWIRE)
  add_test(NAME niricapture-sound-ui-test COMMAND niricapture-sound-ui-test)
  set_tests_properties(niricapture-sound-ui-test PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 20)
  add_executable(niricapture-in-place-editor-test tests/in_place_editor_test.cpp ${NIRICAPTURE_UI_TEST_SOURCES})
  set_target_properties(niricapture-in-place-editor-test PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/test-ui")
  target_include_directories(niricapture-in-place-editor-test PRIVATE src ${GIO_INCLUDE_DIRS})
  target_link_libraries(niricapture-in-place-editor-test PRIVATE ${OpenCV_LIBS} Qt6::Test Qt6::Widgets Qt6::Svg Qt6::DBus Qt6::Network LayerShellQt::Interface nlohmann_json::nlohmann_json ${GIO_LIBRARIES} PkgConfig::PULSE PkgConfig::PIPEWIRE)
  add_test(NAME in-place-editor COMMAND niricapture-in-place-editor-test)
  set_tests_properties(in-place-editor PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 90)
  add_executable(niricapture-scroll-live-test tests/scroll_capture_live_test.cpp ${NIRICAPTURE_UI_TEST_SOURCES})
  set_target_properties(niricapture-scroll-live-test PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/test-ui")
  target_include_directories(niricapture-scroll-live-test PRIVATE src ${GIO_INCLUDE_DIRS})
  target_link_libraries(niricapture-scroll-live-test PRIVATE ${OpenCV_LIBS} Qt6::Test Qt6::Widgets Qt6::Svg Qt6::DBus Qt6::Network LayerShellQt::Interface nlohmann_json::nlohmann_json ${GIO_LIBRARIES} PkgConfig::PULSE PkgConfig::PIPEWIRE)
  # Run audio_echo_live_test.py, audio_application_live_test.py,
  # aec_pipewire_test.py and fullscreen_window_live_test.py manually in
  # a suitable Hyprland/PipeWire session. They act on the live desktop.
  add_test(NAME scroll-live COMMAND niricapture-scroll-live-test)
  set_tests_properties(scroll-live PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
  # Optional receiver for the isolated GTK touchpad regression; not a UI runtime dependency.
  pkg_check_modules(GTK3 QUIET IMPORTED_TARGET gtk+-3.0)
  if(GTK3_FOUND)
    add_executable(niricapture-scroll-gtk-fixture tests/scroll_gtk_fixture.cpp)
    target_link_libraries(niricapture-scroll-gtk-fixture PRIVATE PkgConfig::GTK3)
    set_target_properties(niricapture-scroll-gtk-fixture PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/test-ui")
  endif()

  add_executable(niricapture-audio-timeline-test tests/audio_timeline_test.cpp)
  target_include_directories(niricapture-audio-timeline-test PRIVATE src)
  target_compile_options(niricapture-audio-timeline-test PRIVATE -UNDEBUG)
  add_test(NAME niricapture-audio-timeline-test COMMAND niricapture-audio-timeline-test)
  # Ignore inherited PYTHONOPTIMIZE/PYTHONPATH: assertions are part of these tests.
  find_package(Python3 REQUIRED COMPONENTS Interpreter)
  if(Python3_Interpreter_FOUND)
    add_test(NAME build-dependencies COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/build_dependencies_test.py)
    set_tests_properties(build-dependencies PROPERTIES TIMEOUT 60)
    add_test(NAME capture-integration COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/capture_integration_test.py)
    add_test(NAME aec-source-pins COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/aec_sources_test.py)
    set_tests_properties(aec-source-pins PROPERTIES TIMEOUT 45)
    add_test(NAME recording-transcode COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/recording_transcode_test.py $<TARGET_FILE:niricapture-ui>)
    set_tests_properties(recording-transcode PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
    add_test(NAME recording-permissions COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/recording_permissions_test.py $<TARGET_FILE:niricapture-ui>)
    set_tests_properties(recording-permissions PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
    add_test(NAME omarchy-aec-setup COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/omarchy_aec_setup_test.py)
    set_tests_properties(omarchy-aec-setup PROPERTIES TIMEOUT 10)
    add_test(NAME shot-helper COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/shot_helper_test.py $<TARGET_FILE:niricapture-ui>)
    set_tests_properties(shot-helper PROPERTIES TIMEOUT 30)
    add_test(NAME shot-cli COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/shot_cli_test.py $<TARGET_FILE:niricapture-shot>)
    set_tests_properties(shot-cli PROPERTIES TIMEOUT 30)
    add_test(NAME session-startup-ui COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/session_startup_ui_test.py $<TARGET_FILE:niricapture-ui>)
    set_tests_properties(session-startup-ui PROPERTIES TIMEOUT 40)
    add_test(NAME pin-launch COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/pin_launch_test.py $<TARGET_FILE:niricapture-ui>)
    set_tests_properties(pin-launch PROPERTIES TIMEOUT 20)
    add_test(NAME aec-ui-feedback COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/aec_ui_feedback_test.py $<TARGET_FILE:niricapture-sound-ui-test>)
    set_tests_properties(aec-ui-feedback PROPERTIES TIMEOUT 25)
  endif()
  if(Python3_Interpreter_FOUND)
    add_test(NAME niricapture-audio-finalize-test COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/audio_finalize_test.py $<TARGET_FILE:niricapture-ui>)
    set_tests_properties(niricapture-audio-finalize-test PROPERTIES TIMEOUT 90 SKIP_RETURN_CODE 77)
  endif()
  add_executable(niricapture-scroll-capture-test tests/scroll_capture_test.cpp src/ui/annotation_editor.cpp src/plugin/window_stream.cpp src/shared/config.cpp src/shared/protocol.cpp src/ui/scroll_capture.cpp src/ui/scroll_stitcher.cpp src/ui/clipboard_utils.cpp src/ui/i18n.cpp src/shared/process_environment.cpp src/shared/trusted_path.cpp)
  target_include_directories(niricapture-scroll-capture-test PRIVATE src)
  target_link_libraries(niricapture-scroll-capture-test PRIVATE ${OpenCV_LIBS} Qt6::Network Qt6::Svg Qt6::Widgets Qt6::Test LayerShellQt::Interface nlohmann_json::nlohmann_json)
  add_test(NAME scroll-capture COMMAND niricapture-scroll-capture-test)
  set_tests_properties(scroll-capture PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 20)

  add_executable(niricapture-scroll-benchmark tests/scroll_stitcher_benchmark.cpp src/ui/scroll_stitcher.cpp)
  target_include_directories(niricapture-scroll-benchmark PRIVATE src)
  target_link_libraries(niricapture-scroll-benchmark PRIVATE ${OpenCV_LIBS} Qt6::Gui)
  add_executable(niricapture-scroll-stitcher-test tests/scroll_stitcher_test.cpp src/ui/scroll_stitcher.cpp)
  target_include_directories(niricapture-scroll-stitcher-test PRIVATE src)
  target_link_libraries(niricapture-scroll-stitcher-test PRIVATE ${OpenCV_LIBS} Qt6::Gui)
  add_test(NAME scroll-stitcher COMMAND niricapture-scroll-stitcher-test)
  set_tests_properties(scroll-stitcher PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 90)

  add_executable(niricapture-scroll-pacing-test tests/scroll_pacing_test.cpp)
  target_include_directories(niricapture-scroll-pacing-test PRIVATE src)
  add_test(NAME scroll-pacing COMMAND niricapture-scroll-pacing-test)

  add_executable(niricapture-scroll-input-queue-test tests/scroll_input_queue_test.cpp)
  target_include_directories(niricapture-scroll-input-queue-test PRIVATE src)
  add_test(NAME scroll-input-queue COMMAND niricapture-scroll-input-queue-test)

  add_executable(niricapture-scroll-motion-test tests/scroll_motion_test.cpp)
  target_include_directories(niricapture-scroll-motion-test PRIVATE src)
  add_test(NAME scroll-motion COMMAND niricapture-scroll-motion-test)

  add_executable(niricapture-scroll-text-test tests/scroll_text_test.cpp src/ui/scroll_stitcher.cpp)
  target_include_directories(niricapture-scroll-text-test PRIVATE src)
  target_link_libraries(niricapture-scroll-text-test PRIVATE ${OpenCV_LIBS} Qt6::Gui)
  add_test(NAME scroll-text COMMAND niricapture-scroll-text-test)
  set_tests_properties(scroll-text PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 60)

  add_executable(niricapture-scroll-tracking-test tests/scroll_tracking_test.cpp src/ui/scroll_stitcher.cpp)
  target_include_directories(niricapture-scroll-tracking-test PRIVATE src)
  target_link_libraries(niricapture-scroll-tracking-test PRIVATE ${OpenCV_LIBS} Qt6::Gui)
  add_test(NAME scroll-tracking COMMAND niricapture-scroll-tracking-test)
  set_tests_properties(scroll-tracking PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 60)

  add_executable(niricapture-scroll-sticky-test tests/scroll_sticky_test.cpp src/ui/scroll_stitcher.cpp)
  target_include_directories(niricapture-scroll-sticky-test PRIVATE src)
  target_link_libraries(niricapture-scroll-sticky-test PRIVATE ${OpenCV_LIBS} Qt6::Gui)
  add_test(NAME scroll-sticky COMMAND niricapture-scroll-sticky-test)
  set_tests_properties(scroll-sticky PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 30)
  foreach(fab_case fab fab-stall fab-sidebar fab-translucent)
    add_test(NAME scroll-${fab_case} COMMAND niricapture-scroll-sticky-test ${fab_case})
    set_tests_properties(scroll-${fab_case} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 60)
  endforeach()

  add_executable(niricapture-mapped-image-test tests/mapped_image_test.cpp)
  target_include_directories(niricapture-mapped-image-test PRIVATE src)
  target_link_libraries(niricapture-mapped-image-test PRIVATE Qt6::Gui)
  add_test(NAME mapped-image COMMAND niricapture-mapped-image-test)
  set_tests_properties(mapped-image PROPERTIES TIMEOUT 10)

  add_executable(niricapture-material-icon-test tests/material_icon_test.cpp)
  target_include_directories(niricapture-material-icon-test PRIVATE src)
  target_link_libraries(niricapture-material-icon-test PRIVATE Qt6::Gui Qt6::Svg)
  add_test(NAME material-icon COMMAND niricapture-material-icon-test)
  set_tests_properties(material-icon PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 10)

  add_executable(niricapture-screenshot-notification-test
    tests/screenshot_notification_test.cpp src/ui/screenshot_notification.cpp src/shared/config.cpp)
  target_include_directories(niricapture-screenshot-notification-test PRIVATE src)
  target_link_libraries(niricapture-screenshot-notification-test PRIVATE Qt6::Gui)
  target_compile_options(niricapture-screenshot-notification-test PRIVATE -UNDEBUG)
  add_test(NAME screenshot-notification COMMAND niricapture-screenshot-notification-test)
  set_tests_properties(screenshot-notification PROPERTIES TIMEOUT 10)

  add_executable(niricapture-shot-channel-test tests/shot_channel_test.cpp)
  set_target_properties(niricapture-shot-channel-test PROPERTIES AUTOMOC OFF)
  target_include_directories(niricapture-shot-channel-test PRIVATE src)
  add_test(NAME shot-channel COMMAND niricapture-shot-channel-test)
  add_executable(niricapture-session-startup-test tests/session_startup_test.cpp)
  target_include_directories(niricapture-session-startup-test PRIVATE src)
  add_test(NAME session-startup COMMAND niricapture-session-startup-test)
  set_tests_properties(session-startup PROPERTIES TIMEOUT 10)

  add_executable(niricapture-supervised-process-test
    tests/supervised_process_test.cpp
    src/shared/supervised_process.cpp
  )
  target_include_directories(niricapture-supervised-process-test PRIVATE src)
  add_test(NAME niricapture-supervised-process-test COMMAND niricapture-supervised-process-test)
  set_tests_properties(niricapture-supervised-process-test PROPERTIES TIMEOUT 10)

  add_executable(niricapture-capture-options-test tests/capture_options_test.cpp src/shared/config.cpp src/shared/protocol.cpp)
  target_include_directories(niricapture-capture-options-test PRIVATE src ${LUA_INCLUDE_DIRS})
  target_link_directories(niricapture-capture-options-test PRIVATE ${LUA_LIBRARY_DIRS})
  target_link_libraries(niricapture-capture-options-test PRIVATE ${LUA_LIBRARIES} nlohmann_json::nlohmann_json)
  target_compile_options(niricapture-capture-options-test PRIVATE -UNDEBUG)
  add_test(NAME capture-options COMMAND niricapture-capture-options-test)

  add_executable(niricapture-save-action-test tests/save_action_test.cpp src/ui/capture_output.cpp
    src/ui/result_thumbnail.cpp src/ui/screenshot_notification.cpp src/ui/i18n.cpp src/shared/config.cpp)
  target_include_directories(niricapture-save-action-test PRIVATE src ${GIO_INCLUDE_DIRS})
  target_link_libraries(niricapture-save-action-test PRIVATE niricapture-hdr niricapture-hdr-backdrop
    Qt6::Widgets Qt6::Svg Qt6::DBus LayerShellQt::Interface ${GIO_LIBRARIES})
  target_compile_options(niricapture-save-action-test PRIVATE -UNDEBUG)
  add_test(NAME save-action COMMAND niricapture-save-action-test)
  set_tests_properties(save-action PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 60)

  add_executable(niricapture-thumbnail-style-test tests/thumbnail_style_test.cpp)
  target_include_directories(niricapture-thumbnail-style-test PRIVATE src)
  target_link_libraries(niricapture-thumbnail-style-test PRIVATE Qt6::Widgets)
  add_test(NAME thumbnail-style COMMAND niricapture-thumbnail-style-test)
  set_tests_properties(thumbnail-style PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QPA_PLATFORMTHEME=;QT_LINUX_ACCESSIBILITY_ALWAYS_ON=0;DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/niricapture-tests-no-bus" TIMEOUT 20)

  add_executable(niricapture-config-test
    tests/config_test.cpp
    src/shared/config.cpp
    src/shared/protocol.cpp
  )
  target_include_directories(niricapture-config-test PRIVATE src)
  target_link_libraries(niricapture-config-test PRIVATE nlohmann_json::nlohmann_json)
  add_test(NAME niricapture-config-test COMMAND niricapture-config-test)

  add_executable(niricapture-watermark-test
    tests/watermark_test.cpp
    src/ui/watermark.cpp
    src/shared/config.cpp
  )
  target_include_directories(niricapture-watermark-test PRIVATE src)
  target_link_libraries(niricapture-watermark-test PRIVATE Qt6::Gui Qt6::Svg)
  add_test(NAME niricapture-watermark-test COMMAND niricapture-watermark-test)

  add_executable(niricapture-security-test
    tests/security_test.cpp
    src/ui/clipboard_utils.cpp
    src/shared/process_environment.cpp
    src/shared/trusted_path.cpp
  )
  target_include_directories(niricapture-security-test PRIVATE src)
  target_link_libraries(niricapture-security-test PRIVATE Qt6::Core Qt6::Gui)
  add_test(NAME niricapture-security-test COMMAND niricapture-security-test)

  add_executable(niricapture-process-environment-test
    tests/process_environment_test.cpp
    src/shared/process_environment.cpp
  )
  target_include_directories(niricapture-process-environment-test PRIVATE src)
  add_test(NAME niricapture-process-environment-test COMMAND niricapture-process-environment-test)

  add_executable(niricapture-overlay-paint-test
    tests/overlay_paint_test.cpp
    src/ui/overlay_paint.cpp
  )
  target_include_directories(niricapture-overlay-paint-test PRIVATE src)
  target_link_libraries(niricapture-overlay-paint-test PRIVATE Qt6::Gui)
  add_test(NAME niricapture-overlay-paint-test COMMAND niricapture-overlay-paint-test)

  add_executable(niricapture-recording-state-test
    tests/recording_state_test.cpp
    src/plugin/recording_state.cpp
  )
  target_include_directories(niricapture-recording-state-test PRIVATE src)
  target_link_libraries(niricapture-recording-state-test PRIVATE nlohmann_json::nlohmann_json)
  add_test(NAME niricapture-recording-state-test COMMAND niricapture-recording-state-test)

  add_executable(niricapture-timing-test tests/timing_test.cpp src/plugin/timing.cpp)
  target_include_directories(niricapture-timing-test PRIVATE src)
  target_link_libraries(niricapture-timing-test PRIVATE Threads::Threads)
  target_compile_options(niricapture-timing-test PRIVATE -UNDEBUG)
  add_test(NAME plugin-timing COMMAND niricapture-timing-test)
  set_tests_properties(plugin-timing PROPERTIES TIMEOUT 15)

  add_executable(niricapture-recording-codec-test tests/recording_codec_test.cpp)
  target_include_directories(niricapture-recording-codec-test PRIVATE src)
  target_compile_options(niricapture-recording-codec-test PRIVATE -UNDEBUG)
  add_test(NAME niricapture-recording-codec-test COMMAND niricapture-recording-codec-test)

  add_executable(niricapture-timestamped-rgba-fixture tests/timestamped_rgba_fixture.cpp src/plugin/timestamped_rgba.cpp)
  target_include_directories(niricapture-timestamped-rgba-fixture PRIVATE src)
  target_link_libraries(niricapture-timestamped-rgba-fixture PRIVATE PkgConfig::FFMPEG_MUX)
  if(Python3_Interpreter_FOUND)
    add_test(NAME niricapture-recording-timestamps-test COMMAND ${Python3_EXECUTABLE} -E
      ${CMAKE_CURRENT_SOURCE_DIR}/tests/recording_timestamps_test.py
      $<TARGET_FILE:niricapture-timestamped-rgba-fixture> $<TARGET_FILE:niricapture-ui>)
    set_tests_properties(niricapture-recording-timestamps-test PROPERTIES TIMEOUT 90 SKIP_RETURN_CODE 77)
  endif()

  add_executable(niricapture-rgba-transform-test
    tests/rgba_transform_test.cpp
    src/shared/rgba_transform.cpp
  )
  target_include_directories(niricapture-rgba-transform-test PRIVATE src)
  add_test(NAME niricapture-rgba-transform-test COMMAND niricapture-rgba-transform-test)

  add_executable(niricapture-trusted-path-test
    tests/trusted_path_test.cpp
    src/shared/trusted_path.cpp
  )
  target_include_directories(niricapture-trusted-path-test PRIVATE src)
  add_test(NAME niricapture-trusted-path-test COMMAND niricapture-trusted-path-test)
  if(Python3_Interpreter_FOUND)
    add_test(NAME niricapture-trusted-path-namespace-test COMMAND ${Python3_EXECUTABLE} -E
      ${CMAKE_CURRENT_SOURCE_DIR}/tests/trusted_path_namespace_test.py $<TARGET_FILE:niricapture-trusted-path-test>)
    set_tests_properties(niricapture-trusted-path-namespace-test PROPERTIES TIMEOUT 20 SKIP_RETURN_CODE 77)
  endif()

  add_executable(niricapture-window-stream-test
    tests/window_stream_test.cpp
    src/plugin/window_stream.cpp
  )
  target_include_directories(niricapture-window-stream-test PRIVATE src)
  target_compile_options(niricapture-window-stream-test PRIVATE -UNDEBUG)
  add_test(NAME niricapture-window-stream-test COMMAND niricapture-window-stream-test)

  add_executable(niricapture-window-stream-sender-test
    tests/window_stream_sender_test.cpp
    src/plugin/window_stream.cpp
    src/plugin/window_stream_sender.cpp
  )
  target_include_directories(niricapture-window-stream-sender-test PRIVATE src)
  target_compile_options(niricapture-window-stream-sender-test PRIVATE -UNDEBUG)
  add_test(NAME niricapture-window-stream-sender-test COMMAND niricapture-window-stream-sender-test)

  add_executable(niricapture-window-stream-sender-startup-test
    tests/window_stream_sender_startup_test.cpp
    src/plugin/window_stream.cpp
    src/plugin/window_stream_sender.cpp
  )
  target_include_directories(niricapture-window-stream-sender-startup-test PRIVATE src)
  target_compile_options(niricapture-window-stream-sender-startup-test PRIVATE -UNDEBUG)
  target_link_libraries(niricapture-window-stream-sender-startup-test PRIVATE Threads::Threads ${CMAKE_DL_LIBS})
  add_test(NAME window-stream-sender-startup COMMAND niricapture-window-stream-sender-startup-test)
  set_tests_properties(window-stream-sender-startup PROPERTIES TIMEOUT 5)

  add_executable(niricapture-window-gpu-wire-test
    tests/window_gpu_wire_test.cpp
    src/plugin/window_gpu_wire.cpp
  )
  target_include_directories(niricapture-window-gpu-wire-test PRIVATE src)
  target_compile_options(niricapture-window-gpu-wire-test PRIVATE -UNDEBUG)
  add_test(NAME niricapture-window-gpu-wire-test COMMAND niricapture-window-gpu-wire-test)

  add_executable(niricapture-window-gpu-sender-test
    tests/window_gpu_sender_test.cpp
    src/plugin/window_gpu_wire.cpp
    src/plugin/window_gpu_sender.cpp
  )
  target_include_directories(niricapture-window-gpu-sender-test PRIVATE src)
  target_compile_options(niricapture-window-gpu-sender-test PRIVATE -UNDEBUG)
  target_link_libraries(niricapture-window-gpu-sender-test PRIVATE Threads::Threads)
  add_test(NAME niricapture-window-gpu-sender-test COMMAND niricapture-window-gpu-sender-test)
  set_tests_properties(niricapture-window-gpu-sender-test PROPERTIES TIMEOUT 10)

  option(NIRICAPTURE_GPU_EXPORT_TEST "Build hardware-dependent EGL DMA-BUF export test" OFF)
  if(NIRICAPTURE_GPU_EXPORT_TEST)
    pkg_check_modules(GPU_EXPORT_EGL REQUIRED IMPORTED_TARGET egl glesv2)
    add_executable(niricapture-window-gpu-export-test
      tests/window_gpu_export_test.cpp
      src/plugin/window_gpu_export.cpp
      src/plugin/window_gpu_wire.cpp
      src/plugin/window_gpu_sender.cpp
    )
    target_include_directories(niricapture-window-gpu-export-test PRIVATE src)
    target_compile_options(niricapture-window-gpu-export-test PRIVATE -UNDEBUG)
    target_link_libraries(niricapture-window-gpu-export-test PRIVATE PkgConfig::GPU_EXPORT_EGL Threads::Threads)
    add_test(NAME niricapture-window-gpu-export-test COMMAND niricapture-window-gpu-export-test)
    set_tests_properties(niricapture-window-gpu-export-test PROPERTIES TIMEOUT 15)
  endif()

  add_executable(niricapture-window-stream-control-test
    tests/window_stream_control_test.cpp
    src/plugin/window_stream_control.cpp
  )
  target_include_directories(niricapture-window-stream-control-test PRIVATE src)
  target_compile_options(niricapture-window-stream-control-test PRIVATE -UNDEBUG)
  target_link_libraries(niricapture-window-stream-control-test PRIVATE nlohmann_json::nlohmann_json)
  add_test(NAME niricapture-window-stream-control-test COMMAND niricapture-window-stream-control-test)

  add_executable(niricapture-window-stream-extent-test tests/window_stream_extent_test.cpp)
  target_include_directories(niricapture-window-stream-extent-test PRIVATE src)
  target_compile_options(niricapture-window-stream-extent-test PRIVATE -UNDEBUG)
  add_test(NAME niricapture-window-stream-extent-test COMMAND niricapture-window-stream-extent-test)

  add_executable(niricapture-recording-cursor-test tests/recording_cursor_test.cpp)
  target_include_directories(niricapture-recording-cursor-test PRIVATE src)
  target_compile_options(niricapture-recording-cursor-test PRIVATE -UNDEBUG)
  add_test(NAME recording-cursor COMMAND niricapture-recording-cursor-test)

  add_executable(niricapture-recording-cursor-composite-test tests/recording_cursor_composite_test.cpp)
  target_include_directories(niricapture-recording-cursor-composite-test PRIVATE src)
  target_compile_options(niricapture-recording-cursor-composite-test PRIVATE -UNDEBUG)
  add_test(NAME recording-cursor-composite COMMAND niricapture-recording-cursor-composite-test)

  add_executable(niricapture-window-stream-cadence-test tests/window_stream_cadence_test.cpp)
  target_include_directories(niricapture-window-stream-cadence-test PRIVATE src)
  target_compile_options(niricapture-window-stream-cadence-test PRIVATE -UNDEBUG)
  add_test(NAME niricapture-window-stream-cadence-test COMMAND niricapture-window-stream-cadence-test)

endif()

if(NOT NIRICAPTURE_NIRI_ONLY)
  install(TARGETS niricapture-plugin LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR})
endif()
install(TARGETS niricapture-ui RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

add_executable(niricapture src/niri/main.cpp)
target_include_directories(niricapture PRIVATE src)
target_link_libraries(niricapture PRIVATE nlohmann_json::nlohmann_json)
target_link_options(niricapture PRIVATE -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack)
install(TARGETS niricapture RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(DIRECTORY resources/licenses/ DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/niricapture)

get_property(hdr_targets DIRECTORY PROPERTY BUILDSYSTEM_TARGETS)
target_link_libraries(niricapture-hdr-backdrop PRIVATE niricapture-hdr)
if(BUILD_TESTING)
  get_target_property(hdr_test_sources niricapture-hdr-backdrop SOURCES)
  add_library(niricapture-hdr-backdrop-testing STATIC ${hdr_test_sources})
  foreach(property INCLUDE_DIRECTORIES COMPILE_DEFINITIONS)
    get_target_property(value niricapture-hdr-backdrop ${property})
    if(value)
      set_property(TARGET niricapture-hdr-backdrop-testing PROPERTY ${property} "${value}")
    endif()
  endforeach()
  get_target_property(hdr_test_libraries niricapture-hdr-backdrop LINK_LIBRARIES)
  target_link_libraries(niricapture-hdr-backdrop-testing PRIVATE ${hdr_test_libraries} PUBLIC Qt6::Gui Threads::Threads)
  target_include_directories(niricapture-hdr-backdrop-testing PUBLIC src)
  target_compile_definitions(niricapture-hdr-backdrop-testing PRIVATE NIRICAPTURE_HDR_TESTING=1)
  target_compile_definitions(niricapture-in-place-editor-test PRIVATE NIRICAPTURE_HDR_TESTING=1)
endif()
foreach(hdr_target IN LISTS hdr_targets)
  get_target_property(hdr_sources ${hdr_target} SOURCES)
  if("src/ui/capture_overlay.cpp" IN_LIST hdr_sources)
    target_sources(${hdr_target} PRIVATE src/ui/capture_output.cpp src/ui/shot_result.cpp)
  endif()
  if("src/ui/annotation_editor.cpp" IN_LIST hdr_sources)
    if(hdr_target STREQUAL "niricapture-in-place-editor-test")
      target_link_libraries(${hdr_target} PRIVATE niricapture-hdr niricapture-hdr-backdrop-testing)
    else()
      target_link_libraries(${hdr_target} PRIVATE niricapture-hdr niricapture-hdr-backdrop)
    endif()
  endif()
endforeach()
if(BUILD_TESTING)
  add_executable(niricapture-hdr-shm-test tests/hdr_shm_test.cpp)
  target_link_libraries(niricapture-hdr-shm-test PRIVATE niricapture-hdr-backdrop)
  target_compile_options(niricapture-hdr-shm-test PRIVATE -UNDEBUG)
  add_test(NAME hdr-shm COMMAND niricapture-hdr-shm-test)
  add_executable(niricapture-hdr-backdrop-test tests/hdr_backdrop_test.cpp)
  target_include_directories(niricapture-hdr-backdrop-test PRIVATE src)
  target_compile_definitions(niricapture-hdr-backdrop-test PRIVATE NIRICAPTURE_HDR_TESTING=1)
  target_link_libraries(niricapture-hdr-backdrop-test PRIVATE niricapture-hdr-backdrop-testing Qt6::Widgets LayerShellQt::Interface)
  target_compile_options(niricapture-hdr-backdrop-test PRIVATE -UNDEBUG)
  add_test(NAME hdr-backdrop COMMAND niricapture-hdr-backdrop-test)
  set_tests_properties(hdr-backdrop PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 20)
  add_executable(niricapture-hdr-test tests/hdr_test.cpp src/ui/annotation_editor.cpp src/shared/config.cpp src/shared/protocol.cpp)
  target_include_directories(niricapture-hdr-test PRIVATE src)
  target_link_libraries(niricapture-hdr-test PRIVATE niricapture-hdr niricapture-hdr-backdrop Qt6::Widgets Qt6::Svg nlohmann_json::nlohmann_json)
  if(NIRICAPTURE_GAINMAP_HEIC)
    target_compile_definitions(niricapture-hdr-test PRIVATE NIRICAPTURE_HAVE_ULTRAHDR=1)
    target_link_libraries(niricapture-hdr-test PRIVATE ${NIRICAPTURE_ULTRAHDR_TARGET})
  endif()
  target_compile_options(niricapture-hdr-test PRIVATE -UNDEBUG)
  add_test(NAME hdr-color-export COMMAND niricapture-hdr-test)
  set_tests_properties(hdr-color-export PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 60)
endif()
if(BUILD_TESTING)
  add_executable(niricapture-hdr-capability-test tests/hdr_capability_test.cpp src/ui/hdr_image.cpp)
  target_include_directories(niricapture-hdr-capability-test PRIVATE src)
  target_link_libraries(niricapture-hdr-capability-test PRIVATE Qt6::Gui)
  target_compile_options(niricapture-hdr-capability-test PRIVATE -UNDEBUG)
  add_test(NAME hdr-no-heic-capability COMMAND niricapture-hdr-capability-test)
endif()

if(BUILD_TESTING)
  pkg_check_modules(EGL_GLES QUIET IMPORTED_TARGET egl glesv2)
  if(EGL_GLES_FOUND)
    add_executable(niricapture-sdr-resolve-gpu-test tests/sdr_resolve_gpu_test.cpp)
    target_include_directories(niricapture-sdr-resolve-gpu-test PRIVATE src)
    target_compile_options(niricapture-sdr-resolve-gpu-test PRIVATE -UNDEBUG)
    target_link_libraries(niricapture-sdr-resolve-gpu-test PRIVATE PkgConfig::EGL_GLES)
    add_test(NAME sdr-resolve-gpu COMMAND niricapture-sdr-resolve-gpu-test)
    set_tests_properties(sdr-resolve-gpu PROPERTIES ENVIRONMENT "EGL_PLATFORM=surfaceless;LIBGL_ALWAYS_SOFTWARE=1" SKIP_RETURN_CODE 77 TIMEOUT 30)
  endif()
endif()

if(BUILD_TESTING AND HDR_GPU_FOUND)
  add_executable(niricapture-hdr-gpu-test tests/hdr_gpu_test.cpp)
  target_include_directories(niricapture-hdr-gpu-test PRIVATE src)
  target_compile_definitions(niricapture-hdr-gpu-test PRIVATE NIRICAPTURE_HDR_TESTING=1)
  target_link_libraries(niricapture-hdr-gpu-test PRIVATE niricapture-hdr-backdrop-testing PkgConfig::HDR_GPU)
  add_test(NAME hdr-gpu COMMAND niricapture-hdr-gpu-test)
  set_tests_properties(hdr-gpu PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" SKIP_RETURN_CODE 77 TIMEOUT 30)
endif()

# Every annotation editor surface shares the same OCR display/input layer.
add_library(niricapture-live-text STATIC src/ui/live_text_layer.cpp src/ui/live_text_layout.cpp
  src/ui/clipboard_utils.cpp src/ui/screenshot_notification.cpp src/ui/i18n.cpp)
target_include_directories(niricapture-live-text PUBLIC src)
target_link_libraries(niricapture-live-text PUBLIC niricapture-ocr niricapture-hdr Qt6::Widgets Qt6::Svg Threads::Threads)
if(BUILD_TESTING)
  add_executable(niricapture-live-text-layout-test tests/live_text_layout_test.cpp src/ui/live_text_layout.cpp)
  target_link_libraries(niricapture-live-text-layout-test PRIVATE niricapture-ocr Qt6::Widgets Qt6::Test)
  add_executable(niricapture-ocr-copy-test tests/ocr_copy_test.cpp src/ui/live_text_layout.cpp)
  target_link_libraries(niricapture-ocr-copy-test PRIVATE niricapture-ocr Qt6::Widgets Qt6::Test)
  add_test(NAME ocr-copy COMMAND niricapture-ocr-copy-test)
  set_tests_properties(ocr-copy PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen" TIMEOUT 120)
  add_test(NAME live-text-layout COMMAND niricapture-live-text-layout-test)
  set_tests_properties(live-text-layout PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
get_property(ocr_editor_targets DIRECTORY PROPERTY BUILDSYSTEM_TARGETS)
foreach(ocr_editor_target IN LISTS ocr_editor_targets)
  get_target_property(ocr_editor_sources ${ocr_editor_target} SOURCES)
  if("src/ui/annotation_editor.cpp" IN_LIST ocr_editor_sources)
    target_link_libraries(${ocr_editor_target} PRIVATE niricapture-live-text)
  endif()
endforeach()
if(BUILD_TESTING AND Python3_Interpreter_FOUND)
  add_test(NAME ocr-editor-wiring COMMAND ${Python3_EXECUTABLE} -E ${CMAKE_CURRENT_SOURCE_DIR}/tests/ocr_editor_wiring_test.py)
endif()
