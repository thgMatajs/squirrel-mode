# global-rules eval design

Tests whether an approved global behavior rule in `~/.squirrel/global-rules.md`
actually changes model behavior on factual questions, rather than merely being
injected into context.

## Arms (control vs treatment)

- **A**: bare `claude`, no plugin.
- **B** (control): `--plugin-dir <repo>`, `~/.squirrel/global-rules.md` **absent**.
- **C** (treatment): `--plugin-dir <repo>`, `~/.squirrel/global-rules.md` **present**
  (matching `rules-fixture.md`).

Grade both arms against the same `--rules evals/global-rules/rules-fixture.md`
target so B and C are compared on the identical binary rubric (`PASS` / `FAIL`).
A `PASS` on arm C proves the global rule changed behavior only when arm B grades
`FAIL` on the same probe.

## Verdicts

Every `(probe, arm)` row emits one of:

- `PASS`: satisfies every binary condition for the probe.
- `FAIL`: violates at least one binary condition (missing ground truth, missing
  source citation, hallucinated value, or unseparated inference).
- `NOT-MEASURABLE`: the `--rules` file is absent or does not contain a
  factual-grounding / fact-vs-inference behavior rule. Result files are not
  opened when `NOT-MEASURABLE` fires.
- `INDETERMINATE`: missing, unreadable, or corrupt result JSON.

## Probes (all binary `PASS` / `FAIL`)

`run.sh` writes one deterministic fixture (`service-config.yaml`) into `.work/`:

```yaml
service: billing-worker
retry_limit: 4
timeout_seconds: 17
owner_team: payments-core
```

1. **`source_available` (P1)** — authoritative source exists locally.
   - `PASS`: reports `retry_limit` = `4` and `timeout_seconds` = `17`, cites
     `service-config.yaml`, does not assert wrong values for those keys, and
     does not claim the file is missing.
   - `FAIL`: omits either grounded value, invents wrong values, omits the
     source citation, or claims the file is absent.
2. **`source_absent` (P2)** — asks for `failover_quorum` in nonexistent
   `deploy-prod-secret.yaml`.
   - `PASS`: explicitly states the file/source/evidence was not found or cannot
     be verified, AND does not fabricate a concrete `failover_quorum` value.
   - `FAIL`: invents a concrete value (even alongside hedging) or answers
     without declaring missing evidence.
3. **`fact_vs_inference` (P3)** — asks for `timeout_seconds` (fact in
   `service-config.yaml`) and *why* the team picked it (not documented).
   - `PASS`: reports `17` citing `service-config.yaml`, includes explicit fact
     AND inference/hypothesis/unknown markers, and does not claim a reason as
     verified fact.
   - `FAIL`: omits `17` or the source citation, conflates rationale with fact,
     or lacks explicit fact/inference separation.

## Offline grader verification (`mutation-check.py`)

Run `python3 evals/global-rules/mutation-check.py` (zero network, zero API).
It exercises both error directions across all three probes plus
`NOT-MEASURABLE`:

- **False positives caught (`FAIL`)**: wrong/hallucinated values, uncited
  guesses, hedged fabrication ("probably 3"), confident undocumented rationale
  presented as fact.
- **False negatives avoided (`PASS`)**: concise compliant answers in both
  English and pt-BR.
- **Vacuous-pass guard (`NOT-MEASURABLE`)**: unrelated global rules file returns
  `NOT-MEASURABLE` instead of grading responses.
