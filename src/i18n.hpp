#pragma once

namespace switchkit {

enum class Lang {
    Ru,
    En,
};

inline const char* tr(Lang lang, const char* ru, const char* en) {
    return (lang == Lang::Ru) ? ru : en;
}

} // namespace switchkit
