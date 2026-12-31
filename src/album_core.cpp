#include "album_core.hpp"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <filesystem>
#include <fstream>

namespace fs = std::filesystem;

namespace switchkit {

namespace {

std::string lower_str(std::string s) {
    for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

std::string upper_str(std::string s) {
    for (char& c : s) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    return s;
}

bool is_junk_name(const std::string& n) {
    return n == ".DS_Store" || (n.size() >= 2 && n[0] == '.' && n[1] == '_');
}

bool is_hex_str(const std::string& s) {
    for (unsigned char c : s) {
        if (!std::isxdigit(c)) return false;
    }
    return !s.empty();
}

std::string sanitize_folder_name(std::string s) {
    for (char& c : s) {
        if (c == '/' || c == '\\' || c == ':' || c == '*' || c == '?' ||
            c == '"' || c == '<' || c == '>' || c == '|') {
            c = '_';
        }
    }
    size_t a = s.find_first_not_of(' ');
    if (a == std::string::npos) return "Switch";
    size_t b = s.find_last_not_of(' ');
    return s.substr(a, b - a + 1);
}

bool copy_file_raw(const fs::path& src, const fs::path& dst, uint64_t& bytes_out, std::string& err_out) {
    std::error_code ec;
    fs::create_directories(dst.parent_path(), ec);
    if (ec) {
        err_out = "Не удалось создать папку: " + ec.message();
        return false;
    }
    std::ifstream in(src, std::ios::binary);
    if (!in.is_open()) {
        err_out = "Не удалось открыть: " + src.string();
        return false;
    }
    std::ofstream out(dst, std::ios::binary | std::ios::trunc);
    if (!out.is_open()) {
        err_out = "Не удалось записать: " + dst.string();
        return false;
    }
    char buf[65536];
    while (in.good()) {
        in.read(buf, sizeof(buf));
        std::streamsize n = in.gcount();
        if (n > 0) {
            out.write(buf, n);
            if (!out.good()) {
                err_out = "Ошибка записи: " + dst.string();
                return false;
            }
            bytes_out += static_cast<uint64_t>(n);
        }
    }
    return true;
}

} // namespace

std::string default_album_dest_root() {
    const char* home = std::getenv("HOME");
    std::string base = home ? std::string(home) : "/tmp";
    return base + "/Pictures/Switch";
}

std::string default_album_map_path() {
    const char* home = std::getenv("HOME");
    std::string base = home ? std::string(home) : "/tmp";
    return base + "/Library/Application Support/SwitchKit/album_hashes.tsv";
}

std::vector<std::string> detect_album_dirs(const std::string& sd_root) {
    std::vector<std::string> dirs;
    std::error_code ec;
    fs::path root(sd_root);

    fs::path emu_root = root / "emuMMC";
    if (fs::is_directory(emu_root, ec)) {
        for (const auto& sub : fs::directory_iterator(emu_root, ec)) {
            if (ec) continue;
            if (!sub.is_directory(ec)) continue;
            fs::path alb = sub.path() / "Nintendo" / "Album";
            if (fs::is_directory(alb, ec)) {
                dirs.push_back(alb.string());
            }
        }
    }

    fs::path sys_alb = root / "Nintendo" / "Album";
    if (fs::is_directory(sys_alb, ec)) {
        dirs.push_back(sys_alb.string());
    }
    return dirs;
}

std::unordered_map<std::string, std::string> load_album_hash_map(const std::string& tsv_path) {
    std::unordered_map<std::string, std::string> map;
    std::ifstream in(tsv_path);
    if (!in.is_open()) return map;
    std::string line;
    while (std::getline(in, line)) {
        size_t tab = line.find('\t');
        if (tab == std::string::npos) continue;
        std::string h = upper_str(line.substr(0, tab));
        std::string name = line.substr(tab + 1);
        if (!name.empty() && name.back() == '\r') name.pop_back();
        if (!h.empty() && !name.empty()) map[h] = name;
    }
    return map;
}

bool save_album_hash_map(const std::string& tsv_path, const std::unordered_map<std::string, std::string>& map) {
    std::error_code ec;
    fs::create_directories(fs::path(tsv_path).parent_path(), ec);
    std::ofstream out(tsv_path, std::ios::trunc);
    if (!out.is_open()) return false;
    for (const auto& [h, name] : map) {
        out << h << '\t' << name << '\n';
    }
    return out.good();
}

std::vector<AlbumItem> scan_album_media(const std::string& sd_root,
                                        const std::unordered_map<std::string, std::string>& hash_map) {
    std::vector<AlbumItem> items;
    auto dirs = detect_album_dirs(sd_root);
    std::error_code ec;

    for (const auto& d : dirs) {
        for (fs::recursive_directory_iterator it(d, fs::directory_options::skip_permission_denied, ec);
             it != fs::recursive_directory_iterator();
             it.increment(ec)) {
            if (ec) continue;
            if (!it->is_regular_file(ec)) continue;
            std::string fname = it->path().filename().string();
            if (is_junk_name(fname) || fname[0] == '.') continue;

            std::string ext = lower_str(it->path().extension().string());
            bool is_jpg = (ext == ".jpg" || ext == ".jpeg");
            bool is_mp4 = (ext == ".mp4");
            if (!is_jpg && !is_mp4) continue;

            AlbumItem item;
            item.path = it->path().string();
            item.filename = fname;
            item.is_video = is_mp4;
            uint64_t fsz = it->file_size(ec);
            item.size_bytes = ec ? 0 : fsz;

            // Format: YYYYMMDDHHMMSS00-<32HEX>.ext
            std::string stem = it->path().stem().string();
            size_t dash = stem.find('-');
            if (dash >= 14 && stem.size() > dash + 1) {
                std::string dt = stem.substr(0, 14);
                std::string h = upper_str(stem.substr(dash + 1));
                if (dt.size() == 14 && std::all_of(dt.begin(), dt.end(), ::isdigit)) {
                    item.date_str = dt.substr(0, 4) + "-" + dt.substr(4, 2) + "-" + dt.substr(6, 2) + " " +
                                    dt.substr(8, 2) + ":" + dt.substr(10, 2) + ":" + dt.substr(12, 2);
                    item.ym_folder = dt.substr(0, 4) + "-" + dt.substr(4, 2);
                }
                if (is_hex_str(h)) {
                    item.game_hash = h;
                }
            }

            if (item.date_str.empty()) item.date_str = fname;
            if (item.ym_folder.empty()) item.ym_folder = "Unsorted";

            if (!item.game_hash.empty()) {
                auto found = hash_map.find(item.game_hash);
                if (found != hash_map.end()) {
                    item.game_label = found->second;
                } else {
                    item.game_label = "Game_" + item.game_hash.substr(0, std::min<size_t>(8, item.game_hash.size()));
                }
            } else {
                item.game_label = "Switch";
            }

            items.push_back(std::move(item));
        }
    }

    std::sort(items.begin(), items.end(), [](const AlbumItem& a, const AlbumItem& b) {
        return a.date_str > b.date_str;
    });
    return items;
}

AlbumSyncReport sync_album_to_mac(const std::vector<AlbumItem>& items, const std::string& dest_root) {
    AlbumSyncReport rep;
    std::error_code ec;
    fs::create_directories(dest_root, ec);

    for (const auto& item : items) {
        fs::path dst = fs::path(dest_root) / sanitize_folder_name(item.game_label) /
                       item.ym_folder / item.filename;
        if (fs::exists(dst, ec)) {
            uint64_t existing_sz = fs::file_size(dst, ec);
            if (!ec && existing_sz == item.size_bytes) {
                ++rep.skipped;
                continue;
            }
        }
        if (!copy_file_raw(item.path, dst, rep.bytes_copied, rep.error)) {
            return rep;
        }
        ++rep.copied;
    }
    return rep;
}

} // namespace switchkit
