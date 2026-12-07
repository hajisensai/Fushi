cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "clipboard_image_channel.cc"
  "external_open_handoff.cc"
  "floating_ball_channel.cc"
  "floating_ball_window.cc"
  "floating_lyric_channel.cc"
  "floating_lyric_window.cc"
  "screen_capture.cc"
  "screen_ocr_overlay.cc"
  "deck_buttons.cc"
  "global_lookup_channel.cc"
  "hang_watchdog.cc"
  "subtitle_font_fallback.cc"
  "subtitle_font_fallback_channel.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})
# Fushi's own runner code is C++20 (std::jthread, std::format). Plugins keep
# the standard settings' C++14.
target_compile_features(${BINARY_NAME} PRIVATE cxx_std_20)
target_compile_options(${BINARY_NAME} PRIVATE -Werror)

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# BUG-5634: libgcc_s must come before libflutter_linux_gtk.so in the
# executable's DT_NEEDED list. The engine library exports part of LLVM
# libunwind (_Unwind_RaiseException, _Unwind_Resume, _Unwind_GetGR, ... but not
# _Unwind_GetIPInfo), and the dynamic linker resolves each symbol from the
# first object in load order that defines it. With libflutter first, a C++
# exception thrown by g++-built code (plugins, this runner) starts in LLVM's
# unwinder while libstdc++'s personality routine queries libgcc's with LLVM's
# context: no handler is ever found and every throw ends in std::terminate,
# even inside a matching try/catch (gamepads_linux aborted the app at startup
# when /dev/input is missing). Linking libgcc_s first (kept even under
# --as-needed) makes the whole _Unwind_* ABI resolve to libgcc for everyone.
# tool/linux/build_bundle.sh checks the resulting order.
target_link_options(${BINARY_NAME} BEFORE PRIVATE
  "LINKER:--push-state,--no-as-needed" "-lgcc_s" "LINKER:--pop-state")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
# Floating lyrics (floating_lyric_window.cc): font files from the font library
# are registered with fontconfig (always there under GTK / Pango); dlopen loads
# libgtk-layer-shell on Wayland when present.
pkg_check_modules(FONTCONFIG REQUIRED IMPORTED_TARGET fontconfig)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::FONTCONFIG
  ${CMAKE_DL_LIBS})
# Hang watchdog (hang_watchdog.cc): its side thread.
find_package(Threads REQUIRED)
target_link_libraries(${BINARY_NAME} PRIVATE Threads::Threads)

# ASS missing-font fallback must replay libass's fontconfig get_fallback against
# the real system fonts: sorted sans-serif fallback list, append-only face list
# and libass weight matching inside the family (same gate as the Windows
# DirectWrite one in windows/runner/CMakeLists.txt).
add_executable(fushi_linux_subtitle_font_fallback_test
  "tests/subtitle_font_fallback_test.cc"
  "subtitle_font_fallback.cc"
)
apply_standard_settings(fushi_linux_subtitle_font_fallback_test)
target_compile_features(fushi_linux_subtitle_font_fallback_test PRIVATE
  cxx_std_20)
target_link_libraries(fushi_linux_subtitle_font_fallback_test PRIVATE
  PkgConfig::FONTCONFIG)
add_custom_target(fushi_linux_subtitle_font_fallback_gate
  COMMAND "$<TARGET_FILE:fushi_linux_subtitle_font_fallback_test>"
  DEPENDS fushi_linux_subtitle_font_fallback_test
  VERBATIM
)
add_dependencies(${BINARY_NAME} fushi_linux_subtitle_font_fallback_gate)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Screen capture in Steam Deck Game Mode (screen_capture.h): Gamescope's
# PipeWire stream through GStreamer. Optional: without it, Game Mode screen OCR
# fails with "capture_failed" (the X root there is Steam's display).
pkg_check_modules(GSTREAMER QUIET IMPORTED_TARGET
  gstreamer-1.0 gstreamer-app-1.0 gstreamer-video-1.0)
if(GSTREAMER_FOUND)
  target_compile_definitions(${BINARY_NAME} PRIVATE FUSHI_GAMESCOPE_CAPTURE)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GSTREAMER)
else()
  message(WARNING "Game Mode screen capture not built: needs gstreamer-1.0, "
    "gstreamer-app-1.0 and gstreamer-video-1.0")
endif()

# Primary selection from Wayland apps (wayland_selection.h): ext-data-control-v1
# client code generated from wayland-protocols. Optional: without it the
# selection lookup reads X11 PRIMARY only.
pkg_check_modules(WAYLAND_CLIENT QUIET IMPORTED_TARGET wayland-client)
pkg_check_modules(WAYLAND_PROTOCOLS QUIET wayland-protocols>=1.39)
find_program(WAYLAND_SCANNER wayland-scanner)
if(WAYLAND_CLIENT_FOUND AND WAYLAND_PROTOCOLS_FOUND AND WAYLAND_SCANNER)
  enable_language(C)
  pkg_get_variable(WAYLAND_PROTOCOLS_DIR wayland-protocols pkgdatadir)
  set(DATA_CONTROL_XML
    "${WAYLAND_PROTOCOLS_DIR}/staging/ext-data-control/ext-data-control-v1.xml")
  set(DATA_CONTROL_GEN "${CMAKE_CURRENT_BINARY_DIR}/wayland-gen")
  file(MAKE_DIRECTORY "${DATA_CONTROL_GEN}")
  add_custom_command(
    OUTPUT "${DATA_CONTROL_GEN}/ext-data-control-v1-client-protocol.h"
           "${DATA_CONTROL_GEN}/ext-data-control-v1-protocol.c"
    COMMAND "${WAYLAND_SCANNER}" client-header "${DATA_CONTROL_XML}"
            "${DATA_CONTROL_GEN}/ext-data-control-v1-client-protocol.h"
    COMMAND "${WAYLAND_SCANNER}" private-code "${DATA_CONTROL_XML}"
            "${DATA_CONTROL_GEN}/ext-data-control-v1-protocol.c"
    DEPENDS "${DATA_CONTROL_XML}")
  target_sources(${BINARY_NAME} PRIVATE
    "wayland_selection.cc"
    "${DATA_CONTROL_GEN}/ext-data-control-v1-client-protocol.h"
    "${DATA_CONTROL_GEN}/ext-data-control-v1-protocol.c")
  target_include_directories(${BINARY_NAME} PRIVATE "${DATA_CONTROL_GEN}")
  target_compile_definitions(${BINARY_NAME} PRIVATE FUSHI_WAYLAND_SELECTION)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::WAYLAND_CLIENT)
else()
  message(WARNING "Wayland selection reader not built: needs wayland-client, "
    "wayland-protocols >= 1.39 and wayland-scanner (X11 PRIMARY only)")
endif()
