package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"ascend/backend/internal/auth"
)

func getenvDefault(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

// ---------------------------------------------------------------------------
// Onboarding answers sync
// ---------------------------------------------------------------------------

// GET /v1/onboarding — returns the saved onboarding answers, or null.
func (s *Server) handleGetOnboarding(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	var raw []byte
	err := s.DB.QueryRow(r.Context(),
		`select onboarding from public.users where id = $1`, claims.Subject).Scan(&raw)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load onboarding answers.", nil)
		return
	}
	if len(raw) == 0 {
		writeJSON(w, http.StatusOK, map[string]any{"onboarding": nil})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"onboarding": json.RawMessage(raw)})
}

// PUT /v1/onboarding — stores the onboarding answers (same fields the Flutter
// OnboardingAnswers.toJson() produces).
func (s *Server) handlePutOnboarding(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	var raw json.RawMessage
	if err := decodeJSON(r, &raw); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	var body map[string]any
	if err := json.Unmarshal(raw, &body); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	var goals, equipment, injuries []string
	fields := map[string]string{}
	if v, ok := body["goals"]; ok {
		goals = stringList(v)
		if goals == nil {
			fields["goals"] = "must be a list of strings"
		}
	}
	if v, ok := body["equipment"]; ok {
		equipment = stringList(v)
		if equipment == nil {
			fields["equipment"] = "must be a list of strings"
		}
	}
	if v, ok := body["injuries"]; ok {
		injuries = stringList(v)
		if injuries == nil {
			fields["injuries"] = "must be a list of strings"
		}
	}
	experience, _ := body["experience"].(string)
	switch experience {
	case "new", "returning", "steady", "veteran":
	default:
		fields["experience"] = "must be new, returning, steady or veteran"
	}
	if len(goals) > 3 {
		fields["goals"] = "must have at most 3 items"
	}
	if notes, ok := body["injury_notes"]; ok && notes != nil {
		if s2, ok := notes.(string); !ok || len(s2) > 200 {
			fields["injury_notes"] = "must be text of at most 200 characters"
		}
	}
	if len(fields) > 0 {
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "Request body is not valid.", fields)
		return
	}
	if _, ok := body["saved_at"]; !ok {
		rawJSON, _ := json.Marshal(body)
		var m map[string]any
		_ = json.Unmarshal(rawJSON, &m)
		m["saved_at"] = time.Now().UTC().Format(time.RFC3339)
		raw, _ = json.Marshal(m)
		body = m
	}
	stored, _ := json.Marshal(body)
	if _, err := s.DB.Exec(r.Context(),
		`update public.users set onboarding = $2::jsonb where id = $1`, claims.Subject, string(stored)); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not save onboarding answers.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"onboarding": json.RawMessage(stored)})
}

func stringList(v any) []string {
	arr, ok := v.([]any)
	if !ok {
		return nil
	}
	out := make([]string, 0, len(arr))
	for _, item := range arr {
		s, ok := item.(string)
		if !ok {
			return nil
		}
		out = append(out, s)
	}
	return out
}

// ---------------------------------------------------------------------------
// AI plan sync
// ---------------------------------------------------------------------------

// GET /v1/plan — returns the latest saved plan, or null.
func (s *Server) handleGetPlan(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	var raw []byte
	err := s.DB.QueryRow(r.Context(),
		`select plan from public.user_plans where user_id = $1`, claims.Subject).Scan(&raw)
	if errors.Is(err, pgx.ErrNoRows) {
		writeJSON(w, http.StatusOK, map[string]any{"plan": nil})
		return
	}
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the plan.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"plan": json.RawMessage(raw)})
}

type planGenerateRequest struct {
	Goals             []string `json:"goals"`
	Equipment         []string `json:"equipment"`
	Experience        string   `json:"experience"`
	Injuries          []string `json:"injuries"`
	DaysPerWeek       int      `json:"days_per_week"`
	MinutesPerSession int      `json:"minutes_per_session"`
}

// POST /v1/plan/generate — builds a deterministic starter week from the
// onboarding brief and saves it. The shape matches the Flutter PlanDraft.
func (s *Server) handleGeneratePlan(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	var req planGenerateRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	fields := map[string]string{}
	if req.DaysPerWeek < 1 || req.DaysPerWeek > 7 {
		fields["days_per_week"] = "must be between 1 and 7"
	}
	if req.MinutesPerSession < 5 || req.MinutesPerSession > 180 {
		fields["minutes_per_session"] = "must be between 5 and 180"
	}
	switch req.Experience {
	case "new", "returning", "steady", "veteran":
	default:
		fields["experience"] = "must be new, returning, steady or veteran"
	}
	if len(req.Goals) > 3 {
		fields["goals"] = "must have at most 3 items"
	}
	if len(fields) > 0 {
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "Request body is not valid.", fields)
		return
	}
	plan := composePlan(req, time.Now().UTC())
	raw, err := json.Marshal(plan)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not build the plan.", nil)
		return
	}
	if _, err := s.DB.Exec(r.Context(),
		`insert into public.user_plans (user_id, plan, updated_at) values ($1, $2::jsonb, now())
		 on conflict (user_id) do update set plan = excluded.plan, updated_at = now()`,
		claims.Subject, string(raw)); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not save the plan.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"plan": plan})
}

// ---------------------------------------------------------------------------
// Deterministic plan composer (mirror of the Flutter PlanComposer)
// ---------------------------------------------------------------------------

type planDay struct {
	LegNumber int      `json:"leg_number"`
	Title     string   `json:"title"`
	Stat      string   `json:"stat"`
	Minutes   int      `json:"minutes"`
	Blocks    []string `json:"blocks"`
	RestNote  *string  `json:"rest_note"`
}

type planDraft struct {
	Title          string    `json:"title"`
	Summary        string    `json:"summary"`
	Days           []planDay `json:"days"`
	GuardrailNotes []string  `json:"guardrail_notes"`
	GeneratedAt    time.Time `json:"generated_at"`
	IsDraft        bool      `json:"is_draft"`
}

type legTemplate struct {
	title  string
	stat   string
	blocks []string
}

var goalShort = map[string]string{
	"strength": "Stronger", "endurance": "Engine", "agility": "Quick feet",
	"consistency": "Habit", "mobility": "Mobility",
}

var guardrailNotes = map[string]string{
	"knees":     "Knee-friendly swaps applied to squats and footwork.",
	"back":      "Back-safe swaps applied to rows.",
	"shoulders": "Shoulder-friendly swaps applied to pressing.",
	"ankles":    "Low-impact swaps applied to footwork and balance.",
	"heart":     "Keep every session easy, and check with your doctor before you start.",
	"other":     "Skip or swap any move that hurts.",
}

func templatesFor(goal string, equipment []string) []legTemplate {
	gym := contains(equipment, "gym")
	home := contains(equipment, "home") || gym
	switch goal {
	case "strength":
		if gym {
			return []legTemplate{
				{"Strength ladder", "Strength", []string{"Goblet squats · 4 × 8", "Bench press · 4 × 6", "Row · 3 × 10"}},
				{"Posterior chain", "Strength", []string{"Romanian deadlift · 3 × 8", "Lat pulldown · 3 × 10", "Farmer carry · 3 × 30 m"}},
			}
		}
		row := "Backpack rows · 3 × 10"
		if home {
			row = "Dumbbell rows · 3 × 10 each"
		}
		return []legTemplate{
			{"Strength ladder", "Strength", []string{row, "Push-ups · 3 × 8", "Split squats · 3 × 8 each", "Plank · 3 × 30 s"}},
			{"Lower half", "Strength", []string{"Glute bridges · 3 × 12", "Step-ups · 3 × 8 each", "Wall sit · 3 × 30 s"}},
		}
	case "endurance":
		return []legTemplate{
			{"Engine builder", "Endurance", []string{"Easy run or brisk walk · 15 min", "4 × 2 min steady pick-ups", "Cool-down walk · 5 min"}},
			{"Long steady", "Endurance", []string{"Steady run, ride or row · 25 min", "Nasal-breathing finish · 3 min"}},
		}
	case "agility":
		return []legTemplate{
			{"Quick feet", "Agility", []string{"Warm-up marching · 3 min", "Ladder or cone footwork · 6 min", "Single-leg balance · 3 × 30 s each"}},
			{"Turnover", "Agility", []string{"Sprint drills · 6 × 20 m", "Pogo hops · 3 × 10", "Walk-back reset · 2 min"}},
		}
	case "mobility":
		return []legTemplate{
			{"Range and reset", "Agility", []string{"Hip openers · 6 min", "Thoracic twists · 4 min", "Easy breathing · 3 min"}},
			{"Unwind", "Discipline", []string{"Calf and ankle rocks · 3 min", "Hamstring floss · 5 min", "Shoulder circles · 3 min"}},
		}
	default:
		return []legTemplate{
			{"Habit loop", "Discipline", []string{"Ten-minute walk before breakfast", "One set of ten squats every hour", "Stretch for five minutes at night"}},
			{"Easy win", "Discipline", []string{"Pick your next session time and set a reminder", "Walk one extra stop on the way home", "Lights out on time tonight"}},
		}
	}
}

func adaptBlock(block string, injuries map[string]bool) string {
	out := block
	rep := func(old, new string) { out = strings.ReplaceAll(out, old, new) }
	if injuries["knees"] {
		rep("Split squats", "High-box step-ups")
		rep("Goblet squats", "Box squats to a chair")
		rep("skips", "marching steps")
		rep("Ladder or cone footwork", "Side steps")
	}
	if injuries["back"] {
		rep("Dumbbell rows", "Chest-supported rows")
		rep("Row ·", "Chest-supported row ·")
	}
	if injuries["shoulders"] {
		rep("Push-ups", "Wall push-ups")
		rep("Bench press", "Light floor press")
	}
	if injuries["ankles"] {
		rep("skips", "quick rocks")
		rep("Single-leg balance", "Two-leg balance")
		rep("Pogo hops", "Step touches")
	}
	return out
}

func composePlan(req planGenerateRequest, now time.Time) planDraft {
	goals := req.Goals
	if len(goals) == 0 {
		goals = []string{"consistency"}
	}
	var lanes [][]legTemplate
	for _, g := range goals {
		if lane := templatesFor(g, req.Equipment); len(lane) > 0 {
			lanes = append(lanes, lane)
		}
	}
	if len(lanes) == 0 {
		lanes = append(lanes, templatesFor("consistency", req.Equipment))
	}
	blockLimit := 3
	switch req.Experience {
	case "new":
		blockLimit = 2
	case "veteran":
		blockLimit = 9
	}
	injurySet := map[string]bool{}
	for _, i := range req.Injuries {
		injurySet[i] = true
	}
	days := make([]planDay, 0, req.DaysPerWeek)
	for i := 0; i < req.DaysPerWeek; i++ {
		lane := lanes[i%len(lanes)]
		tpl := lane[(i/len(lanes))%len(lane)]
		blocks := make([]string, 0, len(tpl.blocks)+1)
		for n, b := range tpl.blocks {
			if n >= blockLimit {
				break
			}
			blocks = append(blocks, adaptBlock(b, injurySet))
		}
		if req.Experience == "veteran" {
			blocks = append(blocks, "Finisher · 1 min easy pace")
		}
		day := planDay{
			LegNumber: i + 1, Title: tpl.title, Stat: tpl.stat,
			Minutes: req.MinutesPerSession, Blocks: blocks,
		}
		if (i+1)%2 == 0 && i < req.DaysPerWeek-1 {
			note := "Book an easy day after this leg."
			day.RestNote = &note
		}
		days = append(days, day)
	}
	notes := []string{}
	for _, inj := range req.Injuries {
		if inj != "none" {
			if note, ok := guardrailNotes[inj]; ok {
				notes = append(notes, note)
			}
		}
	}
	short := make([]string, 0, 2)
	for _, g := range goals {
		name := goalShort[g]
		if name == "" {
			name = g
		}
		short = append(short, name)
		if len(short) == 2 {
			break
		}
	}
	return planDraft{
		Title:   strings.Join(short, " + ") + " week",
		Summary: itoa(req.DaysPerWeek) + " legs, " + itoa(req.MinutesPerSession) + " minutes each. Shaped by your route card.",
		Days:    days, GuardrailNotes: notes, GeneratedAt: now, IsDraft: true,
	}
}

func contains(list []string, v string) bool {
	for _, s := range list {
		if s == v {
			return true
		}
	}
	return false
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
