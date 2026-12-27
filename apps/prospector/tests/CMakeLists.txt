# For the harness, which has to give offscreen windows the focus.
set(QT_NO_PRIVATE_MODULE_WARNING ON)
find_package(Qt6 REQUIRED COMPONENTS Test GuiPrivate DBus)

add_executable(sectest
  harness.cpp
  spy.h
  test_network.cpp
  test_page.cpp
  test_browser.cpp
  test_review.cpp
  test_cookies.cpp
  test_hardening.cpp
  ${CMAKE_SOURCE_DIR}/resources/resources.qrc
)
target_link_libraries(sectest PRIVATE prospector_core Qt6::Test Qt6::GuiPrivate Qt6::DBus)
target_compile_definitions(sectest PRIVATE
  BROWSER_BINARY="$<TARGET_FILE:prospector>")

# One process per test: a fresh profile and home each time.
set(tests
  # network
  httpsUpgrade httpsFailed certificateError hsts thirdPartyCookies trackingParams
  referrer globalPrivacyControl adBlocking maliciousSites listUpdates secureDns
  # page
  fingerprint permissions insecurePermission screenCapture lockedSettings
  popupsAndClipboard externalLinks adInterestApis forgeScheme themeChange clientIdentity
  # browser
  sandbox unsafeFlags addressBar downloads privateWindow clearOnExit clearOnExitBinary ipc
  tabsAndSession verticalTabs shields widevine
  # regressions from the security review
  addressBarSpoof addressBarPending privateGrants privateShields httpOnce httpsEveryPage
  launchFlags lookalikes externalPrompt downloadNames socketFolder
  forgeLinks farbleHooks farbleRealms farbleSites fullScreenNotice
  # the encrypted cookie vault
  cookieRestart cookiePrivate cookieClear cookieTampered cookieMigration
  cookieMigrationFails cookieLockedKeyring cookieLateKeyring cookieNoKeyring
  # the second review
  legacyLogoutNoKeyring twoLaunches lockHeldElsewhere legacyRemovalFails
  legacyInterrupted coreDumpsOff fullScreenTabGone idnLookalikes externalFlood
  unstorableCookies noticeAgain logoutBeforeLoaded windowDuringRestore riskyTypes
  titlesAreText privateNewTab manyCookies hugeList diskFull redirectUpgrade redirectSubresources
  # Forge Browser's profile
  oldProfile)
foreach(t ${tests})
  add_test(NAME ${t} COMMAND dbus-run-session -- $<TARGET_FILE:sectest> ${t})
  set_tests_properties(${t} PROPERTIES TIMEOUT 60)
endforeach()
