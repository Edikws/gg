// Included after the upstream VGUI implementation to confine Windows macros here.
#include <Windows.h>
#include <cstring>
namespace {
static std::wstring TBObjectName(const wchar_t* variable, std::wstring_view prefix)
{
    wchar_t value[96]{};
    const DWORD len = GetEnvironmentVariableW(variable, value, 96);
    if (len != prefix.size() + 32 || len >= 96) return {};
    std::wstring_view name(value, len);
    if (!name.starts_with(prefix) || name.find_first_not_of(L"0123456789abcdef", prefix.size()) != name.npos)
        return {};
    return std::wstring(name);
}

// Read a single bounded frame from this launcher's per-game, read-only view.
// During a write keep the previous frame. Never wait on the launcher or a network request.
static std::string TBReadCards()
{
    const auto key = TBObjectName(L"TB240_CARDS", L"Local\\TB240Cards");
    if (key.empty()) return {};
    HANDLE mapping = OpenFileMappingW(FILE_MAP_READ, FALSE, key.c_str());
    if (!mapping) return {};
    auto* words = static_cast<const volatile DWORD*>(MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 8192));
    CloseHandle(mapping);
    if (!words) return {};
    char data[8184];
    const DWORD before = words[0];
    MemoryBarrier();
    const DWORD length = words[1];
    bool valid = before != 0 && !(before & 1u) && length && length <= sizeof(data);
    if (valid) {
        std::memcpy(data, const_cast<const DWORD*>(words + 2), length);
        MemoryBarrier();
        valid = words[0] == before;
    }
    UnmapViewOfFile(const_cast<const DWORD*>(words));
    return valid ? std::string(data, length) : std::string();
}

// The installer listens only during the first start. This signal carries no player data.
static void TBFirstPaint()
{
    static bool signalled = false;
    if (signalled) return;
    signalled = true;
    auto eventName = TBObjectName(L"TB240_READY", L"Local\\TB240Ready");
    if (eventName.empty()) return;
    HANDLE ready = OpenEventW(EVENT_MODIFY_STATE, FALSE, eventName.c_str());
    if (!ready) return;
    SetEvent(ready);
    CloseHandle(ready);
}

static std::wstring TBText(const char* text)
{
    if (!text || !*text) return {};
    wchar_t buffer[512]{};
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, buffer, 512))
        if (!MultiByteToWideChar(1251, 0, text, -1, buffer, 512)) return {};
    std::wstring result;
    for (wchar_t ch : buffer)
    {
        if (!ch || result.size() >= 80) break;
        if (ch >= 32 && ch != 127 && !(ch >= 0x202a && ch <= 0x202e) && !(ch >= 0xd800 && ch <= 0xdfff))
            result.push_back(ch);
    }
    return result;
}
}
