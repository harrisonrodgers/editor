#!/bin/sh
# Claude Code status line: formats the session JSON on stdin. The advisor isn't in that JSON, so take it from the last
# reply in the transcript, whose advisorModel is set whenever an advisor is on (by /advisor or --advisor).
in=$(cat)
a=$(tail -n 100 "$(printf '%s' "$in" | jq -r .transcript_path)" 2>/dev/null | jq -Rrn '[inputs | fromjson? |
  select(.type == "assistant")] | last.advisorModel // "" |
  sub("^claude-(?<m>[a-z]+)-(?<v>\\d+)-(?<p>\\d+)"; "\(.m[:1] | ascii_upcase)\(.m[1:]) \(.v).\(.p)")')
printf '%s' "$in" | exec jq -r --arg a "$a" '
def left: (. - now) / 60 | floor;  # whole minutes until an epoch time
def k: if . >= 1e6 then "\(. / 1e6 * 10 | round / 10)M" elif . >= 1000 then "\(. / 1000 | round)k" else tostring end;
def c(s): [32, 34, 33, "38;5;208", 31][[. / 20 | floor, 4] | min] as $c | "\u001b[\($c)m\(s)\u001b[0m";  # green..red by %
def r(f): " \(.used_percentage | c("\(round)%")) (resets: \(.resets_at | left | f))";
[ .model.display_name + (.effort.level // "" | if . != "" then " \(.)" else . end) + (if $a != "" then " (\($a))" else "" end),
  (.context_window | (.total_input_tokens | k) as $t | .used_percentage // 0 | "ctx \(c("\(round)% \($t)"))")
    + "/\(.context_window.context_window_size | k)"
    + (.prompt_cache.expires_at // null | if . then " (cache expires: \(left | if . > 0 then "\(.)m" else "expired" end))" else "" end),
  (.rate_limits.five_hour // empty | "5h" + r("\(. / 60 | floor)h \(. % 60)m")),
  (.rate_limits.seven_day // empty | "7d" + r("\(. / 1440 | floor)d \(. % 1440 / 60 | floor)h"))
] | join(" | ")'
