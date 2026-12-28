#!/usr/bin/env bash
set -euo pipefail

# Measures end-to-end HTTP latency for repeated paraphrased FAQ hits vs fresh misses.
# Run warm (after verify.sh) so Valkey index & Vela models are initialized.
GW="${GW:-http://localhost:8080}"
RUNS="${RUNS:-10}"
AUTH_HEADER=()
[[ -n "${TOKEN:-}" ]] && AUTH_HEADER=(-H "Authorization: Bearer ${TOKEN}")

measure_hit() {
  local tmp; tmp="$(mktemp)"
  for i in $(seq 1 "$RUNS"); do
    curl -sS -o /dev/null -w "%{time_total}\n" "${GW}/v1/chat/completions" \
      "${AUTH_HEADER[@]}" \
      -H "Content-Type: application/json" \
      -H "x-entitlement-tier: standard" \
      -H "x-request-id: bench-${i}-${RANDOM}" \
      -d '{"model":"chat-router","messages":[{"role":"user","content":"Can you explain the refund policy?"}]}' >> "$tmp"
  done
  sort -n "$tmp" | awk -v n="$RUNS" '
    { a[NR] = $1 * 1000 }
    END {
      p50 = a[int((n+1)/2)];
      p95 = a[int(n*0.95 + 0.999)];
      if (p95 == 0) p95 = a[n];
      printf "Runs=%d  min=%.1fms  p50=%.1fms  p95=%.1fms  max=%.1fms\n", n, a[1], p50, p95, a[n]
    }'
  rm -f "$tmp"
}

echo "Warming FAQ cache entry..."
curl -sS -o /dev/null "${GW}/v1/chat/completions" "${AUTH_HEADER[@]}" \
  -H "Content-Type: application/json" -H "x-entitlement-tier: standard" \
  -H "x-request-id: bench-warm-${RANDOM}" \
  -d '{"model":"chat-router","messages":[{"role":"user","content":"What is your refund policy?"}]}'

echo "Measuring semantic cache hits (end-to-end HTTP incl. CPU embedding + classifier):"
measure_hit