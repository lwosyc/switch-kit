CXX := clang++
CXXFLAGS := -O2 -std=c++20 -Wall -Wextra
OBJCXXFLAGS := $(CXXFLAGS) -fobjc-arc
FRAMEWORKS := -framework Cocoa -framework DiskArbitration

APP_NAME := SwitchKit
APP_DIR := build/$(APP_NAME).app
BIN := $(APP_DIR)/Contents/MacOS/$(APP_NAME)
TEST_BIN := build/test_sd_core

CORE_SRCS := src/title_db.cpp src/sd_core.cpp

.PHONY: all app test install clean

all: app

app:
	mkdir -p "$(APP_DIR)/Contents/MacOS" "$(APP_DIR)/Contents/Resources"
	$(CXX) $(CXXFLAGS) -c src/title_db.cpp -o build/title_db.o
	$(CXX) $(CXXFLAGS) -c src/sd_core.cpp -o build/sd_core.o
	$(CXX) $(OBJCXXFLAGS) -c src/main.mm -o build/main.o
	$(CXX) $(OBJCXXFLAGS) build/title_db.o build/sd_core.o build/main.o $(FRAMEWORKS) -o "$(BIN)"
	cp Info.plist "$(APP_DIR)/Contents/Info.plist"
	codesign --force --deep --sign - "$(APP_DIR)"

test:
	mkdir -p build
	$(CXX) $(CXXFLAGS) -Isrc $(CORE_SRCS) tests/test_sd_core.cpp -o "$(TEST_BIN)"
	"./$(TEST_BIN)"

install: app
	rm -rf "/Applications/$(APP_NAME).app"
	cp -R "$(APP_DIR)" "/Applications/$(APP_NAME).app"

clean:
	rm -rf build
