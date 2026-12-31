#include "save_vault.hpp"

#include <cassert>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;
namespace fs = std::filesystem;

namespace {

void write_str(const fs::path& p, const std::string& s) {
    fs::create_directories(p.parent_path());
    std::ofstream out(p, std::ios::binary | std::ios::trunc);
    out << s;
}

int spawn_wait(const char* exe, const std::vector<std::string>& args) {
    std::vector<char*> argv;
    argv.push_back(const_cast<char*>(exe));
    for (const auto& a : args) argv.push_back(const_cast<char*>(a.c_str()));
    argv.push_back(nullptr);
    pid_t pid = 0;
    assert(posix_spawn(&pid, exe, nullptr, nullptr, argv.data(), environ) == 0);
    int st = 0;
    assert(waitpid(pid, &st, 0) >= 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

} // namespace

int main() {
    fs::path tmp = fs::temp_directory_path() / ("switchkit_vault_test_" + std::to_string(getpid()));
    fs::remove_all(tmp);
    fs::path sd = tmp / "sd";
    fs::path vault = tmp / "vault";

    // Create sample JKSV backup with .nx_save_meta.bin inside a zip
    fs::path sdv_stage = tmp / "sdv_orig";
    write_str(sdv_stage / ".nx_save_meta.bin", "META123");
    write_str(sdv_stage / "Farm_1" / "SaveGameInfo", "<SaveGameInfo/>");
    fs::create_directories(sd / "JKSV" / "Stardew Valley");
    assert(spawn_wait("/usr/bin/ditto",
                      {"-c", "-k", "--norsrc", sdv_stage.string(),
                       (sd / "JKSV" / "Stardew Valley" / "orig.zip").string()}) == 0);
    write_str(sd / "JKSV" / "Stardew Valley" / "._orig.zip", "JUNK");

    // 1. Scan JKSV
    auto list = switchkit::scan_jksv_backups(sd.string());
    assert(list.size() == 1);
    assert(list[0].game_name == "Stardew Valley");
    assert(list[0].backup_name == "orig.zip");

    // 2. Incremental backup to vault
    auto r1 = switchkit::backup_jksv_to_vault(sd.string(), vault.string());
    assert(r1.error.empty() && r1.copied == 1 && r1.skipped == 0);
    auto r2 = switchkit::backup_jksv_to_vault(sd.string(), vault.string());
    assert(r2.error.empty() && r2.copied == 0 && r2.skipped == 1);

    auto vlist = switchkit::scan_vault_snapshots(vault.string());
    assert(vlist.size() == 1 && vlist[0].from_vault);

    // 3. Restore snapshot back to SD
    std::string restored_path, err;
    assert(switchkit::restore_snapshot_to_sd(vlist[0].path, sd.string(), vlist[0].game_name, restored_path, err));
    assert(fs::exists(restored_path));

    // 4. Convert PC Stardew save folder to JKSV zip (carrying .nx_save_meta.bin)
    fs::path pc_save = tmp / "pc_farm" / "MyFarm_999";
    write_str(pc_save / "SaveGameInfo", "<SaveGameInfo>PC</SaveGameInfo>");
    write_str(pc_save / "MyFarm_999", "<SaveGame>PC</SaveGame>");
    std::string out_zip;
    assert(switchkit::convert_stardew_pc_to_jksv(pc_save.string(), sd.string(), out_zip, err));
    assert(fs::exists(out_zip));

    fs::path verify_uz = tmp / "verify_uz";
    assert(spawn_wait("/usr/bin/unzip", {"-q", out_zip, "-d", verify_uz.string()}) == 0);
    assert(fs::exists(verify_uz / ".nx_save_meta.bin"));
    assert(fs::exists(verify_uz / "MyFarm_999" / "SaveGameInfo"));

    fs::remove_all(tmp);
    std::cout << "ALL SWITCHKIT SAVE VAULT TESTS PASSED\n";
    return 0;
}
