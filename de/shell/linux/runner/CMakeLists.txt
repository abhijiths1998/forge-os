cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
# Blur behind the panel and cards: ext-background-effect-v1.
enable_language(C)
find_package(PkgConfig REQUIRED)
pkg_check_modules(WAYLAND REQUIRED IMPORTED_TARGET wayland-client)
pkg_get_variable(WAYLAND_PROTOCOLS_DIR wayland-protocols pkgdatadir)
pkg_get_variable(WAYLAND_SCANNER wayland-scanner wayland_scanner)
set(BLUR_XML "${WAYLAND_PROTOCOLS_DIR}/staging/ext-background-effect/ext-background-effect-v1.xml")
set(BLUR_HEADER "${CMAKE_CURRENT_BINARY_DIR}/ext-background-effect-v1-client-protocol.h")
set(BLUR_CODE "${CMAKE_CURRENT_BINARY_DIR}/ext-background-effect-v1-protocol.c")
add_custom_command(OUTPUT "${BLUR_HEADER}" "${BLUR_CODE}"
  COMMAND ${WAYLAND_SCANNER} client-header "${BLUR_XML}" "${BLUR_HEADER}"
  COMMAND ${WAYLAND_SCANNER} private-code "${BLUR_XML}" "${BLUR_CODE}"
  DEPENDS "${BLUR_XML}" VERBATIM)

add_executable(${BINARY_NAME}
  "blur.cc"
  "${BLUR_CODE}"
  "${BLUR_HEADER}"
  "main.cc"
  "my_application.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
find_package(PkgConfig REQUIRED)
pkg_check_modules(LAYER_SHELL REQUIRED IMPORTED_TARGET gtk-layer-shell-0)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::LAYER_SHELL)

target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::WAYLAND)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}" "${CMAKE_CURRENT_BINARY_DIR}")
