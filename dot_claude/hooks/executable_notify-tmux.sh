#!/usr/bin/env bash
# Desktop notifications for Claude Code sessions running inside tmux.
#
# Registered on two events (dot_claude/modify_private_settings.json.tmpl):
#   Stop          -> "finished, your turn" the moment a turn ends.
#   Notification  -> only the "Claude is blocked on you" types (NEEDS_YOU below).
#
# Why (2026-12-01): this used to sit on Notification with matcher "*", so it
# forwarded every notification type Claude Code emits -- including idle_prompt,
# which fires 60s AFTER a turn ends (messageIdleNotifThresholdMs), plus
# agent_completed, elicitation_response, auth_success, etc. With ~9 agent panes
# that was a steady drip of late, out-of-context pings.
#
# Both events are suppressed when you are already looking at the pane: the
# most-recently-active tmux client is focused and currently shows this pane.
# Only the most recent client counts -- a stale ssh client whose terminal never
# reports focus stays flagged "focused" by tmux forever.
#
# Known limit: if another Stop hook (code-review-before-done.sh) blocks the
# stop, this one has already pinged "finished"; the real finish pings again.
#
# Outside tmux, exit: kitty shows Claude's own OSC notifications there.
[ -z "${TMUX:-}" ] && exit 0

# Mirror of the Notification matcher. A missing type (older Claude Code)
# is allowed through; the matcher remains the primary filter.
NEEDS_YOU='permission_prompt|worker_permission_prompt|agent_needs_input|elicitation_dialog|elicitation_url_dialog'

payload=$(cat)
{
    IFS= read -r event
    IFS= read -r ntype
    IFS= read -r title
    IFS= read -r message
} < <(jq -r '
    (.hook_event_name // ""),
    (.notification_type // ""),
    (.title // "" | gsub("[\r\n]+"; " ")),
    (if .hook_event_name == "Stop"
        then ((.last_assistant_message // "")
              | split("\n") | map(select(test("\\S"))) | (.[0] // "")
              | .[0:200])
        else (.message // "" | gsub("[\r\n]+"; " "))
     end)
' <<<"$payload" 2>/dev/null)

case "$event" in
    Stop)
        [ -n "$message" ] || message="Finished — your turn"
        title="done" ;;
    Notification)
        if [ -n "$ntype" ] && ! [[ "$ntype" =~ ^($NEEDS_YOU)$ ]]; then
            exit 0
        fi
        [ -n "$message" ] || message="Claude needs your attention" ;;
    *)
        exit 0 ;;
esac

# Skip if the pane is what you're looking at right now.
# list-clients resolves #{pane_id} from each client's OWN session (its current
# window's active pane). Don't use `display-message -c` here: it resolves the
# pane from $TMUX_PANE's session and takes flags from whatever client is best
# for that session, which wrongly suppresses panes in unattached sessions.
if [ -n "${TMUX_PANE:-}" ]; then
    read -r _ flags pane < <(tmux list-clients \
        -F '#{client_activity} #{client_flags} #{pane_id}' 2>/dev/null | sort -rn | head -n1)
    if [[ ",${flags:-}," == *,focused,* && "${pane:-}" == "$TMUX_PANE" ]]; then
        exit 0
    fi
fi

context=""
if [ -n "${TMUX_PANE:-}" ]; then
    context=$(tmux display-message -p -t "$TMUX_PANE" '#S:#I #W' 2>/dev/null)
fi

summary="Claude Code"
[ -n "$context" ] && summary="$summary — $context"
[ -n "$title" ]   && summary="$summary: $title"

# Plasma renders a markup subset in the body; escape so code in the text
# (a <tag>, an &&) shows literally instead of being eaten. bash >= 5.2 treats
# an unquoted & in the replacement as "the matched text"; turn that off.
shopt -u patsub_replacement 2>/dev/null || true
message=${message//&/&amp;}
message=${message//</&lt;}
message=${message//>/&gt;}

notify-send -a "Claude Code" -u normal "$summary" "$message" || true
exit 0
