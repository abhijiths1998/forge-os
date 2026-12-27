cmake_minimum_required(VERSION 3.21)
project(forge-browser VERSION 1.0.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
option(FORGE_BROWSER_TESTS "Build the security tests" OFF)

find_package(Qt6 6.10 REQUIRED COMPONENTS Widgets Network WebEngineWidgets)
find_package(PkgConfig REQUIRED)
pkg_check_modules(PSL REQUIRED IMPORTED_TARGET libpsl)
# The encrypted cookie vault: its key, its cipher, the old database.
pkg_check_modules(SECRET REQUIRED IMPORTED_TARGET libsecret-1)
pkg_check_modules(SODIUM REQUIRED IMPORTED_TARGET libsodium)
pkg_check_modules(SQLITE REQUIRED IMPORTED_TARGET sqlite3)
# Which international host names may be shown as written.
pkg_check_modules(ICU REQUIRED IMPORTED_TARGET icu-uc icu-i18n)

# Everything but main(), so the tests run the same code as the browser.
add_library(forgebrowser OBJECT
  src/adblock.cpp
  src/app.cpp
  src/bookmarks.cpp
  src/browserwindow.cpp
  src/cookievault.cpp
  src/downloads.cpp
  src/glass.cpp
  src/interstitial.cpp
  src/keyring.cpp
  src/launch.cpp
  src/listfetch.cpp
  src/newtab.cpp
  src/permissions.cpp
  src/policy.cpp
  src/privacypage.cpp
  src/profile.cpp
  src/prompts.cpp
  src/safety.cpp
  src/shield.cpp
  src/tabsidebar.cpp
  src/urls.cpp
  src/webpage.cpp
)
target_link_libraries(forgebrowser PUBLIC
  Qt6::Widgets Qt6::Network Qt6::WebEngineWidgets PkgConfig::PSL
  PkgConfig::SECRET PkgConfig::SODIUM PkgConfig::SQLITE PkgConfig::ICU)
target_include_directories(forgebrowser PUBLIC src)
target_compile_options(forgebrowser PUBLIC -Wall -Wextra)

add_executable(forge-browser src/main.cpp resources/resources.qrc)
target_link_libraries(forge-browser PRIVATE forgebrowser)

if(FORGE_BROWSER_TESTS)
  enable_testing()
  add_subdirectory(tests)
endif()

include(GNUInstallDirs)
install(TARGETS forge-browser RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES data/org.forgeos.browser.desktop
        DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(DIRECTORY data/icons/hicolor DESTINATION ${CMAKE_INSTALL_DATADIR}/icons)
