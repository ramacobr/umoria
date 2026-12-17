# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds the Umoria engine as a Godot 4 GDExtension (libumoria).
#
#   cd godot/extension
#   git clone --depth 1 -b 4.5 https://github.com/godotengine/godot-cpp.git   # once
#   cmake -B build -DCMAKE_BUILD_TYPE=Release
#   cmake --build build -j8
#
# The library and Umoria's data files are written into ../project.

cmake_minimum_required(VERSION 3.17)
project(umoria_godot LANGUAGES CXX)

set(UMORIA_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../..")
set(PROJECT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../project")

add_subdirectory(godot-cpp)

# All game sources except the terminal entry point and the SDL front end
file(GLOB UMORIA_SOURCES "${UMORIA_ROOT}/src/*.cpp")
list(REMOVE_ITEM UMORIA_SOURCES
    "${UMORIA_ROOT}/src/main.cpp"
    "${UMORIA_ROOT}/src/sdl_curses.cpp"
)

add_library(umoria SHARED
    ${UMORIA_SOURCES}
    src/godot_curses.cpp
    src/umoria_game.cpp
    src/register_types.cpp
)

target_include_directories(umoria PRIVATE "${UMORIA_ROOT}/src" src)
target_compile_definitions(umoria PRIVATE UMORIA_GODOT)
target_link_libraries(umoria PRIVATE godot-cpp)

get_target_property(GODOTCPP_SUFFIX godot-cpp GODOTCPP_SUFFIX)

set_target_properties(umoria PROPERTIES
    CXX_STANDARD 17
    CXX_EXTENSIONS OFF
    POSITION_INDEPENDENT_CODE ON
    PREFIX "lib"
    OUTPUT_NAME "umoria${GODOTCPP_SUFFIX}"
    LIBRARY_OUTPUT_DIRECTORY "$<1:${PROJECT_DIR}/bin>"
    RUNTIME_OUTPUT_DIRECTORY "$<1:${PROJECT_DIR}/bin>"
)

# Umoria data files (opened with relative paths from this directory)
set(DATA_OUT "${PROJECT_DIR}/umoria_data")
file(GLOB DATA_TXT "${UMORIA_ROOT}/data/*.txt")
file(COPY ${DATA_TXT} DESTINATION "${DATA_OUT}/data")
file(COPY "${UMORIA_ROOT}/data/scores.dat" "${UMORIA_ROOT}/LICENSE" DESTINATION "${DATA_OUT}")

file(STRINGS "${UMORIA_ROOT}/src/version.h" VERSION_HEADER)
string(REGEX MATCH "CURRENT_VERSION_MAJOR = ([0-9]+)" _ "${VERSION_HEADER}")
set(umoria_version_major ${CMAKE_MATCH_1})
string(REGEX MATCH "CURRENT_VERSION_MINOR = ([0-9]+)" _ "${VERSION_HEADER}")
set(umoria_version_minor ${CMAKE_MATCH_1})
string(REGEX MATCH "CURRENT_VERSION_PATCH = ([0-9]+)" _ "${VERSION_HEADER}")
set(umoria_version_patch ${CMAKE_MATCH_1})
set(umoria_version "${umoria_version_major}.${umoria_version_minor}.${umoria_version_patch}")
string(TIMESTAMP current_date "%Y-%m-%d" UTC)
configure_file("${UMORIA_ROOT}/data/splash.txt.in" "${DATA_OUT}/data/splash.txt")
configure_file("${UMORIA_ROOT}/data/versions.txt.in" "${DATA_OUT}/data/versions.txt")
