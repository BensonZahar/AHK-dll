/*
 * AHK.dll — один файл для HASSLE 2 (ПК): сам загружается игрой, без version.dll.
 *
 * КАК ГРУЗИТСЯ. Это прокси-библиотека DirectSound: exe игры импортирует DSOUND.dll (по ординалам
 * 1, 3, 6, 8, 11, 12), поэтому, если лежать в Binaries\Win64 под именем  dsound.dll , игра загрузит нас
 * вместо системной. Все 12 экспортов пересылаются настоящей dsound.dll из System32 с теми же ординалами.
 * В репозитории файл называется AHK.dll, на диск установщик кладёт его как dsound.dll.
 *
 * ЧТО ДЕЛАЕТ.
 *  1) UE4SS: режим A — своего нет, берём встроенный (ресурсы, см. ahk.rc), раскладываем в Win64\AHK\ и грузим;
 *     режим B — UE4SS уже стоит (Win64\ue4ss\UE4SS.dll или Win64\UE4SS.dll): второй НЕ грузим, кладём TestCar
 *     в Mods существующего.
 *  2) Канал команд для меню АХК «Банда»: слушает 127.0.0.1:17781..17790 (HTTP). Меню шлёт GET /tcar?c=<команда>;
 *     команда проверяется по белому списку (cmd.h) и дописывается в %TEMP%\tcar_chat.txt — оттуда её читает мод
 *     TestCar. GET /ping отвечает "ahk". Чат игры и version.dll не нужны.
 *
 * Лог: %TEMP%\ahk_dll.log
 * Сборка: rc /nologo /fo ahk.res ahk.rc  &&  cl /nologo /utf-8 /LD /O2 /MT /W3 ahk.c ahk.res /Fe:AHK.dll /link /MACHINE:X64 ws2_32.lib cabinet.lib
 *         (перед этим pack.c должен сжать UE4SS.dll в ue4ss.lzms — см. build.bat)
 */
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <compressapi.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>
#include <stdlib.h>
#include "cmd.h"

#ifdef _MSC_VER
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "cabinet.lib")
#endif

/* ── пересылка экспортов настоящей dsound.dll (ординалы как у системной) ── */
#ifdef _MSC_VER
#define FWD(n, o) __pragma(comment(linker, "/EXPORT:" #n "=C:\\Windows\\System32\\dsound." #n ",@" #o))
#else
#define FWD(n, o)   /* mingw (только проверка компиляции) — пересылки задаёт MSVC-сборка */
#endif
FWD(DirectSoundCreate, 1)
FWD(DirectSoundEnumerateA, 2)
FWD(DirectSoundEnumerateW, 3)
FWD(DllCanUnloadNow, 4)
FWD(DllGetClassObject, 5)
FWD(DirectSoundCaptureCreate, 6)
FWD(DirectSoundCaptureEnumerateA, 7)
FWD(DirectSoundCaptureEnumerateW, 8)
FWD(GetDeviceID, 9)
FWD(DirectSoundFullDuplexCreate, 10)
FWD(DirectSoundCreate8, 11)
FWD(DirectSoundCaptureCreate8, 12)

/* метка, по которой установщик отличает нашу dsound.dll от чужой */
__declspec(dllexport) const char AHK_PROXY_MARK[] = "AHK-PROXY-v1";

static HMODULE g_self = NULL;

static void alog(const char *fmt, ...)
{
    wchar_t dir[MAX_PATH], path[MAX_PATH + 32];
    char line[500];
    int n;
    va_list ap;
    HANDLE h;
    DWORD w;
    if (GetEnvironmentVariableW(L"TEMP", dir, MAX_PATH) == 0) return;
    _snwprintf(path, MAX_PATH + 31, L"%ls\\ahk_dll.log", dir);
    va_start(ap, fmt);
    n = vsnprintf(line, sizeof(line) - 2, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if (n > (int)sizeof(line) - 3) n = (int)sizeof(line) - 3;
    line[n++] = '\n';
    h = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return;
    WriteFile(h, line, (DWORD)n, &w, NULL);
    CloseHandle(h);
}

static const void *get_res(const wchar_t *name, DWORD *len)
{
    HRSRC r = FindResourceW(g_self, name, MAKEINTRESOURCEW(10));
    HGLOBAL g;
    if (!r) return NULL;
    g = LoadResource(g_self, r);
    if (!g) return NULL;
    *len = SizeofResource(g_self, r);
    return LockResource(g);
}

static int file_exists(const wchar_t *p)
{
    DWORD a = GetFileAttributesW(p);
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

/* создаёт все каталоги пути до последнего «\» включительно */
static void make_dirs(const wchar_t *file)
{
    wchar_t tmp[MAX_PATH + 64];
    size_t i, n = wcslen(file);
    if (n >= MAX_PATH + 63) return;
    wcscpy(tmp, file);
    for (i = 3; i < n; i++) {
        if (tmp[i] == L'\\') { tmp[i] = 0; CreateDirectoryW(tmp, NULL); tmp[i] = L'\\'; }
    }
}

/* пишет файл, если его нет или он отличается (для крупных — по размеру); 1 — файл актуален */
static int deploy(const wchar_t *path, const void *data, DWORD len)
{
    HANDLE h;
    make_dirs(path);
    h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h != INVALID_HANDLE_VALUE) {
        DWORD sz = GetFileSize(h, NULL), got = 0;
        int same = 0;
        if (sz == len) {
            if (len > (1u << 20) || len == 0) same = 1;
            else {
                unsigned char *buf = (unsigned char *)HeapAlloc(GetProcessHeap(), 0, len);
                if (buf) {
                    if (ReadFile(h, buf, len, &got, NULL) && got == len && memcmp(buf, data, len) == 0) same = 1;
                    HeapFree(GetProcessHeap(), 0, buf);
                }
            }
        }
        CloseHandle(h);
        if (same) return 1;
    }
    h = CreateFileW(path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) { alog("не записан %ls (err %lu)", path, GetLastError()); return 0; }
    {
        DWORD w = 0;
        int ok = (len == 0) || (WriteFile(h, data, len, &w, NULL) && w == len);
        CloseHandle(h);
        if (!ok) alog("ошибка записи %ls", path);
        return ok;
    }
}

static int deploy_res(const wchar_t *dir, const wchar_t *rel, const wchar_t *resname)
{
    wchar_t p[MAX_PATH + 64];
    DWORD len = 0;
    const void *d = get_res(resname, &len);
    if (!d) { alog("ресурс %ls не найден", resname); return 0; }
    _snwprintf(p, MAX_PATH + 63, L"%ls\\%ls", dir, rel);
    p[MAX_PATH + 63] = 0;
    return deploy(p, d, len);
}

/* UE4SS.dll лежит в ресурсах сжатой (LZMS, см. pack.c). Распаковываем, только если на диске нет файла
   нужного размера, поэтому обычный запуск игры на распаковку время не тратит. */
static int deploy_packed(const wchar_t *dir, const wchar_t *rel, const wchar_t *resname)
{
    wchar_t p[MAX_PATH + 64];
    DWORD len = 0;
    SIZE_T full = 0, got = 0;
    void *out = NULL;
    int ok = 0;
    DECOMPRESSOR_HANDLE dec = NULL;
    WIN32_FILE_ATTRIBUTE_DATA fa;
    const void *d = get_res(resname, &len);
    if (!d) { alog("ресурс %ls не найден", resname); return 0; }
    _snwprintf(p, MAX_PATH + 63, L"%ls\\%ls", dir, rel);
    p[MAX_PATH + 63] = 0;
    if (!CreateDecompressor(COMPRESS_ALGORITHM_LZMS, NULL, &dec)) { alog("CreateDecompressor: err %lu", GetLastError()); return 0; }

    /* первый вызов без буфера только сообщает исходный размер */
    if (!Decompress(dec, (PVOID)d, len, NULL, 0, &full) && GetLastError() != ERROR_INSUFFICIENT_BUFFER) {
        alog("ресурс %ls повреждён (err %lu)", resname, GetLastError());
    } else if (GetFileAttributesExW(p, GetFileExInfoStandard, &fa) && fa.nFileSizeHigh == 0 && fa.nFileSizeLow == full) {
        ok = 1;
    } else if (!(out = HeapAlloc(GetProcessHeap(), 0, full))) {
        alog("нет памяти для распаковки %ls", resname);
    } else if (!Decompress(dec, (PVOID)d, len, out, full, &got) || got != full) {
        alog("распаковка %ls не удалась (err %lu)", resname, GetLastError());
    } else {
        ok = deploy(p, out, (DWORD)full);
    }
    if (out) HeapFree(GetProcessHeap(), 0, out);
    CloseDecompressor(dec);
    return ok;
}

/* TestCar + enabled.txt в указанную папку Mods */
static int deploy_testcar(const wchar_t *mods)
{
    wchar_t p[MAX_PATH + 64];
    int ok = deploy_res(mods, L"TestCar\\Scripts\\main.lua", L"TESTCAR_LUA");
    _snwprintf(p, MAX_PATH + 63, L"%ls\\TestCar\\enabled.txt", mods);
    p[MAX_PATH + 63] = 0;
    deploy(p, "", 0);
    return ok;
}

static DWORD WINAPI worker(LPVOID unused)
{
    wchar_t exe[MAX_PATH], win64[MAX_PATH], a[MAX_PATH + 64], b[MAX_PATH + 64], dir[MAX_PATH + 64], mods[MAX_PATH + 64];
    wchar_t *slash;
    int existing, i;
    HMODULE m;
    (void)unused;
    if (!GetModuleFileNameW(NULL, exe, MAX_PATH)) return 0;
    slash = wcsrchr(exe, L'\\');
    if (!slash) return 0;
    *slash = 0;
    wcscpy(win64, exe);

    _snwprintf(a, MAX_PATH + 63, L"%ls\\ue4ss\\UE4SS.dll", win64);
    _snwprintf(b, MAX_PATH + 63, L"%ls\\UE4SS.dll", win64);
    a[MAX_PATH + 63] = b[MAX_PATH + 63] = 0;
    existing = file_exists(a) || file_exists(b);
    m = GetModuleHandleW(L"UE4SS.dll");
    if (!m && existing) {
        /* UE4SS.dll лежит на диске — но грузится ли он в игру? Без прокси-загрузчика (dwmapi.dll и т.п.) он мёртвый груз.
           Ждём до 6 с: если так и не загрузился — берём встроенный (режим A), а не ждём зря. */
        for (i = 0; i < 60 && !(m = GetModuleHandleW(L"UE4SS.dll")); i++) Sleep(100);
        if (!m) alog("UE4SS.dll лежит на диске, но в игру не загружается (нет загрузчика) — беру встроенный");
    }

    if (m) {
        /* режим B: UE4SS уже работает в игре — подкладываем ему TestCar */
        if (!GetModuleFileNameW(m, dir, MAX_PATH)) return 0;
        slash = wcsrchr(dir, L'\\');
        if (!slash) return 0;
        *slash = 0;
        _snwprintf(mods, MAX_PATH + 63, L"%ls\\Mods", dir);
        mods[MAX_PATH + 63] = 0;
        alog("режим B: найден работающий UE4SS в %ls", dir);
        if (deploy_testcar(mods)) alog("TestCar разложен в %ls (перезапустите игру, если UE4SS уже просканировал Mods)", mods);
        return 0;
    }

    /* режим A: свой UE4SS из ресурсов */
    _snwprintf(dir, MAX_PATH + 63, L"%ls\\AHK", win64);
    dir[MAX_PATH + 63] = 0;
    _snwprintf(mods, MAX_PATH + 63, L"%ls\\Mods", dir);
    mods[MAX_PATH + 63] = 0;
    if (!deploy_packed(dir, L"UE4SS.dll", L"UE4SS_LZMS") ||
        !deploy_res(dir, L"UE4SS-settings.ini", L"UE4SS_INI") ||
        !deploy_res(dir, L"Mods\\mods.txt", L"MODS_TXT") ||
        !deploy_res(dir, L"Mods\\shared\\UEHelpers\\UEHelpers.lua", L"UEHELPERS") ||
        !deploy_testcar(mods)) {
        alog("режим A: не удалось разложить файлы — UE4SS не запущен");
        return 0;
    }
    {
        wchar_t marker[MAX_PATH + 64], dll[MAX_PATH + 64];
        HMODULE u;
        _snwprintf(marker, MAX_PATH + 63, L"%ls\\ahk_managed.txt", dir);
        marker[MAX_PATH + 63] = 0;
        deploy(marker, "AHK.dll", 7);
        _snwprintf(dll, MAX_PATH + 63, L"%ls\\UE4SS.dll", dir);
        dll[MAX_PATH + 63] = 0;
        u = LoadLibraryExW(dll, NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
        if (u) alog("режим A: встроенный UE4SS загружен из %ls", dll);
        else   alog("режим A: LoadLibrary(%ls) не удалась, err %lu", dll, GetLastError());
    }
    return 0;
}

/* ───────────── канал команд: локальный HTTP ───────────── */
static void temp_file(const wchar_t *name, wchar_t *out, size_t cap)
{
    wchar_t dir[MAX_PATH];
    if (GetEnvironmentVariableW(L"TEMP", dir, MAX_PATH) == 0) dir[0] = 0;
    _snwprintf(out, cap - 1, L"%ls\\%ls", dir, name);
    out[cap - 1] = 0;
}

static void append_chat(const char *cmd)
{
    wchar_t path[MAX_PATH + 32];
    char line[64];
    int n;
    HANDLE h;
    DWORD w;
    temp_file(L"tcar_chat.txt", path, MAX_PATH + 32);
    n = _snprintf(line, sizeof(line) - 1, "/tcar %s\n", cmd);
    if (n <= 0) return;
    h = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return;
    WriteFile(h, line, (DWORD)n, &w, NULL);
    CloseHandle(h);
}

static void reply(SOCKET c, const char *status, const char *body)
{
    char buf[512];
    int n = _snprintf(buf, sizeof(buf) - 1,
        "HTTP/1.1 %s\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Private-Network: true\r\n"
        "Access-Control-Allow-Methods: GET, OPTIONS\r\nAccess-Control-Allow-Headers: *\r\n"
        "Content-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
        status, (int)strlen(body), body);
    if (n > 0) send(c, buf, n, 0);
}

static void handle_client(SOCKET c)
{
    char req[1024], cmd[64];
    int n = recv(c, req, sizeof(req) - 1, 0);
    if (n <= 0) return;
    req[n] = 0;
    {
        static volatile LONG logged = 0;
        if (InterlockedIncrement(&logged) <= 40) {
            char first[80];
            int k = 0;
            while (k < 79 && req[k] && req[k] != '\r' && req[k] != '\n') { first[k] = req[k]; k++; }
            first[k] = 0;
            alog("HTTP запрос: %s", first);
        }
    }
    if (!strncmp(req, "OPTIONS ", 8)) { reply(c, "204 No Content", ""); return; }
    if (strncmp(req, "GET ", 4)) { reply(c, "405 Method Not Allowed", "no"); return; }
    if (!strncmp(req + 4, "/ping", 5)) { reply(c, "200 OK", "ahk"); return; }
    if (!strncmp(req + 4, "/tcar?c=", 8)) {
        const char *q = req + 12, *e = q;
        while (*e && *e != ' ' && *e != '&' && *e != '\r' && *e != '\n') e++;
        ahk_url_decode(q, (size_t)(e - q), cmd, sizeof(cmd));
        if (ahk_cmd_allowed(cmd)) { append_chat(cmd); reply(c, "200 OK", "ok"); }
        else { alog("команда отклонена: '%s'", cmd); reply(c, "400 Bad Request", "bad"); }
        return;
    }
    reply(c, "404 Not Found", "no");
}

static DWORD WINAPI client_thread(LPVOID p)
{
    SOCKET c = (SOCKET)(UINT_PTR)p;
    DWORD to = 1500;
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, (const char *)&to, sizeof(to));
    handle_client(c);
    closesocket(c);
    return 0;
}

static DWORD WINAPI http_thread(LPVOID unused)
{
    WSADATA wsa;
    SOCKET s;
    int port, bound = 0;
    struct sockaddr_in a;
    (void)unused;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) { alog("WSAStartup не удался"); return 0; }
    s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) { alog("socket() не удался"); return 0; }
    memset(&a, 0, sizeof(a));
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    for (port = 17781; port <= 17790 && !bound; port++) {
        a.sin_port = htons((u_short)port);
        if (bind(s, (struct sockaddr *)&a, sizeof(a)) == 0) bound = port;
    }
    if (!bound || listen(s, 16) != 0) { alog("HTTP: не удалось занять порт 17781-17790"); closesocket(s); return 0; }
    alog("HTTP-канал команд: 127.0.0.1:%d", bound);
    for (;;) {
        SOCKET c = accept(s, NULL, NULL);
        if (c == INVALID_SOCKET) { Sleep(200); continue; }
        {
            HANDLE t = CreateThread(NULL, 0, client_thread, (LPVOID)(UINT_PTR)c, 0, NULL);
            if (t) CloseHandle(t); else closesocket(c);
        }
    }
    return 0;
}

BOOL APIENTRY DllMain(HMODULE h, DWORD reason, LPVOID reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        wchar_t exe[MAX_PATH];
        size_t len;
        g_self = h;
        DisableThreadLibraryCalls(h);
        GetModuleFileNameW(NULL, exe, MAX_PATH);
        len = wcslen(exe);
        if (len >= 12 && _wcsicmp(exe + len - 12, L"Shipping.exe") == 0) {   /* только в самой игре */
            HANDLE t = CreateThread(NULL, 0, worker, NULL, 0, NULL);
            if (t) CloseHandle(t);
            t = CreateThread(NULL, 0, http_thread, NULL, 0, NULL);
            if (t) CloseHandle(t);
        }
    }
    return TRUE;
}
