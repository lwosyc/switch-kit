#include "oc_core.hpp"
#include "title_db.hpp"

#include <cassert>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <unistd.h>

namespace fs = std::filesystem;

int main() {
    fs::path tmp = fs::temp_directory_path() / ("switchkit_oc_test_" + std::to_string(getpid()));
    fs::remove_all(tmp);
    fs::create_directories(tmp / "config" / "horizon-oc");
    fs::create_directories(tmp / "config" / "sys-clk");

    // 1. Test detect_oc_configs
    {
        std::ofstream(tmp / "config" / "sys-clk" / "config.ini") << "[values]\ntemp_log_interval_ms=0\n";
        std::ofstream(tmp / "config" / "horizon-oc" / "config.ini")
            << "[values]\nuncapped_clocks=1\ncrc32=219965714\n\n[01007EF00011E000]\nhandheld_cpu=1428\nhandheld_gpu=537\nhandheld_mem=1996\n";
    }
    auto cfgs = switchkit::detect_oc_configs(tmp.string());
    assert(cfgs.size() == 2);
    assert(cfgs[0].id == "sys-clk" && !cfgs[0].is_horizon_oc);
    assert(cfgs[1].id == "horizon-oc" && cfgs[1].is_horizon_oc);

    // 2. Test load & round-trip save preserving [values] and crc32 verbatim
    switchkit::TitleDB db;
    std::string err;
    auto oc = switchkit::load_oc_config(cfgs[1].path, db, err);
    assert(err.empty());
    assert(oc.profiles.size() == 1);
    assert(oc.profiles[0].tid == "01007EF00011E000");
    assert(oc.profiles[0].handheld_cpu == 1428);
    assert(oc.profiles[0].handheld_mem == 1996);

    oc.profiles[0].docked_cpu = 1963;
    assert(switchkit::save_oc_config(cfgs[1].path, oc, err));

    std::ifstream in(cfgs[1].path);
    std::string saved((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    assert(saved.find("crc32=219965714") != std::string::npos);
    assert(saved.find("uncapped_clocks=1") != std::string::npos);
    assert(saved.find("docked_cpu=1963") != std::string::npos);

    // 3. Test model presets & safety warnings across all 4 hardware revisions
    assert(!switchkit::model_supports_dock(switchkit::SwitchModel::SwitchLite));
    assert(switchkit::model_supports_dock(switchkit::SwitchModel::EristaV1));
    assert(switchkit::model_supports_dock(switchkit::SwitchModel::MarikoV2));
    assert(switchkit::model_supports_dock(switchkit::SwitchModel::SwitchOled));

    auto lite_p = switchkit::make_preset(switchkit::SwitchModel::SwitchLite, switchkit::OcPreset::Performance60, true);
    assert(lite_p.docked_cpu == 0 && lite_p.docked_gpu == 0 && lite_p.docked_mem == 0);
    assert(lite_p.handheld_gpu == 614);
    assert(switchkit::validate_profile_warning(switchkit::SwitchModel::SwitchLite, lite_p, true, switchkit::Lang::En).empty());

    auto erista_bad = switchkit::make_preset(switchkit::SwitchModel::EristaV1, switchkit::OcPreset::Balanced, false);
    erista_bad.handheld_mem = 1996;
    assert(!switchkit::validate_profile_warning(switchkit::SwitchModel::EristaV1, erista_bad, false, switchkit::Lang::Ru).empty());

    erista_bad.handheld_mem = 1600;
    erista_bad.handheld_gpu = 614;
    assert(!switchkit::validate_profile_warning(switchkit::SwitchModel::EristaV1, erista_bad, false, switchkit::Lang::En).empty());

    auto mariko_p = switchkit::make_preset(switchkit::SwitchModel::MarikoV2, switchkit::OcPreset::Balanced, false);
    assert(mariko_p.docked_cpu == 1785 && mariko_p.docked_gpu == 921);

    auto oled_ext = switchkit::make_preset(switchkit::SwitchModel::SwitchOled, switchkit::OcPreset::MaxSafe, true);
    assert(oled_ext.docked_mem == 2133 && oled_ext.docked_cpu == 1963);

    fs::remove_all(tmp);
    std::cout << "ALL SWITCHKIT OC TESTS PASSED\n";
    return 0;
}
