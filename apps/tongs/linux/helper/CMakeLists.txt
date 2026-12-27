# tongs-paste: presses Ctrl+V through the virtual keyboard protocol. A
# program of its own, so that nothing it does can hang or crash the overlay.
pkg_check_modules(PASTE REQUIRED IMPORTED_TARGET wayland-client xkbcommon)
find_program(WAYLAND_SCANNER wayland-scanner REQUIRED)
enable_language(C)

set(XML "${CMAKE_CURRENT_SOURCE_DIR}/virtual-keyboard-unstable-v1.xml")
set(HEADER "${CMAKE_CURRENT_BINARY_DIR}/virtual-keyboard-unstable-v1-client-protocol.h")
set(CODE "${CMAKE_CURRENT_BINARY_DIR}/virtual-keyboard-unstable-v1-protocol.c")
add_custom_command(OUTPUT "${HEADER}" "${CODE}"
  COMMAND ${WAYLAND_SCANNER} client-header "${XML}" "${HEADER}"
  COMMAND ${WAYLAND_SCANNER} private-code "${XML}" "${CODE}"
  DEPENDS "${XML}" VERBATIM)

add_executable(tongs-paste paste.c "${CODE}" "${HEADER}")
target_include_directories(tongs-paste PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_compile_options(tongs-paste PRIVATE -Wall -Werror -O2)
target_compile_definitions(tongs-paste PRIVATE _GNU_SOURCE)
target_link_libraries(tongs-paste PRIVATE PkgConfig::PASTE)
