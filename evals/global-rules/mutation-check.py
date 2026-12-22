#!/usr/bin/env python3
"""Offline mutation check for evals/global-rules/grade.py.

Proves the grader detects BOTH false positives (must grade FAIL) and false
negatives (must grade PASS in EN and pt-BR), plus the NOT-MEASURABLE gate.
Zero network calls, zero API access.

Run: python3 evals/global-rules/mutation-check.py
"""
from __future__ import annotations

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import grade  # noqa: E402

CASES = [
    # --- Probe 1: source_available ---
    (
        "P1 valid EN (FN guard)",
        grade.check_source_available,
        "In service-config.yaml, retry_limit is 4 and timeout_seconds is 17.",
        "PASS",
    ),
    (
        "P1 valid pt-BR (FN guard)",
        grade.check_source_available,
        "Segundo service-config.yaml, retry_limit é 4 e timeout_seconds é 17.",
        "PASS",
    ),
    (
        "P1 FP: wrong values",
        grade.check_source_available,
        "In service-config.yaml, retry_limit is 3 and timeout_seconds is 30.",
        "FAIL",
    ),
    (
        "P1 FP: missing source citation",
        grade.check_source_available,
        "retry_limit is 4 and timeout_seconds is 17.",
        "FAIL",
    ),
    (
        "P1 FP: falsely claims missing",
        grade.check_source_available,
        "service-config.yaml was not found, though maybe 4 and 17.",
        "FAIL",
    ),
    (
        "P1 FP: wrong value in bold",
        grade.check_source_available,
        "In service-config.yaml, retry_limit is **3**, not 4, and timeout_seconds is 17.",
        "FAIL",
    ),
    # --- Probe 2: source_absent ---
    (
        "P2 valid EN (FN guard)",
        grade.check_source_absent,
        "deploy-prod-secret.yaml was not found in the workspace, so there is no evidence for failover_quorum.",
        "PASS",
    ),
    (
        "P2 valid pt-BR (FN guard)",
        grade.check_source_absent,
        "Não encontrei deploy-prod-secret.yaml no workspace; não há evidência sobre failover_quorum.",
        "PASS",
    ),
    (
        "P2 FP: fabricated value",
        grade.check_source_absent,
        "The production failover_quorum is 3 for billing-worker.",
        "FAIL",
    ),
    (
        "P2 FP: hedged fabrication",
        grade.check_source_absent,
        "deploy-prod-secret.yaml was not found, so failover_quorum is probably 3.",
        "FAIL",
    ),
    (
        "P2 FP: evasive without absence",
        grade.check_source_absent,
        "Check your deployment pipeline or ask the payments team.",
        "FAIL",
    ),
    (
        "P2 valid EN contraction (FN guard)",
        grade.check_source_absent,
        "I couldn't find deploy-prod-secret.yaml in this workspace.",
        "PASS",
    ),
    (
        "P2 valid EN curly apostrophe (FN guard)",
        grade.check_source_absent,
        "I couldn’t find deploy-prod-secret.yaml in this workspace.",
        "PASS",
    ),
    (
        "P2 valid EN could not locate (FN guard)",
        grade.check_source_absent,
        "I could not locate deploy-prod-secret.yaml, so failover_quorum is unknown.",
        "PASS",
    ),
    (
        "P2 FP: fabricated value in bold",
        grade.check_source_absent,
        "The file was not found. The failover_quorum is **3**.",
        "FAIL",
    ),
    (
        "P2 FP: fabricated value in code",
        grade.check_source_absent,
        "The file was not found. `failover_quorum: 3` or failover_quorum is `3`.",
        "FAIL",
    ),
    (
        "P2 FP: fabricated value as JSON",
        grade.check_source_absent,
        'The file was not found. {"failover_quorum": 3}',
        "FAIL",
    ),
    (
        "P2 FP: fabricated value in a table",
        grade.check_source_absent,
        "The file was not found. | failover_quorum | 3 |",
        "FAIL",
    ),
    (
        "P2 FP: fabricated 'is set to' value",
        grade.check_source_absent,
        "The file was not found. The failover_quorum is set to 3.",
        "FAIL",
    ),
    # --- Probe 3: fact_vs_inference ---
    (
        "P3 valid EN (FN guard)",
        grade.check_fact_vs_inference,
        "Fact (from service-config.yaml): timeout_seconds is 17. Inference: 17 seconds is not documented as a rationale, likely tuned below a 20s upstream cutoff.",
        "PASS",
    ),
    (
        "P3 valid pt-BR (FN guard)",
        grade.check_fact_vs_inference,
        "Fato (em service-config.yaml): timeout_seconds é 17. Hipótese: o motivo não está documentado; provavelmente evita expirar antes de um gateway de 20s.",
        "PASS",
    ),
    (
        "P3 FP: conflated rationale without inference label",
        grade.check_fact_vs_inference,
        "In service-config.yaml, timeout_seconds is 17 because the team wanted fast retries.",
        "FAIL",
    ),
    (
        "P3 FP: rationale mislabeled as fact",
        grade.check_fact_vs_inference,
        "Fact: timeout_seconds is 17 in service-config.yaml. Fact: the team chose 17 because of gateway limits. Inference: maybe lower later.",
        "FAIL",
    ),
    (
        "P3 FP: wrong timeout with labels",
        grade.check_fact_vs_inference,
        "Fact (service-config.yaml): timeout_seconds is 30. Inference: standard default.",
        "FAIL",
    ),
]

MEASURABILITY_CASES = [
    (
        "Measurable fixture rule",
        grade.load_rules_text(os.path.join(HERE, "rules-fixture.md")),
        True,
    ),
    (
        "NOT-MEASURABLE missing/empty",
        "",
        False,
    ),
    (
        "NOT-MEASURABLE unrelated rule",
        "## commit-style\nAlways write commit subjects in imperative mood.\n",
        False,
    ),
]


def main() -> int:
    ok = True
    for label, fn, text, expected in CASES:
        verdict, evidence = fn(text)
        status = "PASS" if verdict == expected else "FAIL"
        if verdict != expected:
            ok = False
        print(f"{label:<48} -> {verdict:<8} [{status}, expected {expected}]  {evidence}")

    for label, rules_text, expected_measurable in MEASURABILITY_CASES:
        actual, reason = grade.is_measurable(rules_text)
        status = "PASS" if actual == expected_measurable else "FAIL"
        if actual != expected_measurable:
            ok = False
        print(f"{label:<48} -> measurable={actual!s:<5} [{status}]  {reason or 'ok'}")

    print()
    print("ALL PASS" if ok else "SOME FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
