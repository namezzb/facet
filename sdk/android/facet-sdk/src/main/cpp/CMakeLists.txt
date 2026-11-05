cmake_minimum_required(VERSION 3.22.1)
project(facet_paint_inspector LANGUAGES CXX)

# Use the standard JDK JVMTI declarations with the Android NDK's JNI ABI.
# Stage only jvmti.h: adding the host JDK include directory would pick host jni.h.
if(NOT EXISTS "${FACET_JVMTI_HEADER}")
  message(FATAL_ERROR "The build JDK must include jvmti.h")
endif()
configure_file("${FACET_JVMTI_HEADER}" "${CMAKE_CURRENT_BINARY_DIR}/include/jvmti.h" COPYONLY)
add_library(facet_paint_inspector SHARED paint_inspector.cpp)
target_include_directories(facet_paint_inspector PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/include")
target_compile_features(facet_paint_inspector PRIVATE cxx_std_17)
target_compile_options(facet_paint_inspector PRIVATE -Wall -Wextra -Werror)
