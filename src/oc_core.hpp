#pragma once

#include "i18n.hpp"
#include "title_db.hpp"

#include <string>
#include <vector>

namespace switchkit {

enum class SwitchModel {
    EristaV1 = 0,
    MarikoV2 = 1,
    SwitchLite = 2,
    SwitchOled = 3,
};

enum class OcPreset {
    Stock = 0,
    Battery = 1,
    Balanced = 2,
    Performance60 = 3,
    MaxSafe = 4,
};

struct OcProfile {
    std::string tid;
    std::string display_name;

    int handheld_cpu = 0;
    int handheld_gpu = 0;
    int handheld_mem = 0;

    int handheld_charging_cpu = 0;
    int handheld_charging_gpu = 0;
    int handheld_charging_mem = 0;

    int handheld_charging_official_cpu = 0;
    int handheld_charging_official_gpu = 0;
    int handheld_charging_official_mem = 0;

    int docked_cpu = 0;
    int docked_gpu = 0;
    int docked_mem = 0;
};

struct OcConfigFile {
    std::string id;       // "sys-clk" or "horizon-oc"
    std::string label;
    std::string path;
    bool is_horizon_oc = false;
};

struct OcConfig {
    std::vector<std::string> header_lines;
    std::vector<OcProfile> profiles;
};

bool model_supports_dock(SwitchModel m);

std::vector<int> cpu_clocks_for(SwitchModel m, bool extended_oc);
std::vector<int> gpu_clocks_for(SwitchModel m, bool extended_oc);
std::vector<int> mem_clocks_for(SwitchModel m, bool extended_oc);

OcProfile make_preset(SwitchModel m, OcPreset preset, bool extended_oc);
std::string validate_profile_warning(SwitchModel m, const OcProfile& p, bool extended_oc, Lang lang);

std::vector<OcConfigFile> detect_oc_configs(const std::string& sd_root);
OcConfig load_oc_config(const std::string& ini_path, const TitleDB& db, std::string& err_out);
bool save_oc_config(const std::string& ini_path, const OcConfig& cfg, std::string& err_out);

} // namespace switchkit
