cmake_minimum_required(VERSION 3.22.1)

project(nexuspad_usb_fastpath)

add_library(nexuspad_usb_fastpath SHARED
    nexuspad_usb_fastpath.cpp
)

target_link_libraries(nexuspad_usb_fastpath
    log
)
