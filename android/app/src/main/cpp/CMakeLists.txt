cmake_minimum_required(VERSION 3.22.1)
project(latch_pbkdf2 LANGUAGES C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

set(PBKDF2_SOURCES
    pbkdf2_jni.c
    pbkdf2_sha256.c
)

if(ANDROID_ABI STREQUAL "arm64-v8a")
    list(APPEND PBKDF2_SOURCES pbkdf2_armv8.c)
    set_source_files_properties(pbkdf2_armv8.c PROPERTIES
        COMPILE_OPTIONS "-march=armv8-a+crypto")
endif()

add_library(latch_pbkdf2 SHARED ${PBKDF2_SOURCES})
target_compile_options(latch_pbkdf2 PRIVATE -O3 -Wall -Wextra -Werror)
