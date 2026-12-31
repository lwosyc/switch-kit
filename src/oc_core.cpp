#include "oc_core.hpp"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sstream>

namespace fs = std::filesystem;

namespace switchkit {

namespace {

std::string trim_copy(const std::string& s) {
    size_t a = s.find_first_not_of(" \t\r\n");
    if (a == std::string::npos) return {};
    size_t b = s.find_last_not_of(" \t\r\n");
    return s.substr(a, b - a + 1);
}

void set_profile_kv(OcProfile& p, const std::string& key, int val) {
    if (key == "handheld_cpu") p.handheld_cpu = val;
    else if (key == "handheld_gpu") p.handheld_gpu = val;
    else if (key == "handheld_mem") p.handheld_mem = val;
    else if (key == "handheld_charging_cpu") p.handheld_charging_cpu = val;
    else if (key == "handheld_charging_gpu") p.handheld_charging_gpu = val;
    else if (key == "handheld_charging_mem") p.handheld_charging_mem = val;
    else if (key == "handheld_charging_official_cpu") p.handheld_charging_official_cpu = val;
    else if (key == "handheld_charging_official_gpu") p.handheld_charging_official_gpu = val;
    else if (key == "handheld_charging_official_mem") p.handheld_charging_official_mem = val;
    else if (key == "docked_cpu") p.docked_cpu = val;
    else if (key == "docked_gpu") p.docked_gpu = val;
    else if (key == "docked_mem") p.docked_mem = val;
}

void write_kv_if_nonzero(std::ofstream& out, const char* key, int val) {
    if (val > 0) {
        out << key << '=' << val << '\n';
    }
}

} // namespace

bool model_supports_dock(SwitchModel m) {
    return m != SwitchModel::SwitchLite;
}

std::vector<int> cpu_clocks_for(SwitchModel m, bool extended_oc) {
    std::vector<int> v = {0, 612, 714, 816, 918, 1020, 1122, 1224, 1326, 1428, 1581, 1683, 1785};
    if (extended_oc && m != SwitchModel::EristaV1) {
        v.push_back(1887);
        v.push_back(1963);
        v.push_back(2091);
    }
    return v;
}

std::vector<int> gpu_clocks_for(SwitchModel m, bool extended_oc) {
    std::vector<int> v = {0, 76, 153, 230, 307, 384, 460, 537, 614, 691, 768, 844, 921};
    if (extended_oc && m != SwitchModel::EristaV1) {
        v.push_back(998);
        v.push_back(1075);
        v.push_back(1152);
        v.push_back(1228);
        v.push_back(1267);
    }
    return v;
}

std::vector<int> mem_clocks_for(SwitchModel m, bool extended_oc) {
    std::vector<int> v = {0, 800, 1065, 1331, 1600};
    if (extended_oc && m != SwitchModel::EristaV1) {
        v.push_back(1862);
        v.push_back(1996);
        v.push_back(2133);
    }
    return v;
}

OcProfile make_preset(SwitchModel m, OcPreset preset, bool extended_oc) {
    OcProfile p;
    if (preset == OcPreset::Stock) {
        return p;
    }

    if (m == SwitchModel::EristaV1) {
        switch (preset) {
            case OcPreset::Battery:
                p.handheld_cpu = 1020; p.handheld_gpu = 307; p.handheld_mem = 1331;
                p.handheld_charging_cpu = 1020; p.handheld_charging_gpu = 384; p.handheld_charging_mem = 1600;
                p.docked_cpu = 1020; p.docked_gpu = 768; p.docked_mem = 1600;
                break;
            case OcPreset::Balanced:
                p.handheld_cpu = 1224; p.handheld_gpu = 460; p.handheld_mem = 1600;
                p.handheld_charging_cpu = 1581; p.handheld_charging_gpu = 768; p.handheld_charging_mem = 1600;
                p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 921; p.handheld_charging_official_mem = 1600;
                p.docked_cpu = 1785; p.docked_gpu = 921; p.docked_mem = 1600;
                break;
            case OcPreset::Performance60:
            case OcPreset::MaxSafe:
                p.handheld_cpu = 1581; p.handheld_gpu = 460; p.handheld_mem = 1600;
                p.handheld_charging_cpu = 1785; p.handheld_charging_gpu = 768; p.handheld_charging_mem = 1600;
                p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 921; p.handheld_charging_official_mem = 1600;
                p.docked_cpu = 1785; p.docked_gpu = 921; p.docked_mem = 1600;
                break;
            case OcPreset::Stock:
                break;
        }
        return p;
    }

    if (m == SwitchModel::SwitchLite) {
        switch (preset) {
            case OcPreset::Battery:
                p.handheld_cpu = 1020; p.handheld_gpu = 307; p.handheld_mem = 1600;
                p.handheld_charging_cpu = 1224; p.handheld_charging_gpu = 460; p.handheld_charging_mem = 1600;
                break;
            case OcPreset::Balanced:
                p.handheld_cpu = 1224; p.handheld_gpu = 460; p.handheld_mem = 1600;
                p.handheld_charging_cpu = 1581; p.handheld_charging_gpu = 768; p.handheld_charging_mem = 1600;
                p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 768; p.handheld_charging_official_mem = 1600;
                break;
            case OcPreset::Performance60:
                p.handheld_cpu = 1428; p.handheld_gpu = 614; p.handheld_mem = extended_oc ? 1996 : 1600;
                p.handheld_charging_cpu = 1785; p.handheld_charging_gpu = 768; p.handheld_charging_mem = extended_oc ? 1996 : 1600;
                p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 921; p.handheld_charging_official_mem = extended_oc ? 2133 : 1600;
                break;
            case OcPreset::MaxSafe:
                p.handheld_cpu = 1581; p.handheld_gpu = 614; p.handheld_mem = extended_oc ? 1996 : 1600;
                p.handheld_charging_cpu = 1785; p.handheld_charging_gpu = 768; p.handheld_charging_mem = extended_oc ? 2133 : 1600;
                p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 921; p.handheld_charging_official_mem = extended_oc ? 2133 : 1600;
                break;
            case OcPreset::Stock:
                break;
        }
        return p;
    }

    // MarikoV2 / SwitchOled
    switch (preset) {
        case OcPreset::Battery:
            p.handheld_cpu = 1020; p.handheld_gpu = 307; p.handheld_mem = 1600;
            p.handheld_charging_cpu = 1224; p.handheld_charging_gpu = 460; p.handheld_charging_mem = 1600;
            p.docked_cpu = 1224; p.docked_gpu = 768; p.docked_mem = 1600;
            break;
        case OcPreset::Balanced:
            p.handheld_cpu = 1224; p.handheld_gpu = 460; p.handheld_mem = 1600;
            p.handheld_charging_cpu = 1785; p.handheld_charging_gpu = 768; p.handheld_charging_mem = 1600;
            p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 921; p.handheld_charging_official_mem = 1600;
            p.docked_cpu = 1785; p.docked_gpu = 921; p.docked_mem = 1600;
            break;
        case OcPreset::Performance60:
            p.handheld_cpu = 1428; p.handheld_gpu = 614; p.handheld_mem = extended_oc ? 1996 : 1600;
            p.handheld_charging_cpu = 1785; p.handheld_charging_gpu = 768; p.handheld_charging_mem = extended_oc ? 2133 : 1600;
            p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 921; p.handheld_charging_official_mem = extended_oc ? 2133 : 1600;
            p.docked_cpu = extended_oc ? 1963 : 1785; p.docked_gpu = extended_oc ? 1075 : 921; p.docked_mem = extended_oc ? 2133 : 1600;
            break;
        case OcPreset::MaxSafe:
            p.handheld_cpu = 1581; p.handheld_gpu = 768; p.handheld_mem = extended_oc ? 1996 : 1600;
            p.handheld_charging_cpu = 1785; p.handheld_charging_gpu = 921; p.handheld_charging_mem = extended_oc ? 2133 : 1600;
            p.handheld_charging_official_cpu = 1785; p.handheld_charging_official_gpu = 921; p.handheld_charging_official_mem = extended_oc ? 2133 : 1600;
            p.docked_cpu = extended_oc ? 1963 : 1785; p.docked_gpu = extended_oc ? 1152 : 921; p.docked_mem = extended_oc ? 2133 : 1600;
            break;
        case OcPreset::Stock:
            break;
    }
    return p;
}

std::string validate_profile_warning(SwitchModel m, const OcProfile& p, bool extended_oc, Lang lang) {
    if (m == SwitchModel::EristaV1) {
        if (p.handheld_mem > 1600 || p.handheld_charging_mem > 1600 ||
            p.handheld_charging_official_mem > 1600 || p.docked_mem > 1600) {
            return tr(lang,
                      "Внимание (Erista v1): RAM > 1600 МГц не поддерживается на большинстве v1-ревизий.",
                      "Warning (Erista v1): RAM > 1600 MHz is unsupported on most Erista v1 units.");
        }
        if (p.handheld_gpu > 460) {
            return tr(lang,
                      "Внимание (Erista v1): GPU > 460 МГц от батареи сильно греет консоль и сажает аккумулятор.",
                      "Warning (Erista v1): Handheld GPU > 460 MHz draws heavy power on 20nm battery.");
        }
        if (p.docked_gpu > 921 || p.docked_cpu > 1785) {
            return tr(lang,
                      "Внимание (Erista v1): частоты выше 1785/921 требуют кастомный вольтмод (опасно для v1).",
                      "Warning (Erista v1): Clocks above 1785/921 exceed standard safe Erista limits.");
        }
    } else if (m == SwitchModel::SwitchLite) {
        if (p.docked_cpu > 0 || p.docked_gpu > 0 || p.docked_mem > 0) {
            return tr(lang,
                      "Примечание (Switch Lite): док-режима на Lite нет — docked_* частоты будут игнорироваться.",
                      "Note (Switch Lite): Lite has no dock mode — docked_* clocks will be ignored.");
        }
        if (p.handheld_gpu > 614) {
            return tr(lang,
                      "Внимание (Switch Lite): GPU > 614 МГц от батареи заметно повышает нагрев компактного корпуса.",
                      "Warning (Switch Lite): Handheld GPU > 614 MHz runs warm in the compact Lite chassis.");
        }
    } else {
        if (p.handheld_gpu > 768) {
            return tr(lang,
                      "Внимание (Mariko/OLED): GPU > 768 МГц без зарядки быстро расходует батарею.",
                      "Warning (Mariko/OLED): Handheld GPU > 768 MHz on battery drains power quickly.");
        }
        if (!extended_oc &&
            (p.handheld_mem > 1600 || p.handheld_charging_mem > 1600 || p.docked_mem > 1600)) {
            return tr(lang,
                      "Примечание: RAM > 1600 МГц работает только с horizon-oc / OC-патчем (обычный sys-clk обрежет до 1600).",
                      "Note: RAM > 1600 MHz requires horizon-oc / OC loader (stock sys-clk caps at 1600).");
        }
    }
    return {};
}

std::vector<OcConfigFile> detect_oc_configs(const std::string& sd_root) {
    std::vector<OcConfigFile> out;
    std::error_code ec;
    fs::path root(sd_root);

    fs::path sysclk_ini = root / "config" / "sys-clk" / "config.ini";
    if (fs::exists(sysclk_ini, ec)) {
        out.push_back({"sys-clk", "sys-clk (config/sys-clk/config.ini)", sysclk_ini.string(), false});
    }
    fs::path hoc_ini = root / "config" / "horizon-oc" / "config.ini";
    if (fs::exists(hoc_ini, ec)) {
        out.push_back({"horizon-oc", "Horizon OC (config/horizon-oc/config.ini)", hoc_ini.string(), true});
    }
    return out;
}

OcConfig load_oc_config(const std::string& ini_path, const TitleDB& db, std::string& err_out) {
    err_out.clear();
    OcConfig cfg;
    std::ifstream in(ini_path);
    if (!in.is_open()) {
        err_out = "Не удалось открыть " + ini_path;
        return cfg;
    }

    std::string line;
    bool in_game_section = false;
    OcProfile cur;

    auto flush_cur = [&]() {
        if (in_game_section && is_valid_tid(cur.tid)) {
            if (cur.display_name.empty()) {
                std::string looked = db.lookup(cur.tid);
                cur.display_name = looked.empty() ? cur.tid : looked;
            }
            cfg.profiles.push_back(cur);
        }
        cur = OcProfile{};
        in_game_section = false;
    };

    std::string last_comment;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        std::string t = trim_copy(line);

        if (t.size() >= 3 && t.front() == '[' && t.back() == ']') {
            std::string sec = t.substr(1, t.size() - 2);
            if (is_valid_tid(sec)) {
                flush_cur();
                in_game_section = true;
                cur.tid = upper_hex(sec);
                std::string looked = db.lookup(cur.tid);
                if (!looked.empty()) {
                    cur.display_name = looked;
                } else if (!last_comment.empty()) {
                    cur.display_name = last_comment;
                } else {
                    cur.display_name = cur.tid;
                }
                last_comment.clear();
                continue;
            } else {
                flush_cur();
                in_game_section = false;
                last_comment.clear();
                cfg.header_lines.push_back(line);
                continue;
            }
        }

        if (in_game_section) {
            if (t.empty() || t[0] == ';' || t[0] == '#') continue;
            size_t eq = t.find('=');
            if (eq != std::string::npos) {
                std::string k = trim_copy(t.substr(0, eq));
                int v = std::atoi(trim_copy(t.substr(eq + 1)).c_str());
                set_profile_kv(cur, k, v);
            }
        } else {
            if (!t.empty() && (t[0] == ';' || t[0] == '#')) {
                std::string c = trim_copy(t.substr(1));
                if (!c.empty() && c.find("===") == std::string::npos && c.rfind("---", 0) != 0) {
                    last_comment = c;
                }
            } else if (!t.empty()) {
                last_comment.clear();
            }
            cfg.header_lines.push_back(line);
        }
    }
    flush_cur();
    return cfg;
}

bool save_oc_config(const std::string& ini_path, const OcConfig& cfg, std::string& err_out) {
    err_out.clear();
    std::error_code ec;
    fs::create_directories(fs::path(ini_path).parent_path(), ec);

    std::ofstream out(ini_path, std::ios::binary | std::ios::trunc);
    if (!out.is_open()) {
        err_out = "Не удалось записать " + ini_path;
        return false;
    }

    for (const auto& h : cfg.header_lines) {
        out << h << '\n';
    }
    if (!cfg.header_lines.empty() && !cfg.header_lines.back().empty()) {
        out << '\n';
    }

    for (const auto& p : cfg.profiles) {
        if (!is_valid_tid(p.tid)) continue;
        if (!p.display_name.empty() && p.display_name != p.tid) {
            out << "; " << p.display_name << '\n';
        }
        out << '[' << upper_hex(p.tid) << "]\n";
        write_kv_if_nonzero(out, "handheld_cpu", p.handheld_cpu);
        write_kv_if_nonzero(out, "handheld_gpu", p.handheld_gpu);
        write_kv_if_nonzero(out, "handheld_mem", p.handheld_mem);
        write_kv_if_nonzero(out, "handheld_charging_cpu", p.handheld_charging_cpu);
        write_kv_if_nonzero(out, "handheld_charging_gpu", p.handheld_charging_gpu);
        write_kv_if_nonzero(out, "handheld_charging_mem", p.handheld_charging_mem);
        write_kv_if_nonzero(out, "handheld_charging_official_cpu", p.handheld_charging_official_cpu);
        write_kv_if_nonzero(out, "handheld_charging_official_gpu", p.handheld_charging_official_gpu);
        write_kv_if_nonzero(out, "handheld_charging_official_mem", p.handheld_charging_official_mem);
        write_kv_if_nonzero(out, "docked_cpu", p.docked_cpu);
        write_kv_if_nonzero(out, "docked_gpu", p.docked_gpu);
        write_kv_if_nonzero(out, "docked_mem", p.docked_mem);
        out << '\n';
    }

    return out.good();
}

} // namespace switchkit
