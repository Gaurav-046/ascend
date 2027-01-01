// Package xp implements the Stage 1 XP rules (docs/xp-system.md v1.0).
package xp

import "math"

// MaxLevel is the level cap.
const MaxLevel = 50

// XpCost is C(n): XP needed to go from level n to n+1, rounded to the nearest 5.
func XpCost(level int) int {
	return int(math.Round((150+1850*(1-math.Exp(-float64(level-1)/15)))/5) * 5)
}

// LevelFromXP returns the level (1..50) for a total XP amount.
func LevelFromXP(total int64) int {
	var sum int64
	for n := 1; n <= MaxLevel; n++ {
		c := int64(XpCost(n))
		if total < sum+c {
			return n
		}
		sum += c
	}
	return MaxLevel
}

// TotalToLevel is the XP needed to reach the start of level n.
func TotalToLevel(level int) int64 {
	var sum int64
	for n := 1; n < level && n < MaxLevel; n++ {
		sum += int64(XpCost(n))
	}
	return sum
}

// RankFromLevel maps a level to its rank tier (E 1-9, D 10-19, C 20-29,
// B 30-37, A 38-44, S 45-50).
func RankFromLevel(level int) string {
	switch {
	case level >= 45:
		return "S"
	case level >= 38:
		return "A"
	case level >= 30:
		return "B"
	case level >= 20:
		return "C"
	case level >= 10:
		return "D"
	default:
		return "E"
	}
}

// Progress breaks total XP into level progress. xpForNext is nil at max level.
func Progress(total int64) (level int, into int64, xpForNext *int, progress float64) {
	level = LevelFromXP(total)
	if level >= MaxLevel {
		return MaxLevel, 0, nil, 1.0
	}
	into = total - TotalToLevel(level)
	cost := XpCost(level)
	p := math.Round(float64(into)/float64(cost)*1000) / 1000
	return level, into, &cost, p
}

// Stat names as stored in user_stats.stat and xp_events columns.
const (
	StatStrength   = "strength"
	StatEndurance  = "endurance"
	StatAgility    = "agility"
	StatDiscipline = "discipline"
)

// AllStats lists the four stats in display order.
var AllStats = []string{StatStrength, StatEndurance, StatAgility, StatDiscipline}

// DailyCap is the per-stat daily XP cap (section 3.4).
func DailyCap(stat string) int64 {
	switch stat {
	case StatStrength:
		return 300
	case StatEndurance:
		return 300
	case StatAgility:
		return 180
	case StatDiscipline:
		return 120
	}
	return 0
}

// TypeWeights returns the stat weights of an activity type (section 2).
func TypeWeights(activityType string) map[string]float64 {
	switch activityType {
	case "strength":
		return map[string]float64{StatStrength: 1.0}
	case "endurance":
		return map[string]float64{StatEndurance: 1.0}
	case "agility":
		return map[string]float64{StatAgility: 1.0}
	case "circuit":
		return map[string]float64{StatStrength: 0.6, StatEndurance: 0.4}
	case "hiit":
		return map[string]float64{StatEndurance: 0.5, StatAgility: 0.5}
	case "sprint":
		return map[string]float64{StatAgility: 0.6, StatEndurance: 0.4}
	case "mobility":
		return map[string]float64{StatAgility: 0.6, StatDiscipline: 0.4}
	case "discipline":
		return map[string]float64{StatDiscipline: 1.0}
	}
	return nil
}

// IntensityFactor returns I for an intensity level.
func IntensityFactor(intensity string) float64 {
	switch intensity {
	case "light":
		return 0.8
	case "moderate":
		return 1.0
	case "hard":
		return 1.3
	case "max":
		return 1.6
	}
	return 0
}

// RankMultiplier returns R for a workout rank.
func RankMultiplier(rank string) float64 {
	switch rank {
	case "D":
		return 1.10
	case "C":
		return 1.20
	case "B":
		return 1.30
	case "A":
		return 1.45
	case "S":
		return 1.60
	default:
		return 1.00
	}
}

// RepeatMultiplier returns m(k) for the k-th identical activity in one day.
func RepeatMultiplier(k int) float64 {
	if k < 1 {
		k = 1
	}
	if k >= 6 {
		return 0
	}
	return math.Pow(0.6, float64(k-1))
}

// Breakdown is stored in workout_sessions.xp_breakdown and returned by the API.
type Breakdown struct {
	Base             float64 `json:"base"`
	AfterLength      float64 `json:"after_length"`
	RepeatIndex      int     `json:"repeat_index"`
	RepeatMultiplier float64 `json:"repeat_multiplier"`
	Stats            StatXP  `json:"stats"`
	Capped           bool    `json:"capped"`
	LostToCap        int     `json:"lost_to_cap"`
}

// StatXP holds the XP acquired by each stat.
type StatXP struct {
	Strength   int `json:"strength"`
	Endurance  int `json:"endurance"`
	Agility    int `json:"agility"`
	Discipline int `json:"discipline"`
}

// Sum returns the total XP of the four stats.
func (s StatXP) Sum() int {
	return s.Strength + s.Endurance + s.Agility + s.Discipline
}

// Get returns the XP for one stat name.
func (s StatXP) Get(stat string) int {
	switch stat {
	case StatStrength:
		return s.Strength
	case StatEndurance:
		return s.Endurance
	case StatAgility:
		return s.Agility
	case StatDiscipline:
		return s.Discipline
	}
	return 0
}

// Add returns s with XP added to one stat.
func (s StatXP) Add(stat string, amount int) StatXP {
	switch stat {
	case StatStrength:
		s.Strength += amount
	case StatEndurance:
		s.Endurance += amount
	case StatAgility:
		s.Agility += amount
	case StatDiscipline:
		s.Discipline += amount
	}
	return s
}

// roundHalfUp rounds half away from zero (x >= 0 here).
func roundHalfUp(x float64) int {
	return int(math.Floor(x + 0.5))
}

// ComputeSession applies the section 3.5 order of operations. remaining holds
// the remaining daily cap per stat (caps minus XP already earned today).
func ComputeSession(minutes int, intensity, activityType, rank string, repeatIndex int, remaining map[string]int64) (int, Breakdown) {
	i := IntensityFactor(intensity)
	r := RankMultiplier(rank)
	base := 5 * float64(minutes) * i * r

	lengthMult := 1.0
	switch {
	case minutes < 10:
		lengthMult = 0
	case minutes < 15:
		lengthMult = 0.75
	}
	afterLength := base * lengthMult

	repeatMult := RepeatMultiplier(repeatIndex)
	if repeatIndex < 1 {
		repeatIndex = 1
	}
	afterRepeat := afterLength * repeatMult

	weights := TypeWeights(activityType)
	var stats StatXP
	var lost float64
	for stat, w := range weights {
		split := afterRepeat * w
		rem := remaining[stat]
		if rem < 0 {
			rem = 0
		}
		capped := math.Min(split, float64(rem))
		lost += split - capped
		stats = stats.Add(stat, roundHalfUp(capped))
	}
	b := Breakdown{
		Base:             roundTo3(base),
		AfterLength:      roundTo3(afterLength),
		RepeatIndex:      repeatIndex,
		RepeatMultiplier: roundTo3(repeatMult),
		Stats:            stats,
		Capped:           lost > 0.0001,
		LostToCap:        roundHalfUp(lost),
	}
	return stats.Sum(), b
}

func roundTo3(x float64) float64 {
	return math.Round(x*1000) / 1000
}
