#include "CardData.h"
#include <cassert>
#include <iostream>

int main() {
    std::vector<tb240::Card> rows;
    const std::string first = "91.211.118.106:27015\t7\t32\t22\tТест\tzm_snow\n";
    const std::string second = "57.128.252.192:27015\t0\t0\t-1\t\t\n";
    const std::string third = "57.128.252.192:27016\t31\t32\t40\tPublic\tde_dust2\n";
    const std::string last = "57.128.252.192:27018\t0\t32\t3\tClassic\thns_map\n";
    assert(tb240::parse(first + second + third + last, rows));
    assert(rows.size() == 4 && rows[0].title == "Тест" && rows[0].ip == 0x5bd3766a);
    assert(rows[1].capacity == 0 && rows[1].ping == -1);
    assert(rows[2].players == 31 && rows[2].port == 27016 && rows[1].ip == rows[2].ip);
    for (const auto* target : {"", "012.1.2.3:5", "127.0.0.1:50", "0.0.0.0:1", "10.255.1.10:1",
            "100.64.1.2:4", "172.16.1.2:1", "169.254.169.254:80", "192.168.1.1:1", "224.1.2.3:3",
            "192.0.2.1:1", "203.0.113.1:1", "1.2.3.4:0", "1.2.3.4:65536", "1.2.3.4:1;quit",
            "1.2.3.4:1\nquit", "1.2.3:1", "1.2.3.4: 1", "1.2.3.256:2", "5.6.7.8:02"}) {
        assert(!tb240::parse(first + target + "\t0\t0\t-1\t\t\n", rows));
        assert(rows.size() == 4 && rows[0].players == 7);
    }
    for (size_t i = 0; i < first.size(); ++i) assert(!tb240::parse(first.substr(0, i), rows));
    assert(!tb240::parse(first + first, rows));
    assert(!tb240::parse(first + second + third + last + "8.8.8.8:1\t0\t0\t-1\t\t\n", rows));
    assert(!tb240::parse("1.2.3.4:1\t30\t1\t0\tMap\tmap\n", rows));
    assert(!tb240::parse("1.2.3.4:1\t0\t0\t0\tMap\tmap\n", rows));
    assert(!tb240::parse("1.2.3.4:1\t0\t1\t-1\tMap\tmap\n", rows));
    assert(!tb240::parse("1.2.3.4:1\t0\t32\t2\t" + std::string(800, 'a') + "\tmap\n", rows));
    assert(!tb240::parse("1.2.3.4:1\t0\t32\t2\t" + std::string(1, '\0') + "\tmap\n", rows));
    assert(!tb240::parse(std::string(9000, 'a'), rows));
    assert(rows.size() == 4 && rows[0].endpoint == "91.211.118.106:27015");
    assert(tb240::parse(last, rows) && rows.size() == 1 && rows[0].port == 27018);
    std::cout << "[OK] Modern card addresses, UTF-8, counts and interrupted updates.\n";
}
