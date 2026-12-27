// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"slices"
	"strings"
)

// RawMessageRow represents one persisted row from the messages table prior to
// ADR 0007 canonical session-detail assembly.
type RawMessageRow struct {
	UUID           string
	SessionID      string
	Type           string
	Role           string
	ParentUUID     string
	Timestamp      string
	Text           string
	ContentType    string
	IsMeta         bool
	Visibility     string
	Model          string
	IsSidechain    bool
	AgentID        string
	InputTokens    *int64
	OutputTokens   *int64
	CWD            string
	Skill          string
	TurnDurationMs *int64
	Source         string
	HarnessKind    string
}

// RawToolCallRow represents one persisted row from tool_calls in insertion (rowid) order.
type RawToolCallRow struct {
	ID           string
	MessageUUID  string
	SessionID    string
	Name         string
	Presentation string
	InputJSON    string
	FilePath     string
}

// RawToolResultRow represents one persisted row from tool_results.
type RawToolResultRow struct {
	ToolUseID   string
	MessageUUID string
	SessionID   string
	Content     string
	FilePath    string
	IsError     bool
}

// RawWorkflowRow represents one persisted row from workflows.
type RawWorkflowRow struct {
	RunID           string
	SessionID       string
	ParentToolUseID string
	TaskID          string
	Script          string
	ResultJSON      string
	Timestamp       string
	WorkflowName    string
	Status          string
	DurationMs      *int64
	TotalTokens     *int64
	AgentCount      *int
	Agents          []WorkflowAgent
}

// RawSummaryRow represents one persisted row from summaries.
type RawSummaryRow struct {
	ID           string
	SessionID    string
	Timestamp    string
	Source       string
	Content      string
	Visibility   string
	InputTokens  *int64
	OutputTokens *int64
}

// RawSessionDetailInput holds canonical rows to project into a SessionDetailSnapshot.
// When AgentID is non-empty, assembly scopes to that subagent's messages while
// keeping Session metadata intact.
type RawSessionDetailInput struct {
	Session        *SessionSummary
	AgentID        string
	Messages       []RawMessageRow
	ToolCalls      []RawToolCallRow
	ToolResults    []RawToolResultRow
	Subagents      []SubagentRef
	Workflows      []RawWorkflowRow
	WorkflowAgents []WorkflowAgent
	Summaries      []RawSummaryRow
}

// canonicalVisibility normalizes persisted message/summary visibility per ADR 0007.
// Empty/NULL and "visible" are visible; "inactive" is superseded; all other values are hidden.
func canonicalVisibility(value string) string {
	switch value {
	case "", "visible":
		return "visible"
	case "inactive":
		return "inactive"
	default:
		return "hidden"
	}
}

// AssembleSessionDetail is the provider-agnostic ADR 0007 projection from
// canonical transcript rows to a display-ready SessionDetailSnapshot.
// It never branches on provider/source names and never infers semantics from message text.
func AssembleSessionDetail(input RawSessionDetailInput) SessionDetailSnapshot {
	visibleMessages := make([]AssembledMessage, 0, len(input.Messages))
	for _, row := range input.Messages {
		if canonicalVisibility(row.Visibility) != "visible" {
			continue
		}
		if input.AgentID != "" {
			if row.AgentID != input.AgentID {
				continue
			}
		} else if input.Session != nil {
			// Main session view keeps main-timeline messages (NULL/empty agent_id
			// or child-session messages whose agent_id equals session_id).
			if row.AgentID != "" && row.AgentID != row.SessionID {
				continue
			}
		}

		msgType := row.Type
		if msgType == "" {
			msgType = row.Role
		}

		parentUUID := ""
		if row.ContentType == "thinking" && row.ParentUUID != "" {
			parentUUID = row.ParentUUID
		}

		visibleMessages = append(visibleMessages, AssembledMessage{
			UUID:           row.UUID,
			SessionID:      row.SessionID,
			Type:           msgType,
			Role:           row.Role,
			ParentUUID:     parentUUID,
			Timestamp:      row.Timestamp,
			Text:           row.Text,
			ContentType:    row.ContentType,
			IsMeta:         row.IsMeta,
			Model:          row.Model,
			IsSidechain:    row.IsSidechain,
			AgentID:        row.AgentID,
			InputTokens:    cloneInt64Ptr(row.InputTokens),
			OutputTokens:   cloneInt64Ptr(row.OutputTokens),
			CWD:            row.CWD,
			Skill:          row.Skill,
			TurnDurationMs: cloneInt64Ptr(row.TurnDurationMs),
			Source:         row.Source,
			HarnessKind:    row.HarnessKind,
		})
	}

	slices.SortStableFunc(visibleMessages, func(left, right AssembledMessage) int {
		if c := strings.Compare(left.Timestamp, right.Timestamp); c != 0 {
			return c
		}
		return strings.Compare(left.UUID, right.UUID)
	})

	workflows := assembleWorkflows(input.Workflows, input.WorkflowAgents)

	summaries := make([]SummaryItem, 0, len(input.Summaries))
	for _, s := range input.Summaries {
		if canonicalVisibility(s.Visibility) != "visible" {
			continue
		}
		summaries = append(summaries, SummaryItem{
			ID:           s.ID,
			SessionID:    s.SessionID,
			Timestamp:    s.Timestamp,
			Source:       s.Source,
			Content:      s.Content,
			InputTokens:  cloneInt64Ptr(s.InputTokens),
			OutputTokens: cloneInt64Ptr(s.OutputTokens),
		})
	}

	subagents := slices.Clone(input.Subagents)
	assembledMessages := assembleMessageStream(
		visibleMessages,
		input.ToolCalls,
		input.ToolResults,
		subagents,
		workflows,
	)

	var sessionCopy *SessionSummary
	if input.Session != nil {
		cp := *input.Session
		sessionCopy = &cp
	}

	return SessionDetailSnapshot{
		Session:   sessionCopy,
		Messages:  assembledMessages,
		Subagents: subagents,
		Workflows: workflows,
		Summaries: summaries,
		AgentID:   input.AgentID,
	}
}

func assembleWorkflows(rawWorkflows []RawWorkflowRow, extraAgents []WorkflowAgent) []WorkflowDetail {
	agentOrder := make([]string, 0, len(extraAgents))
	agentsByID := make(map[string]WorkflowAgent, len(extraAgents))

	mergeAgent := func(agent WorkflowAgent) {
		existing, ok := agentsByID[agent.AgentID]
		if !ok {
			agentOrder = append(agentOrder, agent.AgentID)
			agentsByID[agent.AgentID] = cloneWorkflowAgent(agent)
			return
		}
		if agent.RunID != "" {
			existing.RunID = agent.RunID
		}
		if agent.SessionID != "" {
			existing.SessionID = agent.SessionID
		}
		if agent.AgentType != "" {
			existing.AgentType = agent.AgentType
		}
		if agent.Description != "" {
			existing.Description = agent.Description
		}
		if agent.Phase != "" {
			existing.Phase = agent.Phase
		}
		if agent.Label != "" {
			existing.Label = agent.Label
		}
		if agent.Model != "" {
			existing.Model = agent.Model
		}
		if agent.State != "" {
			existing.State = agent.State
		}
		if agent.DurationMs != nil {
			existing.DurationMs = cloneInt64Ptr(agent.DurationMs)
		}
		if agent.Tokens != nil {
			existing.Tokens = cloneInt64Ptr(agent.Tokens)
		}
		if agent.ToolCalls != nil {
			existing.ToolCalls = cloneInt64Ptr(agent.ToolCalls)
		}
		agentsByID[agent.AgentID] = existing
	}

	for _, wf := range rawWorkflows {
		for _, a := range wf.Agents {
			if a.RunID == "" {
				a.RunID = wf.RunID
			}
			if a.SessionID == "" {
				a.SessionID = wf.SessionID
			}
			mergeAgent(a)
		}
	}
	for _, a := range extraAgents {
		mergeAgent(a)
	}

	result := make([]WorkflowDetail, 0, len(rawWorkflows))
	for _, wf := range rawWorkflows {
		wfAgents := make([]WorkflowAgent, 0)
		for _, agentID := range agentOrder {
			a := agentsByID[agentID]
			if a.RunID == wf.RunID {
				wfAgents = append(wfAgents, cloneWorkflowAgent(a))
			}
		}
		agentCount := len(wfAgents)
		if wf.AgentCount != nil {
			agentCount = *wf.AgentCount
		}
		result = append(result, WorkflowDetail{
			RunID:           wf.RunID,
			SessionID:       wf.SessionID,
			ParentToolUseID: wf.ParentToolUseID,
			TaskID:          wf.TaskID,
			Script:          wf.Script,
			ResultJSON:      wf.ResultJSON,
			Timestamp:       wf.Timestamp,
			WorkflowName:    wf.WorkflowName,
			Status:          wf.Status,
			DurationMs:      cloneInt64Ptr(wf.DurationMs),
			TotalTokens:     cloneInt64Ptr(wf.TotalTokens),
			AgentCount:      agentCount,
			Agents:          wfAgents,
		})
	}
	return result
}

func assembleMessageStream(
	messages []AssembledMessage,
	toolCalls []RawToolCallRow,
	toolResults []RawToolResultRow,
	subagents []SubagentRef,
	workflows []WorkflowDetail,
) []AssembledMessage {
	visibleMessageUUIDs := make(map[string]bool, len(messages))
	for _, m := range messages {
		visibleMessageUUIDs[m.UUID] = true
	}

	visibleToolCalls := make([]RawToolCallRow, 0, len(toolCalls))
	visibleCallIDs := make(map[string]bool, len(toolCalls))
	for _, tc := range toolCalls {
		if visibleMessageUUIDs[tc.MessageUUID] {
			visibleToolCalls = append(visibleToolCalls, tc)
			visibleCallIDs[tc.ID] = true
		}
	}

	visibleToolResults := make([]RawToolResultRow, 0, len(toolResults))
	attachedResultMessageUUIDs := make(map[string]bool, len(toolResults))
	resultsByCallID := make(map[string]ToolResult, len(toolResults))
	for _, tr := range toolResults {
		if !visibleMessageUUIDs[tr.MessageUUID] {
			continue
		}
		visibleToolResults = append(visibleToolResults, tr)
		if visibleCallIDs[tr.ToolUseID] {
			attachedResultMessageUUIDs[tr.MessageUUID] = true
		}
		resultsByCallID[tr.ToolUseID] = ToolResult{
			ToolUseID:   tr.ToolUseID,
			MessageUUID: tr.MessageUUID,
			SessionID:   tr.SessionID,
			Content:     tr.Content,
			FilePath:    tr.FilePath,
			IsError:     tr.IsError,
		}
	}

	omitToolResultMessage := func(m AssembledMessage) bool {
		return m.ContentType == "tool_result" && (attachedResultMessageUUIDs[m.UUID] || m.Text == "")
	}

	subagentsByCallID := make(map[string]SubagentRef, len(subagents))
	for _, sa := range subagents {
		if sa.ParentToolUseID != "" {
			subagentsByCallID[sa.ParentToolUseID] = sa
		}
	}

	workflowsByCallID := make(map[string]WorkflowDetail, len(workflows))
	for _, wf := range workflows {
		if wf.ParentToolUseID != "" {
			workflowsByCallID[wf.ParentToolUseID] = wf
		}
	}

	callsByMessageUUID := make(map[string][]AssembledToolCall)
	for _, tc := range visibleToolCalls {
		presentation := "default"
		if tc.Presentation == "skill" {
			presentation = "skill"
		}
		call := AssembledToolCall{
			ID:           tc.ID,
			MessageUUID:  tc.MessageUUID,
			SessionID:    tc.SessionID,
			Name:         tc.Name,
			Presentation: presentation,
			InputJSON:    tc.InputJSON,
			FilePath:     tc.FilePath,
		}
		if res, ok := resultsByCallID[tc.ID]; ok {
			resCopy := res
			call.Result = &resCopy
		}
		if sa, ok := subagentsByCallID[tc.ID]; ok {
			saCopy := sa
			saCopy.DurationMs = cloneInt64Ptr(sa.DurationMs)
			saCopy.TotalTokens = cloneInt64Ptr(sa.TotalTokens)
			call.Subagent = &saCopy
		}
		if wf, ok := workflowsByCallID[tc.ID]; ok {
			wfCopy := cloneWorkflowDetail(wf)
			call.Workflow = &wfCopy
		}
		callsByMessageUUID[tc.MessageUUID] = append(callsByMessageUUID[tc.MessageUUID], call)
	}

	raw := make([]AssembledMessage, len(messages))
	rawIndexByUUID := make(map[string]int, len(messages))
	for i, m := range messages {
		if calls := callsByMessageUUID[m.UUID]; len(calls) > 0 {
			m.ToolCalls = calls
		}
		raw[i] = m
		rawIndexByUUID[m.UUID] = i
	}

	// Attach parent-linked reasoning parts before merging: equal timestamps can
	// sort the parent assistant response ahead of its ":think" reasoning row.
	attachedThinking := make(map[string]bool)
	for i := range raw {
		msg := raw[i]
		if msg.Type != "assistant" || msg.ContentType != "thinking" || msg.ParentUUID == "" {
			continue
		}
		parentIdx, ok := rawIndexByUUID[msg.ParentUUID]
		if !ok {
			continue
		}
		parent := &raw[parentIdx]
		if parent.Type != "assistant" || parent.ContentType == "thinking" || !strings.HasPrefix(msg.UUID, parent.UUID+":think") {
			continue
		}
		if parent.Thinking != "" {
			parent.Thinking = parent.Thinking + "\n\n" + msg.Text
		} else {
			parent.Thinking = msg.Text
		}
		attachedThinking[msg.UUID] = true
	}

	output := make([]AssembledMessage, 0, len(raw))
	for index := 0; index < len(raw); index++ {
		msg := raw[index]
		if attachedThinking[msg.UUID] {
			continue
		}
		if omitToolResultMessage(msg) {
			continue
		}

		// Coalesce consecutive thinking messages and attach to following assistant message if present.
		if msg.Type == "assistant" && msg.ContentType == "thinking" {
			thinkingParts := []string{msg.Text}
			nextIndex := index + 1
			for nextIndex < len(raw) &&
				!attachedThinking[raw[nextIndex].UUID] &&
				raw[nextIndex].Type == "assistant" &&
				raw[nextIndex].ContentType == "thinking" {
				thinkingParts = append(thinkingParts, raw[nextIndex].Text)
				nextIndex++
			}
			joined := strings.Join(thinkingParts, "\n\n")
			if nextIndex < len(raw) &&
				!attachedThinking[raw[nextIndex].UUID] &&
				raw[nextIndex].Type == "assistant" &&
				raw[nextIndex].ContentType != "thinking" {
				if raw[nextIndex].Thinking != "" {
					raw[nextIndex].Thinking = joined + "\n\n" + raw[nextIndex].Thinking
				} else {
					raw[nextIndex].Thinking = joined
				}
				index = nextIndex - 1
				continue
			}
			standalone := msg
			standalone.Text = joined
			standalone.ContentType = "thinking"
			output = append(output, standalone)
			index = nextIndex - 1
			continue
		}

		// Merge consecutive assistant tool_use messages (unless skillOnly) and attach skill_instructions.
		if msg.Type == "assistant" && msg.ContentType == "tool_use" {
			merged := msg
			merged.ToolCalls = slices.Clone(msg.ToolCalls)
			skillOnly := len(merged.ToolCalls) == 1 && merged.ToolCalls[0].Presentation == "skill"
			nextIndex := index + 1
			for nextIndex < len(raw) {
				next := raw[nextIndex]
				if omitToolResultMessage(next) {
					nextIndex++
					continue
				}
				if next.ContentType == "skill_instructions" && next.Text != "" {
					merged.SkillMarkdown = next.Text
					nextIndex++
					continue
				}
				if !skillOnly && next.Type == "assistant" && next.ContentType == "tool_use" {
					if len(next.ToolCalls) > 0 {
						merged.ToolCalls = append(merged.ToolCalls, next.ToolCalls...)
					}
					if next.Text != "" && merged.Text == "" {
						merged.Text = next.Text
					}
					nextIndex++
					continue
				}
				break
			}
			output = append(output, merged)
			index = nextIndex - 1
			continue
		}

		// Assistant text/other messages absorb trailing tool_use calls.
		assembled := msg
		assembled.ToolCalls = slices.Clone(msg.ToolCalls)
		if msg.Type == "assistant" && msg.ContentType != "tool_use" && msg.ContentType != "thinking" {
			nextIndex := index + 1
			for nextIndex < len(raw) {
				next := raw[nextIndex]
				if omitToolResultMessage(next) {
					nextIndex++
					continue
				}
				if next.Type == "assistant" && next.ContentType == "tool_use" {
					if len(next.ToolCalls) > 0 {
						assembled.ToolCalls = append(assembled.ToolCalls, next.ToolCalls...)
					}
					nextIndex++
					continue
				}
				break
			}
			if len(assembled.ToolCalls) == 0 {
				assembled.ToolCalls = nil
			}
			index = nextIndex - 1
		}
		output = append(output, assembled)
	}

	return output
}

func cloneInt64Ptr(v *int64) *int64 {
	if v == nil {
		return nil
	}
	cp := *v
	return &cp
}

func cloneWorkflowAgent(a WorkflowAgent) WorkflowAgent {
	a.DurationMs = cloneInt64Ptr(a.DurationMs)
	a.Tokens = cloneInt64Ptr(a.Tokens)
	a.ToolCalls = cloneInt64Ptr(a.ToolCalls)
	return a
}

func cloneWorkflowDetail(w WorkflowDetail) WorkflowDetail {
	w.DurationMs = cloneInt64Ptr(w.DurationMs)
	w.TotalTokens = cloneInt64Ptr(w.TotalTokens)
	if len(w.Agents) > 0 {
		agents := make([]WorkflowAgent, len(w.Agents))
		for i, a := range w.Agents {
			agents[i] = cloneWorkflowAgent(a)
		}
		w.Agents = agents
	}
	return w
}
