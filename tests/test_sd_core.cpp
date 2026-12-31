#include "sd_core.hpp"
#include "title_db.hpp"

#include <cassert>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;
namespace fs = std::filesystem;

namespace {

void write_bytes(const fs::path& p, const std::string& data) {
    std::error_code ec;
    fs::create_directories(p.parent_path(), ec);
    std::ofstream out(p, std::ios::binary | std::ios::trunc);
    assert(out.is_open());
    out.write(data.data(), static_cast<std::streamsize>(data.size()));
    assert(out.good());
}

int run_cmd(const char* exe, const std::vector<std::string>& args) {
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
    fs::path tmp_root = fs::temp_directory_path() / ("switchkit_test_" + std::to_string(getpid()));
    fs::remove_all(tmp_root);
    fs::path volumes = tmp_root / "Volumes";
    fs::path sd = volumes / "SWITCH SD";

    // Create fake Switch SD structure + macOS junk
    write_bytes(sd / "atmosphere" / "contents" / "01009AA000FAA000" / "RomFS" / "Data.rsdk", "DATA123");
    write_bytes(sd / "atmosphere" / "contents" / "01009AA000FAA000" / "RomFS" / "._Data.rsdk", "JUNK");
    write_bytes(sd / ".DS_Store", "JUNKDS");
    write_bytes(sd / ".Spotlight-V100" / "Store-V2" / "idx", "SPOTLIGHT");
    write_bytes(sd / "JKSV" / "dummy.txt", "save");
    write_bytes(sd / "Nintendo" / "Album" / "dummy.jpg", "pic");
    write_bytes(sd / "config" / "sys-clk" / "config.ini", "[global]");

    write_bytes(sd / "atmosphere" / "contents" / "4200000000005350" / "exefs.nsp", "PFS0");
    write_bytes(sd / "atmosphere" / "contents" / "4200000000005350" / "toolbox.json",
                "{\"name\":\"sys-switchproxy\",\"tid\":\"4200000000005350\"}");
    write_bytes(sd / "atmosphere" / "contents" / "4200000000005350" / "flags" / "boot2.flag", "");

    write_bytes(sd / "atmosphere" / "contents" / "051B7E8CC5DCA000" / "exefs" / "main.npdm", "NPDM");
    write_bytes(sd / "atmosphere" / "contents" / "0100000000001007" / "romfs" / "lyt" / "Player.szs", "SZS");

    // 1. Test detect_switch_sd
    switchkit::SdVolumeInfo vol = switchkit::detect_switch_sd(volumes.string());
    assert(vol.valid());
    assert(vol.volume_name == "SWITCH SD");
    assert(vol.has_jksv);
    assert(vol.has_album);
    assert(vol.has_sysclk);

    // 2. Test TitleDB + scan_mods
    switchkit::TitleDB db;
    assert(db.lookup("01009aa000faa000") == "Sonic Mania");
    assert(db.lookup("0100D1501ABAE000") == "SOUTH PARK: SNOW DAY!");
    assert(db.lookup("0100F43008C44000") == "Pokémon Legends: Z-A");

    auto mods = switchkit::scan_mods(sd.string(), db);
    assert(mods.size() == 4);

    const switchkit::ModEntry* sonic = nullptr;
    const switchkit::ModEntry* proxy = nullptr;
    const switchkit::ModEntry* fwd = nullptr;
    const switchkit::ModEntry* theme = nullptr;
    for (const auto& m : mods) {
        if (m.tid == "01009AA000FAA000") sonic = &m;
        else if (m.tid == "4200000000005350") proxy = &m;
        else if (m.tid == "051B7E8CC5DCA000") fwd = &m;
        else if (m.tid == "0100000000001007") theme = &m;
    }
    assert(sonic && sonic->display_name == "Sonic Mania" && sonic->enabled && sonic->has_romfs && !sonic->summary.empty());
    assert(proxy && proxy->display_name == "sys-switchproxy" && proxy->enabled && proxy->is_sysmodule);
    assert(fwd && fwd->is_forwarder && !fwd->is_sysmodule);
    assert(theme && theme->is_hos_applet && !theme->is_sysmodule);

    // 3. Test toggle_mod (disable & re-enable game mod and sysmodule)
    std::string err;
    assert(switchkit::toggle_mod(sd.string(), *sonic, false, err));
    assert(fs::exists(sd / "atmosphere" / "contents_disabled" / "01009AA000FAA000" / "RomFS" / "Data.rsdk"));
    assert(!fs::exists(sd / "atmosphere" / "contents" / "01009AA000FAA000"));

    auto mods_after_off = switchkit::scan_mods(sd.string(), db);
    assert(mods_after_off.size() == 4);
    for (const auto& m : mods_after_off) {
        if (m.tid == "01009AA000FAA000") {
            assert(!m.enabled);
            assert(switchkit::toggle_mod(sd.string(), m, true, err));
        }
    }
    assert(fs::exists(sd / "atmosphere" / "contents" / "01009AA000FAA000" / "RomFS" / "Data.rsdk"));

    assert(switchkit::toggle_mod(sd.string(), *proxy, false, err));
    assert(fs::exists(sd / "atmosphere" / "contents" / "4200000000005350" / "flags" / "boot2.flag.disabled"));
    assert(!fs::exists(sd / "atmosphere" / "contents" / "4200000000005350" / "flags" / "boot2.flag"));

    auto mods_sys_off = switchkit::scan_mods(sd.string(), db);
    for (const auto& m : mods_sys_off) {
        if (m.tid == "4200000000005350") {
            assert(!m.enabled);
            assert(switchkit::toggle_mod(sd.string(), m, true, err));
        }
    }
    assert(fs::exists(sd / "atmosphere" / "contents" / "4200000000005350" / "flags" / "boot2.flag"));

    // 4. Test install_mod_from_path (directory & zip archive, skipping ._*)
    fs::path mod_src_dir = tmp_root / "mod_pkg";
    write_bytes(mod_src_dir / "Some Mod" / "atmosphere" / "contents" / "0100AD10102B2000" / "romfs" / "patch.bin",
                "PATCHDATA");
    write_bytes(mod_src_dir / "Some Mod" / "atmosphere" / "contents" / "0100AD10102B2000" / "romfs" / "._patch.bin",
                "JUNK");

    auto rep_dir = switchkit::install_mod_from_path(sd.string(), (mod_src_dir / "Some Mod").string());
    assert(rep_dir.ok());
    assert(rep_dir.files_copied == 1);
    assert(rep_dir.installed_tids.size() == 1 && rep_dir.installed_tids[0] == "0100AD10102B2000");
    assert(fs::exists(sd / "atmosphere" / "contents" / "0100AD10102B2000" / "romfs" / "patch.bin"));
    assert(!fs::exists(sd / "atmosphere" / "contents" / "0100AD10102B2000" / "romfs" / "._patch.bin"));

    fs::path zip_src = tmp_root / "zip_stage";
    write_bytes(zip_src / "atmosphere" / "contents" / "0100000000010000" / "exefs" / "main.npdm", "NPDM");
    fs::path zip_file = tmp_root / "odyssey_mod.zip";
    int zrc = run_cmd("/usr/bin/ditto", {"-c", "-k", zip_src.string(), zip_file.string()});
    assert(zrc == 0);

    auto rep_zip = switchkit::install_mod_from_path(sd.string(), zip_file.string());
    assert(rep_zip.ok());
    assert(rep_zip.installed_tids[0] == "0100000000010000");
    assert(fs::exists(sd / "atmosphere" / "contents" / "0100000000010000" / "exefs" / "main.npdm"));

    // 5. Test clean_macos_junk
    auto clean = switchkit::clean_macos_junk(sd.string());
    assert(clean.error.empty());
    assert(clean.files_removed >= 2);
    assert(clean.dirs_removed >= 1);
    assert(!fs::exists(sd / ".DS_Store"));
    assert(!fs::exists(sd / ".Spotlight-V100"));
    assert(!fs::exists(sd / "atmosphere" / "contents" / "01009AA000FAA000" / "RomFS" / "._Data.rsdk"));
    assert(fs::exists(sd / "atmosphere" / "contents" / "01009AA000FAA000" / "RomFS" / "Data.rsdk"));

    fs::remove_all(tmp_root);
    std::cout << "ALL SWITCHKIT CORE TESTS PASSED\n";
    return 0;
}
