// verify is an independent Go reference implementation of FARECALC's pricing.
//
// It recomputes every selling price from the EK file and the rules, using
// integer cents only, and diffs the result against the VK file the COBOL job
// wrote. Any change to the COBOL program can be checked this way before it
// goes to a customer: a regression test for a batch job.
//
//	usage: go run . <ek.dat> <rules.csv> <vk.dat>
package main

import (
	"bufio"
	"encoding/csv"
	"fmt"
	"os"
	"strconv"
	"strings"
)

type rule struct {
	id, orig, dest, pax string
	from, to            string // YYYYMMDD, compares correctly as text
	percent             bool
	value, min, max     int64 // hundredths: percent points or cents
}

type ek struct {
	key, orig, dest, pax, date string
	cents                      int64
}

func main() {
	if len(os.Args) != 4 {
		fmt.Fprintln(os.Stderr, "usage: verify <ek.dat> <rules.csv> <vk.dat>")
		os.Exit(2)
	}
	rules := must(loadRules(os.Args[2]))
	fares := must(loadEK(os.Args[1]))
	got := must(loadVK(os.Args[3]))

	want := map[string]int64{}
	for _, f := range fares {
		if r, ok := match(rules, f); ok {
			want[f.key] = price(r, f.cents)
		}
	}

	bad := 0
	for k, w := range want {
		g, ok := got[k]
		switch {
		case !ok:
			fmt.Printf("  MISSING %s want VK %s\n", k, eur(w))
			bad++
		case g != w:
			fmt.Printf("  DIFF    %s cobol %s go %s\n", k, eur(g), eur(w))
			bad++
		}
	}
	for k := range got {
		if _, ok := want[k]; !ok {
			fmt.Printf("  EXTRA   %s published without a rule\n", k)
			bad++
		}
	}
	if bad > 0 {
		fmt.Printf("verify: FAIL, %d mismatches\n", bad)
		os.Exit(1)
	}
	fmt.Printf("verify: OK, all %d VK prices match the Go reference\n", len(want))
}

func match(rules []rule, f ek) (rule, bool) {
	for _, r := range rules {
		if (r.orig == "*" || r.orig == f.orig) &&
			(r.dest == "*" || r.dest == f.dest) &&
			(r.pax == "*" || r.pax == f.pax) &&
			f.date >= r.from && f.date <= r.to {
			return r, true
		}
	}
	return rule{}, false
}

// price returns VK in cents: EK + markup (clamped), rounded up to a full euro.
func price(r rule, ekCents int64) int64 {
	m := r.value
	if r.percent {
		m = (ekCents*r.value + 5000) / 10000 // half away from zero; inputs are positive
	}
	if m < r.min {
		m = r.min
	}
	if r.max > 0 && m > r.max {
		m = r.max
	}
	return (ekCents + m + 99) / 100 * 100
}

func loadRules(path string) ([]rule, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	cr := csv.NewReader(f)
	cr.Comment = '#'
	cr.FieldsPerRecord = 10
	recs, err := cr.ReadAll()
	if err != nil {
		return nil, err
	}
	var out []rule
	for _, x := range recs[1:] { // skip header
		r := rule{id: x[0], orig: x[1], dest: x[2], pax: x[3], from: x[4], to: x[5], percent: x[6] == "P"}
		if r.value, err = hundredths(x[7]); err == nil {
			if r.min, err = hundredths(x[8]); err == nil {
				r.max, err = hundredths(x[9])
			}
		}
		if err != nil {
			return nil, fmt.Errorf("rule %s: %w", r.id, err)
		}
		out = append(out, r)
	}
	return out, nil
}

// hundredths parses "12.5" or "12.50" as 1250 without floating point.
func hundredths(s string) (int64, error) {
	whole, frac, _ := strings.Cut(strings.TrimSpace(s), ".")
	frac = (frac + "00")[:2]
	return strconv.ParseInt(whole+frac, 10, 64)
}

func loadEK(path string) ([]ek, error) {
	var out []ek
	err := eachLine(path, 36, func(l string) error {
		c, err := strconv.ParseInt(l[24:33], 10, 64)
		out = append(out, ek{key: l[:24], date: l[7:15], orig: l[15:18], dest: l[18:21], pax: l[21:24], cents: c})
		return err
	})
	return out, err
}

func loadVK(path string) (map[string]int64, error) {
	out := map[string]int64{}
	err := eachLine(path, 55, func(l string) error {
		c, err := strconv.ParseInt(l[42:51], 10, 64)
		out[l[:24]] = c
		return err
	})
	return out, err
}

func eachLine(path string, width int, fn func(string) error) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for n := 1; sc.Scan(); n++ {
		l := sc.Text()
		if len(l) != width {
			return fmt.Errorf("%s line %d: want %d bytes, got %d", path, n, width, len(l))
		}
		if err := fn(l); err != nil {
			return fmt.Errorf("%s line %d: %w", path, n, err)
		}
	}
	return sc.Err()
}

func eur(c int64) string { return fmt.Sprintf("%d.%02d", c/100, c%100) }

func must[T any](v T, err error) T {
	if err != nil {
		fmt.Fprintln(os.Stderr, "verify:", err)
		os.Exit(2)
	}
	return v
}
