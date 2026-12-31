#include "title_db.hpp"

#include <cctype>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <spawn.h>
#include <sstream>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>

extern char** environ;

namespace fs = std::filesystem;

namespace switchkit {

std::string upper_hex(const std::string& s) {
    std::string out = s;
    for (char& c : out) {
        c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    }
    return out;
}

bool is_valid_tid(const std::string& s) {
    if (s.size() != 16) return false;
    for (unsigned char c : s) {
        if (!std::isxdigit(c)) return false;
    }
    return true;
}

std::string default_titledb_cache_path() {
    const char* home = std::getenv("HOME");
    std::string base = home ? std::string(home) : "/tmp";
    return base + "/Library/Application Support/SwitchKit/titles.tsv";
}

namespace {

int run_spawn(const char* exe, const std::vector<std::string>& args) {
    std::vector<char*> argv;
    argv.reserve(args.size() + 2);
    argv.push_back(const_cast<char*>(exe));
    for (const auto& a : args) {
        argv.push_back(const_cast<char*>(a.c_str()));
    }
    argv.push_back(nullptr);

    pid_t pid = 0;
    int rc = posix_spawn(&pid, exe, nullptr, nullptr, argv.data(), environ);
    if (rc != 0) return -1;

    int status = 0;
    if (waitpid(pid, &status, 0) < 0) return -1;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    return -1;
}

std::string sanitize_title(std::string s) {
    for (char& c : s) {
        if (c == '\t' || c == '\r' || c == '\n') c = ' ';
    }
    size_t a = s.find_first_not_of(' ');
    if (a == std::string::npos) return {};
    size_t b = s.find_last_not_of(' ');
    return s.substr(a, b - a + 1);
}

bool parse_json_string(const std::string& buf, size_t& pos, std::string& out) {
    if (pos >= buf.size() || buf[pos] != '"') return false;
    ++pos;
    out.clear();
    while (pos < buf.size()) {
        char c = buf[pos++];
        if (c == '"') return true;
        if (c == '\\' && pos < buf.size()) {
            char esc = buf[pos++];
            switch (esc) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case '/': out.push_back('/'); break;
                case 'b': out.push_back('\b'); break;
                case 'f': out.push_back('\f'); break;
                case 'n': out.push_back(' '); break;
                case 'r': break;
                case 't': out.push_back(' '); break;
                case 'u':
                    if (pos + 4 <= buf.size()) {
                        unsigned int cp = 0;
                        std::istringstream iss(buf.substr(pos, 4));
                        if (iss >> std::hex >> cp) {
                            if (cp < 0x80) {
                                out.push_back(static_cast<char>(cp));
                            } else if (cp < 0x800) {
                                out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
                                out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
                            } else {
                                out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
                                out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
                                out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
                            }
                        }
                        pos += 4;
                    }
                    break;
                default:
                    out.push_back(esc);
                    break;
            }
        } else {
            out.push_back(c);
        }
    }
    return false;
}

} // namespace

TitleDB::TitleDB() {
    seed_builtin();
}

void TitleDB::seed_builtin() {
    static const struct {
        const char* tid;
        const char* name;
    } kSeed[] = {
        {"01009AA000FAA000", "Sonic Mania"},
        {"0100AD10102B2000", "BioShock Remastered"},
        {"0100B04011742000", "Monster Hunter Rise"},
        {"0100000000010000", "Super Mario Odyssey"},
        {"01007EF00011E000", "The Legend of Zelda: Breath of the Wild"},
        {"0100F2C0115B6000", "The Legend of Zelda: Tears of the Kingdom"},
        {"0100E65002BB8000", "Stardew Valley"},
        {"01006F8002326000", "Animal Crossing: New Horizons"},
        {"01007820196A6000", "Red Dead Redemption"},
        {"01000A10041EA000", "The Elder Scrolls V: Skyrim"},
        {"0100F43008C44000", "Super Mario Bros. Wonder"},
        {"0100152000022000", "Mario Kart 8 Deluxe"},
        {"01006A800016E000", "Super Smash Bros. Ultimate"},
        {"0100BAE021B70000", "Gran Turismo 4 Revisited"},
        {"010013C00E930000", "Resident Evil Revelations 2"},
        {"010018E011D92000", "Pokemon Legends: Arceus"},
        {"0100D2F00D5C0000", "Cuphead"},
        {"010065D018172000", "Sonic Frontiers"},
        {"0100A5C00D162000", "Terraria"},
        {"010030D005AE6000", "Hollow Knight"},
        {"010024701DC2E000", "Balatro"},
        {"0100D1501ABAE000", "Persona 5 Royal"},
        {"0100F28011892000", "The Witcher 3: Wild Hunt"},
        {"0100965017338000", "Fallout 3 (Megaton)"},
        {"0100AE800C9C6000", "Minecraft"},
        {"4200000000005350", "sys-switchproxy"},
        {"0100000000000352", "emuiibo"},
        {"420000000007E51A", "Tesla Menu"},
        {"00FF0000636C6BFF", "sys-clk"},
        {"420000000000000E", "sys-ftpd-light"},
        {"420000000000000B", "sys-con"},
        {"0100000000000FAF", "Hekate Toolbox"},
        {"010000000000BD00", "MissionControl"},
        {"010000000000D609", "SysDVR"},
        {"4200000000000010", "ldn_mitm"},
    };
    for (const auto& item : kSeed) {
        entries_[item.tid] = item.name;
    }
}

std::string TitleDB::lookup(const std::string& tid) const {
    auto it = entries_.find(upper_hex(tid));
    if (it != entries_.end()) return it->second;
    return {};
}

bool TitleDB::load_cache(const std::string& tsv_path) {
    std::ifstream in(tsv_path);
    if (!in.is_open()) return false;
    std::string line;
    size_t loaded = 0;
    while (std::getline(in, line)) {
        size_t tab = line.find('\t');
        if (tab == std::string::npos) continue;
        std::string tid = upper_hex(line.substr(0, tab));
        std::string name = sanitize_title(line.substr(tab + 1));
        if (is_valid_tid(tid) && !name.empty()) {
            entries_[tid] = name;
            ++loaded;
        }
    }
    return loaded > 0;
}

bool TitleDB::save_cache(const std::string& tsv_path) const {
    std::error_code ec;
    fs::create_directories(fs::path(tsv_path).parent_path(), ec);
    std::ofstream out(tsv_path, std::ios::trunc);
    if (!out.is_open()) return false;
    for (const auto& [tid, name] : entries_) {
        out << tid << '\t' << name << '\n';
    }
    return out.good();
}

size_t TitleDB::parse_titledb_json_file(const std::string& json_path) {
    std::ifstream in(json_path, std::ios::binary);
    if (!in.is_open()) return 0;

    in.seekg(0, std::ios::end);
    std::streamoff sz = in.tellg();
    if (sz <= 0 || sz > 256 * 1024 * 1024) return 0;
    in.seekg(0, std::ios::beg);

    std::string buf(static_cast<size_t>(sz), '\0');
    in.read(buf.data(), sz);

    // Stream through top-level objects looking for "id":"<16hex>" and "name":"..."
    size_t added = 0;
    int depth = 0;
    std::string cur_id;
    std::string cur_name;
    size_t pos = 0;

    while (pos < buf.size()) {
        char c = buf[pos];
        if (c == '"') {
            std::string key;
            if (!parse_json_string(buf, pos, key)) break;
            size_t p = pos;
            while (p < buf.size() && std::isspace(static_cast<unsigned char>(buf[p]))) ++p;
            if (p < buf.size() && buf[p] == ':') {
                ++p;
                while (p < buf.size() && std::isspace(static_cast<unsigned char>(buf[p]))) ++p;
                if (depth == 2 && (key == "id" || key == "name") && p < buf.size() && buf[p] == '"') {
                    std::string val;
                    if (parse_json_string(buf, p, val)) {
                        if (key == "id" && is_valid_tid(val)) {
                            cur_id = upper_hex(val);
                        } else if (key == "name") {
                            cur_name = sanitize_title(val);
                        }
                        if (!cur_id.empty() && !cur_name.empty()) {
                            entries_[cur_id] = cur_name;
                            ++added;
                        }
                        pos = p;
                        continue;
                    }
                }
            }
            continue;
        }
        if (c == '{') {
            ++depth;
            if (depth == 2) {
                cur_id.clear();
                cur_name.clear();
            }
        } else if (c == '}') {
            if (depth == 2) {
                cur_id.clear();
                cur_name.clear();
            }
            if (depth > 0) --depth;
        }
        ++pos;
    }
    return added;
}

bool TitleDB::update_from_network(const std::string& cache_path, std::string& err_out) {
    err_out.clear();
    std::string tmp_json = "/tmp/switchkit_titledb_" + std::to_string(getpid()) + ".json";
    int rc = run_spawn("/usr/bin/curl", {
        "-fsSL",
        "--connect-timeout", "10",
        "--max-time", "60",
        "-o", tmp_json,
        "https://raw.githubusercontent.com/blawar/titledb/master/US.en.json",
    });

    std::error_code ec;
    if (rc != 0) {
        fs::remove(tmp_json, ec);
        err_out = "Не удалось скачать TitleDB (curl код " + std::to_string(rc) + ")";
        return false;
    }

    size_t parsed = parse_titledb_json_file(tmp_json);
    fs::remove(tmp_json, ec);
    if (parsed == 0) {
        err_out = "Загружен пустой или некорректный JSON TitleDB";
        return false;
    }

    seed_builtin();
    if (!save_cache(cache_path)) {
        err_out = "Не удалось сохранить кэш " + cache_path;
        return false;
    }
    return true;
}

} // namespace switchkit
