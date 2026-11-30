# fn-captions.exe: Teams live captions (with speaker names) through UI
# Automation; see fn_captions.cpp.
add_executable(fn-captions fn_captions.cpp)
target_compile_features(fn-captions PRIVATE cxx_std_17)
target_compile_definitions(fn-captions PRIVATE UNICODE _UNICODE)
target_link_libraries(fn-captions PRIVATE ole32 oleaut32)
# Installed to tools/ by ../CMakeLists.txt (after Flutter sets the install prefix).
