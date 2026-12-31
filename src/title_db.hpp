#pragma once

#include <cstddef>
#include <string>
#include <unordered_map>

namespace switchkit {

std::string upper_hex(const std::string& s);
bool is_valid_tid(const std::string& s);

class TitleDB {
public:
    TitleDB();

    std::string lookup(const std::string& tid) const;
    size_t size() const { return entries_.size(); }

    bool load_cache(const std::string& tsv_path);
    bool save_cache(const std::string& tsv_path) const;
    size_t parse_titledb_json_file(const std::string& json_path);
    bool update_from_network(const std::string& cache_path, std::string& err_out);

private:
    void seed_builtin();
    std::unordered_map<std::string, std::string> entries_;
};

std::string default_titledb_cache_path();

} // namespace switchkit
