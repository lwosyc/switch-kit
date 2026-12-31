#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace switchkit {

struct SaveEntry {
    std::string game_name;
    std::string backup_name;
    std::string path;
    uint64_t size_bytes = 0;
    std::string modified_str;
    bool is_dir = false;
    bool from_vault = false;
};

struct VaultSyncReport {
    size_t copied = 0;
    size_t skipped = 0;
    uint64_t bytes_copied = 0;
    std::string error;
};

std::string default_save_vault_root();

std::vector<SaveEntry> scan_jksv_backups(const std::string& sd_root);
std::vector<SaveEntry> scan_vault_snapshots(const std::string& vault_root);

VaultSyncReport backup_jksv_to_vault(const std::string& sd_root, const std::string& vault_root);

bool restore_snapshot_to_sd(const std::string& snapshot_path,
                            const std::string& sd_root,
                            const std::string& game_name,
                            std::string& out_path,
                            std::string& err_out);

bool convert_stardew_pc_to_jksv(const std::string& pc_save_dir,
                                const std::string& sd_root,
                                std::string& out_zip_path,
                                std::string& err_out);

} // namespace switchkit
