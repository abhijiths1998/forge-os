# fn-transcribe: mixed-language transcription on the whisper.cpp library.
# Not part of the app's own build: CI copies this folder into whisper.cpp's
# examples/ (as examples/fn-transcribe) and builds it with whisper-cli, so it
# links the same whisper.dll and ggml backends.
set(TARGET fn-transcribe)
add_executable(${TARGET} fn_transcribe.cpp)
include(DefaultTargetOptions)
target_compile_features(${TARGET} PRIVATE cxx_std_17)  # structured bindings
target_link_libraries(${TARGET} PRIVATE whisper ${CMAKE_THREAD_LIBS_INIT})
install(TARGETS ${TARGET} RUNTIME)
