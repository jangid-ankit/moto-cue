# Architecture Decision Records (ADRs)

Retrospective and ongoing records of significant engineering decisions in moto-cue (formerly NeuroTorq). Accepted ADRs remain historically stable; supersede prior decisions with a new ADR rather than rewriting history.

> **Rename note (2026-12-30):** The app and codebase were fully renamed from `NeuroTorq` / `NeuroTorqV1` (`com.ankit.neurotorq`) to `moto-cue` / `MotoCue` (`com.ankit.motocue`, `MotoCue.*` Keychain/CB IDs). Earlier ADRs keep their original names as historical records.
>
> **Post-ADR evolution notes:** `lab.llm.systemPromptMigrationVersion` referenced in [ADR-002](002-ephemeral-context.md) is now `2`; MAP smoothing noted in [ADR-006](006-fuel-estimation.md) is tracked at [`ROADMAP.md`](../../ROADMAP.md) **P0 #3**.

Undocumented historical alternatives or rationale are explicitly marked as unknown rather than reconstructed.

| ADR | Title | Status | Date |
|---|---|---|---|
| [001](001-native-swift.md) | Native Swift architecture | Accepted | 2026-12-27 |
| [002](002-ephemeral-context.md) | Static system prompt and ephemeral turn context | Accepted | 2026-12-27 |
| [003](003-background-compute.md) | Background compute switching and Metal safety | Accepted | 2026-12-28 |
| [004](004-audio-ownership.md) | Audio session ownership and CallKit integration | Accepted | 2026-12-27 |
| [005](005-telemetry-isolation.md) | High-frequency telemetry observation isolation | Accepted | 2026-12-28 |
| [006](006-fuel-estimation.md) | Fuel estimation strategy | Accepted | 2026-12-27 |
| [007](007-navigation-arbitration.md) | Navigation speech arbitration | Superseded by [008](008-navigation-cue-interruption.md) | 2026-12-27 |
| [008](008-navigation-cue-interruption.md) | Navigation cue interruption, preemption, and freshness | Accepted | 2026-12-30 |
