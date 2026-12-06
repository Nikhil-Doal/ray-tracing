cmake_minimum_required(VERSION 3.18)
project(raytracer LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)  # for clangd / clang-tidy
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

option(RT_NATIVE   "Tune for THIS machine (-march=native). Never for binaries you ship." OFF)
option(RT_WERROR   "Treat warnings as errors (CI)" OFF)
option(RT_SANITIZE "AddressSanitizer + UBSan (Debug CI job, GCC/Clang)" OFF)

find_package(Threads REQUIRED)

# ---- settings every target of ours gets ------------------------------------------------
add_library(rt_options INTERFACE)
target_include_directories(rt_options INTERFACE ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_definitions(rt_options INTERFACE RT_ASSET_DIR="${CMAKE_CURRENT_SOURCE_DIR}/assets")
if(RT_NATIVE)
  target_compile_options(rt_options INTERFACE $<$<COMPILE_LANG_AND_ID:CXX,GNU,Clang>:-march=native>)
endif()
if(RT_SANITIZE)
  target_compile_options(rt_options INTERFACE -fsanitize=address,undefined -fno-omit-frame-pointer)
  target_link_options(rt_options INTERFACE -fsanitize=address,undefined)
endif()

# Warnings for OUR code only (not stb / tinyobjloader).
add_library(rt_warnings INTERFACE)
target_compile_options(rt_warnings INTERFACE
  $<$<COMPILE_LANG_AND_ID:CXX,GNU,Clang>:-Wall -Wextra -Wpedantic -Wshadow -Wnon-virtual-dtor -Woverloaded-virtual>
  $<$<COMPILE_LANG_AND_ID:CXX,MSVC>:/W4 /permissive->
  $<$<AND:$<BOOL:${RT_WERROR}>,$<COMPILE_LANG_AND_ID:CXX,GNU,Clang>>:-Werror>
  $<$<AND:$<BOOL:${RT_WERROR}>,$<COMPILE_LANG_AND_ID:CXX,MSVC>>:/WX>)

# ---- third party, compiled once ------------------------------------------------------------
add_library(rt_thirdparty STATIC external/stb_image_impl.cpp external/stb_image_write_impl.cpp)
target_link_libraries(rt_thirdparty PRIVATE rt_options)

# ---- core: compiled ONCE and linked by every executable (it used to be compiled 3 times) ----
add_library(rt_core STATIC
  core/camera.cpp core/ray.cpp
  objects/sphere.cpp objects/triangle.cpp objects/plane.cpp objects/bvh.cpp
  objects/hittable_list.cpp objects/obj_loader.cpp
  materials/lambertian.cpp materials/metal.cpp materials/dielectric.cpp materials/glossy.cpp
  textures/image_texture.cpp
  lights/point_light.cpp lights/directional_light.cpp lights/area_light.cpp
  scenes/scene_registry.cpp)
target_link_libraries(rt_core PUBLIC rt_options Threads::Threads rt_thirdparty PRIVATE rt_warnings)

# ---- scenes: an OBJECT library on purpose, not STATIC. Scenes register themselves from static
# initialisers; from a static library the linker would silently drop every scene object file
# that nothing references by name.
add_library(rt_scenes OBJECT
  scenes/scene_random_spheres.cpp scenes/scene_normal_map_test.cpp scenes/scene_sponza.cpp
  scenes/scene_san_miguel.cpp scenes/scene_test.cpp)
target_link_libraries(rt_scenes PRIVATE rt_core rt_warnings)

add_executable(render src/main.cpp)
target_link_libraries(render PRIVATE rt_core rt_scenes rt_warnings)

# ---- tests (ctest) -------------------------------------------------------------------------
enable_testing()
add_executable(rt_tests tests/regression_tests.cpp)
target_link_libraries(rt_tests PRIVATE rt_core rt_scenes rt_warnings)
add_test(NAME regression COMMAND rt_tests)
add_executable(rt_bvh_tests tests/bvh_tests.cpp)
target_link_libraries(rt_bvh_tests PRIVATE rt_core rt_warnings)
add_test(NAME bvh COMMAND rt_bvh_tests)

# ---- CUDA -----------------------------------------------------------------------------------
include(CheckLanguage)
check_language(CUDA)
if(CMAKE_CUDA_COMPILER)
  enable_language(CUDA)
  set(CMAKE_CUDA_STANDARD 17)
  set(CMAKE_CUDA_STANDARD_REQUIRED ON)
  if(NOT DEFINED CMAKE_CUDA_ARCHITECTURES)
    set(CMAKE_CUDA_ARCHITECTURES 86)  # your GPU; CI/release builds pass e.g. "75;86;89"
  endif()
  # All device code is in one .cu file, so separable compilation (-rdc) is not needed: it only
  # blocks cross-file device inlining and adds a device-link step.
  add_library(rt_cuda STATIC renderer/cuda/cuda_renderer.cu)
  target_link_libraries(rt_cuda PUBLIC rt_core curand)
  target_compile_options(rt_cuda PUBLIC
    "$<$<COMPILE_LANGUAGE:CUDA>:--use_fast_math;--expt-relaxed-constexpr;-lineinfo>")

  add_executable(render_cuda src/main_cuda.cu)
  target_link_libraries(render_cuda PRIVATE rt_cuda rt_scenes)
  add_executable(benchmark src/benchmark/test.cu)
  target_link_libraries(benchmark PRIVATE rt_cuda rt_scenes)
  message(STATUS "CUDA ${CMAKE_CUDA_COMPILER_VERSION}: render_cuda + benchmark enabled (${CMAKE_CUDA_ARCHITECTURES})")
else()
  message(STATUS "CUDA not found: CPU targets only")
endif()