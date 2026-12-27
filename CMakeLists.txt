# 给 CLion / 其他 CMake 环境用的构建脚本
# 主程序是 Objective-C++（.mm），需要启用 OBJCXX 语言并链接 Cocoa / ImageIO
# （macOS 默认按 C++98 编译会报错，这里强制指定 C++11）
cmake_minimum_required(VERSION 3.16)
project(renminfei LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 11)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_OBJCXX_STANDARD 11)
set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)

if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release)
endif()

# 窗口版（主程序）
add_executable(renminfei renminfei.mm)
target_link_libraries(renminfei "-framework Cocoa" "-framework ImageIO")

# 早期终端版（可选）
add_executable(renminfei-terminal renminfei.cpp)