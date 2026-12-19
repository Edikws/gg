"""Offline Linux checks for Modern 2.5.0 using g++ 13+ and the actual patch."""
from contextlib import closing
import json
import os
from pathlib import Path
import runpy
import time
from unittest.mock import patch
import subprocess
import tempfile
import unittest


def harness():
    patch = Path(__file__).with_name("modern-250.patch").read_text(encoding="utf8")
    code = "\n".join(line[1:] for line in patch.splitlines()
                     if line.startswith("+") and not line.startswith("+++ "))

    def block(start, stop):
        first = code.index(start)
        return code[first:code.index(stop, first)]

    # Supply only the CRT and game interfaces used by the extracted code.
    return r'''
#include <cassert>
#include <cstdio>
#include <format>
#include <vector>
int _wgetenv_s(size_t *n, wchar_t *path, size_t, const wchar_t *) {
    *n = 2; *path = L'x'; return 0;
}
int _wfopen_s(FILE **f, const wchar_t *, const wchar_t *) {
    *f = fopen("events.tsv","ab"); return !*f;
}
''' + code[code.rindex("#pragma once") + len("#pragma once"):] + block(
        "struct TBEntry", "static std::string TBFetch();") + r'''
struct Slot {
    std::string address;
    unsigned ip = 0;
    unsigned short port = 0;
    void Reset() { address.clear(); ip = port = 0; }
    void prepare(const std::string& target) {
''' + block("        if (address != target)", "        if (now < next)") + r'''
    }
} tbDetails[4];
struct servernetadr_t {
    unsigned ip, port;
    void Init(unsigned i, unsigned p, unsigned) { ip=i; port=p; }
    unsigned GetIP() { return ip; }
    unsigned GetConnectionPort() { return port; }
    std::string GetConnectionAddressString() { return tbtrace::endpoint(ip,port); }
};
enum class GuiConnectionSource { ServersInternet, ServersFavorites, ServersHistory, GameMenu };
struct Native {
''' + block('    void SetLastConnectionInfo(', '\n') + r'''
} native;
Native& GameUINext() { return native; }
using CGameUINext = Native;
''' + block("void CGameUINext::SetLastConnectionInfo", "\n") + r''' {
    assert(connection_source == GuiConnectionSource::GameMenu && !*sq_map);
''' + block("    if (address.GetIP()", '    TB250_STEP("next.listen")') + r'''
}
struct Mock {
    std::string cmd;
    void pfnClientCmd(const char* s) { cmd = s; }
    const char* pfnGetCvarString(const char*) { return "test"; }
    void ActivateServerBrowser() { assert(false); }
} game, *engine = &game;
Mock& GameUI() { return game; }
void click(int id_) {
''' + block("        const int row = id_", "    void Paint() override") + r'''
void bindEngine(int IP, int port) {
''' + block("    const unsigned net=", "    tbtrace::onDisconnect();") + r'''
}
int main() {
    for (auto bad : {"0.0.0.0:1","224.0.0.1:1","1.2.256.4:1","1.02.3.4:1","1.2.3:1",
                     "1.2.3.4:0","1.2.3.4:65536","1.2.3.4:1;quit","1.2.3.4:1 extra"}) {
        assert(!TBValid(bad));
        assert(TBParse(std::string("192.0.2.1:27015\n") + bad).empty());
    }
    tbList = TBParse("\xEF\xBB\xBF" "192.0.2.1:27015\r\n192.0.2.2:27016\n");
    assert(tbList.size()==2);
    click(0);
    assert(game.cmd.empty()); // stale or uninitialized slot
    for (int i=0; i<2; ++i) {
        tbDetails[i].prepare(tbList[i].endpoint);
        click(i ? 5 : 0);
        assert(game.cmd == "connect " + tbList[i].endpoint + "\n");
        tbtrace::onDisconnect(); // engine reset before binding
        bindEngine(i ? 0x020200c0 : 0x010200c0, 27015+i);
        tbtrace::playing("maps/test.bsp","test");
        tbtrace::playing("maps/test.bsp","test");
        tbtrace::onDisconnect();
    }
}
'''


class MenuTest(unittest.TestCase):
    def test_parser_buttons_and_trace(self):
        with tempfile.TemporaryDirectory() as d:
            subprocess.run(["g++", "-std=c++23", "-Wall", "-Wextra", "-Werror",
                            "-x", "c++", "-", "-o", "check"], cwd=d,
                           input=harness(), text=True, check=True)
            subprocess.run(["./check"], cwd=d, check=True)
            rows = Path(d, "events.tsv").read_text().splitlines()
            self.assertEqual([r.split("\t")[1:4] for r in rows], [
                [event, server, source]
                for server, source in [("192.0.2.1:27015", "quick"), ("192.0.2.2:27016", "card")]
                for event in ("attempt", "engine", "joined", "leave")
            ])
        self.check_joint_history(rows)

    def check_joint_history(self, rows):
        # No live requests. Route the real trace through the collector's parser,
        # in-memory SQLite, the bridge and the JavaScript used by the admin panel.
        here = Path(__file__).resolve().parent
        old_mask = os.umask(0o077)
        try:
            collector = runpy.run_path(str(here / "tbservice.py"))
            joint = runpy.run_path(str(here / "tb-unified.py"))
            updates = runpy.run_path(str(here / "tb-updates.py"))
            base = updates["load_base"]()
            rendered = joint["render"](base, updates["render"](base, "0"*64))
            bridge = {"__name__": "test"}
            exec(rendered["bridge"], bridge)
        finally:
            os.umask(old_mask)
        # Documentation IPs are rejected by the collector. Use routable data
        # in the fixture only, never send packets or open a socket.
        fixture = [line.replace("192.0.2.", "1.1.1.") for line in rows]
        data = dict(session="2"*32, uid="11111111-1111-1111-1111-111111111111",
                    start=0, lines=fixture, build="ABCDEF0123456789")
        with patch.dict(os.environ, TB_DB=":memory:"), closing(collector["db"]()) as db:
            for _ in range(2):
                collector["ingest"](db, "a"*64, data)
            games = bridge["snapshot"](db, int(time.time()))["games"]
        self.assertEqual(len(games), 2)
        script = joint["CORE"] + joint["LOAD"].split("async function jointLoad")[0]
        script += "const games=" + json.dumps(games) + ";\n"
        script += """
const assert = require("node:assert/strict");
const attempts = games.map(jointAttempt);
const mirror = {...attempts[0],client:'nextclient',source:'menu',build:''};
const group = mergedSessions(attempts,[mirror]);
assert.equal(group.merged,1);
assert.equal(new Set(group.rows.map(r=>r.key)).size,1);
assert.deepEqual(group.rows.map(r=>r.source).sort(),['card','quick']);
assert.ok(group.rows.every(r=>r.ok && r.build==='ABCDEF0123456789'));
"""
        subprocess.run(["node", "-"], input=script, text=True, check=True)


if __name__ == "__main__":
    unittest.main()
