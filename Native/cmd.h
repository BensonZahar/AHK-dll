/* Чистые функции разбора команд (без WinAPI) — вынесены, чтобы их можно было тестировать отдельно. */
#ifndef AHK_CMD_H
#define AHK_CMD_H
#include <string.h>
#include <ctype.h>

/* %XX и '+' -> символы; возвращает длину, пишет не больше cap-1 байт */
static int ahk_url_decode(const char *src, size_t srclen, char *out, size_t cap)
{
    size_t i, n = 0;
    for (i = 0; i < srclen && n + 1 < cap; i++) {
        char c = src[i];
        if (c == '+') c = ' ';
        else if (c == '%' && i + 2 < srclen + 0 && isxdigit((unsigned char)src[i + 1]) && isxdigit((unsigned char)src[i + 2])) {
            char h[3] = { src[i + 1], src[i + 2], 0 };
            c = (char)strtol(h, NULL, 16);
            i += 2;
        }
        out[n++] = c;
    }
    out[n] = 0;
    return (int)n;
}

/* номер машины: латиница, цифры и байты UTF-8 (кириллица); без пробелов и управляющих символов */
static int ahk_is_plate(const char *s)
{
    size_t i, n = strlen(s);
    if (n == 0 || n > 32) return 0;
    for (i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c < 0x80 && !isalnum(c)) return 0;
    }
    return 1;
}

/* белый список: только команды мода TestCar, ничего лишнего в файл не попадёт */
static int ahk_cmd_allowed(const char *cmd)
{
    char a[16], b[16];
    int n = 0;
    a[0] = b[0] = 0;
    if (!cmd || !*cmd) return 0;
    if (!strncmp(cmd, "plate ", 6)) return ahk_is_plate(cmd + 6);
    if (strlen(cmd) > 24) return 0;
    {
        const char *sp = strchr(cmd, ' ');
        if (!sp) {
            if (strlen(cmd) >= sizeof(a)) return 0;
            strcpy(a, cmd); n = 1;
        } else {
            size_t la = (size_t)(sp - cmd);
            const char *rest = sp + 1;
            if (la == 0 || la >= sizeof(a) || strlen(rest) == 0 || strlen(rest) >= sizeof(b) || strchr(rest, ' ')) return 0;
            memcpy(a, cmd, la); a[la] = 0;
            strcpy(b, rest); n = 2;
        }
    }
    if (n == 1) {
        return !strcmp(a, "off") || !strcmp(a, "status") || !strcmp(a, "cars") ||
               !strcmp(a, "dump") || !strcmp(a, "swap") || !strcmp(a, "col");
    }
    if (!strcmp(a, "nums")) return !strcmp(b, "on") || !strcmp(b, "off");
    if (!strcmp(a, "car"))  return !strcmp(b, "real") || !strcmp(b, "box") || !strcmp(b, "off");
    if (!strcmp(a, "line")) return !strcmp(b, "on") || !strcmp(b, "off");
    if (!strcmp(a, "occ"))  return !strcmp(b, "on") || !strcmp(b, "off");
    if (!strcmp(a, "far"))  return !strcmp(b, "on") || !strcmp(b, "off");
    return 0;
}
#endif
