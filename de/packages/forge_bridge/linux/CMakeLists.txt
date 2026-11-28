cmake_minimum_required(VERSION 3.10)
cmake_policy(SET CMP0079 NEW)
set(PROJECT_NAME "forge_bridge")
project(${PROJECT_NAME} LANGUAGES CXX)

# Builds de/crates/forge-bridge with cargo (cargokit) as part of the app.
include("../cargokit/cmake/cargokit.cmake")
# Flutter reaches this file through a symlink; find the crate from the real path.
get_filename_component(FORGE_BRIDGE_REAL "${CMAKE_CURRENT_SOURCE_DIR}" REALPATH)
get_filename_component(FORGE_BRIDGE_CRATE "${FORGE_BRIDGE_REAL}/../../../crates/forge-bridge" ABSOLUTE)
apply_cargokit(${PROJECT_NAME} ${FORGE_BRIDGE_CRATE} forge_bridge "")

set(forge_bridge_bundled_libraries
  "${${PROJECT_NAME}_cargokit_lib}"
  PARENT_SCOPE
)
