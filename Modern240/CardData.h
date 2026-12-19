#pragma once
#include <charconv>
#include <string>
#include <string_view>
#include <vector>

namespace tb240 {
struct Card {
    std::string endpoint, title, map;
    unsigned int ip{};
    unsigned short port{};
    int players{}, capacity{}, ping = -1;
};

inline bool number(std::string_view field, int limit, int& value) {
    if (field.empty() || field.size() > 5 || (field.size() > 1 && field.front() == '0') ||
        field.front() < '0' || field.front() > '9') return false;
    const char* end = field.data() + field.size();
    const auto result = std::from_chars(field.data(), end, value);
    return result.ec == std::errc{} && result.ptr == end && value >= 0 && value <= limit;
}

inline bool endpoint(std::string_view text, Card& row) {
    int octet[4]{};
    auto rest = text;
    for (int i = 0; i < 4; ++i) {
        const auto pos = rest.find(i == 3 ? ':' : '.');
        if (pos == std::string_view::npos || !number(rest.substr(0, pos), 255, octet[i])) return false;
        rest.remove_prefix(pos + 1);
    }
    const unsigned int a = octet[0], b = octet[1], c = octet[2];
    if (!a || a == 10 || a == 127 || a >= 224 || (a == 100 && b >= 64 && b <= 127) ||
        (a == 169 && b == 254) || (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && (b == 168 || (!b && (!c || c == 2)) || (b == 88 && c == 99))) ||
        (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) ||
        (a == 203 && !b && c == 113)) return false;
    int port = 0;
    if (!number(rest, 65535, port) || !port) return false;
    row.endpoint.assign(text);
    row.ip = (a << 24) | (b << 16) | (c << 8) | static_cast<unsigned int>(octet[3]);
    row.port = static_cast<unsigned short>(port);
    return true;
}

// Only the first field can become a connection target. Commit complete snapshots only.
inline bool parse(std::string_view data, std::vector<Card>& current) {
    if (data.empty() || data.size() > 8184) return false;
    std::vector<Card> next;
    while (!data.empty()) {
        auto end = data.find('\n');
        if (end == std::string_view::npos || end > 512 || next.size() == 4) return false;
        auto line = data.substr(0, end);
        data.remove_prefix(end + 1);
        std::string_view fields[6]{};
        for (int i = 0; i < 5; ++i) {
            auto tab = line.find('\t');
            if (tab == std::string_view::npos) return false;
            fields[i] = line.substr(0, tab);
            line.remove_prefix(tab + 1);
        }
        fields[5] = line;
        for (auto field : fields)
            for (unsigned char ch : field) if (ch < 32 || ch == 127) return false;
        Card row;
        if (!endpoint(fields[0], row) || !number(fields[1], 255, row.players) ||
            !number(fields[2], 255, row.capacity) || row.players > row.capacity ||
            (fields[3] != "-1" && !number(fields[3], 99999, row.ping)) ||
            (row.capacity == 0) != (row.ping == -1)) return false;
        for (const auto& prior : next) if (row.endpoint == prior.endpoint) return false;
        row.title = fields[4];
        row.map = fields[5];
        next.push_back(std::move(row));
    }
    current.swap(next);
    return true;
}
}
