package api

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"

	"ascend/backend/internal/auth"
	"ascend/backend/internal/xp"
)

// ---------------------------------------------------------------------------
// Shared helpers: timezone, streaks, stats, milestones
// ---------------------------------------------------------------------------

func userLocation(tz string) *time.Location {
	if tz == "" {
		return time.UTC
	}
	loc, err := time.LoadLocation(tz)
	if err != nil {
		return time.UTC
	}
	return loc
}

func localDate(t time.Time, loc *time.Location) string {
	return t.In(loc).Format("2006-01-02")
}

func (s *Server) userTimezone(ctx context.Context, userID string) string {
	var tz string
	err := s.DB.QueryRow(ctx, `select timezone from public.users where id = $1`, userID).Scan(&tz)
	if err != nil || tz == "" {
		return "UTC"
	}
	return tz
}

// touchStreak updates the streak for activity on localDate. Runs in a tx.
func touchStreak(ctx context.Context, tx pgx.Tx, userID, date string) error {
	if _, err := tx.Exec(ctx,
		`insert into public.streaks (user_id) values ($1) on conflict (user_id) do nothing`, userID); err != nil {
		return err
	}
	var current, longest int
	var last *time.Time
	if err := tx.QueryRow(ctx,
		`select current_days, longest_days, last_active_date from public.streaks where user_id = $1 for update`, userID,
	).Scan(&current, &longest, &last); err != nil {
		return err
	}
	day, _ := time.Parse("2006-01-02", date)
	if last != nil && last.Format("2006-01-02") == date {
		return nil
	}
	if last != nil && last.Format("2006-01-02") == day.AddDate(0, 0, -1).Format("2006-01-02") {
		current++
	} else {
		current = 1
	}
	if current > longest {
		longest = current
	}
	_, err := tx.Exec(ctx,
		`update public.streaks set current_days = $2, longest_days = $3, last_active_date = $4 where user_id = $1`,
		userID, current, longest, date)
	return err
}

// remainingCaps returns the remaining daily cap per stat for localDate.
func remainingCaps(ctx context.Context, tx pgx.Tx, userID, date string) (map[string]int64, error) {
	var used xp.StatXP
	err := tx.QueryRow(ctx,
		`select coalesce(sum(strength_xp),0)::int, coalesce(sum(endurance_xp),0)::int,
		        coalesce(sum(agility_xp),0)::int, coalesce(sum(discipline_xp),0)::int
		 from public.xp_events where user_id = $1 and local_date = $2`,
		userID, date,
	).Scan(&used.Strength, &used.Endurance, &used.Agility, &used.Discipline)
	if err != nil {
		return nil, err
	}
	rem := make(map[string]int64, 4)
	for _, stat := range xp.AllStats {
		left := xp.DailyCap(stat) - int64(used.Get(stat))
		if left < 0 {
			left = 0
		}
		rem[stat] = left
	}
	return rem, nil
}

// statLevels reads the current XP and level of the four stats.
func statLevels(ctx context.Context, tx pgx.Tx, userID string) (map[string]int64, error) {
	rows, err := tx.Query(ctx, `select stat::text, xp from public.user_stats where user_id = $1`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]int64{}
	for rows.Next() {
		var stat string
		var x int64
		if err := rows.Scan(&stat, &x); err != nil {
			return nil, err
		}
		out[stat] = x
	}
	return out, rows.Err()
}

// addStatXP adds XP to one stat pool. Runs in a tx.
func addStatXP(ctx context.Context, tx pgx.Tx, userID, stat string, amount int) error {
	if amount <= 0 {
		return nil
	}
	_, err := tx.Exec(ctx,
		`insert into public.user_stats (user_id, stat, xp) values ($1, $2::public.stat_kind, $3)
		 on conflict (user_id, stat) do update set xp = public.user_stats.xp + excluded.xp`,
		userID, stat, amount)
	return err
}

type milestoneAward struct {
	Code string `json:"code"`
	XP   int    `json:"xp"`
}

type milestoneDef struct {
	code     string
	amount   int
	discXP   int
	achieved bool
}

// applyMilestones pays one-time milestones once each (xp_events unique index).
func applyMilestones(ctx context.Context, tx pgx.Tx, userID, date string) ([]milestoneAward, error) {
	var workouts, minutes int64
	if err := tx.QueryRow(ctx,
		`select count(*), coalesce(sum(duration_minutes),0)
		 from public.workout_sessions where user_id = $1`, userID,
	).Scan(&workouts, &minutes); err != nil {
		return nil, err
	}
	var rankC, rankS bool
	if err := tx.QueryRow(ctx,
		`select exists(select 1 from public.workout_sessions where user_id = $1 and workout_rank in ('C','B','A','S')),
		        exists(select 1 from public.workout_sessions where user_id = $1 and workout_rank = 'S')`, userID,
	).Scan(&rankC, &rankS); err != nil {
		return nil, err
	}
	var streak int
	if err := tx.QueryRow(ctx, `select current_days from public.streaks where user_id = $1`, userID).Scan(&streak); err != nil {
		if !errors.Is(err, pgx.ErrNoRows) {
			return nil, err
		}
	}
	defs := []milestoneDef{
		{"first_workout", 100, 0, workouts >= 1},
		{"workouts_10", 250, 0, workouts >= 10},
		{"workouts_50", 800, 0, workouts >= 50},
		{"workouts_100", 1500, 0, workouts >= 100},
		{"workouts_250", 3500, 0, workouts >= 250},
		{"workouts_500", 7500, 0, workouts >= 500},
		{"minutes_1000", 300, 0, minutes >= 1000},
		{"minutes_5000", 1200, 0, minutes >= 5000},
		{"minutes_10000", 2500, 0, minutes >= 10000},
		{"minutes_25000", 6000, 0, minutes >= 25000},
		{"rank_c_plus", 500, 0, rankC},
		{"rank_s", 1000, 0, rankS},
		{"streak_7", 200, 200, streak >= 7},
		{"streak_30", 750, 750, streak >= 30},
		{"streak_100", 2500, 2500, streak >= 100},
		{"streak_365", 8000, 8000, streak >= 365},
	}
	var awarded []milestoneAward
	for _, d := range defs {
		if !d.achieved {
			continue
		}
		var id int64
		err := tx.QueryRow(ctx,
			`insert into public.xp_events
			   (user_id, source, amount, discipline_xp, milestone_code, local_date, idempotency_key)
			 values ($1, 'milestone', $2, $3, $4, $5, $6)
			 on conflict do nothing
			 returning id`,
			userID, d.amount, d.discXP, d.code, date, "milestone:"+userID+":"+d.code,
		).Scan(&id)
		if errors.Is(err, pgx.ErrNoRows) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if _, err := tx.Exec(ctx, `update public.users set total_xp = total_xp + $2 where id = $1`, userID, d.amount); err != nil {
			return nil, err
		}
		if err := addStatXP(ctx, tx, userID, xp.StatDiscipline, d.discXP); err != nil {
			return nil, err
		}
		awarded = append(awarded, milestoneAward{Code: d.code, XP: d.amount})
	}
	return awarded, nil
}

// ---------------------------------------------------------------------------
// Workouts
// ---------------------------------------------------------------------------

type workoutSummary struct {
	ID              string  `json:"id"`
	Slug            string  `json:"slug"`
	Name            string  `json:"name"`
	Description     *string `json:"description"`
	ActivityType    string  `json:"activity_type"`
	Rank            string  `json:"rank"`
	RankMultiplier  float64 `json:"rank_multiplier"`
	EstimatedMinute int     `json:"estimated_minutes"`
}

type exerciseJSON struct {
	ID           string  `json:"id"`
	Position     int     `json:"position"`
	Name         string  `json:"name"`
	Instructions *string `json:"instructions"`
	TargetMetric string  `json:"target_metric"`
	TargetValue  *int    `json:"target_value"`
	RestSeconds  int     `json:"rest_seconds"`
}

// GET /v1/workouts
func (s *Server) handleListWorkouts(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	limit := 20
	if raw := q.Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > 50 {
			writeError(w, r, http.StatusBadRequest, "bad_query", "limit must be between 1 and 50.", nil)
			return
		}
		limit = n
	}
	activityType := q.Get("activity_type")
	rank := q.Get("rank")
	var afterSlug *string
	if raw := q.Get("cursor"); raw != "" {
		decoded, err := base64.RawURLEncoding.DecodeString(raw)
		if err != nil || len(decoded) > 256 {
			writeError(w, r, http.StatusBadRequest, "bad_query", "cursor is not valid.", nil)
			return
		}
		slug := string(decoded)
		afterSlug = &slug
	}
	rows, err := s.DB.Query(r.Context(),
		`select id::text, slug, name, description, activity_type::text, workout_rank::text,
		        rank_multiplier::float8, estimated_minutes
		 from public.workouts
		 where is_public
		   and ($1 = '' or activity_type::text = $1)
		   and ($2 = '' or workout_rank::text = $2)
		   and ($3::text is null or slug > $3)
		 order by slug
		 limit $4`,
		activityType, rank, afterSlug, limit+1)
	if err != nil {
		s.Log.Error("workouts query failed", "error", err.Error())
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load workouts.", nil)
		return
	}
	defer rows.Close()
	items := make([]workoutSummary, 0, limit+1)
	for rows.Next() {
		var ws workoutSummary
		if err := rows.Scan(&ws.ID, &ws.Slug, &ws.Name, &ws.Description, &ws.ActivityType, &ws.Rank,
			&ws.RankMultiplier, &ws.EstimatedMinute); err != nil {
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load workouts.", nil)
			return
		}
		items = append(items, ws)
	}
	var next any
	if len(items) > limit {
		items = items[:limit]
		next = base64.RawURLEncoding.EncodeToString([]byte(items[limit-1].Slug))
	}
	writeJSON(w, http.StatusOK, map[string]any{"data": items, "next_cursor": next})
}

// GET /v1/workouts/{id}
func (s *Server) handleGetWorkout(w http.ResponseWriter, r *http.Request) {
	id := chi.URLParam(r, "id")
	if !validUUID(id) {
		writeError(w, r, http.StatusBadRequest, "bad_query", "Workout id is not valid.", nil)
		return
	}
	var ws workoutSummary
	err := s.DB.QueryRow(r.Context(),
		`select id::text, slug, name, description, activity_type::text, workout_rank::text,
		        rank_multiplier::float8, estimated_minutes
		 from public.workouts where id = $1 and is_public`, id,
	).Scan(&ws.ID, &ws.Slug, &ws.Name, &ws.Description, &ws.ActivityType, &ws.Rank, &ws.RankMultiplier, &ws.EstimatedMinute)
	if errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusNotFound, "not_found", "Workout not found.", nil)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the workout.", nil)
		return
	}
	rows, err := s.DB.Query(r.Context(),
		`select id::text, position, name, instructions, target_metric, target_value, rest_seconds
		 from public.exercises where workout_id = $1 order by position`, id)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load exercises.", nil)
		return
	}
	defer rows.Close()
	exercises := []exerciseJSON{}
	for rows.Next() {
		var e exerciseJSON
		if err := rows.Scan(&e.ID, &e.Position, &e.Name, &e.Instructions, &e.TargetMetric, &e.TargetValue, &e.RestSeconds); err != nil {
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load exercises.", nil)
			return
		}
		exercises = append(exercises, e)
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"id": ws.ID, "slug": ws.Slug, "name": ws.Name, "description": ws.Description,
		"activity_type": ws.ActivityType, "rank": ws.Rank, "rank_multiplier": ws.RankMultiplier,
		"estimated_minutes": ws.EstimatedMinute, "exercises": exercises,
	})
}

// ---------------------------------------------------------------------------
// Sessions
// ---------------------------------------------------------------------------

type sessionCreateRequest struct {
	ClientSessionID string     `json:"client_session_id"`
	WorkoutID       *string    `json:"workout_id"`
	ActivityKey     string     `json:"activity_key"`
	ActivityType    string     `json:"activity_type"`
	DurationMinutes int        `json:"duration_minutes"`
	Intensity       string     `json:"intensity"`
	PerformedAt     *time.Time `json:"performed_at"`
	Notes           *string    `json:"notes"`
}

type sessionJSON struct {
	ID              string    `json:"id"`
	WorkoutID       *string   `json:"workout_id"`
	ActivityKey     string    `json:"activity_key"`
	ActivityType    string    `json:"activity_type"`
	DurationMinutes int       `json:"duration_minutes"`
	Intensity       string    `json:"intensity"`
	WorkoutRank     string    `json:"workout_rank"`
	PerformedAt     time.Time `json:"performed_at"`
	LocalDate       string    `json:"local_date"`
	Notes           *string   `json:"notes"`
	XPAwarded       *int      `json:"xp_awarded,omitempty"`
}

type statAward struct {
	Stat        string `json:"stat"`
	XPGained    int    `json:"xp_gained"`
	LevelBefore int    `json:"level_before"`
	LevelAfter  int    `json:"level_after"`
	Level       int    `json:"level"`
}

type awardJSON struct {
	XPAwarded   int              `json:"xp_awarded"`
	Breakdown   *xp.Breakdown    `json:"breakdown"`
	LevelBefore int              `json:"level_before"`
	LevelAfter  int              `json:"level_after"`
	RankBefore  string           `json:"rank_before"`
	RankAfter   string           `json:"rank_after"`
	Stats       []statAward      `json:"stats"`
	Milestones  []milestoneAward `json:"milestones"`
	Replay      bool             `json:"replay,omitempty"`
}

var validActivityTypes = map[string]bool{
	"strength": true, "endurance": true, "agility": true, "circuit": true,
	"hiit": true, "sprint": true, "mobility": true,
}

var validIntensities = map[string]bool{"light": true, "moderate": true, "hard": true, "max": true}

// POST /v1/sessions — log a workout session and award XP (idempotent).
func (s *Server) handleCreateSession(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject

	var req sessionCreateRequest
	if err := decodeJSON(r, &req); err != nil {
		writeError(w, r, http.StatusBadRequest, "bad_json", "Request body is not valid JSON.", nil)
		return
	}
	fields := map[string]string{}
	if !validUUID(req.ClientSessionID) {
		fields["client_session_id"] = "must be a UUID"
	}
	if req.WorkoutID != nil && *req.WorkoutID != "" && !validUUID(*req.WorkoutID) {
		fields["workout_id"] = "must be a UUID"
	}
	if strings.TrimSpace(req.ActivityKey) == "" && (req.WorkoutID == nil || *req.WorkoutID == "") {
		fields["activity_key"] = "is required when workout_id is empty"
	}
	if len(req.ActivityKey) > 128 {
		fields["activity_key"] = "must be at most 128 characters"
	}
	if !validActivityTypes[req.ActivityType] {
		fields["activity_type"] = "must be a known activity type"
	}
	if req.DurationMinutes < 1 || req.DurationMinutes > 600 {
		fields["duration_minutes"] = "must be between 1 and 600"
	}
	if !validIntensities[req.Intensity] {
		fields["intensity"] = "must be light, moderate, hard or max"
	}
	now := time.Now().UTC()
	if req.PerformedAt == nil {
		fields["performed_at"] = "is required"
	} else if req.PerformedAt.Before(now.Add(-48*time.Hour)) || req.PerformedAt.After(now.Add(5*time.Minute)) {
		fields["performed_at"] = "must be within the last 48 hours and no more than 5 minutes ahead"
	}
	if req.Notes != nil && len(*req.Notes) > 500 {
		fields["notes"] = "must be at most 500 characters"
	}
	if len(fields) > 0 {
		writeError(w, r, http.StatusUnprocessableEntity, "validation_failed", "Request body is not valid.", fields)
		return
	}

	loc := userLocation(s.userTimezone(r.Context(), uid))
	date := localDate(*req.PerformedAt, loc)

	// Repeat / idempotency check (outside the lock; the lock re-checks below).
	var existingUser string
	err := s.DB.QueryRow(r.Context(),
		`select user_id::text from public.workout_sessions where id = $1`, req.ClientSessionID,
	).Scan(&existingUser)
	if err == nil {
		s.respondExistingSession(w, r, existingUser, uid, req)
		return
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not check the session.", nil)
		return
	}

	ctx := r.Context()
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not start the transaction.", nil)
		return
	}
	defer func() { _ = tx.Rollback(ctx) }()

	if _, err := tx.Exec(ctx, `select pg_advisory_xact_lock(hashtextextended($1, 0))`, uid+":"+date); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not lock.", nil)
		return
	}
	var raceUser string
	err = tx.QueryRow(ctx, `select user_id::text from public.workout_sessions where id = $1`, req.ClientSessionID).Scan(&raceUser)
	if err == nil {
		_ = tx.Rollback(ctx)
		s.respondExistingSession(w, r, raceUser, uid, req)
		return
	}

	// Resolve the catalog workout when given: rank and type come from the DB.
	activityType := req.ActivityType
	rank := "E"
	activityKey := strings.TrimSpace(req.ActivityKey)
	var workoutID *string
	if req.WorkoutID != nil && *req.WorkoutID != "" {
		var catType, catRank string
		var isPublic bool
		err := tx.QueryRow(ctx,
			`select activity_type::text, workout_rank::text, is_public from public.workouts where id = $1`,
			*req.WorkoutID,
		).Scan(&catType, &catRank, &isPublic)
		if errors.Is(err, pgx.ErrNoRows) || (err == nil && !isPublic) {
			writeError(w, r, http.StatusNotFound, "workout_not_found", "Workout not found.", nil)
			return
		}
		if err != nil {
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the workout.", nil)
			return
		}
		activityType = catType
		rank = catRank
		activityKey = "workout:" + *req.WorkoutID
		workoutID = req.WorkoutID
	}

	var repeatCount int
	if err := tx.QueryRow(ctx,
		`select count(*) from public.workout_sessions where user_id = $1 and local_date = $2 and activity_key = $3`,
		uid, date, activityKey,
	).Scan(&repeatCount); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not count repeats.", nil)
		return
	}
	rem, err := remainingCaps(ctx, tx, uid, date)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not read daily caps.", nil)
		return
	}

	var totalBefore int64
	var levelBefore int
	if err := tx.QueryRow(ctx, `select total_xp, level::int from public.users where id = $1`, uid).
		Scan(&totalBefore, &levelBefore); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the profile.", nil)
		return
	}
	rankBefore := xp.RankFromLevel(levelBefore)

	awarded, breakdown := xp.ComputeSession(req.DurationMinutes, req.Intensity, activityType, rank, repeatCount+1, rem)
	statsBefore, err := statLevels(ctx, tx, uid)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not read stats.", nil)
		return
	}

	breakdownJSON, _ := json.Marshal(breakdown)
	if _, err := tx.Exec(ctx,
		`insert into public.workout_sessions
		   (id, user_id, workout_id, activity_key, activity_type, duration_minutes, intensity,
		    workout_rank, performed_at, local_date, notes, xp_awarded, xp_breakdown)
		 values ($1, $2, $3, $4, $5::public.activity_type, $6, $7::public.intensity_level,
		         $8::public.rank_tier, $9, $10, $11, $12, $13::jsonb)`,
		req.ClientSessionID, uid, workoutID, activityKey, activityType, req.DurationMinutes, req.Intensity,
		rank, req.PerformedAt.UTC(), date, req.Notes, awarded, breakdownJSON,
	); err != nil {
		s.Log.Error("session insert failed", "error", err.Error())
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not save the session.", nil)
		return
	}

	statAwards := []statAward{}
	if awarded > 0 {
		if _, err := tx.Exec(ctx,
			`insert into public.xp_events
			   (user_id, source, amount, strength_xp, endurance_xp, agility_xp, discipline_xp,
			    session_id, local_date, idempotency_key)
			 values ($1, 'workout', $2, $3, $4, $5, $6, $7, $8, $9)`,
			uid, awarded, breakdown.Stats.Strength, breakdown.Stats.Endurance,
			breakdown.Stats.Agility, breakdown.Stats.Discipline,
			req.ClientSessionID, date, "session:"+req.ClientSessionID,
		); err != nil {
			s.Log.Error("xp event insert failed", "error", err.Error())
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not save the XP.", nil)
			return
		}
		if _, err := tx.Exec(ctx, `update public.users set total_xp = total_xp + $2 where id = $1`, uid, awarded); err != nil {
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not update totals.", nil)
			return
		}
		for _, stat := range xp.AllStats {
			gained := breakdown.Stats.Get(stat)
			if gained <= 0 {
				continue
			}
			if err := addStatXP(ctx, tx, uid, stat, gained); err != nil {
				writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not update stats.", nil)
				return
			}
			before := xp.LevelFromXP(statsBefore[stat])
			after := xp.LevelFromXP(statsBefore[stat] + int64(gained))
			statAwards = append(statAwards, statAward{
				Stat: stat, XPGained: gained, LevelBefore: before, LevelAfter: after, Level: after,
			})
		}
		if err := touchStreak(ctx, tx, uid, date); err != nil {
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not update the streak.", nil)
			return
		}
	}

	milestones, err := applyMilestones(ctx, tx, uid, date)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not apply milestones.", nil)
		return
	}
	if err := tx.Commit(ctx); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not save the session.", nil)
		return
	}

	levelAfter := xp.LevelFromXP(totalBefore + int64(awarded))
	if len(milestones) > 0 {
		// Milestone XP also counts for the level shown after this session.
		var totalNow int64
		_ = s.DB.QueryRow(ctx, `select total_xp from public.users where id = $1`, uid).Scan(&totalNow)
		levelAfter = xp.LevelFromXP(totalNow)
	}

	writeJSON(w, http.StatusCreated, map[string]any{
		"session": sessionJSON{
			ID: req.ClientSessionID, WorkoutID: workoutID, ActivityKey: activityKey,
			ActivityType: activityType, DurationMinutes: req.DurationMinutes, Intensity: req.Intensity,
			WorkoutRank: rank, PerformedAt: req.PerformedAt.UTC(), LocalDate: date, Notes: req.Notes,
		},
		"award": awardJSON{
			XPAwarded: awarded, Breakdown: &breakdown,
			LevelBefore: levelBefore, LevelAfter: levelAfter,
			RankBefore: rankBefore, RankAfter: xp.RankFromLevel(levelAfter),
			Stats: statAwards, Milestones: nonNilMilestones(milestones),
		},
	})
}

func nonNilMilestones(m []milestoneAward) []milestoneAward {
	if m == nil {
		return []milestoneAward{}
	}
	return m
}

// respondExistingSession answers a replay of an already stored client_session_id.
func (s *Server) respondExistingSession(w http.ResponseWriter, r *http.Request, existingUser, uid string, req sessionCreateRequest) {
	ctx := r.Context()
	if existingUser != uid {
		writeError(w, r, http.StatusConflict, "session_already_awarded", "This session id is already used.", nil)
		return
	}
	var sess sessionJSON
	var xpAwarded int
	var breakdownRaw []byte
	err := s.DB.QueryRow(ctx,
		`select id::text, workout_id::text, activity_key, activity_type::text, duration_minutes,
		        intensity::text, workout_rank::text, performed_at, local_date::text, notes, xp_awarded, xp_breakdown
		 from public.workout_sessions where id = $1`, req.ClientSessionID,
	).Scan(&sess.ID, &sess.WorkoutID, &sess.ActivityKey, &sess.ActivityType, &sess.DurationMinutes,
		&sess.Intensity, &sess.WorkoutRank, &sess.PerformedAt, &sess.LocalDate, &sess.Notes, &xpAwarded, &breakdownRaw)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the session.", nil)
		return
	}
	if req.WorkoutID != nil && *req.WorkoutID != "" {
		if sess.WorkoutID == nil || *sess.WorkoutID != *req.WorkoutID {
			// Different payload for the same id: reject, do not double-award.
			writeError(w, r, http.StatusConflict, "session_already_awarded", "This session id is already used with a different workout.", nil)
			return
		}
	} else if sess.ActivityKey != strings.TrimSpace(req.ActivityKey) || sess.ActivityType != req.ActivityType ||
		sess.DurationMinutes != req.DurationMinutes || sess.Intensity != req.Intensity {
		writeError(w, r, http.StatusConflict, "session_already_awarded", "This session id is already used with different values.", nil)
		return
	}
	sess.PerformedAt = sess.PerformedAt.UTC()
	var breakdown *xp.Breakdown
	if len(breakdownRaw) > 0 {
		var b xp.Breakdown
		if json.Unmarshal(breakdownRaw, &b) == nil {
			breakdown = &b
		}
	}
	user, err := s.loadUser(ctx, uid)
	level := 1
	rank := "E"
	if err == nil {
		level = user.Level
		rank = user.Rank
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"session": sess,
		"award": awardJSON{
			XPAwarded: xpAwarded, Breakdown: breakdown,
			LevelBefore: level, LevelAfter: level, RankBefore: rank, RankAfter: rank,
			Stats: []statAward{}, Milestones: []milestoneAward{}, Replay: true,
		},
	})
}

// GET /v1/sessions — own session history.
func (s *Server) handleListSessions(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	q := r.URL.Query()
	limit := 20
	if raw := q.Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > 50 {
			writeError(w, r, http.StatusBadRequest, "bad_query", "limit must be between 1 and 50.", nil)
			return
		}
		limit = n
	}
	var cursorTime *time.Time
	var cursorID *string
	if raw := q.Get("cursor"); raw != "" {
		decoded, err := base64.RawURLEncoding.DecodeString(raw)
		if err != nil {
			writeError(w, r, http.StatusBadRequest, "bad_query", "cursor is not valid.", nil)
			return
		}
		parts := strings.SplitN(string(decoded), "|", 2)
		if len(parts) != 2 {
			writeError(w, r, http.StatusBadRequest, "bad_query", "cursor is not valid.", nil)
			return
		}
		t, err := time.Parse(time.RFC3339Nano, parts[0])
		if err != nil || !validUUID(parts[1]) {
			writeError(w, r, http.StatusBadRequest, "bad_query", "cursor is not valid.", nil)
			return
		}
		cursorTime = &t
		cursorID = &parts[1]
	}
	rows, err := s.DB.Query(r.Context(),
		`select id::text, workout_id::text, activity_key, activity_type::text, duration_minutes,
		        intensity::text, workout_rank::text, performed_at, local_date::text, notes, xp_awarded
		 from public.workout_sessions
		 where user_id = $1
		   and ($2::timestamptz is null or (performed_at, id) < ($2, $3::uuid))
		 order by performed_at desc, id desc
		 limit $4`, uid, cursorTime, cursorID, limit+1)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load sessions.", nil)
		return
	}
	defer rows.Close()
	items := []sessionJSON{}
	for rows.Next() {
		var sess sessionJSON
		var xpAwarded int
		if err := rows.Scan(&sess.ID, &sess.WorkoutID, &sess.ActivityKey, &sess.ActivityType, &sess.DurationMinutes,
			&sess.Intensity, &sess.WorkoutRank, &sess.PerformedAt, &sess.LocalDate, &sess.Notes, &xpAwarded); err != nil {
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load sessions.", nil)
			return
		}
		sess.PerformedAt = sess.PerformedAt.UTC()
		sess.XPAwarded = &xpAwarded
		items = append(items, sess)
	}
	var next any
	if len(items) > limit {
		items = items[:limit]
		last := items[limit-1]
		next = base64.RawURLEncoding.EncodeToString([]byte(last.PerformedAt.Format(time.RFC3339Nano) + "|" + last.ID))
	}
	writeJSON(w, http.StatusOK, map[string]any{"data": items, "next_cursor": next})
}

// GET /v1/sessions/{id}
func (s *Server) handleGetSession(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	id := chi.URLParam(r, "id")
	if !validUUID(id) {
		writeError(w, r, http.StatusBadRequest, "bad_query", "Session id is not valid.", nil)
		return
	}
	var sess sessionJSON
	var xpAwarded int
	var breakdownRaw []byte
	err := s.DB.QueryRow(r.Context(),
		`select id::text, workout_id::text, activity_key, activity_type::text, duration_minutes,
		        intensity::text, workout_rank::text, performed_at, local_date::text, notes, xp_awarded, xp_breakdown
		 from public.workout_sessions where id = $1 and user_id = $2`, id, claims.Subject,
	).Scan(&sess.ID, &sess.WorkoutID, &sess.ActivityKey, &sess.ActivityType, &sess.DurationMinutes,
		&sess.Intensity, &sess.WorkoutRank, &sess.PerformedAt, &sess.LocalDate, &sess.Notes, &xpAwarded, &breakdownRaw)
	if errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusNotFound, "not_found", "Session not found.", nil)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the session.", nil)
		return
	}
	sess.PerformedAt = sess.PerformedAt.UTC()
	sess.XPAwarded = &xpAwarded
	var breakdown any
	if len(breakdownRaw) > 0 {
		var b map[string]any
		if json.Unmarshal(breakdownRaw, &b) == nil {
			breakdown = b
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"session": sess,
		"award":   map[string]any{"xp_awarded": xpAwarded, "breakdown": breakdown},
	})
}

// GET /v1/xp/events — own XP ledger.
func (s *Server) handleListXPEvents(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	q := r.URL.Query()
	limit := 20
	if raw := q.Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > 100 {
			writeError(w, r, http.StatusBadRequest, "bad_query", "limit must be between 1 and 100.", nil)
			return
		}
		limit = n
	}
	var beforeID *int64
	if raw := q.Get("cursor"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			writeError(w, r, http.StatusBadRequest, "bad_query", "cursor is not valid.", nil)
			return
		}
		beforeID = &n
	}
	source := q.Get("source")
	rows, err := s.DB.Query(r.Context(),
		`select id, source::text, amount, strength_xp, endurance_xp, agility_xp, discipline_xp,
		        session_id::text, quest_id::text, milestone_code, local_date::text, created_at
		 from public.xp_events
		 where user_id = $1
		   and ($2 = '' or source::text = $2)
		   and ($3::bigint is null or id < $3)
		 order by id desc
		 limit $4`, claims.Subject, source, beforeID, limit+1)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load XP history.", nil)
		return
	}
	defer rows.Close()
	data := []map[string]any{}
	ids := []int64{}
	for rows.Next() {
		var (
			id                                      int64
			src                                     string
			amount, st, en, ag, disc                int
			sessionID, questID, milestoneCode, date *string
			createdAt                               time.Time
		)
		if err := rows.Scan(&id, &src, &amount, &st, &en, &ag, &disc, &sessionID, &questID, &milestoneCode, &date, &createdAt); err != nil {
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load XP history.", nil)
			return
		}
		ids = append(ids, id)
		data = append(data, map[string]any{
			"id": id, "source": src, "amount": amount,
			"stats":      map[string]int{"strength": st, "endurance": en, "agility": ag, "discipline": disc},
			"session_id": sessionID, "quest_id": questID, "milestone_code": milestoneCode,
			"local_date": date, "created_at": createdAt.UTC(),
		})
	}
	var next any
	if len(data) > limit {
		data = data[:limit]
		next = strconv.FormatInt(ids[limit-1], 10)
	}
	writeJSON(w, http.StatusOK, map[string]any{"data": data, "next_cursor": next})
}

// make sure sort is used (kept for stable imports in future edits)
var _ = sort.Strings
