# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(piliplus LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "piliplus")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

add_compile_options(/utf-8)

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

# Use the locked media_kit_video sources with a Windows texture-release
# acknowledgement. Only the build copy is patched.
find_package(Git REQUIRED)
get_target_property(MEDIA_KIT_VIDEO_SOURCE media_kit_video_plugin SOURCE_DIR)
get_target_property(MEDIA_KIT_VIDEO_FILES media_kit_video_plugin SOURCES)
set(MEDIA_KIT_VIDEO_PATCH "${CMAKE_CURRENT_SOURCE_DIR}/media_kit_video_dispose.patch")
set(MEDIA_KIT_VIDEO_RESIZE_PATCH
  "${CMAKE_CURRENT_SOURCE_DIR}/media_kit_video_resize.patch")
set(MEDIA_KIT_VIDEO_COPY "${CMAKE_CURRENT_BINARY_DIR}/media_kit_video_80b")
file(GLOB MEDIA_KIT_VIDEO_INPUTS
  "${MEDIA_KIT_VIDEO_SOURCE}/*.cc" "${MEDIA_KIT_VIDEO_SOURCE}/*.h")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${MEDIA_KIT_VIDEO_PATCH}" "${MEDIA_KIT_VIDEO_RESIZE_PATCH}"
  "${CMAKE_CURRENT_SOURCE_DIR}/media_kit_video_frame_state.h"
  ${MEDIA_KIT_VIDEO_INPUTS})
file(COPY ${MEDIA_KIT_VIDEO_INPUTS} DESTINATION "${MEDIA_KIT_VIDEO_COPY}")
configure_file(
  "${CMAKE_CURRENT_SOURCE_DIR}/media_kit_video_frame_state.h"
  "${MEDIA_KIT_VIDEO_COPY}/media_kit_video_frame_state.h" COPYONLY)
execute_process(
  COMMAND "${CMAKE_COMMAND}" -E env "GIT_CEILING_DIRECTORIES=${CMAKE_CURRENT_BINARY_DIR}"
    "${GIT_EXECUTABLE}" apply --no-index "${MEDIA_KIT_VIDEO_PATCH}"
  WORKING_DIRECTORY "${MEDIA_KIT_VIDEO_COPY}"
  RESULT_VARIABLE MEDIA_KIT_VIDEO_PATCH_RESULT)
if(NOT MEDIA_KIT_VIDEO_PATCH_RESULT EQUAL 0)
  message(FATAL_ERROR "Could not apply the media_kit_video texture-release patch")
endif()
execute_process(
  COMMAND "${CMAKE_COMMAND}" -E env
    "GIT_CEILING_DIRECTORIES=${CMAKE_CURRENT_BINARY_DIR}"
    "${GIT_EXECUTABLE}" apply --no-index "${MEDIA_KIT_VIDEO_RESIZE_PATCH}"
  WORKING_DIRECTORY "${MEDIA_KIT_VIDEO_COPY}"
  RESULT_VARIABLE MEDIA_KIT_VIDEO_RESIZE_PATCH_RESULT)
if(NOT MEDIA_KIT_VIDEO_RESIZE_PATCH_RESULT EQUAL 0)
  message(FATAL_ERROR "Could not apply the media_kit_video stable-texture patch")
endif()
set(MEDIA_KIT_VIDEO_PATCHED_FILES)
foreach(SOURCE IN LISTS MEDIA_KIT_VIDEO_FILES)
  get_filename_component(NAME "${SOURCE}" NAME)
  list(APPEND MEDIA_KIT_VIDEO_PATCHED_FILES "${MEDIA_KIT_VIDEO_COPY}/${NAME}")
endforeach()
set_property(TARGET media_kit_video_plugin PROPERTY SOURCES "${MEDIA_KIT_VIDEO_PATCHED_FILES}")
target_include_directories(media_kit_video_plugin PRIVATE "${MEDIA_KIT_VIDEO_SOURCE}")
target_include_directories(media_kit_video_plugin PRIVATE "${MEDIA_KIT_VIDEO_COPY}")

# Replace only the runtime libmpv DLL. The media_kit plugin remains compiled
# against its existing headers/import library so the other platform assets and
# the 80B texture-release patch stay unchanged.
set(PILIPLUS_LIBMPV_ARCHIVE
  "${CMAKE_BINARY_DIR}/libmpv-v0.42.0-x86_64-w64-mingw32-lgpl.zip")
set(PILIPLUS_LIBMPV_URL
  "https://github.com/mpv-player/mpv/releases/download/v0.42.0/libmpv-v0.42.0-x86_64-w64-mingw32-lgpl.zip")
set(PILIPLUS_LIBMPV_DOWNLOAD
  "${PILIPLUS_LIBMPV_ARCHIVE}.partial")
set(PILIPLUS_LIBMPV_SHA256
  "8e5f77430efc53ef175804ba6618527e3af0448a0dcabf04d3cc72659d1a6fce")
set(PILIPLUS_LIBMPV_DLL_SHA256
  "94fb87247732c59915cd59808bc582e843a71c22214b7b6c1e5563aa8149cef4")
if(NOT EXISTS "${PILIPLUS_LIBMPV_ARCHIVE}")
  find_program(PILIPLUS_CURL_EXECUTABLE curl.exe)
  if(NOT PILIPLUS_CURL_EXECUTABLE)
    message(FATAL_ERROR "curl.exe is required to download libmpv 0.42.0")
  endif()
  file(REMOVE "${PILIPLUS_LIBMPV_DOWNLOAD}")
  execute_process(
    COMMAND "${PILIPLUS_CURL_EXECUTABLE}" --fail --location --silent
      --show-error --connect-timeout 15 --max-time 180
      --output "${PILIPLUS_LIBMPV_DOWNLOAD}" "${PILIPLUS_LIBMPV_URL}"
    RESULT_VARIABLE PILIPLUS_LIBMPV_DOWNLOAD_RESULT)
  if(NOT PILIPLUS_LIBMPV_DOWNLOAD_RESULT EQUAL 0)
    file(REMOVE "${PILIPLUS_LIBMPV_DOWNLOAD}")
    message(FATAL_ERROR "Could not download the libmpv 0.42.0 archive")
  endif()
  file(SHA256 "${PILIPLUS_LIBMPV_DOWNLOAD}" PILIPLUS_LIBMPV_DOWNLOAD_SHA256)
  if(NOT PILIPLUS_LIBMPV_DOWNLOAD_SHA256 STREQUAL PILIPLUS_LIBMPV_SHA256)
    file(REMOVE "${PILIPLUS_LIBMPV_DOWNLOAD}")
    message(FATAL_ERROR "The downloaded libmpv 0.42.0 archive failed SHA-256 verification")
  endif()
  file(RENAME "${PILIPLUS_LIBMPV_DOWNLOAD}" "${PILIPLUS_LIBMPV_ARCHIVE}")
endif()
file(SHA256 "${PILIPLUS_LIBMPV_ARCHIVE}" PILIPLUS_LIBMPV_ARCHIVE_SHA256)
if(NOT PILIPLUS_LIBMPV_ARCHIVE_SHA256 STREQUAL PILIPLUS_LIBMPV_SHA256)
  message(FATAL_ERROR "The downloaded libmpv 0.42.0 archive failed SHA-256 verification")
endif()

set(PILIPLUS_LIBMPV_STAGING "${CMAKE_BINARY_DIR}/libmpv-0.42.0")
set(PILIPLUS_LIBMPV_DLL "${PILIPLUS_LIBMPV_STAGING}/libmpv-2.dll")
set(PILIPLUS_LIBMPV_LICENSE "${PILIPLUS_LIBMPV_STAGING}/LICENSE.LGPL")
if(NOT EXISTS "${PILIPLUS_LIBMPV_DLL}")
  file(MAKE_DIRECTORY "${PILIPLUS_LIBMPV_STAGING}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E tar xf "${PILIPLUS_LIBMPV_ARCHIVE}"
    WORKING_DIRECTORY "${PILIPLUS_LIBMPV_STAGING}"
    RESULT_VARIABLE PILIPLUS_LIBMPV_EXTRACT_RESULT)
  if(NOT PILIPLUS_LIBMPV_EXTRACT_RESULT EQUAL 0)
    message(FATAL_ERROR "Could not extract the libmpv 0.42.0 archive")
  endif()
endif()
if(NOT EXISTS "${PILIPLUS_LIBMPV_DLL}")
  message(FATAL_ERROR "The libmpv 0.42.0 archive does not contain libmpv-2.dll")
endif()
if(NOT EXISTS "${PILIPLUS_LIBMPV_LICENSE}")
  message(FATAL_ERROR "The libmpv 0.42.0 archive does not contain LICENSE.LGPL")
endif()
file(SHA256 "${PILIPLUS_LIBMPV_DLL}" PILIPLUS_LIBMPV_EXTRACTED_DLL_SHA256)
if(NOT PILIPLUS_LIBMPV_EXTRACTED_DLL_SHA256 STREQUAL PILIPLUS_LIBMPV_DLL_SHA256)
  message(FATAL_ERROR "The extracted libmpv 0.42.0 DLL failed SHA-256 verification")
endif()


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
install(FILES "${PILIPLUS_LIBMPV_DLL}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "libmpv-2.dll"
  COMPONENT Runtime)
install(FILES "${PILIPLUS_LIBMPV_LICENSE}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "libmpv-LICENSE.LGPL"
  COMPONENT Runtime)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
