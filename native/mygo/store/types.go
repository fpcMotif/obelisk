// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"context"
	"time"
)

// SessionSummary represents one row in the session catalogue or header metadata.
type SessionSummary struct {
	ID           string `json:"id"`
	Title        string `json:"title"`
	Project      string `json:"project"`
	ProjectPath  string `json:"project_path"`
	StartedAt    string `json:"started_at"`
	EndedAt      string `json:"ended_at"`
	GitBranch    string `json:"git_branch"`
	Version      string `json:"version"`
	MessageCount int    `json:"message_count"`
	JSONLPath    string `json:"jsonl_path"`
	Source       string `json:"source"`
	StartedBy    string `json:"started_by,omitempty"`
	MatchSnippet string `json:"match_snippet,omitempty"`
	MatchCount   int    `json:"match_count,omitempty"`
}

// DisplayTimestamp returns EndedAt when present, otherwise StartedAt.
func (s SessionSummary) DisplayTimestamp() string {
	if s.EndedAt != "" {
		return s.EndedAt
	}
	return s.StartedAt
}

// SessionCatalogueFilter configures ListSessions filtering, search, and pagination.
type SessionCatalogueFilter struct {
	// Source filters by provider source; "" or "all" includes all sources.
	Source string `json:"source,omitempty"`
	// Project filters by exact project name; "" or "all" includes all projects.
	Project string `json:"project,omitempty"`
	// Query searches messages_fts and session metadata (title, project, git_branch).
	Query string `json:"query,omitempty"`
	// IncludeQuiet includes sessions whose title is NULL or empty when true.
	IncludeQuiet bool `json:"include_quiet,omitempty"`
	// QuietOnly returns only sessions whose title is NULL or empty when true.
	QuietOnly bool `json:"quiet_only,omitempty"`
	// Ascending orders by COALESCE(ended_at, started_at) ASC, id ASC when true (default DESC).
	Ascending bool `json:"ascending,omitempty"`
	// Limit bounds the page size (default 100 when <= 0).
	Limit int `json:"limit,omitempty"`
	// Offset skips the first Offset matching sessions.
	Offset int `json:"offset,omitempty"`
}

// SessionCatalogueResult is a paginated catalogue response.
type SessionCatalogueResult struct {
	Sessions []SessionSummary `json:"sessions"`
	Total    int              `json:"total"`
	HasMore  bool             `json:"has_more"`
}

// SearchFilter configures full-text search across messages_fts.
type SearchFilter struct {
	Query       string `json:"query"`
	Source      string `json:"source,omitempty"`
	Project     string `json:"project,omitempty"`
	SessionID   string `json:"session_id,omitempty"`
	IncludeMeta bool   `json:"include_meta,omitempty"`
	Limit       int    `json:"limit,omitempty"`
	Offset      int    `json:"offset,omitempty"`
}

// SearchHit is one full-text match from messages_fts.
type SearchHit struct {
	MessageUUID  string  `json:"message_uuid"`
	SessionID    string  `json:"session_id"`
	SessionTitle string  `json:"session_title"`
	Project      string  `json:"project"`
	Source       string  `json:"source"`
	Role         string  `json:"role"`
	ContentType  string  `json:"content_type"`
	Timestamp    string  `json:"timestamp"`
	Snippet      string  `json:"snippet"`
	Text         string  `json:"text"`
	Rank         float64 `json:"rank"`
	IsMeta       bool    `json:"is_meta"`
	AgentID      string  `json:"agent_id,omitempty"`
}

// SourceCount summarizes sessions indexed for a single source.
type SourceCount struct {
	Source       string `json:"source"`
	SessionCount int    `json:"session_count"`
	LastActive   string `json:"last_active"`
}

// ProjectSummary summarizes sessions indexed for a single project.
type ProjectSummary struct {
	Project      string `json:"project"`
	ProjectPath  string `json:"project_path"`
	SessionCount int    `json:"session_count"`
	LastActive   string `json:"last_active"`
}

// StoreStats reports aggregate counts and on-disk footprint of the Obelisk store.
type StoreStats struct {
	Sessions         int           `json:"sessions"`
	QuietSessions    int           `json:"quiet_sessions"`
	Messages         int           `json:"messages"`
	VisibleMessages  int           `json:"visible_messages"`
	MemoriesActive   int           `json:"memories_active"`
	MemoriesArchived int           `json:"memories_archived"`
	Sources          []SourceCount `json:"sources"`
	DBSizeBytes      int64         `json:"db_size_bytes"`
	WALSizeBytes     int64         `json:"wal_size_bytes"`
}

// SessionDetailSnapshot is the provider-agnostic ADR 0007 detail projection for
// either a main session or a subagent drilldown.
type SessionDetailSnapshot struct {
	Session   *SessionSummary    `json:"session"`
	Messages  []AssembledMessage `json:"messages"`
	Subagents []SubagentRef      `json:"subagents,omitempty"`
	Workflows []WorkflowDetail   `json:"workflows"`
	Summaries []SummaryItem      `json:"summaries"`
	AgentID   string             `json:"agent_id,omitempty"`
}

// AssembledMessage is one display-ready message in a SessionDetailSnapshot.
type AssembledMessage struct {
	UUID           string              `json:"uuid"`
	SessionID      string              `json:"session_id"`
	Type           string              `json:"type"`
	Role           string              `json:"role,omitempty"`
	ParentUUID     string              `json:"parent_uuid,omitempty"`
	Timestamp      string              `json:"timestamp"`
	Text           string              `json:"text"`
	ContentType    string              `json:"content_type"`
	IsMeta         bool                `json:"is_meta"`
	Model          string              `json:"model,omitempty"`
	IsSidechain    bool                `json:"is_sidechain,omitempty"`
	AgentID        string              `json:"agent_id,omitempty"`
	InputTokens    *int64              `json:"input_tokens,omitempty"`
	OutputTokens   *int64              `json:"output_tokens,omitempty"`
	CWD            string              `json:"cwd,omitempty"`
	Skill          string              `json:"skill,omitempty"`
	TurnDurationMs *int64              `json:"turn_duration_ms,omitempty"`
	Source         string              `json:"source,omitempty"`
	HarnessKind    string              `json:"harness_kind,omitempty"`
	ToolCalls      []AssembledToolCall `json:"tool_calls,omitempty"`
	Thinking       string              `json:"thinking,omitempty"`
	SkillMarkdown  string              `json:"skill_markdown,omitempty"`
}

// AssembledToolCall is one tool invocation attached to an AssembledMessage.
type AssembledToolCall struct {
	ID           string          `json:"id"`
	MessageUUID  string          `json:"message_uuid"`
	SessionID    string          `json:"session_id"`
	Name         string          `json:"name"`
	Presentation string          `json:"presentation"`
	InputJSON    string          `json:"input_json"`
	FilePath     string          `json:"file_path,omitempty"`
	Result       *ToolResult     `json:"result,omitempty"`
	Subagent     *SubagentRef    `json:"subagent,omitempty"`
	Workflow     *WorkflowDetail `json:"workflow,omitempty"`
}

// ToolResult is the result attached to an AssembledToolCall by tool_use_id.
type ToolResult struct {
	ToolUseID   string `json:"tool_use_id"`
	MessageUUID string `json:"message_uuid"`
	SessionID   string `json:"session_id"`
	Content     string `json:"content"`
	FilePath    string `json:"file_path,omitempty"`
	IsError     bool   `json:"is_error"`
}

// SubagentRef describes a subagent spawned by a parent tool call.
type SubagentRef struct {
	AgentID         string `json:"agent_id"`
	SessionID       string `json:"session_id"`
	ParentToolUseID string `json:"parent_tool_use_id,omitempty"`
	AgentType       string `json:"agent_type,omitempty"`
	Description     string `json:"description,omitempty"`
	DurationMs      *int64 `json:"duration_ms,omitempty"`
	TotalTokens     *int64 `json:"total_tokens,omitempty"`
	MessageCount    int    `json:"message_count,omitempty"`
}

// WorkflowDetail describes an orchestrated workflow run and its participating agents.
type WorkflowDetail struct {
	RunID           string          `json:"run_id"`
	SessionID       string          `json:"session_id"`
	ParentToolUseID string          `json:"parent_tool_use_id,omitempty"`
	TaskID          string          `json:"task_id,omitempty"`
	Script          string          `json:"script,omitempty"`
	ResultJSON      string          `json:"result_json,omitempty"`
	Timestamp       string          `json:"timestamp,omitempty"`
	WorkflowName    string          `json:"workflow_name,omitempty"`
	Status          string          `json:"status,omitempty"`
	DurationMs      *int64          `json:"duration_ms,omitempty"`
	TotalTokens     *int64          `json:"total_tokens,omitempty"`
	AgentCount      int             `json:"agent_count"`
	Agents          []WorkflowAgent `json:"agents"`
}

// WorkflowAgent describes one agent node within a WorkflowDetail.
type WorkflowAgent struct {
	AgentID     string `json:"agent_id"`
	RunID       string `json:"run_id"`
	SessionID   string `json:"session_id"`
	AgentType   string `json:"agent_type,omitempty"`
	Description string `json:"description,omitempty"`
	Phase       string `json:"phase,omitempty"`
	Label       string `json:"label,omitempty"`
	Model       string `json:"model,omitempty"`
	State       string `json:"state,omitempty"`
	DurationMs  *int64 `json:"duration_ms,omitempty"`
	Tokens      *int64 `json:"tokens,omitempty"`
	ToolCalls   *int64 `json:"tool_calls,omitempty"`
}

// SummaryItem represents one visible session compaction/summary record.
type SummaryItem struct {
	ID           string `json:"id"`
	SessionID    string `json:"session_id"`
	Timestamp    string `json:"timestamp"`
	Source       string `json:"source"`
	Content      string `json:"content"`
	InputTokens  *int64 `json:"input_tokens,omitempty"`
	OutputTokens *int64 `json:"output_tokens,omitempty"`
}

// ToolKind categorizes how a tool call should be rendered.
type ToolKind string

const (
	ToolKindDefault  ToolKind = "default"
	ToolKindEdit     ToolKind = "edit"
	ToolKindTerminal ToolKind = "terminal"
	ToolKindSkill    ToolKind = "skill"
)

// DiffLineKind categorizes one line in a computed or parsed line diff.
type DiffLineKind string

const (
	DiffContext DiffLineKind = "context"
	DiffAdded   DiffLineKind = "added"
	DiffRemoved DiffLineKind = "removed"
)

// DiffLine represents a single line in an edit diff.
type DiffLine struct {
	Kind    DiffLineKind `json:"kind"`
	OldLine int          `json:"old_line,omitempty"`
	NewLine int          `json:"new_line,omitempty"`
	Text    string       `json:"text"`
}

// ToolPresentation is the UI-free, provider-agnostic formatted view of an AssembledToolCall.
type ToolPresentation struct {
	Kind            ToolKind   `json:"kind"`
	ToolName        string     `json:"tool_name"`
	ArgPreview      string     `json:"arg_preview"`
	FilePath        string     `json:"file_path,omitempty"`
	Command         string     `json:"command,omitempty"`
	Description     string     `json:"description,omitempty"`
	FormattedInput  string     `json:"formatted_input"`
	FormattedOutput string     `json:"formatted_output,omitempty"`
	InputIsJSON     bool       `json:"input_is_json"`
	OutputIsJSON    bool       `json:"output_is_json"`
	IsError         bool       `json:"is_error"`
	Truncated       bool       `json:"truncated"`
	Diff            []DiffLine `json:"diff,omitempty"`
	AddedLines      int        `json:"added_lines,omitempty"`
	RemovedLines    int        `json:"removed_lines,omitempty"`
}

// MemoryBodySource describes where MemoryRecord.Body was sourced from.
type MemoryBodySource string

const (
	MemoryBodyInline  MemoryBodySource = "inline"
	MemoryBodyFile    MemoryBodySource = "file"
	MemoryBodySummary MemoryBodySource = "summary"
)

// MemoryStatusFilter selects active, archived, or all memories.
type MemoryStatusFilter string

const (
	MemoryStatusActive   MemoryStatusFilter = "active"
	MemoryStatusArchived MemoryStatusFilter = "archived"
	MemoryStatusAll      MemoryStatusFilter = "all"
)

// MemoryRecord is a sync-ready memory record compatible with both stock Stage 1
// schemas and extended schemas with inline body/updated_at/content_hash columns.
type MemoryRecord struct {
	ID            string           `json:"id"`
	SessionID     string           `json:"session_id"`
	SessionTitle  string           `json:"session_title"`
	Project       string           `json:"project"`
	MessageStart  string           `json:"message_start"`
	MessageEnd    string           `json:"message_end"`
	Path          string           `json:"path"`
	Anchors       string           `json:"anchors"`
	Summary       string           `json:"summary"`
	Body          string           `json:"body"`
	BodySource    MemoryBodySource `json:"body_source"`
	CreatedAt     string           `json:"created_at"`
	UpdatedAt     string           `json:"updated_at"`
	DeletedAt     string           `json:"deleted_at,omitempty"`
	DeletedReason string           `json:"deleted_reason,omitempty"`
	ContentHash   string           `json:"content_hash"`
}

// MemoryFilter configures ListMemories filtering and full-text search.
type MemoryFilter struct {
	Status       MemoryStatusFilter `json:"status,omitempty"`
	Project      string             `json:"project,omitempty"`
	SessionID    string             `json:"session_id,omitempty"`
	Query        string             `json:"query,omitempty"`
	SkipFileBody bool               `json:"skip_file_body,omitempty"`
	Limit        int                `json:"limit,omitempty"`
	Offset       int                `json:"offset,omitempty"`
}

// SettingsStatus describes the resolved store layout, files, and SQLite driver runtime.
type SettingsStatus struct {
	Paths                     ObeliskPaths `json:"paths"`
	DBExists                  bool         `json:"db_exists"`
	DBSizeBytes               int64        `json:"db_size_bytes"`
	WALExists                 bool         `json:"wal_exists"`
	WALSizeBytes              int64        `json:"wal_size_bytes"`
	SHMExists                 bool         `json:"shm_exists"`
	WriterLockExists          bool         `json:"writer_lock_exists"`
	MetadataNeverIndexPresent bool         `json:"metadata_never_index_present"`
	JournalMode               string       `json:"journal_mode"`
	SQLiteVersion             string       `json:"sqlite_version"`
	DriverName                string       `json:"driver_name"`
	DriverVersion             string       `json:"driver_version"`
	ReadOnly                  bool         `json:"read_only"`
}

// CommandSpec describes a subprocess invocation executed without a shell.
type CommandSpec struct {
	Name string
	Args []string
	Dir  string
	Env  []string
}

// CommandOutput holds the captured output of a subprocess execution.
type CommandOutput struct {
	Stdout   string
	Stderr   string
	ExitCode int
}

// CommandRunner executes external commands (injectable for tests).
type CommandRunner interface {
	Run(ctx context.Context, spec CommandSpec) (CommandOutput, error)
}

// CommandRunnerFunc adapts a function to CommandRunner.
type CommandRunnerFunc func(ctx context.Context, spec CommandSpec) (CommandOutput, error)

// Run invokes fn(ctx, spec).
func (fn CommandRunnerFunc) Run(ctx context.Context, spec CommandSpec) (CommandOutput, error) {
	return fn(ctx, spec)
}

// BuildOptions configures TriggerBuild (`obelisk --build`).
type BuildOptions struct {
	Binary      string
	Args        []string
	WorkDir     string
	Env         []string
	ObeliskHome string
	Timeout     time.Duration
	Runner      CommandRunner
}

// BuildResult captures the outcome of TriggerBuild.
type BuildResult struct {
	Command  string        `json:"command"`
	Args     []string      `json:"args"`
	Stdout   string        `json:"stdout"`
	Stderr   string        `json:"stderr"`
	ExitCode int           `json:"exit_code"`
	Duration time.Duration `json:"duration"`
}

// ChangeEvent reports an observed database/WAL change from Watcher.
type ChangeEvent struct {
	Timestamp   time.Time `json:"timestamp"`
	DataVersion int64     `json:"data_version"`
	DBModTime   time.Time `json:"db_mod_time"`
	DBSize      int64     `json:"db_size"`
	WALModTime  time.Time `json:"wal_mod_time"`
	WALSize     int64     `json:"wal_size"`
	SHMModTime  time.Time `json:"shm_mod_time"`
	SHMSize     int64     `json:"shm_size"`
	Reason      string    `json:"reason"`
}
