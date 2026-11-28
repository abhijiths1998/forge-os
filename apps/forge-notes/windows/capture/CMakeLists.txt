# fn-capture.exe: speakers (+ microphone) to ffmpeg; see fn_capture.cpp.
add_executable(fn-capture fn_capture.cpp)
target_compile_features(fn-capture PRIVATE cxx_std_17)
target_compile_definitions(fn-capture PRIVATE UNICODE _UNICODE)
target_link_libraries(fn-capture PRIVATE ole32)
install(TARGETS fn-capture RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/tools" COMPONENT Runtime)
