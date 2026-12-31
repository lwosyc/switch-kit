#include "album_core.hpp"

#include <cassert>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <unistd.h>

namespace fs = std::filesystem;

namespace {

void write_str(const fs::path& p, const std::string& s) {
    fs::create_directories(p.parent_path());
    std::ofstream out(p, std::ios::binary | std::ios::trunc);
    out << s;
}

} // namespace

int main() {
    fs::path tmp = fs::temp_directory_path() / ("switchkit_album_test_" + std::to_string(getpid()));
    fs::remove_all(tmp);
    fs::path sd = tmp / "sd";
    fs::path dest = tmp / "pictures";

    std::string h1 = "0123456789ABCDEF0123456789ABCDEF";
    write_str(sd / "emuMMC" / "RAW1" / "Nintendo" / "Album" / "2026" / "12" / "31" /
              ("2026123115300000-" + h1 + ".jpg"), "JPEGDATA");
    write_str(sd / "emuMMC" / "RAW1" / "Nintendo" / "Album" / "2026" / "12" / "31" /
              ("._2026123115300000-" + h1 + ".jpg"), "JUNK");
    write_str(sd / "Nintendo" / "Album" / "2026" / "11" / "01" /
              "2026110112000000-FEDCBA9876543210FEDCBA9876543210.mp4", "MP4DATA");

    // 1. Detect both emuMMC and sysMMC Album dirs
    auto dirs = switchkit::detect_album_dirs(sd.string());
    assert(dirs.size() == 2);

    // 2. Hash map load/save + scan_album_media
    fs::path map_file = tmp / "album_hashes.tsv";
    std::unordered_map<std::string, std::string> hmap{{h1, "Sonic Mania"}};
    assert(switchkit::save_album_hash_map(map_file.string(), hmap));
    auto loaded_map = switchkit::load_album_hash_map(map_file.string());
    assert(loaded_map[h1] == "Sonic Mania");

    auto items = switchkit::scan_album_media(sd.string(), loaded_map);
    assert(items.size() == 2);
    assert(items[0].game_label == "Sonic Mania");
    assert(items[0].ym_folder == "2026-12");
    assert(!items[0].is_video);
    assert(items[1].is_video);
    assert(items[1].game_label == "Game_FEDCBA98");

    // 3. Incremental sync_album_to_mac
    auto r1 = switchkit::sync_album_to_mac(items, dest.string());
    assert(r1.error.empty() && r1.copied == 2 && r1.skipped == 0);
    assert(fs::exists(dest / "Sonic Mania" / "2026-12" / ("2026123115300000-" + h1 + ".jpg")));

    auto r2 = switchkit::sync_album_to_mac(items, dest.string());
    assert(r2.error.empty() && r2.copied == 0 && r2.skipped == 2);

    fs::remove_all(tmp);
    std::cout << "ALL SWITCHKIT ALBUM TESTS PASSED\n";
    return 0;
}
