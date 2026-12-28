# Benchmark Report — Power, CPU & Memory Profiling (`2026-12-28`)

> **Workload classification:** All `S1`–`S5` measurements below are **simulated/mock workloads on real physical iPhone hardware** (Mock OBD2 + Simulated GPS, wireless CoreDevice — **not** live motorcycle rides). Historical voice-latency reference (`bb8bd2d`) is listed separately and is likewise not a P0/P1 live ride test.

---

## 1. Test Hardware, Build & Methodology

- **Device:** Physical iPhone 16 (`A18`, 8 GB RAM, iOS `27.3.1`), connected over **wireless CoreDevice** (no USB charging heat).
- **Build Configuration:** Signed **Release** builds — baseline PID `3400` (pre-`0c1de99`), post-P0/P1 PID `3882` (post-`0c1de99`).
- **Tooling:** `xcrun xctrace` (`Power Profiler`, `Time Profiler`, `SwiftUI`, `Audio System Trace`, `Leaks`).
- **Raw Trace Bundles:** Stored locally outside Git (not committed, not portable across machines).
- **Note on `S5` export:** `Leaks` and `Allocations → Statistics` were exported cleanly in `9a82785` using `xctrace export --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Leaks"]/details/detail[@name="Leaks"]'` (and `Allocations`/`Statistics`), resolving the earlier assumption that `xctrace` omitted `Leaks` XML.

---

## 2. Baseline Scenarios (`S1`–`S5`, Release PID `3400`, Mock-Only)

| Scenario | State | Avg CPU | Peak / p95 CPU | CPU Instr / 60 s | CPU / GPU Impact | Key Finding |
|---|---|---:|---:|---:|---:|---|
| **S1** | Cold Idle (`Ride`, unloaded) | **0.33%** *(0.01% TP)* | 0.0% p50 | 1.5B | 5 / 0 | **PASS** — 40.4 s continuous `0.0%` CPU, zero stray timers, CoreLocation `None`. |
| **S2** | Mock OBD2 + Nav Sim (Voice Off, unloaded) | **13.75%** | 90% p95 / 110% max | 14.3B | 6 / 0 | **FAIL (`>10%`)** — flat across tabs (`Ride 14.16%`, `Nav 13.54%`, `Console 13.56%`); `112,233` SwiftUI updates / 30 s, 0 hitches. |
| **S3a-pre** | Mock + Sim, models loaded (Voice Off, CPU pref) | **14.20%** | 100% p95 / 160% max | 15.3B | 15 / 0 | Idle loaded models add only **+0.45% CPU**; exposed `lstat() = 4.2%`. |
| **S3a** | Always-On Gated (Unlocked, silent) | **14.79%** | 100% p95 / 200% max | 15.2B | 6 / 0 | Net duplex mic + RMS gate + Moonshine 1T idle = **+0.59% CPU**; `AURemoteIO 6 ms (0.01%)`, 0 hang risks, `Normal` IO, `Nominal` thermal. |
| **S3b** | Always-On Gated (**Screen Locked**) | **14.33%** | 100% p95 / 200% max | 13.7B | 6 / 0 | **CRITICAL** — Display `0.0%`, yet Main Thread burned `7,359 / 8,725 ms (84.3%)`; `rsets = 101`. *(Moonshine ORT `~1.8%` came from brief room noise, not a gate bug.)* |
| **S4a** | `ENT On-Demand` Idle (Unlocked, mic off) | **12.54%** | 80% p95 / 110% max | 14.0B | 8 / 0 | **-2.25% CPU** & **-31% active ticks** vs Always-On (`1,335` vs `1,937`). |
| **S4b** | `ENT On-Demand` 4 Turns (**CPU `Zero-GPU`**) | **25.63%** | 100% p95 / 450% max | **80.0B** *(+66.0B)* | **184 / 0** *(sum 184)* | Heavy `ggml_vec_dot_q4_0_q8_0` / `dequantize_row_q4_0` across 4.5 cores. |
| **S4c** | `ENT On-Demand` 4 Turns (**`Fast Metal`**) | **18.87%** | 100% p95 / 230% max | **34.6B** *(+20.6B)* | **109 / 54** *(sum 163)* | **-69% extra CPU instr**, **-11% combined `CPU+GPU` impact** (peak `36 → 23`); Phonon ANE verified (`ANE_ProgramSendRequest`, `MLE5ExecutionStream`); `rsets = 246`. |
| **S5** | `Leaks` churn (2× idle + 2× `Mic Only` lock/unlock, `90.8 s`) | — | — | — | — | PID `3400` survived all 4 churn cycles cleanly. Exported XML: **1 leak** (`Malloc 16 Bytes`, count `1`, stack limit reached); `Allocations` persistent `724.8 MiB` (`386.3 MiB` heap + `338.5 MiB` anon VM, led by one `274.03 MiB` VM alloc), `2.40 GiB` transient freed. |

---

## 3. Optimizations Applied (`0c1de99`)

- **P0 — Off-Screen & Locked-Screen SwiftUI Diff Storm ([ADR-005](../decisions/005-telemetry-isolation.md)):** Dedicated `TelemetryDisplayClock` paused when inactive; leaf observers in `BluetoothTelemetryView`, `BikeDiagnosticsSheet`, `LeanRideView`, and `LiveConsoleView`; `NavigationStore` `@Published` updates gated on `isAppActive && (isNavTabVisible || isConsoleNavVisible)` with always-fresh `currentSnapshot`.
- **P1 — `llama.xcframework` Metal Residency-Set Timer ([ADR-003](../decisions/003-background-compute.md)):** Set `GGML_METAL_NO_RESIDENCY=1` before `llama_backend_init()` in `LlamaLFM3Backend.swift` (skips `_ggml_metal_rsets_init` / `___ggml_metal_rsets_init_block_invoke`).

---

## 4. Before-and-After Comparison (Post-P0/P1, Release PID `3882`, Mock-Only)

| Scenario | Baseline (`PID 3400`) | After P0 + P1 (`PID 3882`) | Change |
|---|---:|---:|---|
| **S2 Overall** *(Mock + Sim, Voice Off)* | `13.75%` (`8,391` samples) | **`6.46%`** (`3,936` samples) | **`-53%`** (PASS `<10%`; `cpu-impact` active `59 → 10 s`) |
| **S2 Breakdown** *(Ride / Nav / Console)* | `14.16%` / `13.54%` / `13.56%` | **`4.17%`** / **`6.00%`** / **`9.00%`** | **`-71%`** / **`-56%`** / **`-34%`** (`ridesHistorySection` / `lstat()` = `0 ms`) |
| **S3b Locked** *(Voice Off, Models Loaded)* | `~14.2%` | **`0.53%`** (`t ≥ 2 s`, `397` samples) | **`-96%`** (`cpu-impact 0.0`, `rsets = 0`) |
| **S3b Locked** *(Always-On Active + Nav Cue)* | `14.33%` (`8,725` samples, `p95 100%`) | **`0.91%`** (`554` samples, **`p95 0.0%`**) | **`-93.6%` (`15.7×`)** (Main Thread `7,359 → 208 ms`, `rsets 101 → 0`, `ExtendedAudioBufferList_Destroy 104 → 3 ms`) |
| **S4c Metal** *(4 Turns, `ENT On-Demand`)* | `18.87%` (`34.6B` instr, `cpu 109 / gpu 54`) | **`11.69%`** (`25.3B` instr, `cpu 95 / gpu 90`) | **`-38%` CPU**, **`-59.5%` Main Thread**, `rsets 246 → 0`; turn #4 remained snappy |

---

## 5. Historical Voice-Latency Reference (`bb8bd2d`, Hardware Test — Not Ride Data)

- **21-turn locked CallKit run** (CPU `LFM3` + `Phonon 31m` ANE `fp16` + `Small-S` `1T ORT`):
  - `TTFA`: **1,025 ms avg** (`106–1,749 ms`) · `STT`: **124 ms** · `TTFT`: **489 ms** · **22.9 tok/s** · `RAM`: **479–646 MB** · `Thermal: nominal`.
  - Pre-dates `0c1de99`, `3eed01d`, `c368fff`, and `3661b30`.

---

## 6. Known Limitations & Unperformed Experiments

- **`S4c` `gpu-impact` delta:** Post-P0/P1 `gpu-impact` rose `54 (4 s, max 23) → 90 (6 s, max 30)` (`13.5 → 15.0 / active s`). Prompt text length was not locked identically across runs, so it is unknown whether this came from a longer turn #4 reply or per-buffer residency work with `GGML_METAL_NO_RESIDENCY=1`.
- **Not re-run post-P0/P1:** `S3a` (`Always-On` unlocked silent), `S4a` (`ENT On-Demand` idle), and `S4b` (CPU `Zero-GPU` 4 turns).
- **Unperformed:** **`S6`** (15–30 min unplugged locked thermal/battery soak comparing `Always-On` vs `ENT On-Demand`).
- **`S5` stack depth:** The single `Malloc 16 Bytes` leak reported `<Call stack limit reached>`, so its allocation site is unattributed.
- **P2 (low priority):** Audio tap converter buffer reuse (`ExtendedAudioBufferList_Destroy` already fell `104 → 3 ms`).
