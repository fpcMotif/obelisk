// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"unicode"
)

const (
	defaultCatalogueLimit = 100
	defaultSearchLimit    = 50
	defaultMemoryLimit    = 200
	maxMemoryFileBytes    = 2 * 1024 * 1024 // 2 MiB bounded on-demand memory body read
	maxSafeFtsTokens      = 12
)

type queryExecutor interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

// ListSessions returns a paginated session catalogue matching Obelisk's ordering
// (COALESCE(ended_at, started_at) DESC, id DESC by default) and filtering contracts.
// When filter.Query is set, it searches both messages_fts (attaching MatchSnippet
// and MatchCount) and session metadata (title, project, git_branch).
func (s *Store) ListSessions(ctx context.Context, filter SessionCatalogueFilter) (SessionCatalogueResult, error) {
	limit := filter.Limit
	if limit <= 0 {
		limit = defaultCatalogueLimit
	}
	offset := filter.Offset
	if offset < 0 {
		offset = 0
	}

	baseClauses, baseArgs := buildSessionFilterClauses(filter)
	dir := "DESC"
	if filter.Ascending {
		dir = "ASC"
	}
	startedByExpr := "''"
	if s.caps.hasSessionStartedBy {
		startedByExpr = "COALESCE(s.started_by, '')"
	}

	queryText := strings.TrimSpace(filter.Query)
	if queryText == "" {
		return s.listSessionsNoQuery(ctx, baseClauses, baseArgs, startedByExpr, dir, limit, offset)
	}

	likeArg := "%" + escapeLike(strings.ToLower(queryText)) + "%"
	if !s.caps.hasMessagesFTS {
		return s.listSessionsMetadataOnly(ctx, baseClauses, baseArgs, likeArg, startedByExpr, dir, limit, offset)
	}

	res, ftsMatches, err := s.listSessionsWithFTS(ctx, queryText, baseClauses, baseArgs, likeArg, startedByExpr, dir, limit, offset)
	if err != nil {
		safe := buildSafeFtsQuery(queryText, " ")
		if safe == "" {
			return s.listSessionsMetadataOnly(ctx, baseClauses, baseArgs, likeArg, startedByExpr, dir, limit, offset)
		}
		res, _, err = s.listSessionsWithFTS(ctx, safe, baseClauses, baseArgs, likeArg, startedByExpr, dir, limit, offset)
		return res, err
	}
	if ftsMatches == 0 && hasUnquotedHyphen(queryText) {
		if safe := buildSafeFtsQuery(queryText, " "); safe != "" && safe != queryText {
			if retryRes, retryFTS, retryErr := s.listSessionsWithFTS(ctx, safe, baseClauses, baseArgs, likeArg, startedByExpr, dir, limit, offset); retryErr == nil && retryFTS > 0 {
				return retryRes, nil
			}
		}
	}
	return res, nil
}

func buildSessionFilterClauses(filter SessionCatalogueFilter) ([]string, []any) {
	var clauses []string
	var args []any

	if filter.Source != "" && filter.Source != "all" {
		clauses = append(clauses, "COALESCE(s.source, 'claude') = ?")
		args = append(args, filter.Source)
	}
	if filter.Project != "" && filter.Project != "all" {
		clauses = append(clauses, "s.project = ?")
		args = append(args, filter.Project)
	}
	switch {
	case filter.QuietOnly:
		clauses = append(clauses, "(s.title IS NULL OR s.title = '')")
	case !filter.IncludeQuiet:
		clauses = append(clauses, "s.title IS NOT NULL AND s.title != ''")
	}
	return clauses, args
}

func (s *Store) listSessionsNoQuery(
	ctx context.Context,
	clauses []string,
	args []any,
	startedByExpr string,
	dir string,
	limit, offset int,
) (SessionCatalogueResult, error) {
	where := ""
	if len(clauses) > 0 {
		where = "WHERE " + strings.Join(clauses, " AND ")
	}

	var total int
	if err := s.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM sessions s "+where, args...).Scan(&total); err != nil {
		return SessionCatalogueResult{}, fmt.Errorf("count sessions: %w", err)
	}

	sqlQuery := fmt.Sprintf(`
		SELECT
			s.id,
			COALESCE(s.title, ''),
			COALESCE(s.project, ''),
			COALESCE(s.project_path, ''),
			COALESCE(s.started_at, ''),
			COALESCE(s.ended_at, ''),
			COALESCE(s.git_branch, ''),
			COALESCE(s.version, ''),
			COALESCE(s.message_count, 0),
			COALESCE(s.jsonl_path, ''),
			COALESCE(s.source, 'claude'),
			%s
		FROM sessions s
		%s
		ORDER BY COALESCE(s.ended_at, s.started_at) %s, s.id %s
		LIMIT ? OFFSET ?`,
		startedByExpr, where, dir, dir,
	)
	queryArgs := append(append([]any{}, args...), limit, offset)
	rows, err := s.db.QueryContext(ctx, sqlQuery, queryArgs...)
	if err != nil {
		return SessionCatalogueResult{}, fmt.Errorf("list sessions: %w", err)
	}
	defer rows.Close()

	sessions := make([]SessionSummary, 0)
	for rows.Next() {
		var item SessionSummary
		if err := rows.Scan(
			&item.ID, &item.Title, &item.Project, &item.ProjectPath,
			&item.StartedAt, &item.EndedAt, &item.GitBranch, &item.Version,
			&item.MessageCount, &item.JSONLPath, &item.Source, &item.StartedBy,
		); err != nil {
			return SessionCatalogueResult{}, fmt.Errorf("scan session: %w", err)
		}
		sessions = append(sessions, item)
	}
	if err := rows.Err(); err != nil {
		return SessionCatalogueResult{}, fmt.Errorf("iterate sessions: %w", err)
	}
	return SessionCatalogueResult{
		Sessions: sessions,
		Total:    total,
		HasMore:  offset+len(sessions) < total,
	}, nil
}

func (s *Store) listSessionsMetadataOnly(
	ctx context.Context,
	baseClauses []string,
	baseArgs []any,
	likeArg string,
	startedByExpr string,
	dir string,
	limit, offset int,
) (SessionCatalogueResult, error) {
	clauses := append(append([]string{}, baseClauses...),
		`(lower(COALESCE(s.title, '')) LIKE ? ESCAPE '\' OR lower(COALESCE(s.project, '')) LIKE ? ESCAPE '\' OR lower(COALESCE(s.git_branch, '')) LIKE ? ESCAPE '\')`,
	)
	args := append(append([]any{}, baseArgs...), likeArg, likeArg, likeArg)
	return s.listSessionsNoQuery(ctx, clauses, args, startedByExpr, dir, limit, offset)
}

func (s *Store) listSessionsWithFTS(
	ctx context.Context,
	matchExpr string,
	baseClauses []string,
	baseArgs []any,
	likeArg string,
	startedByExpr string,
	dir string,
	limit, offset int,
) (SessionCatalogueResult, int, error) {
	clauses := append(append([]string{}, baseClauses...),
		`(f.session_id IS NOT NULL OR lower(COALESCE(s.title, '')) LIKE ? ESCAPE '\' OR lower(COALESCE(s.project, '')) LIKE ? ESCAPE '\' OR lower(COALESCE(s.git_branch, '')) LIKE ? ESCAPE '\')`,
	)
	where := "WHERE " + strings.Join(clauses, " AND ")

	cte := `
		WITH raw_fts AS (
			SELECT
				mf.session_id,
				mf.rank AS r,
				snippet(messages_fts, 2, '«', '»', '…', 24) AS snip
			FROM messages_fts mf
			JOIN messages m ON m.rowid = mf.rowid
			WHERE messages_fts MATCH ?
				AND COALESCE(m.visibility, 'visible') = 'visible'
				AND COALESCE(m.is_meta, 0) = 0
		),
		ranked_fts AS (
			SELECT
				session_id,
				snip,
				ROW_NUMBER() OVER (PARTITION BY session_id ORDER BY r) AS rn,
				COUNT(*) OVER (PARTITION BY session_id) AS match_count
			FROM raw_fts
		),
		fts_sessions AS (
			SELECT session_id, snip, match_count
			FROM ranked_fts
			WHERE rn = 1
		)`

	countSQL := cte + `
		SELECT COUNT(*), COALESCE(SUM(CASE WHEN f.session_id IS NOT NULL THEN 1 ELSE 0 END), 0)
		FROM sessions s
		LEFT JOIN fts_sessions f ON f.session_id = s.id
		` + where

	commonArgs := make([]any, 0, 1+len(baseArgs)+3)
	commonArgs = append(commonArgs, matchExpr)
	commonArgs = append(commonArgs, baseArgs...)
	commonArgs = append(commonArgs, likeArg, likeArg, likeArg)

	var total, ftsMatches int
	if err := s.db.QueryRowContext(ctx, countSQL, commonArgs...).Scan(&total, &ftsMatches); err != nil {
		return SessionCatalogueResult{}, 0, err
	}

	selectSQL := fmt.Sprintf(`%s
		SELECT
			s.id,
			COALESCE(s.title, ''),
			COALESCE(s.project, ''),
			COALESCE(s.project_path, ''),
			COALESCE(s.started_at, ''),
			COALESCE(s.ended_at, ''),
			COALESCE(s.git_branch, ''),
			COALESCE(s.version, ''),
			COALESCE(s.message_count, 0),
			COALESCE(s.jsonl_path, ''),
			COALESCE(s.source, 'claude'),
			%s,
			COALESCE(f.snip, ''),
			COALESCE(f.match_count, 0)
		FROM sessions s
		LEFT JOIN fts_sessions f ON f.session_id = s.id
		%s
		ORDER BY COALESCE(s.ended_at, s.started_at) %s, s.id %s
		LIMIT ? OFFSET ?`,
		cte, startedByExpr, where, dir, dir,
	)

	queryArgs := append(append([]any{}, commonArgs...), limit, offset)
	rows, err := s.db.QueryContext(ctx, selectSQL, queryArgs...)
	if err != nil {
		return SessionCatalogueResult{}, 0, err
	}
	defer rows.Close()

	sessions := make([]SessionSummary, 0)
	for rows.Next() {
		var item SessionSummary
		if err := rows.Scan(
			&item.ID, &item.Title, &item.Project, &item.ProjectPath,
			&item.StartedAt, &item.EndedAt, &item.GitBranch, &item.Version,
			&item.MessageCount, &item.JSONLPath, &item.Source, &item.StartedBy,
			&item.MatchSnippet, &item.MatchCount,
		); err != nil {
			return SessionCatalogueResult{}, 0, fmt.Errorf("scan searched session: %w", err)
		}
		sessions = append(sessions, item)
	}
	if err := rows.Err(); err != nil {
		return SessionCatalogueResult{}, 0, fmt.Errorf("iterate searched sessions: %w", err)
	}
	return SessionCatalogueResult{
		Sessions: sessions,
		Total:    total,
		HasMore:  offset+len(sessions) < total,
	}, ftsMatches, nil
}

// SearchMessages performs visible-only FTS5 search over messages_fts with
// snippet highlighting, BM25 rank ordering, and safe fallback quoting for punctuation.
func (s *Store) SearchMessages(ctx context.Context, filter SearchFilter) ([]SearchHit, error) {
	queryText := strings.TrimSpace(filter.Query)
	if queryText == "" || !s.caps.hasMessagesFTS {
		return nil, nil
	}

	limit := filter.Limit
	if limit <= 0 {
		limit = defaultSearchLimit
	}
	offset := filter.Offset
	if offset < 0 {
		offset = 0
	}

	hits, err := s.runMessageSearch(ctx, queryText, filter, limit, offset)
	if err != nil {
		safe := buildSafeFtsQuery(queryText, " ")
		if safe == "" {
			return nil, nil
		}
		return s.runMessageSearch(ctx, safe, filter, limit, offset)
	}
	if len(hits) == 0 && hasUnquotedHyphen(queryText) {
		if safe := buildSafeFtsQuery(queryText, " "); safe != "" && safe != queryText {
			if retryHits, retryErr := s.runMessageSearch(ctx, safe, filter, limit, offset); retryErr == nil && len(retryHits) > 0 {
				return retryHits, nil
			}
		}
	}
	return hits, nil
}

func (s *Store) runMessageSearch(
	ctx context.Context,
	matchExpr string,
	filter SearchFilter,
	limit, offset int,
) ([]SearchHit, error) {
	clauses := []string{
		"messages_fts MATCH ?",
		"COALESCE(m.visibility, 'visible') = 'visible'",
	}
	args := []any{matchExpr}

	if !filter.IncludeMeta {
		clauses = append(clauses, "COALESCE(m.is_meta, 0) = 0")
	}
	if filter.Source != "" && filter.Source != "all" {
		clauses = append(clauses, "COALESCE(m.source, s.source, 'claude') = ?")
		args = append(args, filter.Source)
	}
	if filter.Project != "" && filter.Project != "all" {
		clauses = append(clauses, "s.project = ?")
		args = append(args, filter.Project)
	}
	if filter.SessionID != "" {
		clauses = append(clauses, "m.session_id = ?")
		args = append(args, filter.SessionID)
	}

	args = append(args, limit, offset)
	sqlQuery := fmt.Sprintf(`
		SELECT
			m.uuid,
			m.session_id,
			COALESCE(s.title, ''),
			COALESCE(s.project, ''),
			COALESCE(m.source, s.source, 'claude'),
			COALESCE(m.role, m.type, ''),
			COALESCE(m.content_type, ''),
			COALESCE(m.timestamp, ''),
			snippet(messages_fts, 2, '«', '»', '…', 24),
			COALESCE(m.text, ''),
			mf.rank,
			COALESCE(m.is_meta, 0),
			COALESCE(m.agent_id, '')
		FROM messages_fts mf
		JOIN messages m ON m.rowid = mf.rowid
		LEFT JOIN sessions s ON s.id = m.session_id
		WHERE %s
		ORDER BY mf.rank
		LIMIT ? OFFSET ?`,
		strings.Join(clauses, " AND "),
	)

	rows, err := s.db.QueryContext(ctx, sqlQuery, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	hits := make([]SearchHit, 0)
	for rows.Next() {
		var h SearchHit
		var isMetaInt int
		if err := rows.Scan(
			&h.MessageUUID, &h.SessionID, &h.SessionTitle, &h.Project,
			&h.Source, &h.Role, &h.ContentType, &h.Timestamp,
			&h.Snippet, &h.Text, &h.Rank, &isMetaInt, &h.AgentID,
		); err != nil {
			return nil, fmt.Errorf("scan search hit: %w", err)
		}
		h.IsMeta = isMetaInt != 0
		hits = append(hits, h)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate search hits: %w", err)
	}
	return hits, nil
}

// GetSessionDetail loads and assembles a complete ADR 0007 SessionDetailSnapshot
// inside a single read-only SQLite snapshot transaction.
func (s *Store) GetSessionDetail(ctx context.Context, sessionID string) (SessionDetailSnapshot, error) {
	tx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return SessionDetailSnapshot{}, fmt.Errorf("begin read tx: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	session, err := s.querySessionByID(ctx, tx, sessionID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}

	messages, err := s.queryMainSessionMessages(ctx, tx, sessionID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}
	toolCalls, err := s.queryMainSessionToolCalls(ctx, tx, sessionID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}
	toolResults, err := s.queryMainSessionToolResults(ctx, tx, sessionID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}
	subagents, err := s.querySubagents(ctx, tx, sessionID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}
	workflows, workflowAgents, err := s.queryWorkflows(ctx, tx, sessionID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}
	summaries, err := s.querySummaries(ctx, tx, sessionID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}

	return AssembleSessionDetail(RawSessionDetailInput{
		Session:        session,
		Messages:       messages,
		ToolCalls:      toolCalls,
		ToolResults:    toolResults,
		Subagents:      subagents,
		Workflows:      workflows,
		WorkflowAgents: workflowAgents,
		Summaries:      summaries,
	}), nil
}

// GetSubagentDetail loads and assembles an ADR 0007 SessionDetailSnapshot scoped
// to a specific subagent (or workflow agent) using the exact same assembly rules.
func (s *Store) GetSubagentDetail(ctx context.Context, sessionID, agentID string) (SessionDetailSnapshot, error) {
	if strings.TrimSpace(agentID) == "" {
		return SessionDetailSnapshot{}, fmt.Errorf("empty agent id: %w", ErrNotFound)
	}

	tx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return SessionDetailSnapshot{}, fmt.Errorf("begin read tx: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	effectiveSessionID := sessionID
	agentExists := false

	var foundSessionID sql.NullString
	err = tx.QueryRowContext(ctx, `SELECT session_id FROM subagents WHERE agent_id = ? LIMIT 1`, agentID).Scan(&foundSessionID)
	if err == nil {
		agentExists = true
		if effectiveSessionID == "" && foundSessionID.Valid {
			effectiveSessionID = foundSessionID.String
		}
	} else if !errors.Is(err, sql.ErrNoRows) {
		return SessionDetailSnapshot{}, fmt.Errorf("lookup subagent %q: %w", agentID, err)
	}

	if !agentExists {
		err = tx.QueryRowContext(ctx, `SELECT session_id FROM workflow_agents WHERE agent_id = ? LIMIT 1`, agentID).Scan(&foundSessionID)
		if err == nil {
			agentExists = true
			if effectiveSessionID == "" && foundSessionID.Valid {
				effectiveSessionID = foundSessionID.String
			}
		} else if !errors.Is(err, sql.ErrNoRows) {
			return SessionDetailSnapshot{}, fmt.Errorf("lookup workflow agent %q: %w", agentID, err)
		}
	}

	messages, err := s.querySubagentMessages(ctx, tx, sessionID, agentID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}
	if !agentExists && len(messages) == 0 {
		return SessionDetailSnapshot{}, fmt.Errorf("subagent %q: %w", agentID, ErrNotFound)
	}
	if effectiveSessionID == "" && len(messages) > 0 {
		effectiveSessionID = messages[0].SessionID
	}

	toolCalls, err := s.querySubagentToolCalls(ctx, tx, sessionID, agentID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}
	toolResults, err := s.querySubagentToolResults(ctx, tx, sessionID, agentID)
	if err != nil {
		return SessionDetailSnapshot{}, err
	}

	var session *SessionSummary
	if effectiveSessionID != "" {
		sess, err := s.querySessionByID(ctx, tx, effectiveSessionID)
		if err == nil {
			session = sess
		} else if !errors.Is(err, ErrNotFound) {
			return SessionDetailSnapshot{}, err
		}
	}

	return AssembleSessionDetail(RawSessionDetailInput{
		Session:     session,
		AgentID:     agentID,
		Messages:    messages,
		ToolCalls:   toolCalls,
		ToolResults: toolResults,
	}), nil
}

// ListSubagents returns all subagents recorded for sessionID with visible message counts.
func (s *Store) ListSubagents(ctx context.Context, sessionID string) ([]SubagentRef, error) {
	return s.querySubagents(ctx, s.db, sessionID)
}

// ListMemories returns sync-ready MemoryRecord entries supporting active/archived/all
// filters, optional memories_fts search, and both stock & extended memory schemas.
func (s *Store) ListMemories(ctx context.Context, filter MemoryFilter) ([]MemoryRecord, error) {
	if !s.caps.hasMemoriesTable {
		return nil, nil
	}

	limit := filter.Limit
	if limit <= 0 {
		limit = defaultMemoryLimit
	}
	offset := filter.Offset
	if offset < 0 {
		offset = 0
	}

	queryText := strings.TrimSpace(filter.Query)
	if queryText == "" {
		return s.runMemoryQuery(ctx, "", filter, limit, offset)
	}

	if !s.caps.hasMemoriesFTS {
		return s.runMemoryLikeQuery(ctx, queryText, filter, limit, offset)
	}

	records, err := s.runMemoryQuery(ctx, queryText, filter, limit, offset)
	if err != nil {
		safe := buildSafeFtsQuery(queryText, " ")
		if safe == "" {
			return nil, nil
		}
		return s.runMemoryQuery(ctx, safe, filter, limit, offset)
	}
	if len(records) == 0 && hasUnquotedHyphen(queryText) {
		if safe := buildSafeFtsQuery(queryText, " "); safe != "" && safe != queryText {
			if retryRecs, retryErr := s.runMemoryQuery(ctx, safe, filter, limit, offset); retryErr == nil && len(retryRecs) > 0 {
				return retryRecs, nil
			}
		}
	}
	return records, nil
}

// GetMemory fetches one memory record by ID and populates all sync-ready fields.
func (s *Store) GetMemory(ctx context.Context, id string) (MemoryRecord, error) {
	if !s.caps.hasMemoriesTable {
		return MemoryRecord{}, fmt.Errorf("memory %q: %w", id, ErrNotFound)
	}

	bodyExpr, updatedExpr, hashExpr := s.memorySelectExprs()
	sqlQuery := fmt.Sprintf(`
		SELECT
			m.id,
			COALESCE(m.session_id, ''),
			COALESCE(s.title, ''),
			COALESCE(m.project, ''),
			COALESCE(m.message_start, ''),
			COALESCE(m.message_end, ''),
			COALESCE(m.path, ''),
			COALESCE(m.anchors, ''),
			COALESCE(m.summary, ''),
			%s,
			COALESCE(m.created_at, ''),
			%s,
			COALESCE(m.deleted_at, ''),
			COALESCE(m.deleted_reason, ''),
			%s
		FROM memories m
		LEFT JOIN sessions s ON s.id = m.session_id
		WHERE m.id = ?`,
		bodyExpr, updatedExpr, hashExpr,
	)

	var rec MemoryRecord
	var dbBody, dbUpdated, dbHash string
	err := s.db.QueryRowContext(ctx, sqlQuery, id).Scan(
		&rec.ID, &rec.SessionID, &rec.SessionTitle, &rec.Project,
		&rec.MessageStart, &rec.MessageEnd, &rec.Path, &rec.Anchors,
		&rec.Summary, &dbBody, &rec.CreatedAt, &dbUpdated,
		&rec.DeletedAt, &rec.DeletedReason, &dbHash,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return MemoryRecord{}, fmt.Errorf("memory %q: %w", id, ErrNotFound)
		}
		return MemoryRecord{}, fmt.Errorf("get memory %q: %w", id, err)
	}

	hydrateMemoryRecord(&rec, dbBody, dbUpdated, dbHash, false)
	return rec, nil
}

// ListSources returns indexed session counts grouped by source.
func (s *Store) ListSources(ctx context.Context) ([]SourceCount, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT
			COALESCE(source, 'claude') AS src,
			COUNT(*) AS session_count,
			COALESCE(MAX(COALESCE(ended_at, started_at)), '') AS last_active
		FROM sessions
		GROUP BY COALESCE(source, 'claude')
		ORDER BY session_count DESC, src ASC
	`)
	if err != nil {
		return nil, fmt.Errorf("list sources: %w", err)
	}
	defer rows.Close()

	result := make([]SourceCount, 0)
	for rows.Next() {
		var item SourceCount
		if err := rows.Scan(&item.Source, &item.SessionCount, &item.LastActive); err != nil {
			return nil, fmt.Errorf("scan source count: %w", err)
		}
		result = append(result, item)
	}
	return result, rows.Err()
}

// ListProjects returns projects ordered by most recent activity, optionally filtered by source.
func (s *Store) ListProjects(ctx context.Context, source string) ([]ProjectSummary, error) {
	clauses := []string{"s.project IS NOT NULL", "s.project != ''"}
	var args []any
	if source != "" && source != "all" {
		clauses = append(clauses, "COALESCE(s.source, 'claude') = ?")
		args = append(args, source)
	}

	sqlQuery := fmt.Sprintf(`
		SELECT
			s.project,
			COALESCE((
				SELECT s2.project_path
				FROM sessions s2
				WHERE s2.project = s.project AND s2.project_path IS NOT NULL AND s2.project_path != ''
				ORDER BY COALESCE(s2.ended_at, s2.started_at) DESC, s2.id DESC
				LIMIT 1
			), '') AS project_path,
			COUNT(*) AS session_count,
			COALESCE(MAX(COALESCE(s.ended_at, s.started_at)), '') AS last_active
		FROM sessions s
		WHERE %s
		GROUP BY s.project
		ORDER BY last_active DESC, s.project ASC`,
		strings.Join(clauses, " AND "),
	)

	rows, err := s.db.QueryContext(ctx, sqlQuery, args...)
	if err != nil {
		return nil, fmt.Errorf("list projects: %w", err)
	}
	defer rows.Close()

	result := make([]ProjectSummary, 0)
	for rows.Next() {
		var p ProjectSummary
		if err := rows.Scan(&p.Project, &p.ProjectPath, &p.SessionCount, &p.LastActive); err != nil {
			return nil, fmt.Errorf("scan project: %w", err)
		}
		result = append(result, p)
	}
	return result, rows.Err()
}

// GetStats returns aggregate session, message, memory, source, and file-size statistics.
func (s *Store) GetStats(ctx context.Context, source string) (StoreStats, error) {
	var stats StoreStats

	sessWhere := ""
	msgWhere := ""
	var sessArgs []any
	var msgArgs []any
	if source != "" && source != "all" {
		sessWhere = " WHERE COALESCE(source, 'claude') = ?"
		sessArgs = append(sessArgs, source)
		msgWhere = " WHERE COALESCE(source, 'claude') = ?"
		msgArgs = append(msgArgs, source)
	}

	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM sessions`+sessWhere, sessArgs...).Scan(&stats.Sessions); err != nil {
		return StoreStats{}, fmt.Errorf("count sessions: %w", err)
	}

	quietCond := "(title IS NULL OR title = '')"
	if sessWhere == "" {
		quietCond = " WHERE " + quietCond
	} else {
		quietCond = sessWhere + " AND " + quietCond
	}
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM sessions`+quietCond, sessArgs...).Scan(&stats.QuietSessions); err != nil {
		return StoreStats{}, fmt.Errorf("count quiet sessions: %w", err)
	}

	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM messages`+msgWhere, msgArgs...).Scan(&stats.Messages); err != nil {
		return StoreStats{}, fmt.Errorf("count messages: %w", err)
	}

	visCond := "COALESCE(visibility, 'visible') = 'visible'"
	if msgWhere == "" {
		visCond = " WHERE " + visCond
	} else {
		visCond = msgWhere + " AND " + visCond
	}
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM messages`+visCond, msgArgs...).Scan(&stats.VisibleMessages); err != nil {
		return StoreStats{}, fmt.Errorf("count visible messages: %w", err)
	}

	if s.caps.hasMemoriesTable {
		if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM memories WHERE deleted_at IS NULL OR deleted_at = ''`).Scan(&stats.MemoriesActive); err != nil {
			return StoreStats{}, fmt.Errorf("count active memories: %w", err)
		}
		if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM memories WHERE deleted_at IS NOT NULL AND deleted_at != ''`).Scan(&stats.MemoriesArchived); err != nil {
			return StoreStats{}, fmt.Errorf("count archived memories: %w", err)
		}
	}

	sources, err := s.ListSources(ctx)
	if err != nil {
		return StoreStats{}, err
	}
	stats.Sources = sources

	if fi, err := os.Stat(s.paths.DBPath); err == nil {
		stats.DBSizeBytes = fi.Size()
	}
	if fi, err := os.Stat(s.paths.DBPath + "-wal"); err == nil {
		stats.WALSizeBytes = fi.Size()
	}

	return stats, nil
}

func (s *Store) querySessionByID(ctx context.Context, q queryExecutor, sessionID string) (*SessionSummary, error) {
	startedByExpr := "''"
	if s.caps.hasSessionStartedBy {
		startedByExpr = "COALESCE(started_by, '')"
	}
	sqlQuery := fmt.Sprintf(`
		SELECT
			id,
			COALESCE(title, ''),
			COALESCE(project, ''),
			COALESCE(project_path, ''),
			COALESCE(started_at, ''),
			COALESCE(ended_at, ''),
			COALESCE(git_branch, ''),
			COALESCE(version, ''),
			COALESCE(message_count, 0),
			COALESCE(jsonl_path, ''),
			COALESCE(source, 'claude'),
			%s
		FROM sessions
		WHERE id = ?`,
		startedByExpr,
	)

	var sess SessionSummary
	err := q.QueryRowContext(ctx, sqlQuery, sessionID).Scan(
		&sess.ID, &sess.Title, &sess.Project, &sess.ProjectPath,
		&sess.StartedAt, &sess.EndedAt, &sess.GitBranch, &sess.Version,
		&sess.MessageCount, &sess.JSONLPath, &sess.Source, &sess.StartedBy,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, fmt.Errorf("session %q: %w", sessionID, ErrNotFound)
		}
		return nil, fmt.Errorf("query session %q: %w", sessionID, err)
	}
	return &sess, nil
}

func (s *Store) messageHarnessExpr() string {
	if s.caps.hasMessageHarness {
		return "COALESCE(m.harness_kind, '')"
	}
	return "''"
}

func (s *Store) queryMainSessionMessages(ctx context.Context, q queryExecutor, sessionID string) ([]RawMessageRow, error) {
	sqlQuery := fmt.Sprintf(`
		SELECT
			m.uuid,
			COALESCE(m.session_id, ''),
			COALESCE(m.type, ''),
			COALESCE(m.role, ''),
			COALESCE(m.parent_uuid, ''),
			COALESCE(m.timestamp, ''),
			COALESCE(m.text, ''),
			COALESCE(m.content_type, ''),
			COALESCE(m.is_meta, 0),
			COALESCE(m.visibility, 'visible'),
			COALESCE(m.model, ''),
			COALESCE(m.is_sidechain, 0),
			COALESCE(m.agent_id, ''),
			m.input_tokens,
			m.output_tokens,
			COALESCE(m.cwd, ''),
			COALESCE(m.skill, ''),
			m.turn_duration_ms,
			COALESCE(m.source, 'claude'),
			%s
		FROM messages m
		WHERE m.session_id = ?
			AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
			AND COALESCE(m.visibility, 'visible') = 'visible'
		ORDER BY m.timestamp, m.uuid`,
		s.messageHarnessExpr(),
	)
	return scanMessageRows(ctx, q, sqlQuery, sessionID)
}

func (s *Store) querySubagentMessages(ctx context.Context, q queryExecutor, sessionID, agentID string) ([]RawMessageRow, error) {
	clauses := []string{
		"m.agent_id = ?",
		"COALESCE(m.visibility, 'visible') = 'visible'",
	}
	args := []any{agentID}
	if sessionID != "" {
		clauses = append(clauses, "m.session_id = ?")
		args = append(args, sessionID)
	}
	sqlQuery := fmt.Sprintf(`
		SELECT
			m.uuid,
			COALESCE(m.session_id, ''),
			COALESCE(m.type, ''),
			COALESCE(m.role, ''),
			COALESCE(m.parent_uuid, ''),
			COALESCE(m.timestamp, ''),
			COALESCE(m.text, ''),
			COALESCE(m.content_type, ''),
			COALESCE(m.is_meta, 0),
			COALESCE(m.visibility, 'visible'),
			COALESCE(m.model, ''),
			COALESCE(m.is_sidechain, 0),
			COALESCE(m.agent_id, ''),
			m.input_tokens,
			m.output_tokens,
			COALESCE(m.cwd, ''),
			COALESCE(m.skill, ''),
			m.turn_duration_ms,
			COALESCE(m.source, 'claude'),
			%s
		FROM messages m
		WHERE %s
		ORDER BY m.timestamp, m.uuid`,
		s.messageHarnessExpr(), strings.Join(clauses, " AND "),
	)
	return scanMessageRows(ctx, q, sqlQuery, args...)
}

func scanMessageRows(ctx context.Context, q queryExecutor, sqlQuery string, args ...any) ([]RawMessageRow, error) {
	rows, err := q.QueryContext(ctx, sqlQuery, args...)
	if err != nil {
		return nil, fmt.Errorf("query messages: %w", err)
	}
	defer rows.Close()

	result := make([]RawMessageRow, 0)
	for rows.Next() {
		var r RawMessageRow
		var isMetaInt, isSidechainInt int
		var inTok, outTok, turnDur sql.NullInt64
		if err := rows.Scan(
			&r.UUID, &r.SessionID, &r.Type, &r.Role, &r.ParentUUID,
			&r.Timestamp, &r.Text, &r.ContentType, &isMetaInt, &r.Visibility,
			&r.Model, &isSidechainInt, &r.AgentID, &inTok, &outTok,
			&r.CWD, &r.Skill, &turnDur, &r.Source, &r.HarnessKind,
		); err != nil {
			return nil, fmt.Errorf("scan message: %w", err)
		}
		r.IsMeta = isMetaInt != 0
		r.IsSidechain = isSidechainInt != 0
		r.InputTokens = nullInt64Ptr(inTok)
		r.OutputTokens = nullInt64Ptr(outTok)
		r.TurnDurationMs = nullInt64Ptr(turnDur)
		result = append(result, r)
	}
	return result, rows.Err()
}

func (s *Store) queryMainSessionToolCalls(ctx context.Context, q queryExecutor, sessionID string) ([]RawToolCallRow, error) {
	// Explicit ORDER BY tc.rowid preserves provider source order rather than the (session_id, name) index order (ADR 0007).
	const sqlQuery = `
		SELECT
			tc.id,
			COALESCE(tc.message_uuid, ''),
			COALESCE(tc.session_id, ''),
			COALESCE(tc.name, ''),
			COALESCE(tc.presentation, 'default'),
			COALESCE(tc.input_json, ''),
			COALESCE(tc.file_path, '')
		FROM messages m
		CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
		WHERE m.session_id = ?
			AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
			AND COALESCE(m.visibility, 'visible') = 'visible'
			AND tc.session_id = ?
		ORDER BY tc.rowid`
	return scanToolCallRows(ctx, q, sqlQuery, sessionID, sessionID)
}

func (s *Store) querySubagentToolCalls(ctx context.Context, q queryExecutor, sessionID, agentID string) ([]RawToolCallRow, error) {
	clauses := []string{
		"m.agent_id = ?",
		"COALESCE(m.visibility, 'visible') = 'visible'",
	}
	args := []any{agentID}
	if sessionID != "" {
		clauses = append(clauses, "m.session_id = ?")
		args = append(args, sessionID)
	}
	sqlQuery := fmt.Sprintf(`
		SELECT
			tc.id,
			COALESCE(tc.message_uuid, ''),
			COALESCE(tc.session_id, ''),
			COALESCE(tc.name, ''),
			COALESCE(tc.presentation, 'default'),
			COALESCE(tc.input_json, ''),
			COALESCE(tc.file_path, '')
		FROM tool_calls tc
		JOIN messages m ON m.uuid = tc.message_uuid
		WHERE %s
		ORDER BY tc.rowid`,
		strings.Join(clauses, " AND "),
	)
	return scanToolCallRows(ctx, q, sqlQuery, args...)
}

func scanToolCallRows(ctx context.Context, q queryExecutor, sqlQuery string, args ...any) ([]RawToolCallRow, error) {
	rows, err := q.QueryContext(ctx, sqlQuery, args...)
	if err != nil {
		return nil, fmt.Errorf("query tool calls: %w", err)
	}
	defer rows.Close()

	result := make([]RawToolCallRow, 0)
	for rows.Next() {
		var r RawToolCallRow
		if err := rows.Scan(&r.ID, &r.MessageUUID, &r.SessionID, &r.Name, &r.Presentation, &r.InputJSON, &r.FilePath); err != nil {
			return nil, fmt.Errorf("scan tool call: %w", err)
		}
		result = append(result, r)
	}
	return result, rows.Err()
}

func (s *Store) queryMainSessionToolResults(ctx context.Context, q queryExecutor, sessionID string) ([]RawToolResultRow, error) {
	const sqlQuery = `
		SELECT
			tr.tool_use_id,
			COALESCE(tr.message_uuid, ''),
			COALESCE(tr.session_id, ''),
			COALESCE(tr.content, ''),
			COALESCE(tr.file_path, ''),
			COALESCE(tr.is_error, 0)
		FROM messages m
		CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
		WHERE m.session_id = ?
			AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
			AND COALESCE(m.visibility, 'visible') = 'visible'
			AND tr.session_id = ?`
	return scanToolResultRows(ctx, q, sqlQuery, sessionID, sessionID)
}

func (s *Store) querySubagentToolResults(ctx context.Context, q queryExecutor, sessionID, agentID string) ([]RawToolResultRow, error) {
	clauses := []string{
		"m.agent_id = ?",
		"COALESCE(m.visibility, 'visible') = 'visible'",
	}
	args := []any{agentID}
	if sessionID != "" {
		clauses = append(clauses, "m.session_id = ?")
		args = append(args, sessionID)
	}
	sqlQuery := fmt.Sprintf(`
		SELECT
			tr.tool_use_id,
			COALESCE(tr.message_uuid, ''),
			COALESCE(tr.session_id, ''),
			COALESCE(tr.content, ''),
			COALESCE(tr.file_path, ''),
			COALESCE(tr.is_error, 0)
		FROM tool_results tr
		JOIN messages m ON m.uuid = tr.message_uuid
		WHERE %s`,
		strings.Join(clauses, " AND "),
	)
	return scanToolResultRows(ctx, q, sqlQuery, args...)
}

func scanToolResultRows(ctx context.Context, q queryExecutor, sqlQuery string, args ...any) ([]RawToolResultRow, error) {
	rows, err := q.QueryContext(ctx, sqlQuery, args...)
	if err != nil {
		return nil, fmt.Errorf("query tool results: %w", err)
	}
	defer rows.Close()

	result := make([]RawToolResultRow, 0)
	for rows.Next() {
		var r RawToolResultRow
		var isErrInt int
		if err := rows.Scan(&r.ToolUseID, &r.MessageUUID, &r.SessionID, &r.Content, &r.FilePath, &isErrInt); err != nil {
			return nil, fmt.Errorf("scan tool result: %w", err)
		}
		r.IsError = isErrInt != 0
		result = append(result, r)
	}
	return result, rows.Err()
}

func (s *Store) querySubagents(ctx context.Context, q queryExecutor, sessionID string) ([]SubagentRef, error) {
	const sqlQuery = `
		SELECT
			sa.agent_id,
			COALESCE(sa.session_id, ''),
			COALESCE(sa.parent_tool_use_id, ''),
			COALESCE(sa.agent_type, ''),
			COALESCE(sa.description, ''),
			sa.duration_ms,
			COALESCE(
				sa.total_tokens,
				(
					SELECT SUM(COALESCE(m.input_tokens, 0) + COALESCE(m.output_tokens, 0))
					FROM messages m
					WHERE m.agent_id = sa.agent_id
						AND (m.input_tokens IS NOT NULL OR m.output_tokens IS NOT NULL)
				)
			) AS total_tokens,
			(
				SELECT COUNT(*)
				FROM messages m
				WHERE m.agent_id = sa.agent_id
					AND COALESCE(m.visibility, 'visible') = 'visible'
			) AS message_count
		FROM subagents sa
		WHERE sa.session_id = ?
		ORDER BY sa.rowid`

	rows, err := q.QueryContext(ctx, sqlQuery, sessionID)
	if err != nil {
		return nil, fmt.Errorf("query subagents: %w", err)
	}
	defer rows.Close()

	result := make([]SubagentRef, 0)
	for rows.Next() {
		var sa SubagentRef
		var dur, tok sql.NullInt64
		if err := rows.Scan(
			&sa.AgentID, &sa.SessionID, &sa.ParentToolUseID,
			&sa.AgentType, &sa.Description, &dur, &tok, &sa.MessageCount,
		); err != nil {
			return nil, fmt.Errorf("scan subagent: %w", err)
		}
		sa.DurationMs = nullInt64Ptr(dur)
		sa.TotalTokens = nullInt64Ptr(tok)
		result = append(result, sa)
	}
	return result, rows.Err()
}

func (s *Store) queryWorkflows(ctx context.Context, q queryExecutor, sessionID string) ([]RawWorkflowRow, []WorkflowAgent, error) {
	const wfSQL = `
		SELECT
			run_id,
			COALESCE(session_id, ''),
			COALESCE(parent_tool_use_id, ''),
			COALESCE(task_id, ''),
			COALESCE(script, ''),
			COALESCE(result_json, ''),
			COALESCE(timestamp, ''),
			COALESCE(workflow_name, ''),
			COALESCE(status, ''),
			duration_ms,
			total_tokens,
			agent_count
		FROM workflows
		WHERE session_id = ?
		ORDER BY rowid`

	rows, err := q.QueryContext(ctx, wfSQL, sessionID)
	if err != nil {
		return nil, nil, fmt.Errorf("query workflows: %w", err)
	}
	defer rows.Close()

	workflows := make([]RawWorkflowRow, 0)
	for rows.Next() {
		var wf RawWorkflowRow
		var dur, tok, agentCount sql.NullInt64
		if err := rows.Scan(
			&wf.RunID, &wf.SessionID, &wf.ParentToolUseID, &wf.TaskID,
			&wf.Script, &wf.ResultJSON, &wf.Timestamp, &wf.WorkflowName,
			&wf.Status, &dur, &tok, &agentCount,
		); err != nil {
			return nil, nil, fmt.Errorf("scan workflow: %w", err)
		}
		wf.DurationMs = nullInt64Ptr(dur)
		wf.TotalTokens = nullInt64Ptr(tok)
		if agentCount.Valid {
			c := int(agentCount.Int64)
			wf.AgentCount = &c
		}
		workflows = append(workflows, wf)
	}
	if err := rows.Err(); err != nil {
		return nil, nil, fmt.Errorf("iterate workflows: %w", err)
	}

	const waSQL = `
		SELECT
			wa.agent_id,
			COALESCE(wa.run_id, ''),
			COALESCE(wa.session_id, ''),
			COALESCE(wa.agent_type, ''),
			COALESCE(wa.description, ''),
			COALESCE(wa.phase, ''),
			COALESCE(wa.label, ''),
			COALESCE(wa.model, ''),
			COALESCE(wa.state, ''),
			wa.duration_ms,
			wa.tokens,
			wa.tool_calls
		FROM workflow_agents wa
		WHERE wa.session_id = ? OR wa.run_id IN (SELECT run_id FROM workflows WHERE session_id = ?)
		ORDER BY wa.rowid`

	agentRows, err := q.QueryContext(ctx, waSQL, sessionID, sessionID)
	if err != nil {
		return nil, nil, fmt.Errorf("query workflow agents: %w", err)
	}
	defer agentRows.Close()

	agents := make([]WorkflowAgent, 0)
	for agentRows.Next() {
		var a WorkflowAgent
		var dur, tok, calls sql.NullInt64
		if err := agentRows.Scan(
			&a.AgentID, &a.RunID, &a.SessionID, &a.AgentType, &a.Description,
			&a.Phase, &a.Label, &a.Model, &a.State, &dur, &tok, &calls,
		); err != nil {
			return nil, nil, fmt.Errorf("scan workflow agent: %w", err)
		}
		a.DurationMs = nullInt64Ptr(dur)
		a.Tokens = nullInt64Ptr(tok)
		a.ToolCalls = nullInt64Ptr(calls)
		agents = append(agents, a)
	}
	return workflows, agents, agentRows.Err()
}

func (s *Store) querySummaries(ctx context.Context, q queryExecutor, sessionID string) ([]RawSummaryRow, error) {
	const sqlQuery = `
		SELECT
			id,
			COALESCE(session_id, ''),
			COALESCE(timestamp, ''),
			COALESCE(source, ''),
			COALESCE(content, ''),
			COALESCE(visibility, 'visible'),
			input_tokens,
			output_tokens
		FROM summaries
		WHERE session_id = ? AND COALESCE(visibility, 'visible') = 'visible'
		ORDER BY timestamp, id`

	rows, err := q.QueryContext(ctx, sqlQuery, sessionID)
	if err != nil {
		return nil, fmt.Errorf("query summaries: %w", err)
	}
	defer rows.Close()

	result := make([]RawSummaryRow, 0)
	for rows.Next() {
		var item RawSummaryRow
		var inTok, outTok sql.NullInt64
		if err := rows.Scan(
			&item.ID, &item.SessionID, &item.Timestamp, &item.Source,
			&item.Content, &item.Visibility, &inTok, &outTok,
		); err != nil {
			return nil, fmt.Errorf("scan summary: %w", err)
		}
		item.InputTokens = nullInt64Ptr(inTok)
		item.OutputTokens = nullInt64Ptr(outTok)
		result = append(result, item)
	}
	return result, rows.Err()
}

func (s *Store) memorySelectExprs() (bodyExpr, updatedExpr, hashExpr string) {
	bodyExpr = "''"
	if s.caps.hasMemoryBody {
		bodyExpr = "COALESCE(m.body, '')"
	}
	updatedExpr = "''"
	if s.caps.hasMemoryUpdatedAt {
		updatedExpr = "COALESCE(m.updated_at, '')"
	}
	hashExpr = "''"
	if s.caps.hasMemoryContentHash {
		hashExpr = "COALESCE(m.content_hash, '')"
	}
	return bodyExpr, updatedExpr, hashExpr
}

func buildMemoryFilterClauses(filter MemoryFilter) ([]string, []any) {
	var clauses []string
	var args []any

	status := filter.Status
	if status == "" {
		status = MemoryStatusActive
	}
	switch status {
	case MemoryStatusActive:
		clauses = append(clauses, "(m.deleted_at IS NULL OR m.deleted_at = '')")
	case MemoryStatusArchived:
		clauses = append(clauses, "(m.deleted_at IS NOT NULL AND m.deleted_at != '')")
	case MemoryStatusAll:
		// No deleted_at restriction.
	}

	if filter.Project != "" && filter.Project != "all" {
		clauses = append(clauses, "m.project = ?")
		args = append(args, filter.Project)
	}
	if filter.SessionID != "" {
		clauses = append(clauses, "m.session_id = ?")
		args = append(args, filter.SessionID)
	}
	return clauses, args
}

func (s *Store) runMemoryQuery(
	ctx context.Context,
	matchExpr string,
	filter MemoryFilter,
	limit, offset int,
) ([]MemoryRecord, error) {
	bodyExpr, updatedExpr, hashExpr := s.memorySelectExprs()
	clauses, args := buildMemoryFilterClauses(filter)

	var sqlQuery string
	var queryArgs []any
	if matchExpr == "" {
		where := ""
		if len(clauses) > 0 {
			where = "WHERE " + strings.Join(clauses, " AND ")
		}
		sqlQuery = fmt.Sprintf(`
			SELECT
				m.id,
				COALESCE(m.session_id, ''),
				COALESCE(s.title, ''),
				COALESCE(m.project, ''),
				COALESCE(m.message_start, ''),
				COALESCE(m.message_end, ''),
				COALESCE(m.path, ''),
				COALESCE(m.anchors, ''),
				COALESCE(m.summary, ''),
				%s,
				COALESCE(m.created_at, ''),
				%s,
				COALESCE(m.deleted_at, ''),
				COALESCE(m.deleted_reason, ''),
				%s
			FROM memories m
			LEFT JOIN sessions s ON s.id = m.session_id
			%s
			ORDER BY m.created_at DESC, m.id DESC
			LIMIT ? OFFSET ?`,
			bodyExpr, updatedExpr, hashExpr, where,
		)
		queryArgs = append(append([]any{}, args...), limit, offset)
	} else {
		allClauses := append([]string{"memories_fts MATCH ?"}, clauses...)
		sqlQuery = fmt.Sprintf(`
			SELECT
				m.id,
				COALESCE(m.session_id, ''),
				COALESCE(s.title, ''),
				COALESCE(m.project, ''),
				COALESCE(m.message_start, ''),
				COALESCE(m.message_end, ''),
				COALESCE(m.path, ''),
				COALESCE(m.anchors, ''),
				COALESCE(m.summary, ''),
				%s,
				COALESCE(m.created_at, ''),
				%s,
				COALESCE(m.deleted_at, ''),
				COALESCE(m.deleted_reason, ''),
				%s
			FROM memories_fts mf
			JOIN memories m ON m.rowid = mf.rowid
			LEFT JOIN sessions s ON s.id = m.session_id
			WHERE %s
			ORDER BY mf.rank, m.created_at DESC, m.id DESC
			LIMIT ? OFFSET ?`,
			bodyExpr, updatedExpr, hashExpr, strings.Join(allClauses, " AND "),
		)
		queryArgs = append(append([]any{matchExpr}, args...), limit, offset)
	}

	return s.scanMemories(ctx, sqlQuery, queryArgs, filter.SkipFileBody)
}

func (s *Store) runMemoryLikeQuery(
	ctx context.Context,
	queryText string,
	filter MemoryFilter,
	limit, offset int,
) ([]MemoryRecord, error) {
	bodyExpr, updatedExpr, hashExpr := s.memorySelectExprs()
	clauses, args := buildMemoryFilterClauses(filter)
	likeArg := "%" + escapeLike(strings.ToLower(queryText)) + "%"
	clauses = append(clauses, `(lower(COALESCE(m.summary, '')) LIKE ? ESCAPE '\' OR lower(COALESCE(m.path, '')) LIKE ? ESCAPE '\')`)
	args = append(args, likeArg, likeArg, limit, offset)

	sqlQuery := fmt.Sprintf(`
		SELECT
			m.id,
			COALESCE(m.session_id, ''),
			COALESCE(s.title, ''),
			COALESCE(m.project, ''),
			COALESCE(m.message_start, ''),
			COALESCE(m.message_end, ''),
			COALESCE(m.path, ''),
			COALESCE(m.anchors, ''),
			COALESCE(m.summary, ''),
			%s,
			COALESCE(m.created_at, ''),
			%s,
			COALESCE(m.deleted_at, ''),
			COALESCE(m.deleted_reason, ''),
			%s
		FROM memories m
		LEFT JOIN sessions s ON s.id = m.session_id
		WHERE %s
		ORDER BY m.created_at DESC, m.id DESC
		LIMIT ? OFFSET ?`,
		bodyExpr, updatedExpr, hashExpr, strings.Join(clauses, " AND "),
	)
	return s.scanMemories(ctx, sqlQuery, args, filter.SkipFileBody)
}

func (s *Store) scanMemories(ctx context.Context, sqlQuery string, args []any, skipFileBody bool) ([]MemoryRecord, error) {
	rows, err := s.db.QueryContext(ctx, sqlQuery, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	records := make([]MemoryRecord, 0)
	for rows.Next() {
		var rec MemoryRecord
		var dbBody, dbUpdated, dbHash string
		if err := rows.Scan(
			&rec.ID, &rec.SessionID, &rec.SessionTitle, &rec.Project,
			&rec.MessageStart, &rec.MessageEnd, &rec.Path, &rec.Anchors,
			&rec.Summary, &dbBody, &rec.CreatedAt, &dbUpdated,
			&rec.DeletedAt, &rec.DeletedReason, &dbHash,
		); err != nil {
			return nil, fmt.Errorf("scan memory: %w", err)
		}
		hydrateMemoryRecord(&rec, dbBody, dbUpdated, dbHash, skipFileBody)
		records = append(records, rec)
	}
	return records, rows.Err()
}

func hydrateMemoryRecord(rec *MemoryRecord, dbBody, dbUpdated, dbHash string, skipFileBody bool) {
	switch {
	case dbBody != "":
		rec.Body = dbBody
		rec.BodySource = MemoryBodyInline
	case !skipFileBody && rec.Path != "":
		if fileText, ok := readBoundedRegularFile(rec.Path, maxMemoryFileBytes); ok {
			rec.Body = fileText
			rec.BodySource = MemoryBodyFile
		} else {
			rec.Body = rec.Summary
			rec.BodySource = MemoryBodySummary
		}
	default:
		rec.Body = rec.Summary
		rec.BodySource = MemoryBodySummary
	}

	switch {
	case dbUpdated != "":
		rec.UpdatedAt = dbUpdated
	case rec.DeletedAt != "":
		rec.UpdatedAt = rec.DeletedAt
	default:
		rec.UpdatedAt = rec.CreatedAt
	}

	if dbHash != "" {
		rec.ContentHash = dbHash
	} else {
		sum := sha256.Sum256([]byte(rec.Body))
		rec.ContentHash = hex.EncodeToString(sum[:])
	}
}

func readBoundedRegularFile(path string, maxBytes int64) (string, bool) {
	fi, err := os.Stat(path)
	if err != nil || !fi.Mode().IsRegular() {
		return "", false
	}
	f, err := os.Open(path)
	if err != nil {
		return "", false
	}
	defer f.Close()

	data, err := io.ReadAll(io.LimitReader(f, maxBytes))
	if err != nil {
		return "", false
	}
	return string(data), true
}

// buildSafeFtsQuery mirrors packages/core/src/query.ts:
// extracts up to 12 Unicode letter/number tokens and quotes each for FTS5.
func buildSafeFtsQuery(text, separator string) string {
	var tokens []string
	var cur strings.Builder
	flush := func() {
		if cur.Len() > 0 {
			if len(tokens) < maxSafeFtsTokens {
				tokens = append(tokens, `"`+cur.String()+`"`)
			}
			cur.Reset()
		}
	}
	for _, r := range text {
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			cur.WriteRune(r)
		} else {
			flush()
			if len(tokens) >= maxSafeFtsTokens {
				break
			}
		}
	}
	flush()
	return strings.Join(tokens, separator)
}

// hasUnquotedHyphen reports whether query contains a bare hyphen between word characters
// outside double quotes (which SQLite FTS5 interprets as the NOT operator instead of a separator).
func hasUnquotedHyphen(query string) bool {
	inQuotes := false
	runes := []rune(query)
	for i, r := range runes {
		if r == '"' {
			inQuotes = !inQuotes
			continue
		}
		if !inQuotes && r == '-' && i > 0 && i+1 < len(runes) {
			prev := runes[i-1]
			next := runes[i+1]
			if (unicode.IsLetter(prev) || unicode.IsNumber(prev)) &&
				(unicode.IsLetter(next) || unicode.IsNumber(next)) {
				return true
			}
		}
	}
	return false
}

func escapeLike(value string) string {
	return strings.NewReplacer(
		`\`, `\\`,
		`%`, `\%`,
		`_`, `\_`,
	).Replace(value)
}

func nullInt64Ptr(n sql.NullInt64) *int64 {
	if !n.Valid {
		return nil
	}
	v := n.Int64
	return &v
}
