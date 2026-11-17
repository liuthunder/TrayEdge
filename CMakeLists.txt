cmake_minimum_required(VERSION 3.20)

project(TrayEdge VERSION 0.1.0 LANGUAGES CXX)

add_executable(TrayEdge WIN32
    src/main.cpp
)

target_compile_features(TrayEdge PRIVATE cxx_std_20)

target_compile_definitions(TrayEdge PRIVATE
    UNICODE
    _UNICODE
    WIN32_LEAN_AND_MEAN
    NOMINMAX
)

if(MSVC)
    # 源码统一使用 UTF-8 编码（含中文注释），避免按系统代码页解析导致乱码。
    target_compile_options(TrayEdge PRIVATE /utf-8)
endif()

target_link_libraries(TrayEdge PRIVATE
    user32
    gdi32
    shell32
    ole32
    uuid
    advapi32
    gdiplus
)

add_custom_command(TARGET TrayEdge POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_SOURCE_DIR}/dist"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        "$<TARGET_FILE:TrayEdge>"
        "${CMAKE_SOURCE_DIR}/dist/TrayEdge.exe"
)
