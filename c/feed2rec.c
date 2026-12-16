/*
 * feed2rec.c - airline fare feed adapter
 *
 * Reads a daily fare feed from an airline (CSV), validates every line and
 * writes fixed-width EK (Einkauf / purchase price) records, sorted by key,
 * for the COBOL batch job FARECALC.
 *
 *   usage: feed2rec <feed.csv> <ek.dat>
 *
 * Input CSV:  carrier,flight,date,orig,dest,paxtype,fare_eur,seats
 *             ZZ,2410,2026-12-22,FRA,AYT,ADT,189.00,42
 *
 * Output record (36 bytes + newline), all numbers zero-padded:
 *   carrier X(3) | flight 9(4) | date 9(8) | orig X(3) | dest X(3) |
 *   pax X(3) | fare 9(7)V99 (cents) | seats 9(3)
 *
 * Bad lines are rejected with a reason on stderr, never passed through.
 * If the same key appears twice, the later line wins (delta-feed semantics).
 */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_RECS 100000
#define KEY_LEN  24
#define MAX_LINE 512

typedef struct {
    char key[KEY_LEN + 1];
    long fare_cents;
    int  seats;
    int  line_no;
} rec_t;

static rec_t recs[MAX_RECS];
static int   n_recs;

static char *trim(char *s)
{
    while (isspace((unsigned char)*s)) s++;
    char *e = s + strlen(s);
    while (e > s && isspace((unsigned char)e[-1])) *--e = '\0';
    return s;
}

/* exactly n upper-case letters (IATA airport / passenger type) */
static int is_upper_code(const char *s, size_t n)
{
    if (strlen(s) != n) return 0;
    for (size_t i = 0; i < n; i++)
        if (!isupper((unsigned char)s[i])) return 0;
    return 1;
}

/* 2-3 upper-case letters or digits (IATA/ICAO airline designator) */
static int is_carrier(const char *s)
{
    size_t n = strlen(s);
    if (n < 2 || n > 3) return 0;
    for (size_t i = 0; i < n; i++)
        if (!isupper((unsigned char)s[i]) && !isdigit((unsigned char)s[i]))
            return 0;
    return 1;
}

static int all_digits(const char *s, size_t min, size_t max)
{
    size_t n = strlen(s);
    if (n < min || n > max) return 0;
    for (size_t i = 0; i < n; i++)
        if (!isdigit((unsigned char)s[i])) return 0;
    return 1;
}

/* YYYY-MM-DD -> YYYYMMDD, with a real calendar check */
static int parse_date(const char *s, char out[9])
{
    static const int mdays[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    if (strlen(s) != 10 || s[4] != '-' || s[7] != '-') return 0;
    for (int i = 0; i < 10; i++)
        if (i != 4 && i != 7 && !isdigit((unsigned char)s[i])) return 0;

    int y = atoi(s), m = atoi(s + 5), d = atoi(s + 8);
    if (m < 1 || m > 12) return 0;
    int leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
    int maxd = mdays[m - 1] + (m == 2 && leap);
    if (d < 1 || d > maxd) return 0;

    memcpy(out, s, 4); memcpy(out + 4, s + 5, 2); memcpy(out + 6, s + 8, 2);
    out[8] = '\0';
    return 1;
}

/* "189", "189.5", "189.50" -> 18950 cents. No sign, no exponent, no floats. */
static int parse_money(const char *s, long *cents)
{
    const char *dot = strchr(s, '.');
    size_t int_len = dot ? (size_t)(dot - s) : strlen(s);
    if (int_len < 1 || int_len > 7) return 0;
    long euros = 0;
    for (size_t i = 0; i < int_len; i++) {
        if (!isdigit((unsigned char)s[i])) return 0;
        euros = euros * 10 + (s[i] - '0');
    }
    long frac = 0;
    if (dot) {
        const char *f = dot + 1;
        size_t fl = strlen(f);
        if (fl < 1 || fl > 2 || !all_digits(f, 1, 2)) return 0;
        frac = (f[0] - '0') * 10 + (fl == 2 ? f[1] - '0' : 0);
    }
    *cents = euros * 100 + frac;
    return *cents > 0;
}

static int cmp_rec(const void *a, const void *b)
{
    const rec_t *x = a, *y = b;
    int c = strcmp(x->key, y->key);
    return c ? c : x->line_no - y->line_no;
}

static void reject(int line_no, const char *why, const char *raw)
{
    fprintf(stderr, "REJECT line %d: %s: %s\n", line_no, why, raw);
}

int main(int argc, char **argv)
{
    if (argc != 3) {
        fprintf(stderr, "usage: %s <feed.csv> <ek.dat>\n", argv[0]);
        return 1;
    }
    FILE *in = fopen(argv[1], "r");
    if (!in) { perror(argv[1]); return 1; }

    char line[MAX_LINE];
    int line_no = 0, rejected = 0;

    while (fgets(line, sizeof line, in)) {
        line_no++;
        char raw[MAX_LINE];
        strcpy(raw, trim(line));
        if (raw[0] == '\0' || raw[0] == '#') continue;
        if (line_no == 1 && strncmp(raw, "carrier", 7) == 0) continue;

        char buf[MAX_LINE], *f[8];
        strcpy(buf, raw);
        int nf = 0;
        for (char *p = buf, *tok; (tok = strsep(&p, ",")); nf++)
            if (nf < 8) f[nf] = trim(tok);
        if (nf != 8) {
            reject(line_no, "expected 8 fields", raw); rejected++; continue;
        }

        char date[9];
        long cents;
        if (!is_carrier(f[0]))           { reject(line_no, "bad carrier", raw);   rejected++; continue; }
        if (!all_digits(f[1], 1, 4))     { reject(line_no, "bad flight no", raw); rejected++; continue; }
        if (!parse_date(f[2], date))     { reject(line_no, "bad date", raw);      rejected++; continue; }
        if (!is_upper_code(f[3], 3))     { reject(line_no, "bad origin", raw);    rejected++; continue; }
        if (!is_upper_code(f[4], 3))     { reject(line_no, "bad destination", raw); rejected++; continue; }
        if (strcmp(f[5], "ADT") && strcmp(f[5], "CHD") && strcmp(f[5], "INF"))
                                         { reject(line_no, "bad pax type", raw);  rejected++; continue; }
        if (!parse_money(f[6], &cents))  { reject(line_no, "bad fare", raw);      rejected++; continue; }
        if (!all_digits(f[7], 1, 3))     { reject(line_no, "bad seats", raw);     rejected++; continue; }

        if (n_recs == MAX_RECS) { fprintf(stderr, "too many records\n"); return 1; }
        rec_t *r = &recs[n_recs++];
        snprintf(r->key, sizeof r->key, "%-3s%04d%s%s%s%s",
                 f[0], atoi(f[1]), date, f[3], f[4], f[5]);
        r->fare_cents = cents;
        r->seats = atoi(f[7]);
        r->line_no = line_no;
    }
    fclose(in);

    /* COBOL match-merge needs sorted input; ties keep file order */
    qsort(recs, n_recs, sizeof recs[0], cmp_rec);

    FILE *out = fopen(argv[2], "w");
    if (!out) { perror(argv[2]); return 1; }
    int written = 0, dupes = 0;
    for (int i = 0; i < n_recs; i++) {
        if (i + 1 < n_recs && strcmp(recs[i].key, recs[i + 1].key) == 0) {
            fprintf(stderr, "DUPLICATE line %d superseded by line %d\n",
                    recs[i].line_no, recs[i + 1].line_no);
            dupes++;
            continue;
        }
        fprintf(out, "%s%09ld%03d\n", recs[i].key, recs[i].fare_cents, recs[i].seats);
        written++;
    }
    fclose(out);

    fprintf(stderr, "feed2rec: %d written, %d rejected, %d superseded\n",
            written, rejected, dupes);
    return 0;
}
