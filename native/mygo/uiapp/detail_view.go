// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	"fmt"
	"strconv"
	"strings"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/markdown"
	"github.com/fpcMotif/obelisk/native/mygo/store"
)

const (
	maxInlineDiffLines = 120
	maxInlineTextLines = 32
)

func (a *App) sessionDetailPane() {
	ui.Column().Style(stylePaneColumn).Children(func() {
		ui.Show(func() bool { return a.SelectedSessionID.Get() == "" }, func() {
			ui.Column().Style(styleEmptyBox).Children(func() {
				ui.Text("Select a session").Style(styleTitleMD)
				ui.Text("Choose any indexed session from the catalogue to audit its visible transcript, tool diffs, and subagents.").
					Style(styleMutedSM)
			})
		}, func() {
			a.populatedSessionDetail()
		})
	})
}

func (a *App) populatedSessionDetail() {
	// Memos scoped to this populated branch; disposed automatically when selection clears.
	subagentsMemo := ui.NewMemoFunc(func() []store.SubagentRef {
		return a.DetailSnapshot.Get().Subagents
	}, nil)
	summariesMemo := ui.NewMemoFunc(func() []store.SummaryItem {
		return a.DetailSnapshot.Get().Summaries
	}, nil)

	// Subagent drilldown breadcrumb bar (shown only while viewing a subagent).
	ui.Show(func() bool { return a.ActiveSubagentID.Get() != "" }, func() {
		ui.Row().Style(styleBreadcrumbBar).Children(func() {
			ui.Button("<- Back to Session").
				Label("Back to Session").
				Style(styleCompactBtn).
				OnClick(func() { a.ExitSubagent() })

			ui.Text("SUBAGENT").Style(styleBadgeSky)

			ui.Text(func() string {
				meta := a.ActiveSubagentMeta.Get()
				id := a.ActiveSubagentID.Get()
				if meta.AgentID != "" {
					id = meta.AgentID
				}
				var parts []string
				parts = append(parts, id)
				if meta.AgentType != "" {
					parts = append(parts, meta.AgentType)
				}
				if meta.Description != "" {
					parts = append(parts, meta.Description)
				}
				return strings.Join(parts, " · ")
			}).Style(s.FontSize(12), s.FontWeight(s.Medium), s.TextColor(colorText), s.Grow(1), s.SingleLine(true))
		})
	})

	// Session header bar (display-only source badge, zero provider branching).
	ui.Column().Style(stylePaneHeader).Children(func() {
		ui.Row().Style(s.Justify(s.SpaceBetween), s.Align(s.Center), s.Gap(12)).Children(func() {
			ui.Text(func() string {
				snap := a.DetailSnapshot.Get()
				if snap.Session != nil {
					return displaySessionTitle(*snap.Session)
				}
				return a.SelectedSessionID.Get()
			}).Style(styleTitleMD, s.Grow(1), s.SingleLine(true))

			ui.Button(func() string {
				if a.ShowThinking.Get() {
					return "Hide Thinking"
				}
				return "Show Thinking"
			}).
				Label("Toggle thinking").
				Style(styleCompactBtn).
				OnClick(func() {
					a.ShowThinking.Set(!a.ShowThinking.Peek())
				})
		})

		ui.Row().Style(styleFilterRow).Children(func() {
			ui.Text(func() string {
				snap := a.DetailSnapshot.Get()
				if snap.Session != nil && snap.Session.Source != "" {
					return snap.Session.Source
				}
				return "unknown"
			}).Style(styleBadgeAccent)

			ui.Text(func() string {
				snap := a.DetailSnapshot.Get()
				if snap.Session != nil && snap.Session.Project != "" {
					return "Project: " + snap.Session.Project
				}
				return "Project: —"
			}).Style(styleBadgeNeutral)

			ui.Show(func() bool {
				snap := a.DetailSnapshot.Get()
				return snap.Session != nil && snap.Session.GitBranch != ""
			}, func() {
				ui.Text(func() string {
					snap := a.DetailSnapshot.Get()
					if snap.Session == nil {
						return ""
					}
					return "Branch: " + snap.Session.GitBranch
				}).Style(styleBadgeNeutral)
			})

			ui.Text(func() string {
				n := len(a.DetailMessages.Get())
				if a.ActiveSubagentID.Get() != "" {
					return fmt.Sprintf("%d subagent messages", n)
				}
				snap := a.DetailSnapshot.Get()
				if snap.Session != nil && snap.Session.MessageCount > 0 {
					return fmt.Sprintf("%d visible · %d indexed", n, snap.Session.MessageCount)
				}
				return fmt.Sprintf("%d visible messages", n)
			}).Style(styleMutedXS)

			ui.Text(func() string {
				snap := a.DetailSnapshot.Get()
				if snap.Session == nil {
					return ""
				}
				return formatFullTime(snap.Session.DisplayTimestamp())
			}).Style(styleMutedXS)
		})
	})

	// Error banner if session detail loading failed.
	ui.Show(func() bool { return a.DetailError.Get() != "" }, func() {
		ui.Row().Style(s.Padding(8, 14), s.Background(colorDangerSoft), s.BorderWidth(0, 0, 1, 0), s.BorderColor(colorDangerBorder)).Children(func() {
			ui.Text(a.DetailError).Style(s.FontSize(12), s.TextColor(colorDanger))
		})
	})

	// Subagents strip (shown on main session view when subagents exist).
	ui.Show(func() bool {
		return a.ActiveSubagentID.Get() == "" && len(subagentsMemo.Get()) > 0
	}, func() {
		ui.Column().Style(styleSubagentStrip).Children(func() {
			ui.Row().Style(s.Gap(8), s.Align(s.Center)).Children(func() {
				ui.Text("SUBAGENTS").Style(styleSectionLabel)
				ui.Text(func() string {
					return strconv.Itoa(len(subagentsMemo.Get()))
				}).Style(styleBadgeSky)
			})
			ui.Row().Style(styleFilterRow).Children(func() {
				ui.For(subagentsMemo, func(sa store.SubagentRef) string { return sa.AgentID }, func(sa store.SubagentRef) {
					sub := sa
					label := formatSubagentButtonLabel(sub)
					ui.Button(label).
						Label("Open subagent " + sub.AgentID).
						Style(styleCompactBtn).
						OnClick(func() {
							a.LoadSubagent(sub.SessionID, sub.AgentID)
						})
				})
			})
		})
	})

	// Visible compaction/session summaries strip.
	ui.Show(func() bool { return len(summariesMemo.Get()) > 0 }, func() {
		ui.Column().Style(styleSummaryStrip).Children(func() {
			ui.Row().Style(s.Gap(8), s.Align(s.Center)).Children(func() {
				ui.Text("VISIBLE SUMMARIES").Style(styleSectionLabel)
				ui.Text(func() string {
					return strconv.Itoa(len(summariesMemo.Get()))
				}).Style(styleBadgeAccent)
			})
			ui.For(summariesMemo, func(sum store.SummaryItem) string { return sum.ID }, func(sum store.SummaryItem) {
				ui.Column().Style(styleSummaryCard).Children(func() {
					ui.Row().Style(s.Justify(s.SpaceBetween), s.Align(s.Center), s.Gap(8)).Children(func() {
						ui.Text("SUMMARY").Style(styleBadgeAccent)
						meta := formatFullTime(sum.Timestamp)
						if sum.InputTokens != nil || sum.OutputTokens != nil {
							meta = meta + " · " + formatTokenSummary(sum.InputTokens, sum.OutputTokens)
						}
						ui.Text(meta).Style(styleMutedXS)
					})
					ui.Text(sum.Content).Style(s.FontSize(12.5), s.TextColor(colorText))
				})
			})
		})
	})

	// Virtualized visible-only message timeline.
	ui.Show(func() bool { return len(a.DetailMessages.Get()) == 0 }, func() {
		ui.Column().Style(styleEmptyBox).Children(func() {
			ui.Text("No visible messages").Style(styleTitleMD)
			ui.Text("This transcript has no visible messages to display.").Style(styleMutedSM)
		})
	}, func() {
		ui.List(
			a.DetailMessages,
			func(msg store.AssembledMessage) string { return msg.UUID },
			func(msg store.AssembledMessage, _ ui.ListRow) {
				a.renderMessageRow(msg)
			},
		).
			EstimatedRowHeight(120).
			Overscan(6).
			Label("Session timeline").
			Style(styleGrowFill)
	})
}

func (a *App) renderMessageRow(msg store.AssembledMessage) {
	roleLabel, cardStyle, badgeStyle := messageRoleAppearance(msg)

	ui.Column().Style(styleTimelineRowWrap).Children(func() {
		ui.Column().Style(cardStyle).Children(func() {
			// Header row: role badge, harness/meta tags, model, tokens, duration, timestamp.
			ui.Row().Style(styleMsgHeaderRow).Children(func() {
				ui.Text(roleLabel).Style(badgeStyle)

				if msg.IsMeta {
					ui.Text("META").Style(styleBadgeNeutral)
				}
				if msg.HarnessKind != "" {
					ui.Text(msg.HarnessKind).Style(styleBadgeNeutral)
				}
				if msg.Model != "" {
					ui.Text(msg.Model).Style(styleMonoXS)
				}
				if tok := formatTokenSummary(msg.InputTokens, msg.OutputTokens); tok != "" {
					ui.Text(tok).Style(styleMutedXS)
				}
				if dur := formatDurationMs(msg.TurnDurationMs); dur != "" {
					ui.Text(dur).Style(styleMutedXS)
				}
				ui.Spacer()
				ui.Text(formatFullTime(msg.Timestamp)).Style(styleMutedXS)
			})

			// Collapsible Thinking block (tracks both global ShowThinking toggle and per-message flip).
			if strings.TrimSpace(msg.Thinking) != "" {
				localFlip := ui.NewSignal(false)
				isOpen := func() bool {
					return a.ShowThinking.Get() != localFlip.Get()
				}
				ui.Column().Style(s.Gap(6)).Children(func() {
					ui.Button(func() string {
						if isOpen() {
							return "▾ Thinking"
						}
						return "▸ Thinking"
					}).
						Label("Toggle thinking for " + msg.UUID).
						Style(styleDisclosureTrigger, s.FontSize(11.5), s.TextColor(colorWarn)).
						OnClick(func() {
							localFlip.Set(!localFlip.Peek())
						})
					ui.Show(isOpen, func() {
						ui.Column().Style(styleThinkingPanel).Children(func() {
							ui.Text(msg.Thinking).Style(s.FontSize(12), s.TextColor(colorText))
						})
					})
				})
			}

			// Message prose / markdown body.
			if strings.TrimSpace(msg.Text) != "" {
				markdown.View(msg.Text, &a.mdOpts)
			}

			// Canonical Skill instructions disclosure.
			if strings.TrimSpace(msg.SkillMarkdown) != "" {
				skillOpen := ui.NewSignal(false)
				co := ui.CollapsibleBase(skillOpen)
				skillLabel := "Skill instructions"
				if msg.Skill != "" {
					skillLabel = "Skill instructions: " + msg.Skill
				}
				co.Trigger.Label(skillLabel).Style(styleDisclosureTrigger).Children(func() {
					ui.Text(func() string {
						if skillOpen.Get() {
							return "▾ " + skillLabel
						}
						return "▸ " + skillLabel
					}).Style(s.FontSize(11.5), s.FontWeight(s.Medium), s.TextColor(colorLavender))
				})
				co.Panel(func(panel ui.Element) {
					panel.Style(styleSkillPanel, s.Margin(4, 0, 0, 0))
					markdown.View(msg.SkillMarkdown, &a.mdOpts)
				})
			}

			// Provider-agnostic formatted tool calls via store.FormatToolCall.
			if len(msg.ToolCalls) > 0 {
				ui.Column().Style(s.Gap(8)).Children(func() {
					for _, tc := range msg.ToolCalls {
						a.renderToolCallCard(tc)
					}
				})
			}
		})
	})
}

func (a *App) renderToolCallCard(tc store.AssembledToolCall) {
	pres := store.FormatToolCall(tc)

	cardStyle := styleToolCard
	if pres.IsError {
		cardStyle = styleToolCardErr
	}

	kindLabel, kindBadge := toolKindAppearance(pres.Kind)

	ui.Column().Style(cardStyle).Children(func() {
		// Header row: tool kind badge, tool name, arg preview, diff stats, error badge.
		ui.Row().Style(styleToolHeaderRow).Children(func() {
			ui.Text(kindLabel).Style(kindBadge)
			if pres.ToolName != "" {
				ui.Text(pres.ToolName).Style(s.Font("monospace"), s.FontSize(12), s.FontWeight(s.Semibold), s.TextColor(colorText))
			}
			if pres.ArgPreview != "" {
				ui.Text(pres.ArgPreview).Style(styleMonoXS, s.Grow(1), s.SingleLine(true))
			}
			if pres.Kind == store.ToolKindEdit && (pres.AddedLines > 0 || pres.RemovedLines > 0) {
				ui.Text(fmt.Sprintf("+%d", pres.AddedLines)).Style(styleBadgeSuccess)
				ui.Text(fmt.Sprintf("-%d", pres.RemovedLines)).Style(styleBadgeDanger)
			}
			if pres.IsError {
				ui.Text("ERROR").Style(styleBadgeDanger)
			}
			if pres.Truncated {
				ui.Text("TRUNCATED").Style(styleBadgeWarn)
			}
		})

		// Presentation-specific body (driven strictly by canonical ToolPresentation.Kind).
		switch pres.Kind {
		case store.ToolKindEdit:
			renderEditToolBody(pres)
		case store.ToolKindTerminal:
			renderTerminalToolBody(pres)
		default:
			renderDefaultToolBody(pres)
		}

		// Inline Subagent drilldown card when tool call spawned a subagent.
		if tc.Subagent != nil {
			sa := *tc.Subagent
			ui.Row().Style(styleSubagentCard).Children(func() {
				ui.Column().Style(s.Grow(1), s.MinWidth(0), s.Gap(2)).Children(func() {
					ui.Row().Style(s.Gap(6), s.Align(s.Center)).Children(func() {
						ui.Text("SUBAGENT").Style(styleBadgeSky)
						if sa.AgentType != "" {
							ui.Text(sa.AgentType).Style(s.FontSize(12), s.FontWeight(s.Semibold), s.TextColor(colorText))
						}
						ui.Text(sa.AgentID).Style(styleMonoXS)
					})
					if sa.Description != "" {
						ui.Text(sa.Description).Style(styleMutedSM)
					}
					var statsParts []string
					if sa.MessageCount > 0 {
						statsParts = append(statsParts, fmt.Sprintf("%d msgs", sa.MessageCount))
					}
					if dur := formatDurationMs(sa.DurationMs); dur != "" {
						statsParts = append(statsParts, dur)
					}
					if sa.TotalTokens != nil && *sa.TotalTokens > 0 {
						statsParts = append(statsParts, fmt.Sprintf("%d tok", *sa.TotalTokens))
					}
					if len(statsParts) > 0 {
						ui.Text(strings.Join(statsParts, " · ")).Style(styleMutedXS)
					}
				})
				ui.Button("Inspect subagent ->").
					Label("Inspect subagent " + sa.AgentID).
					Style(styleCompactBtn).
					OnClick(func() {
						a.LoadSubagent(sa.SessionID, sa.AgentID)
					})
			})
		}

		// Compact Workflow orchestration card.
		if tc.Workflow != nil {
			renderWorkflowCard(*tc.Workflow)
		}
	})
}

func renderEditToolBody(pres store.ToolPresentation) {
	if pres.FilePath != "" {
		ui.Text(pres.FilePath).Style(styleMonoXS)
	}
	if len(pres.Diff) > 0 {
		showAll := ui.NewSignal(false)
		needsFold := len(pres.Diff) > maxInlineDiffLines
		ui.Column().Style(styleCodeBlock, s.Padding(4, 0), s.Gap(0)).Children(func() {
			initial := pres.Diff
			if needsFold {
				initial = pres.Diff[:maxInlineDiffLines]
			}
			for _, line := range initial {
				renderDiffLine(line)
			}
			if needsFold {
				rest := pres.Diff[maxInlineDiffLines:]
				ui.Show(showAll, func() {
					for _, line := range rest {
						renderDiffLine(line)
					}
				})
			}
		})
		if needsFold {
			remaining := len(pres.Diff) - maxInlineDiffLines
			ui.Button(func() string {
				if showAll.Get() {
					return "Collapse diff"
				}
				return fmt.Sprintf("Show %d more diff lines", remaining)
			}).Style(styleCompactBtn, s.AlignSelf(s.Start)).OnClick(func() {
				showAll.Set(!showAll.Peek())
			})
		}
	}
	if strings.TrimSpace(pres.FormattedOutput) != "" && pres.IsError {
		renderBoundedCodeText("Output", pres.FormattedOutput, true)
	}
}

func renderDiffLine(dl store.DiffLine) {
	rowStyle := styleDiffRowCtx
	textStyle := styleDiffTextCtx
	prefix := " "
	switch dl.Kind {
	case store.DiffAdded:
		rowStyle = styleDiffRowAdd
		textStyle = styleDiffTextAdd
		prefix = "+"
	case store.DiffRemoved:
		rowStyle = styleDiffRowDel
		textStyle = styleDiffTextDel
		prefix = "-"
	}

	oldNum := "   "
	if dl.OldLine > 0 {
		oldNum = fmt.Sprintf("%3d", dl.OldLine)
	}
	newNum := "   "
	if dl.NewLine > 0 {
		newNum = fmt.Sprintf("%3d", dl.NewLine)
	}

	ui.Row().Style(rowStyle).Children(func() {
		ui.Text(oldNum + " " + newNum).Style(styleDiffNum)
		ui.Text(prefix + " " + dl.Text).Style(textStyle)
	})
}

func renderTerminalToolBody(pres store.ToolPresentation) {
	if pres.Description != "" {
		ui.Text(pres.Description).Style(styleMutedXS)
	}
	cmdBlockStyle := styleCodeBlock
	if pres.IsError {
		cmdBlockStyle = styleCodeBlockErr
	}
	ui.Column().Style(cmdBlockStyle).Children(func() {
		ui.Text("$ " + pres.Command).Style(styleTerminalCmd)
		if strings.TrimSpace(pres.FormattedOutput) != "" {
			renderBoundedTextLines(pres.FormattedOutput, pres.IsError)
		}
	})
}

func renderDefaultToolBody(pres store.ToolPresentation) {
	if pres.Description != "" {
		ui.Text(pres.Description).Style(styleMutedXS)
	}
	if pres.FilePath != "" && pres.FilePath != pres.ArgPreview {
		ui.Text(pres.FilePath).Style(styleMonoXS)
	}
	if strings.TrimSpace(pres.FormattedInput) != "" && pres.FormattedInput != "{}" {
		renderBoundedCodeText("Input", pres.FormattedInput, false)
	}
	if strings.TrimSpace(pres.FormattedOutput) != "" {
		renderBoundedCodeText("Output", pres.FormattedOutput, pres.IsError)
	}
}

func renderBoundedCodeText(label, body string, isErr bool) {
	boxStyle := styleCodeBlock
	if isErr {
		boxStyle = styleCodeBlockErr
	}
	ui.Column().Style(s.Gap(4)).Children(func() {
		ui.Text(strings.ToUpper(label)).Style(styleSectionLabel)
		ui.Column().Style(boxStyle).Children(func() {
			renderBoundedTextLines(body, isErr)
		})
	})
}

func renderBoundedTextLines(text string, isErr bool) {
	textStyle := styleMonoSM
	if isErr {
		textStyle = s.Of(styleMonoSM, s.TextColor(colorDanger))
	}
	lines := strings.Split(text, "\n")
	if len(lines) <= maxInlineTextLines {
		ui.Text(text).Style(textStyle)
		return
	}
	preview := strings.Join(lines[:maxInlineTextLines], "\n")
	expanded := ui.NewSignal(false)
	ui.Text(func() string {
		if expanded.Get() {
			return text
		}
		return preview
	}).Style(textStyle)
	ui.Button(func() string {
		if expanded.Get() {
			return "Collapse output"
		}
		return fmt.Sprintf("Show all %d lines", len(lines))
	}).Style(styleCompactBtn, s.AlignSelf(s.Start)).OnClick(func() {
		expanded.Set(!expanded.Peek())
	})
}

func renderWorkflowCard(wf store.WorkflowDetail) {
	title := wf.WorkflowName
	if title == "" {
		title = wf.RunID
	}
	ui.Column().Style(styleWorkflowCard).Children(func() {
		ui.Row().Style(styleFilterRow).Children(func() {
			ui.Text("WORKFLOW").Style(styleBadgeWarn)
			ui.Text(title).Style(s.FontSize(12.5), s.FontWeight(s.Semibold), s.TextColor(colorText))
			if wf.Status != "" {
				statusStyle := styleBadgeNeutral
				switch strings.ToLower(wf.Status) {
				case "completed", "done", "ok", "passed":
					statusStyle = styleBadgeSuccess
				case "failed", "error":
					statusStyle = styleBadgeDanger
				}
				ui.Text(wf.Status).Style(statusStyle)
			}
			if dur := formatDurationMs(wf.DurationMs); dur != "" {
				ui.Text(dur).Style(styleMutedXS)
			}
			if wf.AgentCount > 0 {
				ui.Text(fmt.Sprintf("%d agents", wf.AgentCount)).Style(styleMutedXS)
			}
		})

		if len(wf.Agents) > 0 {
			ui.Column().Style(s.Gap(4)).Children(func() {
				for _, ag := range wf.Agents {
					ui.Row().Style(styleWorkflowAgentRow).Children(func() {
						name := ag.Label
						if name == "" {
							name = ag.AgentID
						}
						ui.Text(name).Style(s.Font("monospace"), s.FontSize(11.5), s.FontWeight(s.Medium), s.TextColor(colorText))
						if ag.AgentType != "" {
							ui.Text(ag.AgentType).Style(styleBadgeNeutral)
						}
						if ag.Phase != "" {
							ui.Text(ag.Phase).Style(styleMutedXS)
						}
						if ag.Description != "" {
							ui.Text(ag.Description).Style(styleMutedXS, s.Grow(1), s.SingleLine(true))
						} else {
							ui.Spacer()
						}
						if ag.State != "" {
							ui.Text(ag.State).Style(styleBadgeSuccess)
						}
						if dur := formatDurationMs(ag.DurationMs); dur != "" {
							ui.Text(dur).Style(styleMutedXS)
						}
					})
				}
			})
		}
	})
}

func messageRoleAppearance(msg store.AssembledMessage) (label string, cardStyle s.Attr, badgeStyle s.Attr) {
	role := strings.ToLower(strings.TrimSpace(msg.Role))
	if role == "" {
		role = strings.ToLower(strings.TrimSpace(msg.Type))
	}
	switch {
	case msg.IsMeta || role == "system":
		return "SYSTEM", styleMsgCardSystem, styleBadgeNeutral
	case role == "user":
		return "USER", styleMsgCardUser, styleBadgeAccent
	case role == "assistant":
		return "ASSISTANT", styleMsgCardAsst, styleBadgeSky
	default:
		if role == "" {
			return "MESSAGE", styleMsgCardSystem, styleBadgeNeutral
		}
		return strings.ToUpper(role), styleMsgCardSystem, styleBadgeNeutral
	}
}

func toolKindAppearance(kind store.ToolKind) (string, s.Attr) {
	switch kind {
	case store.ToolKindEdit:
		return "EDIT", styleBadgeSuccess
	case store.ToolKindTerminal:
		return "TERMINAL", styleBadgeSky
	case store.ToolKindSkill:
		return "SKILL", styleBadgeAccent
	default:
		return "TOOL", styleBadgeNeutral
	}
}

func formatSubagentButtonLabel(sa store.SubagentRef) string {
	var b strings.Builder
	if sa.AgentType != "" {
		b.WriteString(sa.AgentType)
		b.WriteString(" · ")
	}
	b.WriteString(sa.AgentID)
	if sa.MessageCount > 0 {
		b.WriteString(fmt.Sprintf(" (%d)", sa.MessageCount))
	}
	return b.String()
}

func formatTokenSummary(in, out *int64) string {
	if in == nil && out == nil {
		return ""
	}
	var inVal, outVal int64
	if in != nil {
		inVal = *in
	}
	if out != nil {
		outVal = *out
	}
	if inVal == 0 && outVal == 0 {
		return ""
	}
	return fmt.Sprintf("%d in / %d out tok", inVal, outVal)
}
