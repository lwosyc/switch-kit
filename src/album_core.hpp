#pragma once

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace switchkit {

struct AlbumItem {
    std::string path;
    std::string filename;
    std::string date_str;
    std::string ym_folder;
    std::string game_hash;
    std::string game_label;
    uint64_t size_bytes = 0;
    bool is_video = false;
};

struct AlbumSyncReport {
    size_t copied = 0;
    size_t skipped = 0;
    uint64_t bytes_copied = 0;
    std::string error;
};

std::string default_album_dest_root();
std::string default_album_map_path();

std::vector<std::string> detect_album_dirs(const std::string& sd_root);

std::unordered_map<std::string, std::string> load_album_hash_map(const std::string& tsv_path);
bool save_album_hash_map(const std::string& tsv_path, const std::unordered_map<std::string, std::string>& map);

std::vector<AlbumItem> scan_album_media(const std::string& sd_root,
                                        const std::unordered_map<std::string, std::string>& hash_map);

AlbumSyncReport sync_album_to_mac(const std::vector<AlbumItem>& items, const std::string& dest_root);

} // namespace switchkit
