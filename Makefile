CXX := clang++
CXXFLAGS := -O2 -std=c++20 -Wall -Wextra
OBJCXXFLAGS := $(CXXFLAGS) -fobjc-arc
FRAMEWORKS := -framework Cocoa -framework DiskArbitration -framework AudioToolbox -framework CoreAudio

APP_NAME := SwitchKit
APP_DIR := build/$(APP_NAME).app
BIN := $(APP_DIR)/Contents/MacOS/$(APP_NAME)
TEST_BIN := build/test_sd_core
TEST_OC_BIN := build/test_oc_core
TEST_SAVE_BIN := build/test_save_vault
TEST_ALBUM_BIN := build/test_album_core
TEST_AUDIO_BIN := build/test_audio_proto

.PHONY: all app test install clean

all: app

app:
	mkdir -p "$(APP_DIR)/Contents/MacOS" "$(APP_DIR)/Contents/Resources"
	$(CXX) $(CXXFLAGS) -c src/title_db.cpp -o build/title_db.o
	$(CXX) $(CXXFLAGS) -c src/sd_core.cpp -o build/sd_core.o
	$(CXX) $(CXXFLAGS) -c src/oc_core.cpp -o build/oc_core.o
	$(CXX) $(CXXFLAGS) -c src/save_vault.cpp -o build/save_vault.o
	$(CXX) $(CXXFLAGS) -c src/album_core.cpp -o build/album_core.o
	$(CXX) $(OBJCXXFLAGS) -c src/audio_bridge.mm -o build/audio_bridge.o
	$(CXX) $(OBJCXXFLAGS) -c src/main.mm -o build/main.o
	$(CXX) $(OBJCXXFLAGS) build/title_db.o build/sd_core.o build/oc_core.o build/save_vault.o build/album_core.o build/audio_bridge.o build/main.o $(FRAMEWORKS) -o "$(BIN)"
	cp Info.plist "$(APP_DIR)/Contents/Info.plist"
	codesign --force --deep --sign - "$(APP_DIR)"

test:
	mkdir -p build
	$(CXX) $(CXXFLAGS) -Isrc src/title_db.cpp src/sd_core.cpp tests/test_sd_core.cpp -o "$(TEST_BIN)"
	"./$(TEST_BIN)"
	$(CXX) $(CXXFLAGS) -Isrc src/title_db.cpp src/oc_core.cpp tests/test_oc_core.cpp -o "$(TEST_OC_BIN)"
	"./$(TEST_OC_BIN)"
	$(CXX) $(CXXFLAGS) -Isrc src/save_vault.cpp tests/test_save_vault.cpp -o "$(TEST_SAVE_BIN)"
	"./$(TEST_SAVE_BIN)"
	$(CXX) $(CXXFLAGS) -Isrc src/album_core.cpp tests/test_album_core.cpp -o "$(TEST_ALBUM_BIN)"
	"./$(TEST_ALBUM_BIN)"
	$(CXX) $(CXXFLAGS) -Isrc tests/test_audio_proto.cpp -o "$(TEST_AUDIO_BIN)"
	"./$(TEST_AUDIO_BIN)"

install: app
	rm -rf "/Applications/$(APP_NAME).app"
	cp -R "$(APP_DIR)" "/Applications/$(APP_NAME).app"

clean:
	rm -rf build
