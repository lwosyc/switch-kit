#pragma once

#include "title_db.hpp"

#include <cstdint>
#include <string>
#include <vector>

namespace switchkit {

struct SdVolumeInfo {
    std::string mount_path;
    std::string volume_name;
    uint64_t free_bytes = 0;
    uint64_t total_bytes = 0;
    bool has_atmosphere = false;
    bool has_jksv = false;
    bool has_album = false;
    bool has_sysclk = false;

    bool valid() const { return !mount_path.empty() && has_atmosphere; }
};

struct CleanReport {
    size_t files_removed = 0;
    size_t dirs_removed = 0;
    uint64_t bytes_freed = 0;
    std::string error;
};

struct ModEntry {
    std::string tid;
    std::string display_name;
    bool enabled = true;
    bool is_sysmodule = false;
    bool is_forwarder = false;
    bool is_hos_applet = false;
    bool has_romfs = false;
    bool has_exefs = false;
    bool has_cheats = false;
    uint64_t size_bytes = 0;
    std::string path;
    std::string summary;
};

struct InstallReport {
    std::vector<std::string> installed_tids;
    size_t files_copied = 0;
    uint64_t bytes_copied = 0;
    std::string error;

    bool ok() const { return error.empty() && !installed_tids.empty(); }
};

SdVolumeInfo inspect_sd_volume(const std::string& mount_path);
SdVolumeInfo detect_switch_sd(const std::string& volumes_root = "/Volumes");

CleanReport clean_macos_junk(const std::string& sd_root);
bool eject_volume(const std::string& mount_path, std::string& err_out);

std::vector<ModEntry> scan_mods(const std::string& sd_root, const TitleDB& db);
bool toggle_mod(const std::string& sd_root, const ModEntry& entry, bool enable, std::string& err_out);

InstallReport install_mod_from_path(const std::string& sd_root, const std::string& src_path);

} // namespace switchkit
