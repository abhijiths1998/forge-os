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
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# my_application.cc (desync_subsurface) reads private structs of Flutter's GTK
# embedder. They were checked against one engine; on any other, stop here.
# engine_stamp.json's content_hash changes exactly when the engine's sources do
# (this one is Flutter 3.50.1).
# 3.50.3 and 3.50.4 were tried on 29 Dec 2026: they desynchronize by themselves
# and never froze, but every panel of the shell stayed empty (no frame of the
# right size ever arrives), with desync_subsurface left out. So the image is
# built with 3.50.1 (build/Containerfile) until that is understood.
set(CHECKED_ENGINE "51379e6df48ea8ee7205623b90fe66491cad8df3")
include("${FLUTTER_MANAGED_DIR}/ephemeral/generated_config.cmake")
set(ENGINE_STAMP "${FLUTTER_ROOT}/bin/cache/engine_stamp.json")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${ENGINE_STAMP}")
set(ENGINE "unknown")
if(EXISTS "${ENGINE_STAMP}")
  file(READ "${ENGINE_STAMP}" ENGINE_STAMP_TEXT)
  if(ENGINE_STAMP_TEXT MATCHES "\"content_hash\" *: *\"([0-9a-f]+)\"")
    set(ENGINE "${CMAKE_MATCH_1}")
  endif()
endif()
if(NOT ENGINE STREQUAL CHECKED_ENGINE)
  message(FATAL_ERROR
    "Flutter's engine changed (${ENGINE}, checked with ${CHECKED_ENGINE}).\n"
    "hearth-shell reads two private structs of it to keep from freezing. Recheck, in\n"
    "${FLUTTER_ROOT}/engine/src/flutter/shell/platform/linux:\n"
    "  1. fl_view_renderer_subsurface.cc, struct _FlViewRendererSubsurface: ten\n"
    "     pointer-sized fields, subsurface third;\n"
    "  2. fl_subsurface.cc, struct _FlSubsurface: wl_surface, then wl_subsurface,\n"
    "     which is still set_sync (if not, desync_subsurface may go).\n"
    "Fix desync_subsurface in shell/linux/runner/my_application.cc, put the new hash\n"
    "in shell/linux/runner/CMakeLists.txt, build, then run: tools/churn.sh")
endif()

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
find_package(PkgConfig REQUIRED)
pkg_check_modules(LAYER_SHELL REQUIRED IMPORTED_TARGET gtk-layer-shell-0)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::LAYER_SHELL)
pkg_check_modules(EPOXY REQUIRED IMPORTED_TARGET epoxy)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::EPOXY)
pkg_check_modules(WAYLAND REQUIRED IMPORTED_TARGET wayland-client)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::WAYLAND)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
