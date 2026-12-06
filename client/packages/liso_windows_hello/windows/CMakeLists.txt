cmake_minimum_required(VERSION 3.15)
set(PROJECT_NAME "liso_windows_hello")
project(${PROJECT_NAME} LANGUAGES CXX)

# Used by the generated plugin registrant; must not change.
set(PLUGIN_NAME "liso_windows_hello_plugin")

add_library(${PLUGIN_NAME} SHARED
  "liso_windows_hello_plugin.cpp"
)

apply_standard_settings(${PLUGIN_NAME})
# C++/WinRT reports failures as C++ exceptions; the app template turns STL exceptions off.
get_target_property(LWH_DEFS ${PLUGIN_NAME} COMPILE_DEFINITIONS)
list(REMOVE_ITEM LWH_DEFS "_HAS_EXCEPTIONS=0")
set_target_properties(${PLUGIN_NAME} PROPERTIES COMPILE_DEFINITIONS "${LWH_DEFS}")
target_compile_options(${PLUGIN_NAME} PRIVATE /bigobj /permissive-)
target_compile_definitions(${PLUGIN_NAME} PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)

set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  flutter_wrapper_plugin
  windowsapp
  ncrypt
)

set(liso_windows_hello_bundled_libraries
  ""
  PARENT_SCOPE
)
