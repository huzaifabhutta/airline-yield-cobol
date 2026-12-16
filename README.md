# Airline yield import: EK → VK in COBOL and C

A small, working batch job for a tour-operator back office. Every day an airline sends new
purchase prices (EK). The job turns them into selling prices (VK) using the operator's markup rules,
then tells product management only what changed.

This is based on the public description of the "Flug-Pooling sowie Airline-Yield/-Flexpreise" tool
and the dynamic fare calculation on wbs-blank.de ("fixe, prozentuale, min./max. Aufschläge
unterteilt nach Erwachsenen, Kindern, Infants; Trennung nach Termin, Ab-/Ziel-3LC"). The record
layouts, carrier `ZZ` and all fares are made up.

```
airline CSV ──► feed2rec (C) ──► EK records ──► FARECALC (COBOL) ──► VK file + exception report
                validate, sort     fixed-width      rules, markup,          │
                reject bad lines                    match-merge vs. VKOLD   ├─► verify (Go): independent re-calc
                                                                            └─► SQLite: "what moved overnight?"
```

## Run it

Needs GnuCOBOL 3.x (`brew install gnucobol` or `apt install gnucobol`), a C compiler, Go and sqlite3.

```bash
./run.sh
```

It runs two days. On day 1 every fare is new. On day 2 the airline raises Antalya fares over
Christmas, cuts a Mallorca fare, drops a flight, adds one, sends a fare outside every rule's season,
and sends three broken lines.

## What each part does

| Part | Language | Job |
|---|---|---|
| `c/feed2rec.c` | C | Interface adapter. It parses the airline CSV, checks dates against a real calendar, carrier and IATA codes, pax types and money (as integer cents, no floats). It rejects bad lines with a reason, lets the later line win on a duplicate key, sorts the records, and writes 36-byte records. |
| `cobol/FARECALC.cbl` | COBOL | Batch pricing. It loads the rules into an `OCCURS` table with `UNSTRING`, and the first matching rule wins. Markups are percent or fixed, clamped to min/max, in `COMP-3` packed decimal. The VK is rounded up to a full euro with `ROUNDED MODE AWAY-FROM-ZERO`. A classic sequential **match-merge** against yesterday's VK gives NEW / UP / DOWN / DROPPED. Unchanged fares are counted, not listed. |
| `verify/main.go` | Go | A second implementation of the pricing in integer cents. It diffs every VK the COBOL job wrote, so you can change the COBOL with a regression test behind it. |
| `sql/report.sql` | SQL | Loads the fixed-width VK files into SQLite and lists the overnight price moves with margins. |

Design choices a back office cares about:

- **A fare with no rule is never published.** Selling at purchase price is the worst failure, so
  the fare is listed as `NO RULE` and the job ends with return code 4, like a JCL condition code.
- Files are bound through `DD_EKIN`, `DD_VKOLD` and so on, the same idea as DD statements in a job step.
- Return codes: 0 = OK, 4 = warning (fares without rule), 12 = I/O error.

## Sample output (day 2)

```
STATUS    FLIGHT  DATE       ROUTE   PAX        EK         VK      DELTA RULE
DOWN      ZZ 0612 2027/02/14 MUC-PMI ADT     82.90      95.00     -17.00 R040
DROPPED   ZZ 0880 2027/03/01 DUS-HRG ADT    219.00     239.00            R999
DROPPED   ZZ 0880 2027/03/01 DUS-HRG CHD    175.00     186.00            R030
NEW       ZZ 0881 2027/03/08 HRG-DUS ADT    205.00     224.00            R999
UP        ZZ 2410 2026/12/22 FRA-AYT ADT    214.00     240.00     +26.00 R020
UP        ZZ 2410 2026/12/22 FRA-AYT CHD    169.00     194.00     +20.00 R020
NO RULE   ZZ 7001 2028/01/05 FRA-LPA ADT    260.00                       ----
```

## Known limits

- It is built with GnuCOBOL on macOS/Linux. The production platform described on the site is
  AIX / IBM System p, where compiler dialects and file handling differ.
- It handles one currency, one carrier feed format, and no taxes or fees as separate components.
