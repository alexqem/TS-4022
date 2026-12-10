/* ============================================================================
 * toggle88 — микро-HTTP-тумблер AmneziaWG для TS-4022 / Tenda HG9.
 * Слушает LAN (IP интерфейса br0, порт 88):
 *   /cgi-bin/turn?turn=1&k=KEY   — включить VPN (start_awg.sh в фоне)
 *   /cgi-bin/turn?turn=0&k=KEY   — выключить (stop_awg.sh в фоне)
 *   /cgi-bin/turn?turn=s&k=KEY   — статус
 * Ключ: содержимое /var/config/awg/toggle.key (если файла нет — без ключа).
 * Сборка: только целочисленная арифметика (роутер без FPU, см. docs/02).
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

#define KEYFILE "/var/config/awg/toggle.key"
#define PORT    88

static int read_key(char *buf, int n)
{
    int f = open(KEYFILE, O_RDONLY);
    if (f < 0) return 0;
    int r = (int)read(f, buf, (size_t)n - 1);
    close(f);
    if (r < 0) r = 0;
    buf[r] = 0;
    /* обрезать \n и пробелы */
    while (r > 0 && (buf[r - 1] == '\n' || buf[r - 1] == '\r' || buf[r - 1] == ' ')) buf[--r] = 0;
    return r;
}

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

int main(void)
{
    char key[64] = {0};
    int have_key = read_key(key, sizeof key);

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
            char turn[8] = {0}, k[64] = {0};
            query_val(req, "turn", turn, sizeof turn);
            query_val(req, "k", k, sizeof k);

            int auth = (!have_key) || (strcmp(k, key) == 0);
            if (!auth) {
                const char *r403 = "HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nbad key\n";
                write(c, r403, strlen(r403));
            } else if (turn[0] == '1' || turn[0] == '0') {
                char cmd[128];
                if (turn[0] == '1')
                    snprintf(cmd, sizeof cmd,
                        "/var/config/awg/start_awg.sh >/var/config/awg/toggle.log 2>&1 &");
                else
                    snprintf(cmd, sizeof cmd,
                        "/var/config/awg/stop_awg.sh >/var/config/awg/toggle.log 2>&1 &");
                system(cmd);
                /* дать скрипту примениться, чтобы ответ отражал результат */
                sleep(turn[0] == '1' ? 12 : 5);
                send_status(c);
            } else if (turn[0] == 's' || turn[0] == 'S') {
                send_status(c);
            } else {
                const char *r400 = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nuse ?turn=1|0|s\n";
                write(c, r400, strlen(r400));
            }
        }
        shutdown(c, SHUT_RDWR);
        close(c);
    }
    return 0;
}
