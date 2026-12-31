#include "sd_core.hpp"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;

namespace fs = std::filesystem;

namespace switchkit {

namespace {

std::string lower_str(std::string s) {
    for (char& c : s) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return s;
}

bool starts_with(const std::string& s, const std::string& prefix) {
    return s.size() >= prefix.size() && s.compare(0, prefix.size(), prefix) == 0;
}

bool ends_with(const std::string& s, const std::string& suffix) {
    return s.size() >= suffix.size() && s.compare(s.size() - suffix.size(), suffix.size(), suffix) == 0;
}

bool is_junk_file_name(const std::string& name) {
    return starts_with(name, "._") || name == ".DS_Store";
}

bool is_junk_dir_name(const std::string& name) {
    return name == ".Spotlight-V100" || name == ".fseventsd" ||
           name == ".Trashes" || name == ".TemporaryItems";
}

int run_spawn_wait(const char* exe, const std::vector<std::string>& args) {
    std::vector<char*> argv;
    argv.reserve(args.size() + 2);
    argv.push_back(const_cast<char*>(exe));
    for (const auto& a : args) {
        argv.push_back(const_cast<char*>(a.c_str()));
    }
    argv.push_back(nullptr);

    pid_t pid = 0;
    if (posix_spawn(&pid, exe, nullptr, nullptr, argv.data(), environ) != 0) {
        return -1;
    }
    int status = 0;
    if (waitpid(pid, &status, 0) < 0) return -1;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return -1;
}

uint64_t compute_dir_size(const fs::path& dir) {
    std::error_code ec;
    uint64_t total = 0;
    for (fs::recursive_directory_iterator it(dir, fs::directory_options::skip_permission_denied, ec);
         it != fs::recursive_directory_iterator();
         it.increment(ec)) {
        if (ec) continue;
        if (it->is_regular_file(ec)) {
            uint64_t fsz = it->file_size(ec);
            if (!ec) total += fsz;
        }
    }
    return total;
}

std::string parse_toolbox_name(const fs::path& json_path) {
    std::ifstream in(json_path);
    if (!in.is_open()) return {};
    std::string content((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    size_t key_pos = content.find("\"name\"");
    if (key_pos == std::string::npos) return {};
    size_t colon = content.find(':', key_pos + 6);
    if (colon == std::string::npos) return {};
    size_t q1 = content.find('"', colon + 1);
    if (q1 == std::string::npos) return {};
    size_t q2 = content.find('"', q1 + 1);
    if (q2 == std::string::npos || q2 <= q1 + 1) return {};
    return content.substr(q1 + 1, q2 - q1 - 1);
}

bool has_child_ci(const fs::path& dir, const std::string& target_lower) {
    std::error_code ec;
    for (const auto& entry : fs::directory_iterator(dir, ec)) {
        if (ec) break;
        if (lower_str(entry.path().filename().string()) == target_lower) {
            return true;
        }
    }
    return false;
}

bool looks_like_mod_tid_dir(const fs::path& dir) {
    std::error_code ec;
    if (!fs::is_directory(dir, ec)) return false;
    return has_child_ci(dir, "romfs") || has_child_ci(dir, "exefs") ||
           has_child_ci(dir, "cheats") || has_child_ci(dir, "exefs.nsp") ||
           has_child_ci(dir, "toolbox.json");
}

std::string build_mod_summary(const fs::path& dir) {
    std::error_code ec;
    std::vector<std::string> items;
    for (const auto& entry : fs::directory_iterator(dir, ec)) {
        if (ec) break;
        std::string name = entry.path().filename().string();
        if (is_junk_file_name(name) || is_junk_dir_name(name)) continue;
        if (name == "romfs_metadata.bin" || name == "fsmitm.flag") continue;
        if (entry.is_directory(ec)) {
            std::string sub_hint;
            for (const auto& sub : fs::directory_iterator(entry.path(), ec)) {
                if (ec) break;
                std::string sname = sub.path().filename().string();
                if (!is_junk_file_name(sname)) {
                    sub_hint = sname;
                    break;
                }
            }
            items.push_back(sub_hint.empty() ? (name + "/") : (name + "/" + sub_hint));
        } else {
            items.push_back(name);
        }
        if (items.size() >= 4) break;
    }
    std::string out;
    for (size_t i = 0; i < items.size(); ++i) {
        if (i > 0) out += ", ";
        out += items[i];
    }
    return out;
}

bool copy_file_raw(const fs::path& src, const fs::path& dst, uint64_t& bytes_out, std::string& err_out) {
    std::error_code ec;
    fs::create_directories(dst.parent_path(), ec);
    if (ec) {
        err_out = "Не удалось создать папку " + dst.parent_path().string() + ": " + ec.message();
        return false;
    }

    std::ifstream in(src, std::ios::binary);
    if (!in.is_open()) {
        err_out = "Не удалось открыть " + src.string();
        return false;
    }
    std::ofstream out(dst, std::ios::binary | std::ios::trunc);
    if (!out.is_open()) {
        err_out = "Не удалось записать " + dst.string();
        return false;
    }

    char buf[65536];
    while (in.good()) {
        in.read(buf, sizeof(buf));
        std::streamsize n = in.gcount();
        if (n > 0) {
            out.write(buf, n);
            if (!out.good()) {
                err_out = "Ошибка записи в " + dst.string();
                return false;
            }
            bytes_out += static_cast<uint64_t>(n);
        }
    }
    return true;
}

void collect_mod_sources(const fs::path& root, std::vector<std::pair<std::string, fs::path>>& out) {
    std::error_code ec;
    if (!fs::is_directory(root, ec)) return;

    std::string fname = root.filename().string();
    if (is_valid_tid(fname) && looks_like_mod_tid_dir(root)) {
        out.emplace_back(upper_hex(fname), root);
        return;
    }

    for (const auto& entry : fs::directory_iterator(root, fs::directory_options::skip_permission_denied, ec)) {
        if (ec) continue;
        if (!entry.is_directory(ec)) continue;
        std::string name = entry.path().filename().string();
        if (is_junk_dir_name(name) || name == "__MACOSX" || starts_with(name, ".")) continue;
        collect_mod_sources(entry.path(), out);
    }
}

void scan_contents_dir(const fs::path& contents_dir,
                       bool dir_enabled,
                       const TitleDB& db,
                       std::vector<ModEntry>& out) {
    std::error_code ec;
    if (!fs::is_directory(contents_dir, ec)) return;

    for (const auto& entry : fs::directory_iterator(contents_dir, ec)) {
        if (ec) continue;
        if (!entry.is_directory(ec)) continue;

        std::string tid = upper_hex(entry.path().filename().string());
        if (!is_valid_tid(tid)) continue;

        ModEntry mod;
        mod.tid = tid;
        mod.path = entry.path().string();
        mod.has_romfs = has_child_ci(entry.path(), "romfs");
        mod.has_exefs = has_child_ci(entry.path(), "exefs");
        mod.has_cheats = has_child_ci(entry.path(), "cheats");

        bool has_exefs_nsp = fs::exists(entry.path() / "exefs.nsp", ec);
        bool has_toolbox = fs::exists(entry.path() / "toolbox.json", ec);
        mod.is_sysmodule = has_exefs_nsp || has_toolbox || starts_with(tid, "4200");
        mod.is_hos_applet = !mod.is_sysmodule && starts_with(tid, "0100000000001");
        mod.is_forwarder = !mod.is_sysmodule && !mod.has_romfs && mod.has_exefs && starts_with(tid, "05");

        if (mod.is_sysmodule) {
            bool flag_on = fs::exists(entry.path() / "flags" / "boot2.flag", ec);
            mod.enabled = dir_enabled && flag_on;
            if (has_toolbox) {
                mod.display_name = parse_toolbox_name(entry.path() / "toolbox.json");
            }
        } else {
            mod.enabled = dir_enabled;
        }

        if (mod.display_name.empty()) {
            mod.display_name = db.lookup(tid);
        }
        if (mod.display_name.empty()) {
            if (mod.is_forwarder) {
                mod.display_name = "Форвардер (" + tid.substr(0, 8) + "...)";
            } else {
                mod.display_name = tid;
            }
        }

        mod.summary = build_mod_summary(entry.path());
        mod.size_bytes = compute_dir_size(entry.path());
        out.push_back(std::move(mod));
    }
}

} // namespace

SdVolumeInfo inspect_sd_volume(const std::string& mount_path) {
    SdVolumeInfo info;
    std::error_code ec;
    fs::path root(mount_path);
    if (!fs::is_directory(root, ec)) return info;
    if (!fs::is_directory(root / "atmosphere", ec)) return info;

    info.mount_path = root.string();
    info.volume_name = root.filename().string();
    info.has_atmosphere = true;
    info.has_jksv = fs::is_directory(root / "JKSV", ec);
    info.has_album = fs::is_directory(root / "Nintendo" / "Album", ec);
    info.has_sysclk = fs::exists(root / "config" / "sys-clk" / "config.ini", ec);

    fs::space_info sp = fs::space(root, ec);
    if (!ec) {
        info.free_bytes = sp.available;
        info.total_bytes = sp.capacity;
    }
    return info;
}

SdVolumeInfo detect_switch_sd(const std::string& volumes_root) {
    std::error_code ec;
    fs::path vroot(volumes_root);
    if (!fs::is_directory(vroot, ec)) return {};

    SdVolumeInfo best;
    int best_score = -1;

    for (const auto& entry : fs::directory_iterator(vroot, ec)) {
        if (ec) continue;
        if (!entry.is_directory(ec)) continue;
        SdVolumeInfo cand = inspect_sd_volume(entry.path().string());
        if (!cand.valid()) continue;

        int score = 1;
        if (fs::is_directory(entry.path() / "Nintendo", ec)) score += 2;
        if (fs::is_directory(entry.path() / "bootloader", ec)) score += 2;
        if (cand.volume_name == "SWITCH SD") score += 3;

        if (score > best_score) {
            best_score = score;
            best = std::move(cand);
        }
    }
    return best;
}

CleanReport clean_macos_junk(const std::string& sd_root) {
    CleanReport rep;
    std::error_code ec;
    fs::path root(sd_root);
    if (!fs::is_directory(root, ec)) {
        rep.error = "Том недоступен: " + sd_root;
        return rep;
    }

    // First remove top-level macOS metadata directories
    for (const auto& entry : fs::directory_iterator(root, fs::directory_options::skip_permission_denied, ec)) {
        if (ec) continue;
        std::string name = entry.path().filename().string();
        if (entry.is_directory(ec) && is_junk_dir_name(name)) {
            uint64_t sz = compute_dir_size(entry.path());
            std::uintmax_t removed = fs::remove_all(entry.path(), ec);
            if (!ec && removed > 0) {
                ++rep.dirs_removed;
                rep.bytes_freed += sz;
            }
        }
    }

    // Walk remaining tree for ._*, .DS_Store, and nested junk dirs
    std::vector<fs::path> junk_files;
    std::vector<fs::path> junk_dirs;

    for (fs::recursive_directory_iterator it(root, fs::directory_options::skip_permission_denied, ec);
         it != fs::recursive_directory_iterator();
         it.increment(ec)) {
        if (ec) continue;
        std::string name = it->path().filename().string();
        if (it->is_directory(ec) && is_junk_dir_name(name)) {
            junk_dirs.push_back(it->path());
            it.disable_recursion_pending();
        } else if (it->is_regular_file(ec) && is_junk_file_name(name)) {
            junk_files.push_back(it->path());
        }
    }

    for (const auto& p : junk_files) {
        uint64_t fsz = fs::file_size(p, ec);
        if (ec) fsz = 0;
        if (fs::remove(p, ec) && !ec) {
            ++rep.files_removed;
            rep.bytes_freed += fsz;
        }
    }
    for (const auto& d : junk_dirs) {
        uint64_t dsz = compute_dir_size(d);
        if (fs::remove_all(d, ec) > 0 && !ec) {
            ++rep.dirs_removed;
            rep.bytes_freed += dsz;
        }
    }

    return rep;
}

bool eject_volume(const std::string& mount_path, std::string& err_out) {
    err_out.clear();
    clean_macos_junk(mount_path);
    int rc = run_spawn_wait("/usr/sbin/diskutil", {"eject", mount_path});
    if (rc != 0) {
        err_out = "diskutil eject завершился с кодом " + std::to_string(rc);
        return false;
    }
    return true;
}

std::vector<ModEntry> scan_mods(const std::string& sd_root, const TitleDB& db) {
    std::vector<ModEntry> mods;
    fs::path root(sd_root);
    scan_contents_dir(root / "atmosphere" / "contents", true, db, mods);
    scan_contents_dir(root / "atmosphere" / "contents_disabled", false, db, mods);

    std::sort(mods.begin(), mods.end(), [](const ModEntry& a, const ModEntry& b) {
        if (a.is_sysmodule != b.is_sysmodule) return !a.is_sysmodule;
        if (a.display_name != b.display_name) return a.display_name < b.display_name;
        return a.tid < b.tid;
    });
    return mods;
}

bool toggle_mod(const std::string& sd_root, const ModEntry& entry, bool enable, std::string& err_out) {
    err_out.clear();
    std::error_code ec;
    fs::path root(sd_root);

    if (entry.is_sysmodule) {
        fs::path mod_dir(entry.path);
        fs::path flags_dir = mod_dir / "flags";
        fs::path flag_on = flags_dir / "boot2.flag";
        fs::path flag_off = flags_dir / "boot2.flag.disabled";

        if (enable) {
            fs::create_directories(flags_dir, ec);
            if (ec) {
                err_out = "Не удалось создать flags/: " + ec.message();
                return false;
            }
            if (fs::exists(flag_off, ec)) {
                fs::rename(flag_off, flag_on, ec);
                if (ec) {
                    err_out = "Не удалось включить boot2.flag: " + ec.message();
                    return false;
                }
            } else if (!fs::exists(flag_on, ec)) {
                std::ofstream out(flag_on, std::ios::binary | std::ios::trunc);
                if (!out.is_open()) {
                    err_out = "Не удалось создать boot2.flag";
                    return false;
                }
            }
        } else {
            if (fs::exists(flag_on, ec)) {
                fs::rename(flag_on, flag_off, ec);
                if (ec) {
                    err_out = "Не удалось отключить boot2.flag: " + ec.message();
                    return false;
                }
            }
        }
        return true;
    }

    fs::path active_dir = root / "atmosphere" / "contents" / entry.tid;
    fs::path disabled_dir = root / "atmosphere" / "contents_disabled" / entry.tid;
    fs::path src = enable ? disabled_dir : active_dir;
    fs::path dst = enable ? active_dir : disabled_dir;

    if (!fs::exists(src, ec)) {
        if (fs::exists(dst, ec)) return true;
        err_out = "Каталог мода не найден: " + src.string();
        return false;
    }

    fs::create_directories(dst.parent_path(), ec);
    if (ec) {
        err_out = "Не удалось создать каталог: " + ec.message();
        return false;
    }

    if (fs::exists(dst, ec)) {
        fs::remove_all(dst, ec);
    }

    fs::rename(src, dst, ec);
    if (ec) {
        err_out = "Не удалось переместить мод: " + ec.message();
        return false;
    }
    return true;
}

InstallReport install_mod_from_path(const std::string& sd_root, const std::string& src_path) {
    InstallReport rep;
    std::error_code ec;

    fs::path src(src_path);
    if (!fs::exists(src, ec)) {
        rep.error = "Источник не найден: " + src_path;
        return rep;
    }

    fs::path search_root = src;
    fs::path temp_extract_dir;

    if (fs::is_regular_file(src, ec)) {
        std::string ext = lower_str(src.extension().string());
        std::string fname_lower = lower_str(src.filename().string());
        temp_extract_dir = fs::temp_directory_path() / ("switchkit_mod_" + std::to_string(getpid()) + "_" +
                                                        std::to_string(std::rand()));
        fs::create_directories(temp_extract_dir, ec);
        if (ec) {
            rep.error = "Не удалось создать временную папку: " + ec.message();
            return rep;
        }

        int rc = -1;
        if (ext == ".zip") {
            rc = run_spawn_wait("/usr/bin/unzip", {"-q", "-o", src.string(), "-d", temp_extract_dir.string()});
        } else if (ext == ".7z" || ext == ".rar") {
            if (fs::exists("/opt/homebrew/bin/7z", ec)) {
                rc = run_spawn_wait("/opt/homebrew/bin/7z",
                                    {"x", "-y", "-o" + temp_extract_dir.string(), src.string()});
            } else {
                rep.error = "Для архивов .7z/.rar требуется /opt/homebrew/bin/7z";
                fs::remove_all(temp_extract_dir, ec);
                return rep;
            }
        } else if (ext == ".tar" || ext == ".tgz" || ends_with(fname_lower, ".tar.gz") ||
                   ends_with(fname_lower, ".tar.xz")) {
            rc = run_spawn_wait("/usr/bin/bsdtar", {"-xf", src.string(), "-C", temp_extract_dir.string()});
        } else {
            rep.error = "Неподдерживаемый формат файла: " + src.filename().string();
            fs::remove_all(temp_extract_dir, ec);
            return rep;
        }

        if (rc != 0) {
            rep.error = "Ошибка распаковки архива (код " + std::to_string(rc) + ")";
            fs::remove_all(temp_extract_dir, ec);
            return rep;
        }
        search_root = temp_extract_dir;
    }

    std::vector<std::pair<std::string, fs::path>> found;
    collect_mod_sources(search_root, found);

    if (found.empty()) {
        rep.error = "Внутри не найдено папок модов (atmosphere/contents/<TitleID> с RomFS/ExeFS/cheats)";
        if (!temp_extract_dir.empty()) fs::remove_all(temp_extract_dir, ec);
        return rep;
    }

    fs::path contents_root = fs::path(sd_root) / "atmosphere" / "contents";
    for (const auto& [tid, mod_src] : found) {
        fs::path mod_dst = contents_root / tid;
        for (fs::recursive_directory_iterator it(mod_src, fs::directory_options::skip_permission_denied, ec);
             it != fs::recursive_directory_iterator();
             it.increment(ec)) {
            if (ec) continue;
            std::string name = it->path().filename().string();
            if (is_junk_dir_name(name) || name == "__MACOSX") {
                it.disable_recursion_pending();
                continue;
            }
            if (it->is_regular_file(ec)) {
                if (is_junk_file_name(name)) continue;
                fs::path rel = fs::relative(it->path(), mod_src, ec);
                if (ec) continue;
                if (!copy_file_raw(it->path(), mod_dst / rel, rep.bytes_copied, rep.error)) {
                    if (!temp_extract_dir.empty()) fs::remove_all(temp_extract_dir, ec);
                    return rep;
                }
                ++rep.files_copied;
            }
        }
        rep.installed_tids.push_back(tid);
    }

    if (!temp_extract_dir.empty()) {
        fs::remove_all(temp_extract_dir, ec);
    }
    return rep;
}

} // namespace switchkit
