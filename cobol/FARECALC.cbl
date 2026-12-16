       IDENTIFICATION DIVISION.
       PROGRAM-ID. FARECALC.
      *================================================================*
      * FARECALC - daily airline yield import: EK -> VK               *
      *                                                                *
      * An airline sends new purchase prices (EK) every day. This job *
      * applies the tour operator's markup rules, writes the new      *
      * selling prices (VK) and compares them with yesterday's VK.    *
      * Product management only sees the exceptions: new, changed,    *
      * dropped, and fares with no rule (those are NEVER published).  *
      *                                                                *
      * Files (DD names, mapped via environment DD_xxx):              *
      *   EKIN   in   EK records from feed2rec, sorted by key         *
      *   RULES  in   markup rules CSV, first matching rule wins      *
      *   VKOLD  in   yesterday's VK file, sorted by key              *
      *   VKNEW  out  today's VK file                                 *
      *   REPORT out  exception report                                *
      *                                                                *
      * Return code: 0 = ok, 4 = fares without rule, 12 = I/O error   *
      *================================================================*
       ENVIRONMENT DIVISION.
       INPUT-OUTPUT SECTION.
       FILE-CONTROL.
           SELECT EK-FILE   ASSIGN TO "EKIN"
                  ORGANIZATION IS LINE SEQUENTIAL
                  FILE STATUS IS FS-EK.
           SELECT RULE-FILE ASSIGN TO "RULES"
                  ORGANIZATION IS LINE SEQUENTIAL
                  FILE STATUS IS FS-RULE.
           SELECT OLD-FILE  ASSIGN TO "VKOLD"
                  ORGANIZATION IS LINE SEQUENTIAL
                  FILE STATUS IS FS-OLD.
           SELECT NEW-FILE  ASSIGN TO "VKNEW"
                  ORGANIZATION IS LINE SEQUENTIAL
                  FILE STATUS IS FS-NEW.
           SELECT RPT-FILE  ASSIGN TO "REPORT"
                  ORGANIZATION IS LINE SEQUENTIAL
                  FILE STATUS IS FS-RPT.

       DATA DIVISION.
       FILE SECTION.
       FD  EK-FILE.
       01  EK-REC.
           05  EK-KEY.
               10  EK-CARRIER      PIC X(3).
               10  EK-FLIGHT       PIC 9(4).
               10  EK-DATE         PIC 9(8).
               10  EK-ORIG         PIC X(3).
               10  EK-DEST         PIC X(3).
               10  EK-PAX          PIC X(3).
           05  EK-AMOUNT           PIC 9(7)V99.
           05  EK-SEATS            PIC 9(3).

       FD  RULE-FILE.
       01  RULE-LINE               PIC X(120).

       FD  OLD-FILE.
       01  OLD-REC.
           05  OLD-KEY.
               10  OLD-CARRIER     PIC X(3).
               10  OLD-FLIGHT      PIC 9(4).
               10  OLD-DATE        PIC 9(8).
               10  OLD-ORIG        PIC X(3).
               10  OLD-DEST        PIC X(3).
               10  OLD-PAX         PIC X(3).
           05  OLD-EK              PIC 9(7)V99.
           05  OLD-MARKUP          PIC 9(7)V99.
           05  OLD-VK              PIC 9(7)V99.
           05  OLD-RULE            PIC X(4).

       FD  NEW-FILE.
       01  NEW-REC.
           05  NEW-KEY             PIC X(24).
           05  NEW-EK              PIC 9(7)V99.
           05  NEW-MARKUP          PIC 9(7)V99.
           05  NEW-VK              PIC 9(7)V99.
           05  NEW-RULE            PIC X(4).

       FD  RPT-FILE.
       01  RPT-LINE                PIC X(100).

       WORKING-STORAGE SECTION.
       01  FILE-STATUSES.
           05  FS-EK               PIC XX.
           05  FS-RULE             PIC XX.
           05  FS-OLD              PIC XX.
           05  FS-NEW              PIC XX.
           05  FS-RPT              PIC XX.

       01  SWITCHES.
           05  WS-RULE-EOF         PIC X VALUE "N".
               88  RULE-EOF              VALUE "Y".
           05  WS-HAS-OLD          PIC X VALUE "N".
               88  HAS-OLD               VALUE "Y".
           05  WS-RULE-FOUND       PIC X VALUE "N".
               88  RULE-FOUND            VALUE "Y".

      * Match-merge keys: HIGH-VALUES marks end of file
       01  WS-EK-KEY               PIC X(24).
       01  WS-OLD-KEY              PIC X(24).

       01  WS-RUN-DATE             PIC X(10) VALUE SPACES.

      * Markup rules, loaded once into memory
       01  RULE-TABLE.
           05  RULE-COUNT          PIC 9(3) VALUE 0.
           05  RULE-ENTRY OCCURS 50 TIMES INDEXED BY RX.
               10  R-ID            PIC X(4).
               10  R-ORIG          PIC X(3).
               10  R-DEST          PIC X(3).
               10  R-PAX           PIC X(3).
               10  R-FROM          PIC 9(8).
               10  R-TO            PIC 9(8).
               10  R-TYPE          PIC X.
                   88  R-PERCENT         VALUE "P".
                   88  R-FIXED           VALUE "F".
               10  R-VALUE         PIC 9(5)V99   COMP-3.
               10  R-MIN           PIC 9(7)V99   COMP-3.
               10  R-MAX           PIC 9(7)V99   COMP-3.

       01  RULE-FIELDS.
           05  RF-ID               PIC X(10).
           05  RF-ORIG             PIC X(10).
           05  RF-DEST             PIC X(10).
           05  RF-PAX              PIC X(10).
           05  RF-FROM             PIC X(10).
           05  RF-TO               PIC X(10).
           05  RF-TYPE             PIC X(10).
           05  RF-VALUE            PIC X(12).
           05  RF-MIN              PIC X(12).
           05  RF-MAX              PIC X(12).

      * Money is packed decimal: exact cents, no floating point
       01  CALC-FIELDS.
           05  WS-MARKUP           PIC 9(7)V99   COMP-3.
           05  WS-VK-RAW           PIC 9(7)V99   COMP-3.
           05  WS-VK-EUR           PIC 9(7)      COMP-3.
           05  WS-VK               PIC 9(7)V99   COMP-3.
           05  WS-DELTA            PIC S9(7)V99  COMP-3.
           05  WS-STATUS           PIC X(9).

       01  COUNTERS.
           05  CNT-READ            PIC 9(6) VALUE 0.
           05  CNT-NEW             PIC 9(6) VALUE 0.
           05  CNT-UP              PIC 9(6) VALUE 0.
           05  CNT-DOWN            PIC 9(6) VALUE 0.
           05  CNT-SAME            PIC 9(6) VALUE 0.
           05  CNT-DROPPED         PIC 9(6) VALUE 0.
           05  CNT-NORULE          PIC 9(6) VALUE 0.
           05  CNT-WRITTEN         PIC 9(6) VALUE 0.

       01  RPT-HEADER-1.
           05  FILLER              PIC X(36)
               VALUE "FARECALC  Airline yield import  run ".
           05  RH-DATE             PIC X(10).
       01  RPT-HEADER-2.
           05  FILLER              PIC X(40) VALUE
               "STATUS    FLIGHT  DATE       ROUTE   PAX".
           05  FILLER              PIC X(37) VALUE
               "        EK         VK      DELTA RULE".

       01  RPT-DETAIL.
           05  RD-STATUS           PIC X(9).
           05  FILLER              PIC X     VALUE SPACE.
           05  RD-CARRIER          PIC X(3).
           05  RD-FLIGHT           PIC 9(4).
           05  FILLER              PIC X     VALUE SPACE.
           05  RD-DATE             PIC 9999/99/99.
           05  FILLER              PIC X     VALUE SPACE.
           05  RD-ROUTE            PIC X(7).
           05  FILLER              PIC X     VALUE SPACE.
           05  RD-PAX              PIC X(3).
           05  RD-EK               PIC ZZZ,ZZ9.99.
           05  FILLER              PIC X     VALUE SPACE.
           05  RD-VK               PIC ZZZ,ZZ9.99.
           05  RD-VK-X    REDEFINES RD-VK    PIC X(10).
           05  FILLER              PIC X     VALUE SPACE.
           05  RD-DELTA           PIC +++,++9.99.
           05  RD-DELTA-X REDEFINES RD-DELTA PIC X(10).
           05  FILLER              PIC X     VALUE SPACE.
           05  RD-RULE             PIC X(4).

       01  RPT-TOTAL.
           05  RT-LABEL            PIC X(30).
           05  RT-COUNT            PIC ZZZ,ZZ9.

       PROCEDURE DIVISION.
       0000-MAIN.
           PERFORM 1000-INIT
           PERFORM 2000-LOAD-RULES
           PERFORM 3100-READ-EK
           PERFORM 3200-READ-OLD
           PERFORM UNTIL WS-EK-KEY = HIGH-VALUES
                     AND WS-OLD-KEY = HIGH-VALUES
               EVALUATE TRUE
                   WHEN WS-EK-KEY < WS-OLD-KEY
                       MOVE "N" TO WS-HAS-OLD
                       PERFORM 4000-PRICE-FARE
                       PERFORM 3100-READ-EK
                   WHEN WS-EK-KEY = WS-OLD-KEY
                       MOVE "Y" TO WS-HAS-OLD
                       PERFORM 4000-PRICE-FARE
                       PERFORM 3100-READ-EK
                       PERFORM 3200-READ-OLD
                   WHEN OTHER
                       PERFORM 5000-DROPPED
                       PERFORM 3200-READ-OLD
               END-EVALUATE
           END-PERFORM
           PERFORM 9000-FINISH
           STOP RUN.

       1000-INIT.
           ACCEPT WS-RUN-DATE FROM ENVIRONMENT "RUN_DATE"
           OPEN INPUT  EK-FILE RULE-FILE OLD-FILE
                OUTPUT NEW-FILE RPT-FILE
           IF FS-EK NOT = "00" OR FS-RULE NOT = "00"
              OR FS-OLD NOT = "00" OR FS-NEW NOT = "00"
              OR FS-RPT NOT = "00"
               DISPLAY "FARECALC: OPEN FAILED  EKIN=" FS-EK
                       " RULES=" FS-RULE " VKOLD=" FS-OLD
                       " VKNEW=" FS-NEW " REPORT=" FS-RPT
                       UPON SYSERR
               MOVE 12 TO RETURN-CODE
               STOP RUN
           END-IF
           MOVE WS-RUN-DATE TO RH-DATE
           WRITE RPT-LINE FROM RPT-HEADER-1
           MOVE SPACES TO RPT-LINE
           WRITE RPT-LINE
           WRITE RPT-LINE FROM RPT-HEADER-2.

      *----------------------------------------------------------------*
      * Rules CSV: id,orig,dest,pax,from,to,type,value,min,max         *
      * "*" is a wildcard. max = 0 means no cap.                       *
      *----------------------------------------------------------------*
       2000-LOAD-RULES.
           PERFORM UNTIL RULE-EOF
               READ RULE-FILE
                   AT END
                       SET RULE-EOF TO TRUE
                   NOT AT END
                       IF RULE-LINE(1:1) NOT = "#"
                          AND RULE-LINE(1:2) NOT = "id"
                          AND RULE-LINE NOT = SPACES
                           PERFORM 2100-PARSE-RULE
                       END-IF
               END-READ
           END-PERFORM
           CLOSE RULE-FILE
           DISPLAY "FARECALC: " RULE-COUNT " markup rules loaded".

       2100-PARSE-RULE.
           IF RULE-COUNT = 50
               DISPLAY "FARECALC: MORE THAN 50 RULES" UPON SYSERR
               MOVE 12 TO RETURN-CODE
               STOP RUN
           END-IF
           INITIALIZE RULE-FIELDS
           UNSTRING RULE-LINE DELIMITED BY ","
               INTO RF-ID RF-ORIG RF-DEST RF-PAX RF-FROM RF-TO
                    RF-TYPE RF-VALUE RF-MIN RF-MAX
           END-UNSTRING
           ADD 1 TO RULE-COUNT
           SET RX TO RULE-COUNT
           MOVE RF-ID   TO R-ID(RX)
           MOVE RF-ORIG TO R-ORIG(RX)
           MOVE RF-DEST TO R-DEST(RX)
           MOVE RF-PAX  TO R-PAX(RX)
           MOVE RF-FROM(1:8) TO R-FROM(RX)
           MOVE RF-TO(1:8)   TO R-TO(RX)
           MOVE RF-TYPE TO R-TYPE(RX)
           COMPUTE R-VALUE(RX) = FUNCTION NUMVAL(RF-VALUE)
           COMPUTE R-MIN(RX)   = FUNCTION NUMVAL(RF-MIN)
           COMPUTE R-MAX(RX)   = FUNCTION NUMVAL(RF-MAX).

       3100-READ-EK.
           READ EK-FILE
               AT END     MOVE HIGH-VALUES TO WS-EK-KEY
               NOT AT END MOVE EK-KEY TO WS-EK-KEY
                          ADD 1 TO CNT-READ
           END-READ.

       3200-READ-OLD.
           READ OLD-FILE
               AT END     MOVE HIGH-VALUES TO WS-OLD-KEY
               NOT AT END MOVE OLD-KEY TO WS-OLD-KEY
           END-READ.

      *----------------------------------------------------------------*
      * Find the first rule for this fare, compute markup and VK,      *
      * write today's VK record and report anything that changed.     *
      *----------------------------------------------------------------*
       4000-PRICE-FARE.
           PERFORM 4100-FIND-RULE
           IF NOT RULE-FOUND
               ADD 1 TO CNT-NORULE
               MOVE "NO RULE" TO WS-STATUS
               MOVE ZERO TO WS-VK
               PERFORM 6000-REPORT-EK
           ELSE
               PERFORM 4200-CALCULATE
               MOVE EK-KEY    TO NEW-KEY
               MOVE EK-AMOUNT TO NEW-EK
               MOVE WS-MARKUP TO NEW-MARKUP
               MOVE WS-VK     TO NEW-VK
               MOVE R-ID(RX)  TO NEW-RULE
               WRITE NEW-REC
               ADD 1 TO CNT-WRITTEN
               PERFORM 4300-CLASSIFY
           END-IF.

       4100-FIND-RULE.
           MOVE "N" TO WS-RULE-FOUND
           PERFORM VARYING RX FROM 1 BY 1
                   UNTIL RX > RULE-COUNT OR RULE-FOUND
               IF  (R-ORIG(RX) = "*" OR R-ORIG(RX) = EK-ORIG)
               AND (R-DEST(RX) = "*" OR R-DEST(RX) = EK-DEST)
               AND (R-PAX(RX)  = "*" OR R-PAX(RX)  = EK-PAX)
               AND EK-DATE >= R-FROM(RX)
               AND EK-DATE <= R-TO(RX)
                   SET RULE-FOUND TO TRUE
               END-IF
           END-PERFORM
      *    the loop bumps RX once more after the match
           IF RULE-FOUND
               SET RX DOWN BY 1
           END-IF.

       4200-CALCULATE.
           IF R-PERCENT(RX)
               COMPUTE WS-MARKUP ROUNDED =
                       EK-AMOUNT * R-VALUE(RX) / 100
           ELSE
               MOVE R-VALUE(RX) TO WS-MARKUP
           END-IF
           IF WS-MARKUP < R-MIN(RX)
               MOVE R-MIN(RX) TO WS-MARKUP
           END-IF
           IF R-MAX(RX) > ZERO AND WS-MARKUP > R-MAX(RX)
               MOVE R-MAX(RX) TO WS-MARKUP
           END-IF
      *    selling prices end on a full euro, always rounded up
           COMPUTE WS-VK-RAW = EK-AMOUNT + WS-MARKUP
           COMPUTE WS-VK-EUR ROUNDED MODE IS AWAY-FROM-ZERO
                   = WS-VK-RAW
           MOVE WS-VK-EUR TO WS-VK.

       4300-CLASSIFY.
           IF NOT HAS-OLD
               ADD 1 TO CNT-NEW
               MOVE "NEW" TO WS-STATUS
               PERFORM 6000-REPORT-EK
           ELSE
               COMPUTE WS-DELTA = WS-VK - OLD-VK
               EVALUATE TRUE
                   WHEN WS-DELTA > ZERO
                       ADD 1 TO CNT-UP
                       MOVE "UP" TO WS-STATUS
                       PERFORM 6000-REPORT-EK
                   WHEN WS-DELTA < ZERO
                       ADD 1 TO CNT-DOWN
                       MOVE "DOWN" TO WS-STATUS
                       PERFORM 6000-REPORT-EK
                   WHEN OTHER
                       ADD 1 TO CNT-SAME
               END-EVALUATE
           END-IF.

       5000-DROPPED.
           ADD 1 TO CNT-DROPPED
           MOVE "DROPPED"   TO RD-STATUS
           MOVE OLD-CARRIER TO RD-CARRIER
           MOVE OLD-FLIGHT  TO RD-FLIGHT
           MOVE OLD-DATE    TO RD-DATE
           MOVE SPACES      TO RD-ROUTE
           STRING OLD-ORIG "-" OLD-DEST DELIMITED BY SIZE
                  INTO RD-ROUTE
           MOVE OLD-PAX     TO RD-PAX
           MOVE OLD-EK      TO RD-EK
           MOVE OLD-VK      TO RD-VK
           MOVE SPACES      TO RD-DELTA-X
           MOVE OLD-RULE    TO RD-RULE
           WRITE RPT-LINE FROM RPT-DETAIL.

       6000-REPORT-EK.
           MOVE WS-STATUS  TO RD-STATUS
           MOVE EK-CARRIER TO RD-CARRIER
           MOVE EK-FLIGHT  TO RD-FLIGHT
           MOVE EK-DATE    TO RD-DATE
           MOVE SPACES     TO RD-ROUTE
           STRING EK-ORIG "-" EK-DEST DELIMITED BY SIZE
                  INTO RD-ROUTE
           MOVE EK-PAX     TO RD-PAX
           MOVE EK-AMOUNT  TO RD-EK
           MOVE WS-VK      TO RD-VK
           IF WS-STATUS = "UP" OR WS-STATUS = "DOWN"
               MOVE WS-DELTA TO RD-DELTA
           ELSE
               MOVE SPACES   TO RD-DELTA-X
           END-IF
           IF RULE-FOUND
               MOVE R-ID(RX) TO RD-RULE
           ELSE
               MOVE SPACES   TO RD-VK-X
               MOVE "----"   TO RD-RULE
           END-IF
           WRITE RPT-LINE FROM RPT-DETAIL.

       9000-FINISH.
           MOVE SPACES TO RPT-LINE
           WRITE RPT-LINE
           MOVE "Fares read"                 TO RT-LABEL
           MOVE CNT-READ    TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           MOVE "VK written"                 TO RT-LABEL
           MOVE CNT-WRITTEN TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           MOVE "  new"                      TO RT-LABEL
           MOVE CNT-NEW     TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           MOVE "  price up"                 TO RT-LABEL
           MOVE CNT-UP      TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           MOVE "  price down"               TO RT-LABEL
           MOVE CNT-DOWN    TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           MOVE "  unchanged (not listed)"   TO RT-LABEL
           MOVE CNT-SAME    TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           MOVE "Dropped by airline"         TO RT-LABEL
           MOVE CNT-DROPPED TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           MOVE "NO RULE - not published"    TO RT-LABEL
           MOVE CNT-NORULE  TO RT-COUNT
           WRITE RPT-LINE FROM RPT-TOTAL
           CLOSE EK-FILE OLD-FILE NEW-FILE RPT-FILE
           IF CNT-NORULE > ZERO
               MOVE 4 TO RETURN-CODE
           ELSE
               MOVE 0 TO RETURN-CODE
           END-IF.
