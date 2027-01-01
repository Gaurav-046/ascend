package xp

import "testing"

func TestCurve(t *testing.T) {
	if got := XpCost(1); got != 150 {
		t.Fatalf("XpCost(1) = %d, want 150", got)
	}
	if got := XpCost(10); got != 985 {
		t.Fatalf("XpCost(10) = %d, want 985", got)
	}
	if got := XpCost(50); got != 1930 {
		t.Fatalf("XpCost(50) = %d, want 1930", got)
	}
	if got := TotalToLevel(50); got != 70425 {
		t.Fatalf("TotalToLevel(50) = %d, want 70425", got)
	}
	cases := []struct {
		xp    int64
		level int
	}{
		{0, 1}, {149, 1}, {150, 2}, {5059, 9}, {5060, 10}, {70424, 49}, {70425, 50}, {999999, 50},
	}
	for _, c := range cases {
		if got := LevelFromXP(c.xp); got != c.level {
			t.Errorf("LevelFromXP(%d) = %d, want %d", c.xp, got, c.level)
		}
	}
}
func TestRank(t *testing.T) {
	cases := map[int]string{1: "E", 9: "E", 10: "D", 20: "C", 30: "B", 38: "A", 45: "S", 50: "S"}
	for lvl, want := range cases {
		if got := RankFromLevel(lvl); got != want {
			t.Errorf("RankFromLevel(%d) = %s, want %s", lvl, got, want)
		}
	}
}

func TestComputeSession(t *testing.T) {
	full := map[string]int64{
		StatStrength: 300, StatEndurance: 300, StatAgility: 180, StatDiscipline: 120,
	}
	// 30 min, moderate, strength, rank E, first repeat: 5*30*1*1 = 150.
	total, b := ComputeSession(30, "moderate", "strength", "E", 1, full)
	if total != 150 || b.Stats.Strength != 150 {
		t.Fatalf("got total=%d stats=%+v, want 150 strength", total, b.Stats)
	}
	// Under 10 minutes earns nothing.
	if total, _ := ComputeSession(9, "moderate", "strength", "E", 1, full); total != 0 {
		t.Fatalf("9 min earned %d, want 0", total)
	}
	// 10-14 minutes gets the 0.75 multiplier.
	if total, _ := ComputeSession(12, "light", "strength", "E", 1, full); total != 36 {
		t.Fatalf("12 min light earned %d, want 36", total)
	}
	// Repeat penalty: second identical session gets x0.6.
	if total, _ := ComputeSession(30, "moderate", "strength", "E", 2, full); total != 90 {
		t.Fatalf("repeat 2 earned %d, want 90", total)
	}
	// Sixth repeat earns nothing.
	if total, _ := ComputeSession(30, "moderate", "strength", "E", 6, full); total != 0 {
		t.Fatalf("repeat 6 earned %d, want 0", total)
	}
	// Daily cap: only 20 strength XP left.
	low := map[string]int64{StatStrength: 20, StatEndurance: 300, StatAgility: 180, StatDiscipline: 120}
	total, b = ComputeSession(30, "moderate", "strength", "E", 1, low)
	if total != 20 || !b.Capped {
		t.Fatalf("capped session got total=%d capped=%v, want 20 true", total, b.Capped)
	}
	// Hybrid split: circuit 30 min moderate = 150 -> strength 90, endurance 60.
	total, b = ComputeSession(30, "moderate", "circuit", "E", 1, full)
	if total != 150 || b.Stats.Strength != 90 || b.Stats.Endurance != 60 {
		t.Fatalf("circuit got total=%d stats=%+v, want 150 (90/60)", total, b.Stats)
	}
}
