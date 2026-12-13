/* ============================================================================
 * toggle88 (ветка home, БЕЗ ключа) — микро-HTTP-тумблер AmneziaWG
 * для TS-4022 / Tenda HG9. Слушает только LAN (IP интерфейса br0, порт 88).
 *
 *   /1   — включить VPN (start_awg.sh в фоне)
 *   /0   — выключить (stop_awg.sh в фоне)
 *   /s   — статус ("VPN: ON/OFF")
 *   /    — статус
 *
 * Обратная совместимость: /cgi-bin/turn?turn=1|0|s (ключ больше не требуется).
 * Только целочисленная арифметика — роутер без FPU (см. docs/02).
 * ========================================================================== */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <sys/ioctl.h>
#include <net/if.h>

#define PORT 88

/* адрес LAN-интерфейса br0; 0 — если не удалось */
static unsigned long lan_addr(void)
{
    int f = socket(AF_INET, SOCK_DGRAM, 0);
    if (f < 0) return 0;
    struct ifreq ifr;
    memset(&ifr, 0, sizeof ifr);
    strncpy(ifr.ifr_name, "br0", IFNAMSIZ - 1);
    if (ioctl(f, SIOCGIFADDR, &ifr) < 0) { close(f); return 0; }
    close(f);
    struct sockaddr_in *sa = (struct sockaddr_in *)&ifr.ifr_addr;
    return (unsigned long)sa->sin_addr.s_addr;
}

/* путь запроса: из "GET /1?x=y HTTP/1.1" берём "/1" */
static int req_path(const char *req, char *out, int n)
{
    const char *p = req + 4; /* после "GET " */
    if (*p != '/') return 0;
    int i = 0;
    while (*p && *p != ' ' && *p != '?' && i < n - 1)
        out[i++] = *p++;
    out[i] = 0;
    return i;
}

/* значение параметра из query string */
static int query_val(const char *req, const char *name, char *out, int n)
{
    const char *q = strchr(req, '?');
    if (!q) return 0;
    char pat[32];
    snprintf(pat, sizeof pat, "%s=", name);
    const char *p = strstr(q, pat);
    if (!p) return 0;
    p += strlen(pat);
    int i = 0;
    while (*p && *p != '&' && *p != ' ' && *p != '\r' && *p != '\n' && i < n - 1)
        out[i++] = *p++;
    out[i] = 0;
    return i;
}

static void trim(char *s)
{
    char *e = s + strlen(s);
    while (e > s && isspace((unsigned char)e[-1])) *--e = 0;
}

static void send_status(int c)
{
    FILE *p = popen("pidof awg >/dev/null 2>&1 && echo ON || echo OFF", "r");
    char st[16] = "?";
    if (p) { if (fgets(st, sizeof st, p) == NULL) st[0] = '?'; pclose(p); }
    trim(st);
    char body[128];
    snprintf(body, sizeof body, "VPN: %s\n", st);
    char resp[256];
    snprintf(resp, sizeof resp,
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
        "Content-Length: %d\r\nConnection: close\r\n\r\n%s",
        (int)strlen(body), body);
    write(c, resp, strlen(resp));
}

static void send_result(int c, int delay_sec)
{
    sleep(delay_sec);
    send_status(c);
}

int main(void)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) { perror("socket"); return 1; }
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    /* не отдавать listener дочерним процессам (start_awg.sh порождает демона) */
    fcntl(s, F_SETFD, FD_CLOEXEC);

    struct sockaddr_in a;
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_port = htons(PORT);
    a.sin_addr.s_addr = lan_addr();
    if (a.sin_addr.s_addr == 0) a.sin_addr.s_addr = htonl(INADDR_ANY);

    if (bind(s, (struct sockaddr *)&a, sizeof a) < 0) { perror("bind"); return 1; }
    if (listen(s, 8) < 0) { perror("listen"); return 1; }

    for (;;) {
        int c = accept(s, NULL, NULL);
        if (c < 0) { if (errno == EINTR) continue; sleep(1); continue; }

        char req[2048];
        memset(req, 0, sizeof req);
        int n = recv(c, req, sizeof req - 1, 0);

        if (n > 0 && strncmp(req, "GET ", 4) == 0) {
            char path[128] = {0}, turn[8] = {0};
            req_path(req, path, sizeof path);
            query_val(req, "turn", turn, sizeof turn);

            char act = 0;
            if (strcmp(path, "/1") == 0 || strcmp(path, "/cgi-bin/t1") == 0) act = '1';
            else if (strcmp(path, "/0") == 0 || strcmp(path, "/cgi-bin/t0") == 0) act = '0';
            else if (strcmp(path, "/s") == 0 || strcmp(path, "/") == 0 ||
                     strcmp(path, "/cgi-bin/ts") == 0) act = 's';
            else if (turn[0] == '1' || turn[0] == '0' || turn[0] == 's') act = turn[0];

            if (act == '1' || act == '0') {
                char cmd[128];
                if (act == '1')
                    snprintf(cmd, sizeof cmd,
                        "/var/config/awg/start_awg.sh >/var/config/awg/toggle.log 2>&1 &");
                else
                    snprintf(cmd, sizeof cmd,
                        "/var/config/awg/stop_awg.sh >/var/config/awg/toggle.log 2>&1 &");
                system(cmd);
                send_result(c, act == '1' ? 12 : 5);
            } else if (act == 's') {
                send_status(c);
            } else {
                const char *r404 = "HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nuse /1 /0 /s\n";
                write(c, r404, strlen(r404));
            }
        }
        shutdown(c, SHUT_RDWR);
        close(c);
    }
    return 0;
}
