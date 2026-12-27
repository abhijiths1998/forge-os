cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES C CXX)

# zwp_virtual_keyboard_v1 is not in wayland-protocols: its XML is here.
find_program(WAYLAND_SCANNER wayland-scanner REQUIRED)
pkg_check_modules(WAYLAND REQUIRED IMPORTED_TARGET wayland-client)
set(VK_XML "${CMAKE_SOURCE_DIR}/protocol/virtual-keyboard-unstable-v1.xml")
set(VK_HEADER "${CMAKE_CURRENT_BINARY_DIR}/virtual-keyboard-client.h")
set(VK_CODE "${CMAKE_CURRENT_BINARY_DIR}/virtual-keyboard-protocol.c")
add_custom_command(OUTPUT "${VK_HEADER}" "${VK_CODE}"
  COMMAND ${WAYLAND_SCANNER} client-header "${VK_XML}" "${VK_HEADER}"
  COMMAND ${WAYLAND_SCANNER} private-code "${VK_XML}" "${VK_CODE}"
  DEPENDS "${VK_XML}" VERBATIM)

add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "typer.cc"
  "${VK_CODE}"
  "${VK_HEADER}"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

apply_standard_settings(${BINARY_NAME})
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK PkgConfig::GIO_UNIX PkgConfig::WAYLAND)
if(LAYER_SHELL_FOUND)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::LAYER_SHELL)
  target_compile_definitions(${BINARY_NAME} PRIVATE HAVE_LAYER_SHELL)
endif()

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}" "${CMAKE_CURRENT_BINARY_DIR}")
