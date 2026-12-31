#include "save_vault.hpp"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;
namespace fs = std::filesystem;

namespace switchkit {

namespace {

bool is_junk_name(const std::string& n) {
    return n == ".DS_Store" || (n.size() >= 2 && n[0] == '.' && n[1] == '_');
}

int run_spawn(const char* exe, const std::vector<std::string>& args) {
    std::vector<char*> argv;
    argv.reserve(args.size() + 2);
    argv.push_back(const_cast<char*>(exe));
    for (const auto& a : args) argv.push_back(const_cast<char*>(a.c_str()));
    argv.push_back(nullptr);

    pid_t pid = 0;
    if (posix_spawn(&pid, exe, nullptr, nullptr, argv.data(), environ) != 0) return -1;
    int st = 0;
    if (waitpid(pid, &st, 0) < 0) return -1;
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

uint64_t calc_entry_size(const fs::path& p) {
    std::error_code ec;
    if (fs::is_regular_file(p, ec)) {
        uint64_t s = fs::file_size(p, ec);
        return ec ? 0 : s;
    }
    uint64_t total = 0;
    for (fs::recursive_directory_iterator it(p, fs::directory_options::skip_permission_denied, ec);
         it != fs::recursive_directory_iterator();
         it.increment(ec)) {
        if (ec) continue;
        if (it->is_regular_file(ec) && !is_junk_name(it->path().filename().string())) {
            uint64_t s = it->file_size(ec);
            if (!ec) total += s;
        }
    }
    return total;
}

std::string format_mtime(const fs::path& p) {
    struct stat st {};
    if (::stat(p.c_str(), &st) != 0) return "";
    std::tm tm_val {};
    localtime_r(&st.st_mtime, &tm_val);
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d",
                  tm_val.tm_year + 1900, tm_val.tm_mon + 1, tm_val.tm_mday,
                  tm_val.tm_hour, tm_val.tm_min);
    return buf;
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

bool copy_entry_raw(const fs::path& src, const fs::path& dst, uint64_t& bytes_out, std::string& err_out) {
    std::error_code ec;
    if (fs::is_regular_file(src, ec)) {
        return copy_file_raw(src, dst, bytes_out, err_out);
    }
    if (!fs::is_directory(src, ec)) {
        err_out = "Источник недоступен: " + src.string();
        return false;
    }
    fs::create_directories(dst, ec);
    for (fs::recursive_directory_iterator it(src, fs::directory_options::skip_permission_denied, ec);
         it != fs::recursive_directory_iterator();
         it.increment(ec)) {
        if (ec) continue;
        std::string name = it->path().filename().string();
        if (is_junk_name(name)) continue;
        if (it->is_regular_file(ec)) {
            fs::path rel = fs::relative(it->path(), src, ec);
            if (ec) continue;
            if (!copy_file_raw(it->path(), dst / rel, bytes_out, err_out)) return false;
        }
    }
    return true;
}

std::vector<SaveEntry> scan_save_tree(const fs::path& base_dir, bool from_vault) {
    std::vector<SaveEntry> out;
    std::error_code ec;
    if (!fs::is_directory(base_dir, ec)) return out;

    for (const auto& game_ent : fs::directory_iterator(base_dir, ec)) {
        if (ec) continue;
        if (!game_ent.is_directory(ec)) continue;
        std::string game = game_ent.path().filename().string();
        if (is_junk_name(game) || game[0] == '.') continue;

        for (const auto& item : fs::directory_iterator(game_ent.path(), ec)) {
            if (ec) continue;
            std::string bname = item.path().filename().string();
            if (is_junk_name(bname) || bname[0] == '.') continue;
            bool is_dir = item.is_directory(ec);
            if (!is_dir) {
                std::string ext = item.path().extension().string();
                std::transform(ext.begin(), ext.end(), ext.begin(),
                               [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
                if (ext != ".zip") continue;
            }
            SaveEntry se;
            se.game_name = game;
            se.backup_name = bname;
            se.path = item.path().string();
            se.is_dir = is_dir;
            se.from_vault = from_vault;
            se.size_bytes = calc_entry_size(item.path());
            se.modified_str = format_mtime(item.path());
            out.push_back(std::move(se));
        }
    }

    std::sort(out.begin(), out.end(), [](const SaveEntry& a, const SaveEntry& b) {
        if (a.game_name != b.game_name) return a.game_name < b.game_name;
        return a.backup_name > b.backup_name;
    });
    return out;
}

} // namespace

std::string default_save_vault_root() {
    const char* home = std::getenv("HOME");
    std::string base = home ? std::string(home) : "/tmp";
    return base + "/Library/Application Support/SwitchKit/SaveVault";
}

std::vector<SaveEntry> scan_jksv_backups(const std::string& sd_root) {
    return scan_save_tree(fs::path(sd_root) / "JKSV", false);
}

std::vector<SaveEntry> scan_vault_snapshots(const std::string& vault_root) {
    return scan_save_tree(fs::path(vault_root), true);
}

VaultSyncReport backup_jksv_to_vault(const std::string& sd_root, const std::string& vault_root) {
    VaultSyncReport rep;
    auto entries = scan_jksv_backups(sd_root);
    std::error_code ec;
    fs::create_directories(vault_root, ec);

    for (const auto& e : entries) {
        fs::path dst = fs::path(vault_root) / e.game_name / e.backup_name;
        if (fs::exists(dst, ec)) {
            uint64_t existing_sz = calc_entry_size(dst);
            if (existing_sz == e.size_bytes) {
                ++rep.skipped;
                continue;
            }
        }
        if (!copy_entry_raw(e.path, dst, rep.bytes_copied, rep.error)) {
            return rep;
        }
        ++rep.copied;
    }
    return rep;
}

bool restore_snapshot_to_sd(const std::string& snapshot_path,
                            const std::string& sd_root,
                            const std::string& game_name,
                            std::string& out_path,
                            std::string& err_out) {
    err_out.clear();
    out_path.clear();
    std::error_code ec;
    fs::path src(snapshot_path);
    if (!fs::exists(src, ec)) {
        err_out = "Снимок не найден: " + snapshot_path;
        return false;
    }

    std::time_t now = std::time(nullptr);
    std::tm tm_val {};
    localtime_r(&now, &tm_val);
    char ts[32];
    std::snprintf(ts, sizeof(ts), "%04d%02d%02d_%02d%02d%02d",
                  tm_val.tm_year + 1900, tm_val.tm_mon + 1, tm_val.tm_mday,
                  tm_val.tm_hour, tm_val.tm_min, tm_val.tm_sec);

    fs::path dst = fs::path(sd_root) / "JKSV" / game_name /
                   ("RESTORE_" + std::string(ts) + "_" + src.filename().string());
    uint64_t bytes = 0;
    if (!copy_entry_raw(src, dst, bytes, err_out)) {
        return false;
    }
    out_path = dst.string();
    return true;
}

bool convert_stardew_pc_to_jksv(const std::string& pc_save_dir,
                                const std::string& sd_root,
                                std::string& out_zip_path,
                                std::string& err_out) {
    err_out.clear();
    out_zip_path.clear();
    std::error_code ec;

    fs::path src_dir(pc_save_dir);
    if (!fs::is_directory(src_dir, ec)) {
        err_out = "Указанный путь не является папкой: " + pc_save_dir;
        return false;
    }

    if (!fs::exists(src_dir / "SaveGameInfo", ec)) {
        bool found = false;
        for (const auto& sub : fs::directory_iterator(src_dir, ec)) {
            if (sub.is_directory(ec) && fs::exists(sub.path() / "SaveGameInfo", ec)) {
                src_dir = sub.path();
                found = true;
                break;
            }
        }
        if (!found) {
            err_out = "В папке не найден файл SaveGameInfo (Stardew Valley)";
            return false;
        }
    }

    std::string farm_name = src_dir.filename().string();
    fs::path tmp_root = fs::temp_directory_path() / ("switchkit_sdv_" + std::to_string(getpid()));
    fs::remove_all(tmp_root, ec);
    fs::path stage = tmp_root / "stage";
    fs::create_directories(stage, ec);

    uint64_t dummy_bytes = 0;
    if (!copy_entry_raw(src_dir, stage / farm_name, dummy_bytes, err_out)) {
        fs::remove_all(tmp_root, ec);
        return false;
    }

    // Extract .nx_save_meta.bin from an existing JKSV Stardew Valley zip if present
    fs::path jksv_sdv = fs::path(sd_root) / "JKSV" / "Stardew Valley";
    if (fs::is_directory(jksv_sdv, ec)) {
        for (const auto& ent : fs::directory_iterator(jksv_sdv, ec)) {
            if (ec) continue;
            if (ent.is_regular_file(ec) && ent.path().extension() == ".zip" &&
                !is_junk_name(ent.path().filename().string())) {
                fs::path meta_stage = tmp_root / "meta_extract";
                fs::create_directories(meta_stage, ec);
                int uz = run_spawn("/usr/bin/unzip",
                                   {"-j", "-o", "-q", ent.path().string(), ".nx_save_meta.bin", "-d", meta_stage.string()});
                if (uz == 0 && fs::exists(meta_stage / ".nx_save_meta.bin", ec)) {
                    copy_file_raw(meta_stage / ".nx_save_meta.bin", stage / ".nx_save_meta.bin", dummy_bytes, err_out);
                    break;
                }
            }
        }
    }

    fs::path tmp_zip = tmp_root / "converted.zip";
    int rc = run_spawn("/usr/bin/ditto", {"-c", "-k", "--norsrc", stage.string(), tmp_zip.string()});
    if (rc != 0 || !fs::exists(tmp_zip, ec)) {
        fs::remove_all(tmp_root, ec);
        err_out = "Не удалось упаковать zip через ditto";
        return false;
    }

    fs::path dst_zip = jksv_sdv / ("converted_" + farm_name + ".zip");
    if (!copy_file_raw(tmp_zip, dst_zip, dummy_bytes, err_out)) {
        fs::remove_all(tmp_root, ec);
        return false;
    }

    fs::remove_all(tmp_root, ec);
    out_zip_path = dst_zip.string();
    return true;
}

} // namespace switchkit
