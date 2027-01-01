package api

import (
	"context"
	"errors"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"

	"ascend/backend/internal/auth"
	"ascend/backend/internal/config"
	"ascend/backend/internal/xp"
)

// ---------------------------------------------------------------------------
// Quests
// ---------------------------------------------------------------------------

type questItem struct {
	UserQuestID string     `json:"user_quest_id"`
	QuestID     string     `json:"quest_id"`
	Code        *string    `json:"code"`
	Title       string     `json:"title"`
	Description *string    `json:"description"`
	Scope       string     `json:"scope"`
	XPReward    int        `json:"xp_reward"`
	DiscXp      int        `json:"discipline_xp"`
	Status      string     `json:"status"`
	CompletedAt *time.Time `json:"completed_at"`
}

// ensureSystemQuests inserts the two official daily quests if the catalog is
// empty, so a fresh Supabase project has quests to assign.
func (s *Server) ensureSystemQuests(ctx context.Context) error {
	_, err := s.DB.Exec(ctx,
		`insert into public.quests (code, title, description, scope, xp_reward, discipline_xp)
		 values
		   ('daily_quest', 'Daily Quest', 'Log one workout today to complete your daily quest.', 'daily', 50, 50),
		   ('rest_day_checkin', 'Rest-Day Check-In', 'Check in on a rest day to keep your streak.', 'daily', 20, 20)
		 on conflict (code) do nothing`)
	return err
}

// loadTodayQuests assigns missing active daily quests to the user's local date.
func (s *Server) loadTodayQuests(ctx context.Context, uid, date string) ([]questItem, error) {
	if _, err := s.DB.Exec(ctx,
		`insert into public.user_quests (user_id, quest_id, quest_date)
		 select $1, q.id, $2::date
		 from public.quests q
		 where q.is_active and q.scope = 'daily'
		 on conflict (user_id, quest_id, quest_date) do nothing`, uid, date); err != nil {
		return nil, err
	}
	rows, err := s.DB.Query(ctx,
		`select uq.id::text, uq.quest_id::text, q.code, q.title, q.description, q.scope::text,
		        q.xp_reward, q.discipline_xp, uq.status::text, uq.completed_at
		 from public.user_quests uq
		 join public.quests q on q.id = uq.quest_id
		 where uq.user_id = $1 and uq.quest_date = $2::date
		 order by q.code nulls last, q.title`, uid, date)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []questItem{}
	for rows.Next() {
		var q questItem
		if err := rows.Scan(&q.UserQuestID, &q.QuestID, &q.Code, &q.Title, &q.Description, &q.Scope,
			&q.XPReward, &q.DiscXp, &q.Status, &q.CompletedAt); err != nil {
			return nil, err
		}
		if q.CompletedAt != nil {
			t := q.CompletedAt.UTC()
			q.CompletedAt = &t
		}
		items = append(items, q)
	}
	return items, rows.Err()
}

// GET /v1/quests/today
func (s *Server) handleQuestsToday(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	ctx := r.Context()
	if err := s.ensureSystemQuests(ctx); err != nil {
		s.Log.Error("quest seed failed", "error", err.Error())
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load quests.", nil)
		return
	}
	loc := userLocation(s.userTimezone(ctx, claims.Subject))
	date := localDate(time.Now().UTC(), loc)
	items, err := s.loadTodayQuests(ctx, claims.Subject, date)
	if err != nil {
		s.Log.Error("quests query failed", "error", err.Error())
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load quests.", nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"date": date, "quests": items})
}

// POST /v1/quests/{id}/complete — id is the user_quest_id.
func (s *Server) handleQuestComplete(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	id := chi.URLParam(r, "id")
	if !validUUID(id) {
		writeError(w, r, http.StatusBadRequest, "bad_query", "Quest id is not valid.", nil)
		return
	}
	ctx := r.Context()
	loc := userLocation(s.userTimezone(ctx, uid))
	date := localDate(time.Now().UTC(), loc)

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

	var (
		questID, code, title, scope, status string
		description                         *string
		questDate                           time.Time
		xpReward, discXp                    int
		completedAt                         *time.Time
	)
	err = tx.QueryRow(ctx,
		`select uq.quest_id::text, coalesce(q.code, ''), q.title, q.description, q.scope::text,
		        uq.status::text, uq.quest_date, q.xp_reward, q.discipline_xp, uq.completed_at
		 from public.user_quests uq
		 join public.quests q on q.id = uq.quest_id
		 where uq.id = $1 and uq.user_id = $2
		 for update of uq`, id, uid,
	).Scan(&questID, &code, &title, &description, &scope, &status, &questDate, &xpReward, &discXp, &completedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusNotFound, "not_found", "Quest not found.", nil)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the quest.", nil)
		return
	}
	if status == "completed" {
		writeError(w, r, http.StatusConflict, "already_completed", "This quest is already completed.", nil)
		return
	}
	if status != "assigned" || questDate.Format("2006-01-02") != date {
		writeError(w, r, http.StatusConflict, "not_eligible", "This quest cannot be completed today.", nil)
		return
	}

	rem, err := remainingCaps(ctx, tx, uid, date)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not read daily caps.", nil)
		return
	}
	discAward := discXp
	if int64(discAward) > rem[xp.StatDiscipline] {
		discAward = int(rem[xp.StatDiscipline])
	}
	if discAward < 0 {
		discAward = 0
	}
	if discAward > xpReward {
		discAward = xpReward
	}
	source := "quest"
	if code == "rest_day_checkin" {
		source = "checkin"
	}

	var totalBefore int64
	var levelBefore int
	if err := tx.QueryRow(ctx, `select total_xp, level::int from public.users where id = $1`, uid).
		Scan(&totalBefore, &levelBefore); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the profile.", nil)
		return
	}
	statsBefore, err := statLevels(ctx, tx, uid)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not read stats.", nil)
		return
	}
	now := time.Now().UTC()
	if _, err := tx.Exec(ctx,
		`insert into public.xp_events
		   (user_id, source, amount, discipline_xp, quest_id, local_date, idempotency_key)
		 values ($1, $2::public.xp_source, $3, $4, $5, $6, $7)`,
		uid, source, xpReward, discAward, questID, date, "quest:"+id,
	); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not award the quest XP.", nil)
		return
	}
	if _, err := tx.Exec(ctx,
		`update public.user_quests set status = 'completed', completed_at = $2, xp_awarded = $3 where id = $1`,
		id, now, xpReward); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not update the quest.", nil)
		return
	}
	if _, err := tx.Exec(ctx, `update public.users set total_xp = total_xp + $2 where id = $1`, uid, xpReward); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not update totals.", nil)
		return
	}
	if err := addStatXP(ctx, tx, uid, xp.StatDiscipline, discAward); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not update stats.", nil)
		return
	}
	if err := touchStreak(ctx, tx, uid, date); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not update the streak.", nil)
		return
	}
	milestones, err := applyMilestones(ctx, tx, uid, date)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not apply milestones.", nil)
		return
	}
	if err := tx.Commit(ctx); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not save the quest.", nil)
		return
	}

	var totalAfter int64
	_ = s.DB.QueryRow(ctx, `select total_xp from public.users where id = $1`, uid).Scan(&totalAfter)
	levelAfter := xp.LevelFromXP(totalAfter)
	stats := []statAward{}
	if discAward > 0 {
		before := xp.LevelFromXP(statsBefore[xp.StatDiscipline])
		after := xp.LevelFromXP(statsBefore[xp.StatDiscipline] + int64(discAward))
		stats = append(stats, statAward{Stat: xp.StatDiscipline, XPGained: discAward, LevelBefore: before, LevelAfter: after, Level: after})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"quest": questItem{
			UserQuestID: id, QuestID: questID, Title: title, Description: description,
			Scope: scope, XPReward: xpReward, DiscXp: discXp, Status: "completed", CompletedAt: &now,
		},
		"award": awardJSON{
			XPAwarded: xpReward, LevelBefore: levelBefore, LevelAfter: levelAfter,
			RankBefore: xp.RankFromLevel(levelBefore), RankAfter: xp.RankFromLevel(levelAfter),
			Stats: stats, Milestones: nonNilMilestones(milestones),
		},
	})
}

// ---------------------------------------------------------------------------
// Player card
// ---------------------------------------------------------------------------

type streakJSON struct {
	CurrentDays    int     `json:"current_days"`
	LongestDays    int     `json:"longest_days"`
	LastActiveDate *string `json:"last_active_date"`
}

// premiumSummary returns the effective premium state and its source.
func (s *Server) premiumSummary(ctx context.Context, uid string) (active bool, until *time.Time, source *string, err error) {
	var adUntil, subUntil *time.Time
	if err := s.DB.QueryRow(ctx,
		`select premium_until from public.premium_balance where user_id = $1`, uid).Scan(&adUntil); err != nil {
		if !errors.Is(err, pgx.ErrNoRows) {
			return false, nil, nil, err
		}
	}
	if err := s.DB.QueryRow(ctx,
		`select max(current_period_end) from public.subscriptions
		 where user_id = $1 and status in ('active', 'trialing', 'past_due')`, uid).Scan(&subUntil); err != nil {
		return false, nil, nil, err
	}
	now := time.Now().UTC()
	if adUntil != nil {
		t := adUntil.UTC()
		adUntil = &t
	}
	if subUntil != nil {
		t := subUntil.UTC()
		subUntil = &t
	}
	switch {
	case subUntil != nil && (adUntil == nil || !adUntil.After(*subUntil)):
		until = subUntil
		src := "subscription"
		source = &src
	case adUntil != nil:
		until = adUntil
		src := "credits"
		source = &src
	}
	if until != nil && until.After(now) {
		active = true
	}
	// Testing phase: while monetization is off every authenticated user is
	// premium, so the player card reports active = true with no paywall.
	if !config.MonetizationEnabled {
		active = true
	}
	return active, until, source, nil
}

// creditedAdsToday counts credited ad views for the user's local today.
func (s *Server) creditedAdsToday(ctx context.Context, uid, date string) (int, error) {
	var n int
	err := s.DB.QueryRow(ctx,
		`select count(*) from public.ad_reward_events
		 where user_id = $1 and local_date = $2::date and status = 'credited'`, uid, date).Scan(&n)
	return n, err
}

// GET /v1/player/card
func (s *Server) handlePlayerCard(w http.ResponseWriter, r *http.Request) {
	claims, _ := auth.ClaimsFrom(r.Context())
	uid := claims.Subject
	ctx := r.Context()

	var (
		username, avatarURL   *string
		displayName, timezone string
		rank                  string
		level                 int
		totalXP               int64
		createdAt             time.Time
	)
	err := s.DB.QueryRow(ctx,
		`select username, display_name, avatar_url, timezone, rank::text, level::int, total_xp, created_at
		 from public.users where id = $1`, uid,
	).Scan(&username, &displayName, &avatarURL, &timezone, &rank, &level, &totalXP, &createdAt)
	if errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusNotFound, "not_found", "Profile not found.", nil)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the player card.", nil)
		return
	}
	// Ensure the four stat rows exist.
	if _, err := s.DB.Exec(ctx,
		`insert into public.user_stats (user_id, stat)
		 select $1, s::public.stat_kind
		 from unnest(array['strength','endurance','agility','discipline']) as s
		 on conflict do nothing`, uid); err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the player card.", nil)
		return
	}
	rows, err := s.DB.Query(ctx,
		`select stat::text, xp from public.user_stats where user_id = $1`, uid)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load stats.", nil)
		return
	}
	statXP := map[string]int64{}
	for rows.Next() {
		var stat string
		var x int64
		if err := rows.Scan(&stat, &x); err != nil {
			rows.Close()
			writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load stats.", nil)
			return
		}
		statXP[stat] = x
	}
	rows.Close()

	stats := make([]map[string]any, 0, 4)
	for _, stat := range xp.AllStats {
		total := statXP[stat]
		lvl, into, next, prog := xp.Progress(total)
		stats = append(stats, map[string]any{
			"stat": stat, "level": lvl, "rank": xp.RankFromLevel(lvl), "xp": total,
			"xp_into_level": into, "xp_for_next_level": next, "progress": prog,
		})
	}

	streak := streakJSON{}
	var lastActive *time.Time
	err = s.DB.QueryRow(ctx,
		`select current_days, longest_days, last_active_date from public.streaks where user_id = $1`, uid,
	).Scan(&streak.CurrentDays, &streak.LongestDays, &lastActive)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load the streak.", nil)
		return
	}
	if lastActive != nil {
		d := lastActive.Format("2006-01-02")
		streak.LastActiveDate = &d
	}

	active, until, source, err := s.premiumSummary(ctx, uid)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load premium state.", nil)
		return
	}
	var credits int
	var adPremiumUntil *time.Time
	err = s.DB.QueryRow(ctx,
		`select credits, premium_until from public.premium_balance where user_id = $1`, uid,
	).Scan(&credits, &adPremiumUntil)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load credits.", nil)
		return
	}
	if adPremiumUntil != nil {
		t := adPremiumUntil.UTC()
		adPremiumUntil = &t
	}
	loc := userLocation(timezone)
	date := localDate(time.Now().UTC(), loc)
	usedToday, err := s.creditedAdsToday(ctx, uid, date)
	if err != nil {
		writeError(w, r, http.StatusInternalServerError, "internal_error", "Could not load ad usage.", nil)
		return
	}

	lvl, into, next, prog := xp.Progress(totalXP)
	writeJSON(w, http.StatusOK, map[string]any{
		"user": map[string]any{
			"id": uid, "username": username, "display_name": displayName, "avatar_url": avatarURL,
			"timezone": timezone, "rank": rank, "level": lvl, "total_xp": totalXP,
			"xp_into_level": into, "xp_for_next_level": next, "progress": prog,
		},
		"stats":  stats,
		"streak": streak,
		"premium": map[string]any{
			"active": active, "until": until, "source": source,
			"credits": credits, "daily_ad_credits_used": usedToday,
			"daily_ad_credit_cap": s.Cfg.AdDailyCap, "premium_until": adPremiumUntil,
		},
	})
}
