# Performance

All numbers measured on this machine with `curl … /v1/chat/completions`, taken
from oMLX's own `usage` block. Single request, no batching, model already warm.

## Hardware

```
Apple M4 · 16 GB unified memory · macOS 27.2.1
Metal wired limit (oMLX-raised): 14.0 GB of 14.5 GB sysctl cap
```

## Measured

| Metric | Value |
|---|---|
| Cold load time | **3.72 s** |
| Time to first token | 6.9 s |
| Generation | **≈ 7 tok/s** (4.7 – 6.95 observed) |
| Prefill | **≈ 4.35 tok/s** |
| Resident memory | **≈ 2.6 GB RSS** (6.83 GB per engine accounting) |
| Windows kept hot | 8 concurrent requests max |

Sample response (`17*23`, `max_tokens: 64`):

```
content: "391"        ← correct
generation_tokens_per_second: 6.95
```

Sample response (`Hello!`, `max_tokens: 50`):

```json
"usage": {
  "prompt_tokens": 30, "completion_tokens": 29, "total_tokens": 59,
  "reasoning_tokens": 19,
  "model_load_duration": 3.72,
  "time_to_first_token": 6.9,
  "prompt_eval_duration": 6.9,
  "generation_duration": 6.17,
  "prompt_tokens_per_second": 4.35,
  "generation_tokens_per_second": 4.7
}
```

## Memory accounting — the important table

| Configuration | Engine-reported footprint | Loads on 16 GB? |
|---|---|---|
| No offload | **34.44 GB** | ✗ |
| MoE offload, `resident_fraction: 0.15` | **6.83 GB** | ✓ (guard off) |
| Text-only tensors | 33.56 GB | — |
| Guard's dynamic ceiling at the time | 3.58 – 9.26 GB | ✗ |

The gap between 34.44 GB and 6.83 GB is the entire point: inactive MoE experts
are memory-mapped from SSD and paged in per token.

## Tuning `moe_expert_offload_resident_fraction`

`0.15` was chosen to coexist with FreeLLMAPI + macOS on a 16 GB machine.

| Fraction | Trade-off |
|---|---|
| `0.05` – `0.10` | lowest RAM, most SSD traffic, slowest |
| **`0.15`** | **current — leaves ~9 GB for everything else** |
| `0.25` – `0.40` | faster per token, risks guard/pressure stalls |
| `1.0` | no offload, needs 34 GB — impossible here |

Related flags in `model_settings.json`:

```json
"qwen4_ple_ssd_offload": true,   // offload PLE embedding tables to SSD
"mtp_enabled": true,             // multi-token prediction (already on)
"turboquant_kv_enabled": false,  // KV-cache quantization — not needed yet
"qwen35_ane_prefill_enabled": false  // ANE prefill — untested here
```

`turboquant_kv_enabled` + `turboquant_kv_bits: 4` is the next lever if you want
longer contexts. `qwen35_ane_prefill_*` (ANE/CPU prefill split) could lift the
4.35 tok/s prefill number substantially, but it is unverified on this model.

## Context

`max_model_len` reports **1,048,576** tokens, but `sampling.max_context_window`
is `32768` and `max_tokens` is `32768`. The practical window is 32 K — raising it
costs KV-cache RAM that a 16 GB machine does not have.

Thinking models spend output budget on reasoning: 19 of 29 completion tokens
above were `reasoning_tokens`. Budget `max_tokens` accordingly.

## Honest assessment

7 tok/s is slow for interactive coding but entirely usable for batch work,
summarisation, and anything that is not latency-sensitive. The alternative on
this hardware is a much smaller model. What you get here is a **35B-parameter
model with vision** on a 16 GB laptop, which would otherwise be impossible.
