cmake_minimum_required(VERSION 3.20)
project({{ident}} CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

add_library(greet src/greet.cpp)
add_executable({{ident}} src/main.cpp)
target_link_libraries({{ident}} PRIVATE greet)

enable_testing()
add_executable(greet_test tests/greet_test.cpp)
target_include_directories(greet_test PRIVATE src)
target_link_libraries(greet_test PRIVATE greet)
add_test(NAME greet COMMAND greet_test)
