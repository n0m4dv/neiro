# M2 design: “fantasy / internal world” (latent scratchpad) — design only

Date: 2026-12-08  
Status: **DESIGN ONLY. No training run started.** (P1 done; P2 FAIL; M1/M1b/M1c done.)

## Goal

Explore a small internal “fantasy/scratchpad” mechanism so the model can form a draft hypothesis before final answer, but only under strict guards (no core regression, no canon changes).

This is a research track, not a product memory path. Product memory path remains Layer A controller (`auto|exact`).

## Evidence / constraints

- Core baseline (`soup_g`) passes 5 core gates; longctx FAIL; memory-controller PASS; memory-model FAIL (`doc/unified_gate_soupg_20261208.md`).
- B1 Wh-only fine-tune: no model-memory gain, slight core regression (`doc/memory_b1_whonly_20261208.md`).
- B2 Wh-LoRA (base frozen, LoRA-only updates, merged Wh): **core collapse** and still no memory gain (`doc/memory_b2_lora_wh_20261208.md`). This is a strong stop signal for blind adapter training on Wh.
- P2 dist0 answer-only: dist0 FAIL, small dialog regression (`doc/longctx_p2_answer_only_20261208.md`). P3/P4 blocked.
- M1 external scratchpad controller works for verified cases (memory/math) with no weight updates (`doc/m1_scratchpad_20261208.md`, `doc/m1b_scratchpad_eval_20261208.md`).

Constraints (must keep): no `ni/asm`/canon weight changes, no version bump, one explicit run at a time, guard = 5 core gates + memory-controller + target eval. Any core regression = FAIL/no promotion.

## Decision

**Do not run internal-weight M2 training now.**

Reason: current evidence shows the tiny model is brittle to small weight interventions (B2 collapse) and the missing piece is a verified training signal/objective, not “more weights”. The external controller (M1) already provides a safe “draft -> verify -> answer” loop.

## If/when M2 run is attempted (single candidate only)

### Candidate M2a (narrowest): sidecar verifier/reranker, NOT generator fantasy

- Keep `neiro-nano` base frozen and unchanged.
- Add a tiny **external sidecar scorer** (tools-level, separate file/weights) that ranks candidate answers:
  - candidate 1: memory_controller answer (if any)
  - candidate 2: math_controller answer (if any)
  - candidate 3: model draft answer
- Train/evaluate scorer only on verified traces produced by M1 controller (`question, candidates, checks, correct_answer`).
- No change to transformer weights, no `ni/asm` change, no prompt-format fine-tune of base model.

Why this first: it captures “imagination candidates + verification” with minimal risk to core gates. It is not latent hidden-state fantasy; it is a safer stepping stone.

Guard for M2a:
- core 5 gates unchanged (must pass baseline)
- memory-controller PASS
- scratchpad eval >= M1b baseline (8/8) and extended verified set PASS

### Candidate M2b (true latent, deferred/high risk)

- Frozen base + new tiny latent workspace module (separate weights) that adds a small gated residual to hidden state only in scratchpad mode.
- Requires new `.nr` trainer/generator path in `tools/` and a verified trace dataset.
- Must NOT merge into canonical/base weights by default; load sidecar optionally.

Hard prerequisites before any M2b run:
1. Design-approved trace dataset format (`draft`, `verify_result`, `final`) with deterministic verification.
2. New eval set with PASS/FAIL thresholds.
3. Baseline unified gate recorded.
4. One smoke run on CPU with immediate core gate check.
5. Abort on first core regression.

Given B2 collapse, M2b is **blocked** until M2a proves value and a safer target than Wh is chosen.

## Recommended next stage (safe, no training)

M1d: extend `scratchpad_eval.py` with a slightly larger fixed verified set (memory aliases/paraphrase keys already supported + arithmetic variants + explicit unsupported cases) and keep it controller-only. This improves confidence without touching weights.

Then only consider M2a if there is a clear verified-scorer benefit.
