cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The app with its window is a library, loaded only when a window is wanted:
# while Daymark waits, neither Flutter nor GTK is in its memory (main.cc).
# (Plugins, should it get any, must be linked to daymark_ui.)
add_library(daymark_ui SHARED
  "my_application.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)
apply_standard_settings(daymark_ui)
set_target_properties(daymark_ui PROPERTIES INSTALL_RPATH "$ORIGIN")

# To change the program's name, change BINARY_NAME in the top-level
# CMakeLists.txt.
add_executable(${BINARY_NAME}
  "main.cc"
  "waiting.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(daymark_ui PRIVATE flutter)
target_link_libraries(daymark_ui PRIVATE PkgConfig::GTK)
pkg_check_modules(GIO REQUIRED IMPORTED_TARGET gio-unix-2.0)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GIO ${CMAKE_DL_LIBS})
add_dependencies(${BINARY_NAME} daymark_ui)

target_include_directories(daymark_ui PRIVATE "${CMAKE_SOURCE_DIR}")
