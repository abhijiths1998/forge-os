# Forge's title bars for KWin (a KDecoration3 plugin).
#   cmake -S . -B build -G Ninja && cmake --build build
# Against an unpacked KWin: add -DCMAKE_PREFIX_PATH=$KWIN_ROOT/usr
cmake_minimum_required(VERSION 3.21)
project(forge-decoration CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

find_package(Qt6 REQUIRED COMPONENTS Core Gui)
find_package(KF6CoreAddons REQUIRED)
find_package(KDecoration3 REQUIRED)

add_library(org.forgeos.decoration MODULE forgedecoration.cpp)
set_target_properties(org.forgeos.decoration PROPERTIES
  PREFIX ""
  LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/plugins/org.kde.kdecoration3")
target_link_libraries(org.forgeos.decoration PRIVATE Qt6::Core Qt6::Gui KF6::CoreAddons KDecoration3::KDecoration)

include(GNUInstallDirs)
set(FORGE_QT_PLUGIN_INSTALL_DIR "${CMAKE_INSTALL_LIBDIR}/qt6/plugins" CACHE PATH "Qt's plugin folder")
install(TARGETS org.forgeos.decoration DESTINATION "${FORGE_QT_PLUGIN_INSTALL_DIR}/org.kde.kdecoration3")
